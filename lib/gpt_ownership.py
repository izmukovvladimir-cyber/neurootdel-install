#!/usr/bin/env python3
"""gpt_ownership.py -- ownership accounting of the gpt-only profile (called by lib/gpt-only-profile.sh, as root).

What it owns: the marker <lib dir>/profile (line 1 "gpt-only", KEY=value lines, the manifest), the sha256 and identity
(device:inode) of every file the installer wrote, the claim of directories, and the uninstall deletion.

Rules (all of them are enforced here, not left to the shell):
  * Ownership is ONLY an explicit write the installer made itself. It is recorded AFTER the whole file is written, read back,
    published and fsynced (the file, then its directory). Before that only a "pending" note exists, and a pending note, an
    intent to make a directory, a path or a matching sha never gives the right to delete anything.
  * Every path is walked component by component with dir_fd and O_NOFOLLOW, starting at "/" for the roots as well; a symlink
    anywhere, an empty component, "." or ".." is an error.
  * Any read, stat or write error stops the command with exit 2 and leaves marker and manifest as they were. An error is never
    read as "absent". A write that returns less than asked is continued until done, a write that returns 0 is an error.
  * A new file is published with link() (it never replaces what is there); an existing file is replaced with renameat2
    RENAME_EXCHANGE and the object that was displaced is checked afterwards (identity and sha256): if it is not the one we
    expected, the exchange is undone and the command refuses. Without renameat2 an existing file is not replaced (refusal).
  * An uninstall writes its whole plan (exact names, identities, private names) durably to a journal next to the lib dir BEFORE
    any change; each step renames the entry to its planned private name, checks the object we now hold (identity and sha256)
    and only then unlinks it; a foreign object is put back under its name with RENAME_NOREPLACE. The touched directory is
    fsynced before the step is marked done; a retry continues the plan from the first unmarked step (never a name pattern),
    and when a foreign object and a taken original name meet it keeps both and the journal and refuses, naming both paths.
  * Deletion needs the full proof: a recorded and confirmed own object whose device:inode and sha256 still match. A directory
    is removed only if it was made by this install (confirmed, same device:inode) and is empty.
  * An install write records the exact temp name it uses (and the staged and the displaced object) durably before link() or the
    exchange; a retry removes only that name, and only while it holds one of those objects (sweep_recorded), never by a pattern.
    A merge over the owner's file (foreign or edited) records its temp too, but there only the staged object may be removed: the
    displaced object is the owner's, and when a write or a retry finds it left under the temp name it is kept and recorded as kept
    (never removed; the uninstall names it). A direct uninstall settles an unfinished "F" record itself (plan_temps): the staged object
    is removed by a plan step, the owner's object is named as kept, anything else stops it with the marker kept.
Not closed (see the report): the brief window in which the renamed entry is absent from its directory, the marker itself
(replaced by rename under the installer lock), a crash between staging the temp file of an INSTALL write and the durable record of
its name (the staged file stays), a crash right after mkdir() (the directory exists and cannot be proven ours).

Exit codes: 0 ok, 1 absent (cat), 2 error (state kept), 3 kept as the owner edited it (write), 4 refused, 5 uninstall done but the
removal of its journal is not confirmed on disk (a repeat confirms it).
Test-only fault points: GPT_OWNERSHIP_FAULT="fail-<point>@<substring of rel>,crash-<point>@...,swap-<point>@..." (inert when unset).
"""
import argparse
import ctypes
import errno
import hashlib
import os
import re
import secrets
import stat
import sys
import time

OPEN_DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
OPEN_REG = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
ROOT_NAMES = ("home", "lib", "sysd", "cron")


class Fail(Exception):
    """An error: the command stops, the state is kept (exit 2)."""


class Refuse(Exception):
    """Not safe, or not ours: nothing is changed (exit 4)."""


class Conflict(Refuse):
    """A refusal of the uninstall for two objects: the moved-aside one and another under the original name (exit 4, "conflict" on stdout)."""


class Absent(Exception):
    """The path (or a parent of it) is not there."""


class Unconfirmed(Exception):
    """Every step of the uninstall is done and its journal is unlinked, but the fsync of the journal directory failed (exit 5)."""


def fault(point, rel="", dfd=None, name=None):
    for item in os.environ.get("GPT_OWNERSHIP_FAULT", "").split(","):
        if not item:
            continue
        act, _, pat = item.partition("@")
        kind, _, what = act.partition("-")
        if what == point and ((rel == pat[:-1]) if pat.endswith("$") else (pat in rel)):   # a trailing "$" means the whole rel
            if kind == "crash":
                os._exit(9)
            if kind == "intr":
                raise KeyboardInterrupt()
            if kind == "wait":
                hold()
            if kind == "swap" and dfd is not None and name is not None:
                tmp = ".swap.%s" % secrets.token_hex(4)
                fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644, dir_fd=dfd)
                os.write(fd, b"foreign update\n")
                os.close(fd)
                os.rename(tmp, name, src_dir_fd=dfd, dst_dir_fd=dfd)
                return
            raise Fail("injected fault at %s (%s)" % (point, rel))


def hold():
    """Test-only: announce the point (the pid goes to GPT_OWNERSHIP_SYNC) and stand still until the test kills this process."""
    sync = os.environ.get("GPT_OWNERSHIP_SYNC")
    if not sync:
        raise Fail("a wait fault point needs GPT_OWNERSHIP_SYNC")
    with open(sync + ".tmp", "w") as fh:
        fh.write("%d\n" % os.getpid())
    os.rename(sync + ".tmp", sync)
    while True:
        time.sleep(0.05)


# ------------------------------------------------------------------------------------------------ low level
def fsync_dir(fd, lenient=False):
    """fsync of a directory: any error raises, and only a confirmed fsync is traced (fsync-dir). lenient is for the install's own
    writes only (marker, files, directories, backups, sweeps): some file systems (sandboxes, network and fuse mounts) have no directory
    fsync and answer EBADF, EINVAL or ENOTSUP, and there an install keeps what that file system makes durable (an uninstall re-checks
    every recorded object by sha256 and dev:ino before it removes it). The uninstall journal, its steps and the confirmation of a repeat
    are never lenient: there the fsync must succeed. (File data is always fsynced strictly.)"""
    try:
        os.fsync(fd)
    except OSError as e:
        if lenient and e.errno in (errno.EBADF, errno.EINVAL, errno.ENOTSUP, errno.EOPNOTSUPP):
            return
        raise
    if os.environ.get("GPT_OWNERSHIP_TRACE") or os.environ.get("GPT_OWNERSHIP_CUT_AT"):
        trace("fsync-dir", fd_path(fd))


def write_all(fd, data):
    view = memoryview(data)
    while len(view):
        n = os.write(fd, view)
        if n <= 0:
            raise Fail("a write returned %d: the file would be incomplete" % n)
        view = view[n:]


def read_all(fd):
    chunks = []
    while True:
        b = os.read(fd, 1 << 20)
        if not b:
            return b"".join(chunks)
        chunks.append(b)


def ident_of(st):
    return "%d:%d" % (st.st_dev, st.st_ino)


def split_rel(rel):
    if not rel or rel.startswith("/"):
        raise Fail("bad relative path %r" % rel)
    parts = rel.split("/")
    for p in parts:
        if p in ("", ".", "..") or "\0" in p or "\t" in p or "\n" in p:
            raise Fail("bad path component %r in %r" % (p, rel))
    return parts


def lstat_at(dfd, name):
    try:
        return os.stat(name, dir_fd=dfd, follow_symlinks=False)
    except FileNotFoundError:
        return None
    except OSError as e:
        raise Fail("cannot stat %s: %s" % (name, e.strerror))


def open_dir_at(dfd, name):
    try:
        return os.open(name, OPEN_DIR, dir_fd=dfd)
    except FileNotFoundError:
        raise Absent(name)
    except OSError as e:
        if e.errno in (errno.ELOOP, errno.ENOTDIR):
            raise Fail("%s is not a plain directory (a symlink or a file in the way)" % name)
        raise Fail("cannot open directory %s: %s" % (name, e.strerror))


def clean_path(path):
    """The configured path as given: absolute, no "..", no empty parts. It is NOT resolved: a symlink in it is refused."""
    if not path.startswith("/"):
        raise Fail("the path %r is not absolute" % path)
    comps = [c for c in path.split("/") if c]
    if any(c in (".", "..") for c in comps):
        raise Fail("the path %r holds '.' or '..'" % path)
    return comps


def open_root(path, parent_only=False):
    """fd of a real directory: every component of the path is opened from "/" with O_NOFOLLOW, so a symlink anywhere in the
    configured path is refused (give the real path). parent_only: the last component may be missing; (fd of the parent, name)."""
    comps = clean_path(path)
    last = None
    if parent_only and comps:
        last = comps.pop()
    cur = os.open("/", OPEN_DIR)
    try:
        for c in comps:
            try:
                nxt = open_dir_at(cur, c)
            except Fail as e:
                raise Fail("%s: the configured path %s must be a real directory path without symlinks" % (e, path))
            os.close(cur)
            cur = nxt
    except BaseException:
        os.close(cur)
        raise
    return (cur, last) if parent_only else cur


def open_reg_at(pfd, name, rel=""):
    """fd of a regular file, never a FIFO / device / symlink: type is checked on the opened object."""
    st = lstat_at(pfd, name)
    if st is None:
        raise Absent(name)
    if not stat.S_ISREG(st.st_mode):
        raise Fail("%s is not a regular file" % name)
    try:
        fd = os.open(name, OPEN_REG, dir_fd=pfd)
    except OSError as e:
        raise Fail("cannot open %s: %s" % (name, e.strerror))
    try:
        fst = os.fstat(fd)
        if not stat.S_ISREG(fst.st_mode):
            raise Fail("%s is not a regular file" % name)
        fault("read", rel or name)
        return fd, fst
    except BaseException:
        os.close(fd)
        raise


def read_obj(pfd, name, rel=""):
    """(sha256, identity, bytes) of the regular file name."""
    fd, fst = open_reg_at(pfd, name, rel)
    try:
        data = read_all(fd)
    except OSError as e:
        raise Fail("cannot read %s: %s" % (name, e.strerror))
    finally:
        os.close(fd)
    return hashlib.sha256(data).hexdigest(), ident_of(fst), data


_libc = None


def renameat2(dfd, a, b, flags):
    global _libc
    fault("renameat2", a)
    try:
        if _libc is None:
            _libc = ctypes.CDLL(None, use_errno=True)
        fn = _libc.renameat2
    except (OSError, AttributeError):
        raise Refuse("renameat2 is not available here: an existing object cannot be replaced or restored safely")
    fn.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    if fn(dfd, os.fsencode(a), dfd, os.fsencode(b), flags) != 0:
        e = ctypes.get_errno()
        if e in (errno.ENOSYS, errno.EINVAL, errno.EOPNOTSUPP):
            raise Refuse("renameat2 is not supported on this system or file system (%s): nothing was replaced" % os.strerror(e))
        raise OSError(e, os.strerror(e))


def exchange(dfd, a, b):
    renameat2(dfd, a, b, 2)          # RENAME_EXCHANGE


def rename_noreplace(dfd, a, b):
    renameat2(dfd, a, b, 1)          # RENAME_NOREPLACE


def tmp_name(base, tag):
    return ".%s.%s.%s" % (base[:40], tag, secrets.token_hex(5))


# ------------------------------------------------------------------------------------------------ state
TMP_RE = re.compile(r"^\.[^/\t\n]{1,40}\.tmp\.[0-9a-f]{10}$")


class State:
    """The marker file and its manifest. Entry: [type, sha, ident, pending, pident] ("-" = none).
    temps: the exact temp name an unfinished install write uses for (root, rel), recorded durably BEFORE that name can hold anything
    but the staged file: (name, staged sha, staged ident, displaced sha, displaced ident, letter). A retry removes only that name, and
    only while it holds one of those two objects (see sweep_recorded); marker line "D<TAB>root<TAB>name<TAB>sha<TAB>ident<TAB>sha<TAB>ident<TAB>rel".
    Letter "F" instead of "D" (same fields): the write merges over the owner's file, only the staged object may be removed.
    kept: an object of the owner displaced by such a merge and left under the temp name, never removed: (sha, ident, rel of the
    target) by the path of the kept object; marker line "K<TAB>root<TAB>sha<TAB>ident<TAB>rel<TAB>path"."""

    def __init__(self, lfd, libdir, roots, must_exist=True):
        self.lfd = lfd
        self.libdir = libdir
        self.keys = []
        self.entries = {}
        self.temps = {}
        self.kept = {}
        self.swept = []          # (root, rel, temp name) of owner's objects sweep_recorded moved to kept in memory, reported after the save
        self.exists = False
        self.roots = roots
        if lfd is None:          # the lib dir is not there yet: no marker
            if must_exist:
                raise Fail("no profile marker: %s does not exist" % libdir)
            return
        st = lstat_at(lfd, "profile")
        if st is None:
            if must_exist:
                raise Fail("no profile marker in %s" % libdir)
            return
        if not stat.S_ISREG(st.st_mode):
            raise Fail("%s/profile is not a regular file" % libdir)
        fd, _ = open_reg_at(lfd, "profile")
        try:
            raw = read_all(fd)
        except OSError as e:
            raise Fail("cannot read the marker: %s" % e.strerror)
        finally:
            os.close(fd)
        lines = raw.decode("utf-8", "strict").split("\n")
        if lines and lines[-1] == "":
            lines.pop()
        if not lines or lines[0] != "gpt-only":
            raise Fail("%s/profile is not a gpt-only marker" % libdir)
        for ln in lines[1:]:
            if ln.startswith("M\t"):
                f = ln.split("\t", 7)
                if len(f) != 8 or f[1] not in ROOT_NAMES or f[2] not in ("f", "d"):
                    raise Fail("malformed manifest line in the marker")
                if (f[1], f[7]) == ("lib", "profile"):     # the marker itself: reserved, as in Plan.parse
                    raise Fail("malformed manifest line in the marker (lib/profile is the marker itself)")
                self.entries[(f[1], f[7])] = [f[2], f[3], f[4], f[5], f[6]]
            elif ln.startswith("D\t") or ln.startswith("F\t"):
                f = ln.split("\t", 7)
                if len(f) != 8 or f[1] not in ROOT_NAMES or not TMP_RE.match(f[2]):
                    raise Fail("malformed temp record in the marker")
                split_rel(f[7])
                self.temps[(f[1], f[7])] = (f[2], f[3], f[4], f[5], f[6], f[0])
            elif ln.startswith("K\t"):
                f = ln.split("\t", 5)
                if len(f) != 6 or f[1] not in ROOT_NAMES or not TMP_RE.match(split_rel(f[5])[-1]):
                    raise Fail("malformed kept record in the marker")
                split_rel(f[4])
                self.kept[(f[1], f[5])] = (f[2], f[3], f[4])
            elif "=" in ln:
                k, _, v = ln.partition("=")
                self.keys.append((k, v))
            elif ln:
                raise Fail("malformed line in the marker")
        self.exists = True

    def get(self, key):
        for k, v in self.keys:
            if k == key:
                return v
        return None

    def check_roots(self):
        for name in ROOT_NAMES:
            want = self.get("ROOT_" + name)
            if want is not None and want != self.roots[name]:
                raise Fail("root %s is %s now, the install recorded %s: the paths differ from the install" % (name, self.roots[name], want))

    def render(self):
        out = ["gpt-only"] + ["%s=%s" % kv for kv in self.keys]
        for (root, rel), (ty, sha, ident, pend, pident) in self.entries.items():
            out.append("M\t%s\t%s\t%s\t%s\t%s\t%s\t%s" % (root, ty, sha, ident, pend, pident, rel))
        for (root, rel), rec in self.temps.items():
            out.append("%s\t%s\t%s\t%s" % (rec[5], root, "\t".join(rec[:5]), rel))
        for (root, path), (sha, ident, rel) in self.kept.items():
            out.append("K\t%s\t%s\t%s\t%s\t%s" % (root, sha, ident, rel, path))
        return ("\n".join(out) + "\n").encode("utf-8")

    def save(self):
        data = self.render()
        tmp = None
        try:
            for _ in range(20):
                tmp = ".profile.%s" % secrets.token_hex(6)
                try:
                    fd = os.open(tmp, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o644, dir_fd=self.lfd)
                    break
                except FileExistsError:
                    tmp = None
            if tmp is None:
                raise Fail("no free temp name in %s" % self.libdir)
            try:
                write_all(fd, data)
                os.fchmod(fd, 0o644)
                os.fsync(fd)
                os.lseek(fd, 0, os.SEEK_SET)
                if read_all(fd) != data:
                    raise Fail("the marker did not read back as written")
            finally:
                os.close(fd)
            fault("before-marker-rename")
            os.rename(tmp, "profile", src_dir_fd=self.lfd, dst_dir_fd=self.lfd)   # our own marker, replaced under the installer lock
            tmp = None
            fsync_dir(self.lfd, lenient=True)
        except OSError as e:
            raise Fail("cannot write the marker: %s" % e.strerror)
        finally:
            if tmp is not None:
                try:
                    os.unlink(tmp, dir_fd=self.lfd)
                except OSError:
                    pass

    def set(self, root, rel, ent):
        self.entries[(root, rel)] = ent

    def drop(self, root, rel):
        self.entries.pop((root, rel), None)


def confirmed(ent):
    """True only for an object whose creation/write was finished, fsynced and recorded with its identity."""
    if ent is None:
        return False
    if ent[0] == "d":
        return ent[2] != "-" and ent[3] == "-"
    return ent[1] != "-" and ent[2] != "-"


class Tree:
    def __init__(self, roots, uid, gid):
        self.roots = roots
        self.uid = uid
        self.gid = gid
        self.fds = {}

    def root_fd(self, name):
        if name not in self.fds:
            try:
                self.fds[name] = open_root(self.roots[name])
            except Absent:
                raise Absent(self.roots[name])
        return self.fds[name]

    def close(self):
        for fd in self.fds.values():
            try:
                os.close(fd)
            except OSError:
                pass

    def chown(self, root, fd):
        if root == "home" and self.uid is not None:
            try:
                os.fchown(fd, self.uid, self.gid if self.gid is not None else -1)
            except OSError as e:
                raise Fail("cannot chown: %s" % e.strerror)

    def walk(self, state, root, parts, create=False):
        """fd of the directory holding parts[-1]. Missing parents are made (create) one by one: the intent is noted, the
        directory is made exclusively, fsynced, and only then recorded as ours with its identity."""
        cur = os.dup(self.root_fd(root))
        so_far = []
        try:
            for comp in parts[:-1]:
                so_far.append(comp)
                rel = "/".join(so_far)
                try:
                    nxt = open_dir_at(cur, comp)
                    ent = state.entries.get((root, rel)) if state else None
                    if ent and ent[0] == "d" and not confirmed(ent):
                        os.close(nxt)
                        raise Refuse("%s exists and cannot be proven to be made by this install (an unfinished claim)" % rel)
                except Absent:
                    if not create:
                        raise
                    nxt = make_dir(self, state, root, cur, rel, comp, 0o755)
                os.close(cur)
                cur = nxt
            return cur
        except BaseException:
            os.close(cur)
            raise


def make_dir(tree, state, root, pfd, rel, name, mode):
    """Create the directory exclusively. Returns its fd. The claim is recorded only after the mkdir and the fsync of the parent."""
    prev = state.entries.get((root, rel))
    state.set(root, rel, ["d", "-", "-", "intent", "-"])
    state.save()
    fault("before-mkdir", rel)
    try:
        os.mkdir(name, mode, dir_fd=pfd)
    except FileExistsError:
        if prev is None:
            state.drop(root, rel)
        else:
            state.set(root, rel, prev)
        state.save()
        raise Refuse("%s was made by someone else meanwhile: it is not claimed" % rel)
    except OSError as e:
        raise Fail("cannot create %s: %s" % (rel, e.strerror))
    fault("after-mkdir", rel)
    dfd = open_dir_at(pfd, name)
    try:
        os.fchmod(dfd, mode)
        tree.chown(root, dfd)
        st = os.fstat(dfd)
        fsync_dir(dfd, lenient=True)
        fsync_dir(pfd, lenient=True)
    except OSError as e:
        os.close(dfd)
        raise Fail("cannot finish %s: %s" % (rel, e.strerror))
    except BaseException:
        os.close(dfd)
        raise
    state.set(root, rel, ["d", "-", ident_of(st), "-", "-"])
    state.save()
    return dfd


def classify(tree, state, root, rel):
    """absent | ours | published | edited | foreign | dir-ours | dir-foreign | unproven | symlink | other. Errors raise."""
    parts = split_rel(rel)
    try:
        pfd = tree.walk(state, root, parts)
    except Absent:
        return "absent", None, None
    except Refuse:
        return "unproven", None, None
    try:
        st = lstat_at(pfd, parts[-1])
        if st is None:
            return "absent", None, None
        ent = state.entries.get((root, rel))
        if stat.S_ISLNK(st.st_mode):
            return "symlink", ent, st
        if stat.S_ISDIR(st.st_mode):
            if ent and ent[0] == "d":
                if ent[3] == "intent":
                    return "unproven", ent, st
                if confirmed(ent) and ent[2] == ident_of(st):
                    return "dir-ours", ent, st
            return "dir-foreign", ent, st
        if not stat.S_ISREG(st.st_mode):
            return "other", ent, st
        if not ent or ent[0] != "f":
            return "foreign", ent, st
        sha, ident, _ = read_obj(pfd, parts[-1], rel)
        if ent[1] != "-" and ent[2] != "-" and sha == ent[1] and ident == ent[2]:
            return "ours", ent, st
        if ent[3] != "-" and sha == ent[3] and ident == ent[4]:
            return "published", ent, st
        return ("edited" if ent[1] != "-" else "foreign"), ent, st
    finally:
        os.close(pfd)


# ------------------------------------------------------------------------------------------------ writing
def stage_tmp(tree, root, pfd, base, data, mode):
    """A complete, fsynced, read-back-verified temp file next to the target. Returns (name, identity)."""
    for _ in range(30):
        tmp = tmp_name(base, "tmp")
        try:
            fd = os.open(tmp, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=pfd)
            break
        except FileExistsError:
            continue
        except OSError as e:
            raise Fail("cannot create a temp file for %s: %s" % (base, e.strerror))
    else:
        raise Fail("no free temp name for %s" % base)
    try:
        write_all(fd, data)
        os.fchmod(fd, mode)
        tree.chown(root, fd)
        os.fsync(fd)
        os.lseek(fd, 0, os.SEEK_SET)
        if read_all(fd) != data:
            raise Fail("%s did not read back as written" % base)
        return tmp, ident_of(os.fstat(fd))
    except BaseException:
        try:
            os.unlink(tmp, dir_fd=pfd)
        except OSError:
            pass
        raise
    finally:
        os.close(fd)


def unlink_quiet(pfd, name):
    try:
        os.unlink(name, dir_fd=pfd)
    except OSError:
        pass


def backup_copy(tree, root, pfd, name, suffix, data, rel):
    """A guaranteed copy of a foreign file before it is replaced: <name><suffix>, or <name><suffix>.1 ... .9 when those hold other
    content. Backups are never recorded as ours, so no uninstall ever deletes them."""
    want = hashlib.sha256(data).hexdigest()
    for i in range(10):
        cand = name + suffix + ("" if i == 0 else ".%d" % i)
        st = lstat_at(pfd, cand)
        if st is None:
            tmp, _ = stage_tmp(tree, root, pfd, cand, data, 0o600)
            try:
                os.link(tmp, cand, src_dir_fd=pfd, dst_dir_fd=pfd, follow_symlinks=False)
            except FileExistsError:
                st = lstat_at(pfd, cand)
            finally:
                unlink_quiet(pfd, tmp)
            if st is None:
                fsync_dir(pfd, lenient=True)
                return cand
        if st is not None and stat.S_ISREG(st.st_mode) and read_obj(pfd, cand, rel)[0] == want:
            return cand
    raise Refuse("no free backup name for %s: nothing was replaced" % rel)


def kept_path(rel, name):
    """The rel (in the same root) of the temp name <name> of rel: it lives in the directory of rel."""
    return "/".join(split_rel(rel)[:-1] + [name])


def full_path(state, root, rel):
    return os.path.join(state.roots[root], *split_rel(rel))


def on_disk(state):
    """The marker as it is on the disk now (re-read, not the state in memory), or None when it cannot be read."""
    try:
        return State(state.lfd, state.libdir, state.roots)
    except (Fail, OSError, ValueError):
        return None


def temp_recorded(state, root, rel, name):
    """True only when the marker on the disk names <name> as the temp of root:rel."""
    disk = on_disk(state)
    return disk is not None and (disk.temps.get((root, rel)) or ("",))[0] == name


def sweep_recorded(state, root, rel, pfd):
    """A cut install write can leave its temp name behind: the staged file (cut before the exchange, or between link() and the
    unlink of the temp) or the displaced object (cut after the exchange). Only the exact name recorded before the write is looked
    at, never a name pattern, and it is removed only while it holds one of the two recorded objects (regular file, same sha256 and
    device:inode); any other name, even a hardlink of the same object, is the owner's and stays (an "F" record over an object it cannot name stops the
    repeat instead and stays). An "F" record (a merge over the
    owner's file) removes only the staged object: the displaced object there is the owner's, it stays and is recorded as kept in the
    same save that drops the temp record. The record is dropped from the in-memory state (the caller saves it) only after the
    directory of the name is synced, whatever the name holds: an unlink by an earlier run may not be durable yet, and the marker
    save syncs only its own directory. Any error keeps the record. Returns True when there was a record."""
    rec = state.temps.get((root, rel))
    if rec is None:
        return False
    name, ssha, sident, dsha, dident, letter = rec
    st = lstat_at(pfd, name)
    ours = keep = False
    if st is not None and stat.S_ISREG(st.st_mode):
        sha, ident, _ = read_obj(pfd, name, rel)
        if letter == "F":
            ours = (sha, ident) == (ssha, sident)
            keep = not ours and (sha, ident) == (dsha, dident)
        else:
            ours = (sha, ident) in ((ssha, sident), (dsha, dident))
    if letter == "F" and st is not None and not ours and not keep:
        # an object the record cannot name (the owner edited his displaced object in place, or put something there): never dropped
        # with its record, the repeat stops and names it, as the direct uninstall does (plan_temps)
        raise Fail("the temp file %s a cut merge left for %s holds an object that is neither the one the install staged nor the one it "
                   "replaced: it is left as it is and stays recorded; check it, move it away and run the installer again"
                   % (full_path(state, root, kept_path(rel, name)), rel))
    try:
        fsync_dir(pfd, lenient=True)                # what the cut left at the target (or an earlier unlink of name) is durable
        if ours:
            os.unlink(name, dir_fd=pfd)
            trace("mutate", "unlink %s" % name)
            fsync_dir(pfd, lenient=True)
    except OSError as e:
        raise Fail("cannot %s the temp file %s a cut install left for %s: %s"
                   % ("remove" if ours else "confirm the state of", name, rel, e.strerror))
    if keep:
        state.kept[(root, kept_path(rel, name))] = (dsha, dident, rel)
        state.swept.append((root, rel, name))       # said by save_report() after the save, from what the disk then holds
    state.temps.pop((root, rel), None)
    return True


def kept_state(state, root, rel, name):
    """What the marker on the DISK says about the owner's object left under temp name <name> of root:rel: "K" (recorded as kept), "F"
    (only the temp record is there, a repeat is needed) or "none" (nothing, or the marker cannot be read)."""
    disk = on_disk(state)
    if disk is None:
        return "none"
    if (root, kept_path(rel, name)) in disk.kept:
        return "K"
    if (disk.temps.get((root, rel)) or ("",))[0] == name:
        return "F"
    return "none"


KEPT_SAYS = {"K": "recorded as kept, the installer never removes it",
             "F": "only its temp record (F) is on disk, it is not kept yet: run the installer again",
             "none": "NOT recorded: check it yourself"}


def save_report(state):
    """state.save(), then the message for every owner's object sweep_recorded kept (also when the save failed, then the error goes on)."""
    try:
        state.save()
    finally:
        pending, state.swept = state.swept, []
        for root, rel, name in pending:
            sys.stderr.write("warning: the object replaced in %s (the owner's) is kept as %s: %s\n"
                             % (full_path(state, root, rel), full_path(state, root, kept_path(rel, name)),
                                KEPT_SAYS[kept_state(state, root, rel, name)]))


def write_file(tree, state, root, rel, data, mode, policy="ours", backup_suffix="", base=None):
    """Write data to root:rel. policy "ours": only what is absent, ours or (with backup_suffix) a foreign file that is kept as a
    backup; policy "merge": an existing file is replaced in place and recorded as ours only if it was absent or ours.
    Returns "written" | "same" | "kept" (the owner edited it)."""
    if not data:
        raise Fail("refusing to write an empty %s" % rel)
    newsha = hashlib.sha256(data).hexdigest()
    parts = split_rel(rel)
    name = parts[-1]
    pfd = tree.walk(state, root, parts, create=True)
    try:
        kind, ent, st = classify(tree, state, root, rel)
        if kind in ("symlink", "other", "dir-foreign", "dir-ours", "unproven"):
            raise Refuse("%s exists and is not a regular file of this install (%s)" % (rel, kind))
        cur = None
        if kind != "absent":
            cur = read_obj(pfd, name, rel)[:2]
        if base is not None and (cur if kind != "absent" else "absent") != base:
            raise Refuse("%s changed after it was read (an edit by the owner?): nothing was written, run the installer again" % rel)
        own = kind in ("absent", "ours", "published")
        if kind == "published":
            if cur[0] == newsha:
                fd, _ = open_reg_at(pfd, name, rel)
                try:
                    os.fsync(fd)
                finally:
                    os.close(fd)
                fsync_dir(pfd, lenient=True)
                sweep_recorded(state, root, rel, pfd)
                state.set(root, rel, ["f", newsha, cur[1], "-", "-"])
                save_report(state)
                return "same"
        if sweep_recorded(state, root, rel, pfd):
            save_report(state)
        if kind == "ours" and cur[0] == newsha:
            return "same"
        if kind == "edited" and policy != "merge":
            return "kept"
        if kind == "foreign":
            if policy == "merge":
                own = False
            elif backup_suffix:
                own = True
            else:
                raise Refuse("%s exists and is not what this install wrote" % rel)
        if kind in ("foreign", "edited") and policy == "merge":
            own = False
        if kind == "foreign" and backup_suffix and policy != "merge":
            fault("before-backup-link", rel)
            backup_copy(tree, root, pfd, name, backup_suffix, read_obj(pfd, name, rel)[2], rel)
        tmp, tident = stage_tmp(tree, root, pfd, name, data, mode)
        prev = state.entries.get((root, rel))
        swapped = False
        published = False                                   # rel may hold the new version: set BEFORE link() or the exchange
        try:
            if own:
                if prev and prev[0] == "f" and prev[1] != "-":
                    state.set(root, rel, ["f", prev[1], prev[2], newsha, tident])
                else:
                    state.set(root, rel, ["f", "-", "-", newsha, tident])
            # the exact temp name and both objects it may hold go into the same durable save, before link() or the exchange; over the
            # owner's file ("F") the record lets a repeat remove only the staged object, the displaced one is the owner's and is kept
            state.temps[(root, rel)] = (tmp, newsha, tident) + (tuple(cur) if cur else ("-", "-")) + ("D" if own else "F",)
            state.save()
            fault("before-rename", rel)
            if kind == "absent":
                published = True                            # an interrupt right after link() must not roll back what it published
                try:
                    os.link(tmp, name, src_dir_fd=pfd, dst_dir_fd=pfd, follow_symlinks=False)
                except FileExistsError:
                    published = False
                    raise Refuse("%s appeared meanwhile: it is not replaced" % rel)
                except Exception:
                    published = False                       # an ordinary failure means nothing was linked
                    raise
                trace("mutate", "link %s %s" % (tmp, name))
                try:
                    os.unlink(tmp, dir_fd=pfd)
                except OSError as e:
                    # rel is published: the saved pending entry and the D record of tmp stay (no rollback below), a repeat sweeps tmp
                    left, tmp = tmp, None
                    raise Fail("%s was written, but its temp file %s could not be removed (%s): it stays recorded, run the installer "
                               "again" % (rel, left, e.strerror))
                trace("mutate", "unlink %s" % tmp)
            else:
                fault("before-exchange", rel, pfd, name)
                swapped = published = True                  # set BEFORE the call: an interrupt right after it must not unlink the displaced object under tmp
                try:
                    exchange(pfd, tmp, name)
                except Exception:
                    swapped = published = False             # an ordinary failure means nothing was exchanged; only an interrupt keeps the flag
                    raise
                trace("mutate", "exchange %s %s" % (tmp, name))
                fault("after-exchange", rel)
                try:
                    gone = read_obj(pfd, tmp, rel)[:2]      # the object that was displaced
                except (Fail, Absent) as e:
                    exchange(pfd, tmp, name)                # cannot check it: put it back, report the error
                    swapped = published = False
                    raise Fail("cannot check the object that was replaced in %s (%s): it was put back" % (rel, e))
                if gone != cur:
                    exchange(pfd, tmp, name)                # not what we checked: put it back
                    swapped = published = False
                    raise Refuse("%s changed while it was being replaced: left as it is" % rel)
                try:
                    os.unlink(tmp, dir_fd=pfd)
                except OSError as e:
                    # rel holds the new version and tmp the displaced object: when own, the saved pending entry and the D record of
                    # tmp stay (no rollback below) and a repeat sweeps tmp through the record; otherwise the owner's object (checked
                    # just above) stays there and is recorded as kept in place of the F record (if that save fails, the F record
                    # stays and a repeat records it as kept); it is never removed
                    left, tmp, swapped = tmp, None, False
                    if own:
                        raise Fail("%s was written, but its temp file %s (the replaced object) could not be removed (%s): it stays "
                                   "recorded, run the installer again" % (rel, left, e.strerror))
                    kp = kept_path(rel, left)
                    try:
                        fsync_dir(pfd, lenient=True)    # the exchange is durable before the F record becomes K: on a fatal error F stays
                    except OSError as e2:
                        raise Fail("%s was written, but the exchange in its directory is not confirmed on disk (%s): the object it replaced "
                                   "(the owner's) is left as %s, only its temp record (F) stays: run the installer again"
                                   % (rel, e2.strerror, full_path(state, root, kp)))
                    state.temps.pop((root, rel), None)
                    state.kept[(root, kp)] = (cur[0], cur[1], rel)
                    try:
                        state.save()
                    except Fail:
                        pass
                    raise Fail("%s was written, but the object it replaced (the owner's) could not be removed (%s): it is kept as %s, %s"
                               % (rel, e.strerror, full_path(state, root, kp), KEPT_SAYS[kept_state(state, root, rel, left)]))
                swapped = False                             # tmp is gone; rel stays published (published stays set)
                trace("mutate", "unlink %s" % tmp)
            tmp = None
            fault("after-publish", rel)
            fsync_dir(pfd, lenient=True)
        except BaseException:
            if swapped:
                # the exchange may have taken effect: rel may hold the new version and tmp the displaced object. The saved record of
                # tmp (it names both objects) stays, and when own the pending entry too, no rollback below; a repeat sweeps tmp, and
                # over the owner's file it removes only the staged object and records the owner's object as kept
                sys.stderr.write("error: the replaced object of %s is left as %s (it could not be put back)%s\n"
                                 % (rel, full_path(state, root, kept_path(rel, tmp)),
                                    ": it stays recorded, run the installer again" if temp_recorded(state, root, rel, tmp)
                                    else ": it is NOT recorded, check it yourself"))
                tmp = None
            elif published:
                # link() or the exchange took effect: rel holds the new version. When own, the saved pending entry and the D record
                # of tmp stay (no rollback below); tmp (the staged object, or a free name after its unlink) is left to the repeat,
                # which removes it only while it holds a recorded object, so an object put there meanwhile is never touched
                if tmp is not None:
                    sys.stderr.write("error: %s was written, its temp name %s is left%s\n"
                                     % (rel, full_path(state, root, kept_path(rel, tmp)),
                                        ": it stays recorded, run the installer again" if temp_recorded(state, root, rel, tmp)
                                        else ": it is NOT recorded, check it yourself"))
                tmp = None
            elif tmp is not None:
                # only the staged object itself, never an object put on that name meanwhile. The D record of tmp goes only when the name
                # is confirmed free (absent, or the staged object removed) or confirmed to hold a foreign object, which stays untouched
                # and unrecorded as in sweep_recorded, and in every case only after the directory of tmp is synced; a failed check,
                # unlink or fsync keeps the record, so a repeat sweeps tmp
                settled = False
                try:
                    st = lstat_at(pfd, tmp)
                    if st is not None and stat.S_ISREG(st.st_mode) and read_obj(pfd, tmp, rel)[:2] == (newsha, tident):
                        os.unlink(tmp, dir_fd=pfd)
                    fsync_dir(pfd, lenient=True)    # absent, removed or foreign: the directory of tmp is synced before its record goes
                    settled = True
                except (Fail, Absent, OSError):
                    pass
            if tmp is not None:
                if settled:
                    state.temps.pop((root, rel), None)      # a run that is still alive reports its leftover itself (below)
                if prev is None:
                    state.drop(root, rel)
                else:
                    state.set(root, rel, prev)
                try:
                    state.save()
                except Fail:
                    pass
                if not settled:                             # what the disk holds after that save decides the message
                    sys.stderr.write("error: the temp file %s of %s could not be checked or removed: %s\n"
                                     % (full_path(state, root, kept_path(rel, tmp)), rel,
                                        "it stays recorded, run the installer again" if temp_recorded(state, root, rel, tmp)
                                        else "it is NOT recorded (its record could not be saved), remove it yourself once you checked it "
                                             "holds the new version"))
            raise
        state.temps.pop((root, rel), None)
        if own:
            state.set(root, rel, ["f", newsha, tident, "-", "-"])
        else:
            state.drop(root, rel)
        state.save()
        return "written"
    finally:
        os.close(pfd)


def read_src(path):
    try:
        with open(path, "rb") as fh:
            return fh.read()
    except OSError as e:
        raise Fail("cannot read the source %s: %s" % (path, e.strerror))


ENV_KEY = re.compile(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$")


def env_transform(old, token, owner, port):
    """The same edit the default profile makes to ~/.hermes/.env (kept lines stay, our keys are set)."""
    lines = old.decode("utf-8").splitlines() if old else []
    have = {}
    for i, line in enumerate(lines):
        m = ENV_KEY.match(line)
        if m and not line.lstrip().startswith("#"):
            have[m.group(1)] = (i, m.group(2).strip("'\""))

    def put(key, value, force):
        if key in have:
            if force or not have[key][1]:
                lines[have[key][0]] = "%s=%s" % (key, value)
        else:
            lines.append("%s=%s" % (key, value))
            have[key] = (len(lines) - 1, value)

    if token:
        put("TELEGRAM_BOT_TOKEN", token, True)
    if owner:
        put("TELEGRAM_ALLOWED_USERS", owner, False)
    if port:   # empty port = no api_server (the server doctor's home: 8642 is the agent's), as _AUDITOR_ENV_PY in install.sh
        put("API_SERVER_KEY", secrets.token_hex(32), False)
        put("API_SERVER_HOST", "127.0.0.1", True)
        put("API_SERVER_PORT", port, False)
    return ("\n".join(lines) + "\n").encode("utf-8")


# ------------------------------------------------------------------------------------------------ deleting: the uninstall plan
# An uninstall first writes its whole PLAN to a journal file next to the lib dir, in its parent:
#   <parent of the lib dir>/.<lib dir name>.gpt-uninstall-plan
# Every step carries the exact names and the identity of its object (sha256 and device:inode, as in the manifest) and the exact
# private name it moves the object to. The journal outlives the marker and the rmdir of the lib dir, a retry finds it from the
# configured lib path alone, and only root writes in that directory. Order: the plan is durable (temp file, fsync, rename, fsync of
# the directory) BEFORE the first change; each step re-checks its object against the plan, the touched directory is fsynced after
# the step, and only then the step is marked done (durable again). A retry continues at the first step that is not marked. The
# journal is removed last.
PLAN_HEAD = "gpt-only-uninstall-plan 1"
PLAN_Q = re.compile(r"^\.[^/\t\n]{1,40}\.rm\.[0-9a-f]{10}$")
PLAN_KINDS = ("f", "d", "info", "marker", "lib")
PLAN_STATUS = ("todo", "removed", "kept", "gone")
PLAN_FIELDS = ("status", "kind", "root", "sha", "ident", "q", "rel", "why")
PLAN_END = re.compile(r"^END\t(0|[1-9][0-9]{0,5})$")          # the last line: the number of steps (a cut plan has none, or a wrong one)
PLAN_SHA = re.compile(r"^[0-9a-f]{64}$")
PLAN_IDENT = re.compile(r"^[0-9]+:[0-9]+$")


def plan_name(leaf):
    return ".%s.gpt-uninstall-plan" % leaf


_traced = [0]


def trace(ev, detail=""):
    """Test-only, inert when unset. GPT_OWNERSHIP_TRACE=<file>: the order of changes, journal writes and fsyncs is appended there.
    GPT_OWNERSHIP_CUT_AT=<n>[:kill|:hold]: right after the n-th traced event the process dies (os._exit), kills itself with
    SIGKILL, or holds still for the test to kill it (see hold). GPT_OWNERSHIP_CUT_MARK=<file>: the cut that fires first writes
    "cut <n>[:how] <event> <detail>" there (fsynced), the proof that it happened and where. GPT_OWNERSHIP_CUT_REL=<rel>: all of the
    above only in the write/env command of that rel (see main). GPT_OWNERSHIP_CUT_COUNT=<file>: the count is kept in that file, so the
    two processes of one uninstall (its journal phase and its run) count as one."""
    path = os.environ.get("GPT_OWNERSHIP_TRACE")
    if path:
        with open(path, "a") as fh:
            fh.write("%s %s\n" % (ev, detail))
    cut = os.environ.get("GPT_OWNERSHIP_CUT_AT")
    if cut:
        cnt = os.environ.get("GPT_OWNERSHIP_CUT_COUNT")
        if cnt:
            try:
                with open(cnt) as fh:
                    _traced[0] = int(fh.read() or 0)
            except FileNotFoundError:
                _traced[0] = 0
        _traced[0] += 1
        if cnt:
            with open(cnt, "w") as fh:
                fh.write("%d" % _traced[0])
        n, _, how = cut.partition(":")
        if _traced[0] == int(n):
            mark = os.environ.get("GPT_OWNERSHIP_CUT_MARK")
            if mark:
                with open(mark, "a") as fh:
                    fh.write("cut %s %s %s\n" % (cut, ev, detail))
                    fh.flush()
                    os.fsync(fh.fileno())
            if how == "kill":
                os.kill(os.getpid(), 9)
            if how == "hold":
                hold()
            os._exit(9)


def fd_path(fd):
    try:
        return os.readlink("/proc/self/fd/%d" % fd)
    except OSError:
        return "?"


class Plan:
    """The uninstall plan: the recorded roots and the steps (each a dict of PLAN_FIELDS, "-" = none)."""

    def __init__(self, roots):
        self.roots = dict(roots)
        self.steps = []

    def add(self, status, kind, root, rel, sha="-", ident="-", q="-", why="-"):
        self.steps.append({"status": status, "kind": kind, "root": root, "sha": sha, "ident": ident, "q": q, "rel": rel,
                           "why": clean_why(why)})

    def render(self):
        out = [PLAN_HEAD] + ["ROOT_%s=%s" % (n, self.roots[n]) for n in ROOT_NAMES]
        out += ["\t".join(["S"] + [s[k] for k in PLAN_FIELDS]) for s in self.steps]
        out.append("END\t%d" % len(self.steps))
        return ("\n".join(out) + "\n").encode("utf-8")

    @classmethod
    def parse(cls, raw, where):
        bad = Fail("the uninstall journal %s is malformed: nothing was changed, it stays" % where)
        try:
            lines = raw.decode("utf-8", "strict").split("\n")
        except UnicodeDecodeError:
            raise bad
        # complete or refused: the head, each root once in the order render() writes them, the steps, the count line last
        n = len(ROOT_NAMES)
        if len(lines) < n + 3 or lines[-1] != "" or lines[0] != PLAN_HEAD:
            raise bad
        plan = cls({})
        for name, ln in zip(ROOT_NAMES, lines[1:n + 1]):
            k, eq, v = ln.partition("=")
            if k != "ROOT_" + name or not eq or not v:
                raise bad
            plan.roots[name] = v
        end = PLAN_END.match(lines[-2])
        if not end or int(end.group(1)) != len(lines) - n - 3:
            raise bad
        for ln in lines[n + 1:-2]:
            f = ln.split("\t")
            if f[0] != "S" or len(f) != len(PLAN_FIELDS) + 1:
                raise bad
            s = dict(zip(PLAN_FIELDS, f[1:]))
            if not cls._step_ok(s):
                raise bad
            plan.steps.append(s)
        # the order build_plan writes: object and info steps, then exactly one marker step, then at most one lib step, last
        kinds = [s["kind"] for s in plan.steps]
        if kinds.count("marker") != 1:
            raise bad
        m = kinds.index("marker")
        if set(kinds[:m]) - {"f", "d", "info"} or kinds[m:] not in (["marker"], ["marker", "lib"]):
            raise bad
        # each object is named by one step: the planner writes one step per manifest entry, and the manifest has one per (root, rel)
        objs = [(s["root"], s["rel"]) for s in plan.steps[:m]]
        if len(set(objs)) != len(objs):
            raise bad
        # lib/profile is the marker step's alone: an f, d or info step of it would remove (or report) the marker before its own step
        if ("lib", "profile") in objs:
            raise bad
        # the statuses a run writes: the steps that execute (f, d, the marker, a lib step planned todo) run in order and each is marked
        # done right after it ran, so a done one never follows a todo one; info steps and a lib step kept at planning never execute
        pending = False
        for s in plan.steps:
            if s["kind"] == "info" or (s["kind"] == "lib" and s["ident"] == "-"):
                continue
            if s["status"] == "todo":
                pending = True
            elif pending:
                raise bad
        return plan

    @staticmethod
    def _step_ok(s):
        """Every field of one step is what build_plan and the runners can write for its kind."""
        st, kind = s["status"], s["kind"]
        if st not in PLAN_STATUS or kind not in PLAN_KINDS or s["root"] not in ROOT_NAMES or not s["why"]:
            return False
        if (s["why"] != "-") != (st == "kept"):         # only a kept step carries a reason
            return False
        if kind in ("f", "d", "info"):
            try:
                name = split_rel(s["rel"])[-1]
            except Fail:
                return False
        if kind in ("f", "d") and not re.match(r"^\.%s\.rm\.[0-9a-f]{10}$" % re.escape(name[:40]), s["q"]):
            return False                                # the private name tmp_name() makes for this rel
        if kind == "f":
            return bool(PLAN_SHA.match(s["sha"]) and PLAN_IDENT.match(s["ident"]) and PLAN_Q.match(s["q"]))
        if kind == "d":
            return s["sha"] == "-" and bool(PLAN_IDENT.match(s["ident"]) and PLAN_Q.match(s["q"]))
        if kind == "info":
            return st in ("gone", "kept") and (s["sha"], s["ident"], s["q"]) == ("-", "-", "-")
        if kind == "marker":
            return (st in ("todo", "removed", "gone") and (s["root"], s["rel"], s["q"]) == ("lib", "profile", "-")
                    and bool(PLAN_SHA.match(s["sha"]) and PLAN_IDENT.match(s["ident"])))
        # lib
        if (s["root"], s["rel"], s["sha"], s["q"]) != ("lib", ".", "-", "-"):
            return False
        # kept at planning: no identity; planned todo: the dev:ino of the lib dir, whatever the run then marked
        return st == "kept" if s["ident"] == "-" else bool(PLAN_IDENT.match(s["ident"]))

    def check_roots(self, roots):
        for n in ROOT_NAMES:
            if self.roots[n] != roots[n]:
                raise Fail("root %s is %s now, the interrupted uninstall planned with %s: the paths differ, nothing was changed"
                           % (n, roots[n], self.roots[n]))


def clean_why(why):
    return re.sub(r"[\t\n]", " ", why or "") or "-"


class Journal:
    """The journal file of an uninstall plan, next to the lib dir. Opening it needs only the configured lib path."""

    def __init__(self, roots):
        self.pfd, self.leaf = open_root(roots["lib"], parent_only=True)      # Absent when the parent of the lib dir is not there
        if not self.leaf:
            os.close(self.pfd)
            raise Fail("the lib dir %s has no parent directory to keep the uninstall journal in" % roots["lib"])
        self.name = plan_name(self.leaf)
        self.where = os.path.join(os.path.dirname(roots["lib"]), self.name)

    def close(self):
        try:
            os.close(self.pfd)
        except OSError:
            pass

    def exists(self):
        return lstat_at(self.pfd, self.name) is not None

    def load(self):
        s = lstat_at(self.pfd, self.name)
        if s is None:
            return None
        if not stat.S_ISREG(s.st_mode):
            raise Fail("%s is not a regular file: nothing was changed" % self.where)
        fd, _ = open_reg_at(self.pfd, self.name, "journal")
        try:
            raw = read_all(fd)
        except OSError as e:
            raise Fail("cannot read the uninstall journal %s: %s" % (self.where, e.strerror))
        finally:
            os.close(fd)
        return Plan.parse(raw, self.where)

    def save(self, plan, label):
        """Durable replace: temp file written, fsynced and read back, renamed over the journal, the directory fsynced.
        The temp file is always a NEW object: created unnamed (O_TMPFILE) and given a fresh random name with link() (which never
        replaces) only right before the rename, so a cut while it is written leaves nothing; where O_TMPFILE or /proc is missing,
        created under a fresh random name with O_EXCL. Any other file (a foreign "<journal>.new", a hardlink of someone's file) is
        never opened, truncated or written. A name a cut leaves between link() and rename() is unique and blocks no retry."""
        data = plan.render()
        tmp = None
        try:
            fd, tmp = self._new_tmp()
            try:
                write_all(fd, data)
                os.fsync(fd)
                os.lseek(fd, 0, os.SEEK_SET)
                if read_all(fd) != data:
                    raise Fail("the uninstall journal did not read back as written")
                trace("journal-write", label)
                fault("journal-rename", label)
                if tmp is None:
                    tmp = self._fresh_name(lambda n: os.link("/proc/self/fd/%d" % fd, n, dst_dir_fd=self.pfd, follow_symlinks=True))
            finally:
                os.close(fd)
            os.rename(tmp, self.name, src_dir_fd=self.pfd, dst_dir_fd=self.pfd)
            tmp = None
            trace("journal-rename", label)
            fsync_dir(self.pfd)
        except OSError as e:
            raise Fail("cannot write the uninstall journal %s: %s" % (self.where, e.strerror))
        finally:
            if tmp is not None:                     # our own fresh name, never published
                unlink_quiet(self.pfd, tmp)
        trace("journal-durable", label)

    def _fresh_name(self, make):
        for _ in range(20):
            name = "%s.new.%s" % (self.name, secrets.token_hex(5))
            try:
                make(name)
                return name
            except FileExistsError:
                continue
        raise Fail("no free temp name next to the uninstall journal %s" % self.where)

    def _new_tmp(self):
        """(fd, None) of a new unnamed temp file in the journal directory, or (fd, name) of a new file under a fresh name."""
        flags = os.O_RDWR | os.O_CLOEXEC
        if getattr(os, "O_TMPFILE", 0) and os.path.isdir("/proc/self/fd"):
            try:
                return os.open(".", flags | os.O_TMPFILE, 0o600, dir_fd=self.pfd), None
            except OSError as e:
                if e.errno not in (errno.EOPNOTSUPP, errno.EISDIR, errno.EINVAL):
                    raise
        fds = []
        name = self._fresh_name(lambda n: fds.append(os.open(n, flags | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=self.pfd)))
        return fds[0], name

    def drop(self):
        fault("journal-drop", "journal")
        try:
            os.unlink(self.name, dir_fd=self.pfd)
        except OSError as e:
            raise Fail("cannot remove the uninstall journal %s: %s (every step is done; remove it by hand)" % (self.where, e.strerror))
        trace("journal-unlink", "journal")
        try:
            fsync_dir(self.pfd)
        except OSError as e:
            # no marker and no journal are left: a repeat finds nothing to finish, so it confirms this directory (sync-journal-dir)
            raise Unconfirmed("every step of the uninstall is done and its journal %s is removed, but that removal is not confirmed on "
                              "disk (fsync of %s: %s): run the uninstall again to confirm it"
                              % (self.where, os.path.dirname(self.where), e.strerror))


def planned_obj(pfd, n, s, rel):
    """True when the object under n is the one the plan names: same type and device:inode, and for a file the same sha256."""
    st = lstat_at(pfd, n)
    if st is None:
        raise Absent(n)
    if s["kind"] == "d":
        return stat.S_ISDIR(st.st_mode) and ident_of(st) == s["ident"]
    if not stat.S_ISREG(st.st_mode):
        return False
    sha, ident, _ = read_obj(pfd, n, rel)
    return sha == s["sha"] and ident == s["ident"]


def put_back(pfd, q, name, full, why):
    """Put the moved-aside object back under its name, atomically and without replacing anything (renameat2 RENAME_NOREPLACE,
    for files and directories alike: there is never a moment with two names). A taken name is a conflict: both objects and the
    journal stay, the run is refused (exit 4) naming both paths. Any other failure: the object stays under q, the run fails."""
    conflict = Conflict("an uninstall moved %s aside as %s and the original path %s is taken by another object: both stay as they are, "
                      "the uninstall journal stays. Move one of them away and run the uninstall again" % (full(name), full(q), full(name)))
    if lstat_at(pfd, name) is not None:
        raise conflict
    try:
        fault("restore", name)
        rename_noreplace(pfd, q, name)
    except OSError as e:
        if e.errno == errno.EEXIST:
            raise conflict
        raise Fail("%s; it could not be put back (%s) and stays as %s: run the uninstall again" % (why, e.strerror, full(q)))
    except Fail as e:
        raise Fail("%s; it could not be put back (%s) and stays as %s: run the uninstall again" % (why, e, full(q)))
    trace("mutate", "rename %s %s" % (full(q), full(name)))
    return why


def run_obj_step(tree, roots, s):
    """One file or directory step of the plan. Every state a cut can leave is recognised and finished:
    the object under its name (not moved yet), under the private name q (moved, not removed), under both names as ONE inode (a cut
    inside an older link/unlink put-back), or under neither (removed, not marked). Returns (status, why)."""
    root, rel, q = s["root"], s["rel"], s["q"]
    parts = split_rel(rel)
    name = parts[-1]
    base = os.path.join(roots[root], *parts[:-1])

    def full(n):
        return os.path.join(base, n)

    try:
        pfd = tree.walk(None, root, parts)
    except Absent:
        return "gone", "-"
    try:
        fault("after-journal", rel)                 # before this step changes anything
        sn, sq = lstat_at(pfd, name), lstat_at(pfd, q)
        if (sn is not None and sq is not None and not stat.S_ISDIR(sq.st_mode)
                and stat.S_IFMT(sn.st_mode) == stat.S_IFMT(sq.st_mode) and (sn.st_dev, sn.st_ino) == (sq.st_dev, sq.st_ino)):
            # the same object (any non-directory type: a regular file, a symlink or a FIFO can carry two names on Linux) under both
            # names, by lstat only: drop the private name, the object stays at its name
            os.unlink(q, dir_fd=pfd)
            trace("mutate", "unlink %s" % full(q))
            fsync_dir(pfd)
            sq = None
        if sq is None:
            if sn is None:
                fsync_dir(pfd)                      # removed by a cut run: its removal is durable before the step is marked
                return "gone", "-"
            if not planned_obj(pfd, name, s, rel):
                fsync_dir(pfd)                      # maybe put back by a cut run: durable before the step is marked
                return "kept", "changed or replaced after the uninstall planned it"
            fault("before-unlink", rel)
            try:
                os.rename(name, q, src_dir_fd=pfd, dst_dir_fd=pfd)
            except FileNotFoundError:
                fsync_dir(pfd)
                return "gone", "-"
            except OSError as e:
                raise Fail("cannot move %s aside: %s" % (rel, e.strerror))
            trace("mutate", "rename %s %s" % (full(name), full(q)))
            fault("after-rename", rel)
        try:
            held = planned_obj(pfd, q, s, rel)
        except (Fail, Absent) as e:
            put_back(pfd, q, name, full, "put back")
            fsync_dir(pfd)
            raise Fail("cannot check %s while removing it (%s); it was put back. Nothing is lost: run the uninstall again" % (rel, e))
        status, why = "removed", "-"
        if not held:
            status, why = "kept", put_back(pfd, q, name, full, "replaced by another object while the uninstall ran")
        else:
            try:
                if s["kind"] == "d":
                    os.rmdir(q, dir_fd=pfd)
                else:
                    os.unlink(q, dir_fd=pfd)
            except OSError as e:
                if s["kind"] == "d" and e.errno in (errno.ENOTEMPTY, errno.EEXIST):
                    status, why = "kept", put_back(pfd, q, name, full, "not empty: it holds files this install did not write")
                else:
                    raise Fail("cannot remove %s: %s" % (rel, e.strerror))
            else:
                trace("mutate", "%s %s" % ("rmdir" if s["kind"] == "d" else "unlink", full(q)))
                fault("after-rmdir" if s["kind"] == "d" else "after-unlink", rel)
        fsync_dir(pfd)                              # the change is durable before the step is marked done
        return status, why
    except OSError as e:
        raise Fail("cannot finish %s: %s" % (rel, e.strerror))
    finally:
        os.close(pfd)


def run_marker_step(journal, s):
    try:
        lfd = open_dir_at(journal.pfd, journal.leaf)
    except Absent:
        try:
            fsync_dir(journal.pfd)                  # the lib dir went in a cut run: durable before the step is marked
        except OSError as e:
            raise Fail("cannot sync the parent of the lib dir: %s (the uninstall journal stays, run the uninstall again)" % e.strerror)
        return "gone", "-"
    try:
        fault("lib-check", "lib")
        if lstat_at(lfd, "profile") is None:
            fsync_dir(lfd)                          # removed by a cut run: its removal is durable before the step is marked
            return "gone", "-"
        sha, ident, _ = read_obj(lfd, "profile", "profile")
        if (sha, ident) != (s["sha"], s["ident"]):
            raise Refuse("the marker %s/profile changed after the uninstall planned its removal: it stays, the journal %s stays"
                         % (journal.leaf, journal.where))
        os.unlink("profile", dir_fd=lfd)
        trace("mutate", "unlink %s/profile" % fd_path(lfd))
        fault("after-marker-unlink", "lib")
        fsync_dir(lfd)
    except OSError as e:
        raise Fail("cannot remove the marker: %s (the uninstall journal stays, run the uninstall again)" % e.strerror)
    finally:
        os.close(lfd)
    return "removed", "-"


def run_lib_step(journal, s):
    st = lstat_at(journal.pfd, journal.leaf)
    if st is None:
        try:
            fsync_dir(journal.pfd)                  # removed by a cut run: its removal is durable before the step is marked
        except OSError as e:
            raise Fail("cannot sync the parent of the lib dir: %s (the uninstall journal stays, run the uninstall again)" % e.strerror)
        return "gone", "-"
    if not stat.S_ISDIR(st.st_mode) or ident_of(st) != s["ident"]:
        return "kept", "is not the directory this install made"
    try:
        fault("lib-rmdir", "lib")
        os.rmdir(journal.leaf, dir_fd=journal.pfd)
    except OSError as e:
        if e.errno in (errno.ENOTEMPTY, errno.EEXIST):
            return "kept", "holds files this install did not write"
        raise Fail("cannot remove the lib dir: %s (the uninstall journal stays, run the uninstall again)" % e.strerror)
    except Fail as e:
        raise Fail("cannot remove the lib dir (%s): the uninstall journal stays, run the uninstall again" % e)
    trace("mutate", "rmdir %s/%s" % (fd_path(journal.pfd), journal.leaf))
    try:
        fsync_dir(journal.pfd)
    except OSError as e:
        raise Fail("cannot sync the parent of the lib dir: %s (the uninstall journal stays, run the uninstall again)" % e.strerror)
    return "removed", "-"


# ------------------------------------------------------------------------------------------------ commands
def cmd_init(a, ctx):
    roots = ctx["roots"]
    created = "0"
    try:
        journal = Journal(roots)
    except Absent:
        journal = None
    if journal is not None:
        try:
            if journal.exists():
                raise Refuse("an interrupted uninstall is not finished (journal %s): run the uninstall again to finish it; nothing was installed"
                             % journal.where)
        finally:
            journal.close()
    try:
        lfd = open_root(roots["lib"])
    except Absent:
        lfd = None
    if lfd is None:
        pfd, leaf = open_root(roots["lib"], parent_only=True)
        try:
            os.mkdir(leaf, 0o755, dir_fd=pfd)
            fsync_dir(pfd, lenient=True)
        except OSError as e:
            raise Fail("cannot create the lib dir %s: %s" % (roots["lib"], e.strerror))
        finally:
            os.close(pfd)
        created = "1"
        lfd = open_root(roots["lib"])
    ctx["lfd"] = lfd
    st = State(lfd, roots["lib"], roots, must_exist=False)
    if st.exists:
        st.check_roots()
        print("exists")
        return 0
    st.keys = [("LIB_DIR_CREATED", created), ("LIB_DIR_IDENT", ident_of(os.fstat(lfd)) if created == "1" else "-"), ("AGENT_USER", a.user), ("AGENT_HOME", a.home), ("AGENT_HOME_REAL", roots["home"]),
               ("SYSTEMD_DIR", a.systemd), ("CRON_DIR", a.cron)] + [("ROOT_" + n, roots[n]) for n in ROOT_NAMES]
    try:
        st.save()
    except Fail:
        if created == "1":
            pfd, leaf = open_root(roots["lib"], parent_only=True)
            try:
                os.rmdir(leaf, dir_fd=pfd)
            except OSError:
                pass
            finally:
                os.close(pfd)
        raise
    print("created")
    return 0


def load(ctx, must_exist=True):
    try:
        lfd = open_root(ctx["roots"]["lib"])
    except Absent:
        lfd = None
    ctx["lfd"] = lfd
    st = State(lfd, ctx["roots"]["lib"], ctx["roots"], must_exist=must_exist)
    if st.exists:
        st.check_roots()
    return st


def cmd_mkdir(a, ctx):
    tree = ctx["tree"]
    st = load(ctx)
    parts = split_rel(a.rel)
    mode = int(a.mode, 8)
    pfd = tree.walk(st, a.root, parts, create=a.parents)
    try:
        name = parts[-1]
        s = lstat_at(pfd, name)
        ent = st.entries.get((a.root, a.rel))
        if s is not None:
            if stat.S_ISLNK(s.st_mode) or not stat.S_ISDIR(s.st_mode):
                raise Refuse("%s exists and is not a plain directory" % a.rel)
            if ent and ent[0] == "d" and ent[3] == "-" and ent[2] == ident_of(s):
                print("ours")
                return 0
            if ent and ent[0] == "d" and ent[3] == "intent":
                raise Refuse("%s exists and the claim on it was cut short: it cannot be proven that this install made it. "
                             "If it is empty and yours, remove it and run the installer again" % a.rel)
            raise Refuse("%s exists and was not made by this profile" % a.rel)
        dfd = make_dir(tree, st, a.root, pfd, a.rel, name, mode)
        os.close(dfd)
        print("created")
        return 0
    finally:
        os.close(pfd)


def cmd_write(a, ctx):
    st = load(ctx)
    r = write_file(ctx["tree"], st, a.root, a.rel, read_src(a.src), int(a.mode, 8), "ours", a.backup_suffix)
    print(r)
    return 3 if r == "kept" else 0


def cmd_env(a, ctx):
    st = load(ctx)
    tree = ctx["tree"]
    token = sys.stdin.read().strip()
    parts = split_rel(a.rel)
    kind, _, _ = classify(tree, st, a.root, a.rel)
    if kind in ("symlink", "other", "dir-foreign", "dir-ours", "unproven"):
        raise Refuse("%s is a %s: not written" % (a.rel, kind))
    old = b""
    base = "absent"
    if kind != "absent":
        pfd = tree.walk(st, a.root, parts)
        try:
            sha, ident, old = read_obj(pfd, parts[-1], a.rel)
            base = (sha, ident)
        finally:
            os.close(pfd)
    new = env_transform(old, token, a.owner, a.port)
    r = write_file(tree, st, a.root, a.rel, new, 0o600, "merge", base=base)
    print(r)
    return 0


def cmd_check(a, ctx):
    st = load(ctx, must_exist=False)
    kind, _, _ = classify(ctx["tree"], st, a.root, a.rel)
    print(kind)
    return 0


# What an uninstall of this profile leaves in ~/.claude-lab once the installed cron has run: the state dir and its parents, kept
# because the cron's lock and log (and the owner's STOP) are in it. Those files are never removed (the installer did not write
# them, the owner may have), so a new install reuses this chain as it is, without claiming it (acceptance 70).
STATE_CHAIN = (".claude-lab", "shared", "state", "hermes-auditor-reset")
# run.lock, reset.log: the cron line; flushed-fp, flush-fails: the nightly memory save (hermes-auditor-reset.sh); request-pending:
# hermes-session-reset.py; STOP: the owner. All written by the profile's own jobs, never by another product.
STATE_FILES = ("run.lock", "reset.log", "STOP", "flushed-fp", "flush-fails", "request-pending")
KEPT_MARK = ".neurootdel-gpt-kept"


def cmd_leftover(a, ctx):
    """Read-only. Prints "leftover" when ~/.claude-lab holds nothing but STATE_CHAIN, each a plain directory, and the last one only
    plain regular files named in STATE_FILES; prints "no" for anything else (absent, a symlink, any other entry)."""
    fd = os.dup(ctx["tree"].root_fd("home"))
    try:
        for i, comp in enumerate(STATE_CHAIN):
            s = lstat_at(fd, comp)
            if s is None or not stat.S_ISDIR(s.st_mode):
                print("no")
                return 0
            nxt = open_dir_at(fd, comp)
            os.close(fd)
            fd = nxt
            try:
                names = os.listdir(fd)
            except OSError as e:
                raise Fail("cannot list %s: %s" % ("/".join(STATE_CHAIN[:i + 1]), e.strerror))
            if i + 1 < len(STATE_CHAIN):
                ok = names == [STATE_CHAIN[i + 1]]
            else:
                ok = all(n in STATE_FILES and stat.S_ISREG(getattr(lstat_at(fd, n), "st_mode", 0)) for n in names)
            if not ok:
                print("no")
                return 0
        print("leftover")
        return 0
    finally:
        os.close(fd)


def _kept_text(st):
    return "gpt-only uninstall kept this directory %s\n" % ident_of(st)


def cmd_kept_mark(a, ctx):
    """After an uninstall: a Hermes home it had to keep (the engine's output, the owner's login) gets KEPT_MARK holding the home's
    identity, so a later install of this profile may use that directory again (kept-check). Not recorded: it is not ours."""
    tree = ctx["tree"]
    parts = split_rel(a.rel)
    try:
        pfd = tree.walk(None, a.root, parts)
    except Absent:
        print("absent")
        return 0
    try:
        s = lstat_at(pfd, parts[-1])
        if s is None:
            print("absent")
            return 0
        if not stat.S_ISDIR(s.st_mode):
            raise Refuse("%s is not a plain directory" % a.rel)
        dfd = open_dir_at(pfd, parts[-1])
    finally:
        os.close(pfd)
    try:
        old = lstat_at(dfd, KEPT_MARK)
        if old is not None and not stat.S_ISREG(old.st_mode):
            raise Refuse("%s/%s is not a plain file" % (a.rel, KEPT_MARK))
        fd = os.open(KEPT_MARK, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o644, dir_fd=dfd)
        try:
            tree.chown(a.root, fd)
            os.write(fd, _kept_text(s).encode())
            os.fsync(fd)
        finally:
            os.close(fd)
        print("marked")
        return 0
    finally:
        os.close(dfd)


def cmd_kept_check(a, ctx):
    """Read-only: "kept" when <rel> is a plain directory whose KEPT_MARK (a plain file) names THIS directory's identity, i.e. what an
    uninstall of this profile kept; "no" for anything else."""
    tree = ctx["tree"]
    parts = split_rel(a.rel)
    try:
        pfd = tree.walk(None, a.root, parts)
    except Absent:
        print("no")
        return 0
    try:
        s = lstat_at(pfd, parts[-1])
        if s is None or not stat.S_ISDIR(s.st_mode):
            print("no")
            return 0
        dfd = open_dir_at(pfd, parts[-1])
    finally:
        os.close(pfd)
    try:
        m = lstat_at(dfd, KEPT_MARK)
        if m is None or not stat.S_ISREG(m.st_mode) or m.st_size > 256:
            print("no")
            return 0
        fd = os.open(KEPT_MARK, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
        try:
            data = os.read(fd, 257)
        finally:
            os.close(fd)
        print("kept" if data == _kept_text(s).encode() else "no")
        return 0
    finally:
        os.close(dfd)


def cmd_cat(a, ctx):
    tree = ctx["tree"]
    parts = split_rel(a.rel)
    try:
        pfd = tree.walk(None, a.root, parts)
    except Absent:
        return 1
    try:
        try:
            _, _, data = read_obj(pfd, parts[-1], a.rel)
        except Absent:
            return 1
    finally:
        os.close(pfd)
    sys.stdout.buffer.write(data)
    sys.stdout.buffer.flush()
    return 0


def plan_temps(st, tree, plan, errors):
    """Every unfinished merge over the owner's file (an F record) is settled by the uninstall, never dropped with the marker. The name
    is looked at with the same proof an install repeat uses (type, sha256 and device:inode): the staged object becomes a removal step of
    the durable plan (a step ends with the fsync of its directory, so the record goes only after that); the owner's displaced object
    is kept and named (info step "kept", the plan's form of the K record, entered only after a strict fsync of its directory); an absent name is a removal step too (it syncs the
    directory). Anything else, or any error, is an unresolved record: nothing is removed and the marker stays, with the full path named.
    D records (an install write over our own file) are not settled here."""
    for (root, rel), (name, ssha, sident, dsha, dident, letter) in st.temps.items():
        if letter != "F":
            continue
        path = kept_path(rel, name)
        if (root, path) in st.entries or any(s["root"] == root and s["rel"] == path for s in plan.steps):
            continue
        full = full_path(st, root, path)
        doubt = ("%s: the temp file of an unfinished merge of %s holds an object that is neither the one the install staged nor the "
                 "one it replaced (or it cannot be checked): it is left as it is and stays recorded, the marker stays; check it, move it "
                 "away and run the uninstall again" % (full, rel))
        try:
            parts = split_rel(path)
            try:
                pfd = tree.walk(st, root, parts)
            except Absent:
                plan.add("gone", "info", root, path)
                continue
            except Refuse:
                errors.append(doubt)
                continue
            try:
                s = lstat_at(pfd, parts[-1])
                held = None
                if s is not None and stat.S_ISREG(s.st_mode):
                    held = read_obj(pfd, parts[-1], rel)[:2]
                if s is None or held == (ssha, sident):
                    plan.add("todo", "f", root, path, ssha, sident, tmp_name(parts[-1], "rm"))
                elif held == (dsha, dident):
                    try:
                        fsync_dir(pfd)      # strict: the exchange that left the owner's object here is on disk before the plan says so
                    except OSError as e:
                        errors.append("%s: the directory of the owner's object left by an unfinished merge of %s could not be synced (%s): "
                                      "nothing was removed, the marker and its F record stay; run the uninstall again"
                                      % (full, rel, e.strerror))
                        continue
                    plan.add("kept", "info", root, path, why="the owner's object that the install replaced in %s: never removed by the "
                                                             "installer" % rel)
                else:
                    errors.append(doubt)
            finally:
                os.close(pfd)
        except (Fail, Absent) as e:
            errors.append("%s: %s (%s)" % (full, doubt.split(": ", 1)[1], e))


def build_plan(st, tree, ctx):
    """Check every recorded object (nothing is changed here) and turn the manifest into the uninstall plan. Any read error stops
    the run before the journal exists: nothing was removed, the marker stays."""
    plan = Plan(ctx["roots"])
    errors = []
    for (root, rel), ent in reversed(list(st.entries.items())):
        try:
            parts = split_rel(rel)
            try:
                pfd = tree.walk(st, root, parts)
            except Absent:
                plan.add("gone", "info", root, rel)
                continue
            except Refuse:
                plan.add("kept", "info", root, rel, why="a parent directory cannot be proven to be ours")
                continue
            try:
                s = lstat_at(pfd, parts[-1])
                q = tmp_name(parts[-1], "rm")
                if s is None:
                    plan.add("gone", "info", root, rel)
                elif ent[0] == "f":
                    if not stat.S_ISREG(s.st_mode):
                        plan.add("kept", "info", root, rel, why="not a regular file")
                    elif ent[1] == "-" or ent[2] == "-":
                        plan.add("kept", "info", root, rel, why="its write was never confirmed, so it cannot be proven ours")
                    else:
                        sha, ident, _ = read_obj(pfd, parts[-1], rel)
                        if sha == ent[1] and ident == ent[2]:
                            plan.add("todo", "f", root, rel, sha, ident, q)
                        else:
                            plan.add("kept", "info", root, rel, why="changed or replaced after the install")
                else:
                    if not stat.S_ISDIR(s.st_mode):
                        plan.add("kept", "info", root, rel, why="not a directory")
                    elif ent[3] == "intent" or ent[2] == "-":
                        plan.add("kept", "info", root, rel, why="its creation was never confirmed, so it cannot be proven ours")
                    elif ident_of(s) != ent[2]:
                        plan.add("kept", "info", root, rel, why="is not the directory this install made")
                    else:
                        plan.add("todo", "d", root, rel, "-", ent[2], q)
            finally:
                os.close(pfd)
        except Fail as e:
            errors.append("%s:%s: %s" % (root, rel, e))
    # an object of the owner that a merge displaced and left under its temp name: never removed, the uninstall names where it is
    for (root, path), (_, _, rel) in st.kept.items():
        if (root, path) not in st.entries:
            plan.add("kept", "info", root, path, why="the owner's object that the install replaced in %s: never removed by the installer" % rel)
    plan_temps(st, tree, plan, errors)
    if errors:
        for e in errors:
            sys.stderr.write("error: %s\n" % e)
        raise Fail("%d path(s) could not be checked: nothing was removed, the marker stays" % len(errors))
    msha, mident, _ = read_obj(st.lfd, "profile", "profile")
    plan.add("todo", "marker", "lib", "profile", msha, mident)
    if st.get("LIB_DIR_CREATED") == "1":
        libident = st.get("LIB_DIR_IDENT")
        if libident not in (None, "-") and ident_of(os.fstat(st.lfd)) == libident:
            plan.add("todo", "lib", "lib", ".", "-", libident)
        else:
            plan.add("kept", "lib", "lib", ".", why="is not the directory this install made")
    return plan


def durable_plan(ctx):
    """The plan of this uninstall, durable on disk before anything is changed: a new one is built from the marker, checked and saved;
    a journal left by an interrupted uninstall is loaded and its directory fsynced. Returns (journal, plan)."""
    tree = ctx["tree"]
    try:
        journal = Journal(ctx["roots"])
    except Absent:
        load(ctx)                                   # no parent of the lib dir: there is no marker either (raises)
        raise Fail("the parent directory of %s is not there" % ctx["roots"]["lib"])
    ctx["journal"] = journal
    plan = journal.load()
    if plan is None:
        st = load(ctx)
        plan = build_plan(st, tree, ctx)
        try:
            Plan.parse(plan.render(), journal.where)    # a new plan meets the same rules a resumed one is held to
        except Fail:
            raise Fail("the uninstall plan built from the marker breaks the rules of the uninstall journal: nothing was changed, "
                       "no journal was written")
        journal.save(plan, "plan")
        fault("after-plan", "plan")
    else:
        plan.check_roots(ctx["roots"])
        try:
            fsync_dir(journal.pfd)                  # a cut may have come between the rename of the journal and its fsync
        except OSError as e:
            raise Fail("cannot sync the directory of the uninstall journal %s: %s (it stays)" % (journal.where, e.strerror))
    return journal, plan


def cmd_uninstall_prepare(a, ctx):
    """The journal phase on its own: the caller runs it under its lock before it stops or disables the unit, so a journal that cannot
    be saved or confirmed stops the uninstall while the unit is untouched."""
    durable_plan(ctx)
    return 0


def cmd_uninstall(a, ctx):
    """Plan, journal, run. A journal left by an interrupted uninstall is finished first (its plan, not a new one): it is found
    without the marker, so a cut after the marker or the lib dir went is finished too."""
    tree = ctx["tree"]
    journal, plan = durable_plan(ctx)
    for i, s in enumerate(plan.steps):
        if s["status"] != "todo":
            continue
        if s["kind"] in ("f", "d"):
            status, why = run_obj_step(tree, ctx["roots"], s)
        elif s["kind"] == "marker":
            status, why = run_marker_step(journal, s)
        else:
            status, why = run_lib_step(journal, s)
        s["status"], s["why"] = status, clean_why(why)
        journal.save(plan, "step:%d" % i)
        fault("after-mark", "%s:%s" % (s["root"], s["rel"]))
    # the report goes out BEFORE the journal is dropped: the journal holds the only record of what was kept (the marker is gone), so
    # an exit 5 or a cut after the drop must not lose it (the caller prints the kept lines for exit 5 too)
    for s in plan.steps:
        if s["kind"] == "marker" or (s["kind"] == "lib" and s["status"] != "kept"):
            continue
        if s["status"] == "kept":
            print("kept\t%s\t%s\t%s" % (s["root"], s["rel"], s["why"]))
        else:
            print("%s\t%s\t%s" % (s["status"], s["root"], s["rel"]))
    sys.stdout.flush()
    journal.drop()
    print("done")
    return 0


def cmd_plan_check(a, ctx):
    """A pending journal is complete, valid and planned for these paths, checked before the caller changes anything (a unit stop):
    rc 0 (also when there is no journal), otherwise rc 2 and the journal stays as it is."""
    try:
        journal = Journal(ctx["roots"])
    except Absent:
        return 0
    ctx["journal"] = journal
    plan = journal.load()
    if plan is not None:
        plan.check_roots(ctx["roots"])
    return 0


def cmd_sync_journal_dir(a, ctx):
    """No marker and no journal: an uninstall whose last fsync (of the journal's removal) failed leaves exactly this, so the journal
    directory is fsynced before anyone is told there is nothing to do. No such directory: nothing to confirm."""
    try:
        journal = Journal(ctx["roots"])
    except Absent:
        return 0
    ctx["journal"] = journal
    try:
        fsync_dir(journal.pfd)
    except OSError as e:
        raise Fail("cannot sync %s, the directory of the uninstall journal: %s" % (os.path.dirname(journal.where), e.strerror))
    return 0


def cmd_selfcheck(a, ctx):
    for fn in (os.open, os.mkdir, os.unlink, os.rename, os.stat, os.rmdir, os.link):
        if fn not in os.supports_dir_fd:
            raise Fail("this Python lacks dir_fd support for %s" % fn.__name__)
    print("ok")
    return 0


def main(argv):
    if sys.version_info < (3, 8):
        sys.stderr.write("error: Python 3.8 or newer is needed\n")
        return 2
    p = argparse.ArgumentParser(prog="gpt_ownership")
    p.add_argument("--marker", required=True)
    p.add_argument("--home", default="/nonexistent-home")
    p.add_argument("--lib", default="")
    p.add_argument("--systemd", default="/nonexistent-systemd")
    p.add_argument("--cron", default="/nonexistent-cron")
    p.add_argument("--uid", type=int)
    p.add_argument("--gid", type=int)
    sub = p.add_subparsers(dest="cmd", required=True)

    def add(name, fn, root=False, rel=False):
        s = sub.add_parser(name)
        if root:
            s.add_argument("--root", choices=ROOT_NAMES, required=True)
        if rel:
            s.add_argument("--rel", required=True)
        s.set_defaults(fn=fn)
        return s

    s = add("init", cmd_init); s.add_argument("--user", required=True)
    s = add("mkdir", cmd_mkdir, True, True); s.add_argument("--mode", default="755"); s.add_argument("--parents", action="store_true")
    s = add("write", cmd_write, True, True); s.add_argument("--src", required=True); s.add_argument("--mode", default="644")
    s.add_argument("--backup-suffix", default="")
    s = add("env", cmd_env, True, True); s.add_argument("--owner", default=""); s.add_argument("--port", required=True)
    add("check", cmd_check, True, True)
    add("cat", cmd_cat, True, True)
    add("leftover", cmd_leftover)
    add("kept-mark", cmd_kept_mark, True, True)
    add("kept-check", cmd_kept_check, True, True)
    add("uninstall", cmd_uninstall)
    add("uninstall-prepare", cmd_uninstall_prepare)
    add("plan-check", cmd_plan_check)
    add("sync-journal-dir", cmd_sync_journal_dir)
    add("selfcheck", cmd_selfcheck)
    a = p.parse_args(argv)
    scope = os.environ.get("GPT_OWNERSHIP_CUT_REL")
    if scope is not None and not (a.cmd in ("write", "env") and a.rel == scope):
        for k in ("GPT_OWNERSHIP_TRACE", "GPT_OWNERSHIP_CUT_AT", "GPT_OWNERSHIP_CUT_MARK", "GPT_OWNERSHIP_CUT_COUNT"):
            os.environ.pop(k, None)
    lib = a.lib or os.path.dirname(a.marker)
    roots = {"home": os.path.normpath(a.home), "lib": os.path.normpath(lib),
             "sysd": os.path.normpath(a.systemd), "cron": os.path.normpath(a.cron)}
    tree = Tree(roots, a.uid, a.gid)
    ctx = {"roots": roots, "tree": tree, "lfd": None, "journal": None}
    try:
        return a.fn(a, ctx)
    except Refuse as e:
        sys.stderr.write("refused: %s\n" % e)
        if isinstance(e, Conflict):
            print("conflict")                       # the caller names a conflict only for this refusal
        return 4
    except Unconfirmed as e:
        sys.stderr.write("error: %s\n" % e)
        return 5
    except (Fail, Absent) as e:
        sys.stderr.write("error: %s\n" % (e if isinstance(e, Fail) else "%s is not there" % e))
        return 2
    except OSError as e:
        sys.stderr.write("error: %s\n" % e)
        return 2
    finally:
        tree.close()
        if ctx["journal"] is not None:
            ctx["journal"].close()
        if ctx["lfd"] is not None:
            try:
                os.close(ctx["lfd"])
            except OSError:
                pass


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
