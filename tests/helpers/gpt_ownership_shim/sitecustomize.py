"""Test-only: makes the syscalls of lib/gpt_ownership.py misbehave the way a hostile or failing system would.
Loaded through PYTHONPATH only by tests; every behaviour is switched on by its own R11_* variable, otherwise this is a no-op.
  R11_SHORT_WRITE=N            os.write writes at most N bytes per call
  R11_ZERO_WRITE=1             os.write writes nothing and returns 0
  R11_SWAP_OPEN=<abs>|<dir>    the first open of <abs> finds a symlink to <dir> instead of the directory
  R11_APPEAR=<name>|<text>     a foreign file <name> appears right before rename()/link() publishes <name> (when it is absent)
  R11_SWAP_FILE=<name>|<text>  right before unlink()/rename() of <name> it is replaced by a foreign file (new inode)
  R11_SWAP_DST=<name>|<text>   right before rename(tmp, <name>) over an existing <name> it is replaced by a foreign file
  R11_MKDIR_RACE=<name>        a foreign empty directory <name> is created right before mkdir(<name>)
  R11_EIO_OPEN=<substr>        a read-only open of a path containing <substr> fails with EIO (a read error)
  R11_EDIT_AT_OPEN=<name>|<n>|<text>  right before the n-th open of <name> the owner appends <text> to it (a concurrent edit)
  R11_FSYNC_DIR=EBADF          fsync() of a DIRECTORY fd fails with EBADF (some sandbox file systems do that), files are fine
  R11_FSYNC_DIR=EIO            fsync() of a DIRECTORY fd fails with EIO (every time), files are fine
  R11_FSYNC_DIR=<ERRNO name>   the same with that errno (EINVAL, ENOTSUP, EOPNOTSUPP, ...)
  R11_FSYNC_EIO_AFTER_UNLINK=<prefix>  after an unlink() of a name starting with <prefix> succeeds, the next fsync() of a DIRECTORY fd
                               fails with EIO (once): the change happened, its durability is not confirmed
  R11_FSYNC_AFTER_UNLINK_ERRNO=<ERRNO name>  that one failure with another errno (EBADF, EINVAL, ...) instead of EIO
  R11_EIO_UNLINK=<prefix>      an unlink() of a name starting with <prefix> fails with EIO (nothing is removed)
  R11_FSYNC_DIR_EIO_AT=<suffix>|<arg>  fsync() of a DIRECTORY whose path ends with <suffix> fails with EIO (every time), only in a
                               process that has <arg> among its arguments (one command of a run); other directories and files are fine
  R11_EIO_LSTAT=<prefix>       an lstat (os.stat without following symlinks) of a name starting with <prefix> fails with EIO
  R11_NO_O_TMPFILE=1           an open() with O_TMPFILE fails with EOPNOTSUPP (a file system without it: the O_EXCL fallback runs)
  R11_NO_O_TMPFILE_ATTR=1      this Python has no os.O_TMPFILE at all (the attribute is removed)
"""
import os

_E = os.environ
if any(k.startswith("R11_") for k in _E):
    _write, _open, _rename, _link, _unlink, _mkdir, _fsync = os.write, os.open, os.rename, os.link, os.unlink, os.mkdir, os.fsync

    _eio_armed = []
    if _E.get("R11_NO_O_TMPFILE_ATTR") and hasattr(os, "O_TMPFILE"):
        del os.O_TMPFILE

    def _errno(name):
        import errno as _errno_mod
        code = getattr(_errno_mod, name)
        return OSError(code, os.strerror(code))

    def fsync(fd):
        if _eio_armed:
            import stat as _st
            if _st.S_ISDIR(os.fstat(fd).st_mode):
                _eio_armed.clear()
                raise _errno(_E.get("R11_FSYNC_AFTER_UNLINK_ERRNO") or "EIO")
        fa = _spec("R11_FSYNC_DIR_EIO_AT")
        if fa:
            import stat as _st
            import sys as _sys
            if fa[1] in _sys.argv and _st.S_ISDIR(os.fstat(fd).st_mode) and os.readlink("/proc/self/fd/%d" % fd).endswith(fa[0]):
                raise _errno("EIO")
        if _E.get("R11_FSYNC_DIR"):
            import stat as _st
            if _st.S_ISDIR(os.fstat(fd).st_mode):
                raise _errno(_E["R11_FSYNC_DIR"])
        return _fsync(fd)

    def _spec(name):
        v = _E.get(name)
        if not v:
            return None
        a, _, b = v.partition("|")
        return a, b

    def _foreign(name, text, dfd):
        tmp = ".r11foreign." + name
        fd = _open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644, dir_fd=dfd)
        _write(fd, text.encode().decode("unicode_escape").encode())
        os.close(fd)
        return tmp

    def write(fd, data):
        if _E.get("R11_ZERO_WRITE") and fd > 2:
            return 0
        n = _E.get("R11_SHORT_WRITE")
        if n and fd > 2:
            return _write(fd, bytes(data)[: int(n)])
        return _write(fd, data)

    def _same_dir(dfd, path):
        try:
            return os.fstat(dfd).st_ino == os.stat(os.path.dirname(path)).st_ino
        except OSError:
            return False

    _opens = {}

    def open_(path, flags, mode=0o777, *, dir_fd=None):
        if _E.get("R11_NO_O_TMPFILE") and getattr(os, "O_TMPFILE", 0) and (flags & os.O_TMPFILE) == os.O_TMPFILE:
            raise OSError(95, "Operation not supported")
        eio = _E.get("R11_EIO_OPEN")
        if eio and eio in str(path) and (flags & os.O_ACCMODE) == os.O_RDONLY and not (flags & os.O_CREAT):
            raise OSError(5, "Input/output error")
        ed = _spec("R11_EDIT_AT_OPEN")
        if ed:
            name, rest = ed
            n, _, text = rest.partition("|")
            if path == name and dir_fd is not None and (flags & os.O_ACCMODE) == os.O_RDONLY:
                _opens[name] = _opens.get(name, 0) + 1
                if _opens[name] == int(n):
                    fd = _open(name, os.O_WRONLY | os.O_APPEND, dir_fd=dir_fd)
                    _write(fd, text.encode().decode("unicode_escape").encode())
                    os.close(fd)
        sw = _spec("R11_SWAP_OPEN")
        if sw:
            target, outside = sw
            hit = (dir_fd is None and path == target) or (
                dir_fd is not None and path == os.path.basename(target) and _same_dir(dir_fd, target))
            if hit and os.path.isdir(target) and not os.path.islink(target) and not os.path.exists(target + ".aside"):
                _rename(target, target + ".aside")
                os.symlink(outside, target)
        return _open(path, flags, mode, dir_fd=dir_fd)

    def rename(src, dst, *, src_dir_fd=None, dst_dir_fd=None):
        sf = _spec("R11_SWAP_FILE")
        if sf and src == sf[0] and src_dir_fd is not None:
            _swap(sf, src_dir_fd)
        sd = _spec("R11_SWAP_DST")
        if sd and dst == sd[0] and dst_dir_fd is not None:
            _swap(sd, dst_dir_fd)
        ap = _spec("R11_APPEAR")
        if ap and dst == ap[0] and dst_dir_fd is not None:
            _appear(ap, dst_dir_fd)
        return _rename(src, dst, src_dir_fd=src_dir_fd, dst_dir_fd=dst_dir_fd)

    def link(src, dst, *, src_dir_fd=None, dst_dir_fd=None, follow_symlinks=True):
        ap = _spec("R11_APPEAR")
        if ap and dst == ap[0] and dst_dir_fd is not None:
            _appear(ap, dst_dir_fd)
        return _link(src, dst, src_dir_fd=src_dir_fd, dst_dir_fd=dst_dir_fd, follow_symlinks=follow_symlinks)

    def unlink(path, *, dir_fd=None):
        sf = _spec("R11_SWAP_FILE")
        if sf and path == sf[0] and dir_fd is not None:
            _swap(sf, dir_fd)
        eu = _E.get("R11_EIO_UNLINK")
        if eu and str(path).startswith(eu):
            raise OSError(5, "Input/output error")
        r = _unlink(path, dir_fd=dir_fd)
        pre = _E.get("R11_FSYNC_EIO_AFTER_UNLINK")
        if pre and str(path).startswith(pre) and dir_fd is not None:
            _eio_armed.append(path)
        return r

    def mkdir(path, mode=0o777, *, dir_fd=None):
        if _E.get("R11_MKDIR_RACE") == path and dir_fd is not None:
            try:
                _mkdir(path, 0o755, dir_fd=dir_fd)
            except FileExistsError:
                pass
        return _mkdir(path, mode, dir_fd=dir_fd)

    _done = set()

    def _swap(spec, dfd):
        name, text = spec
        if (name, dfd) in _done:
            return
        try:
            os.stat(name, dir_fd=dfd, follow_symlinks=False)
        except OSError:
            return
        _done.add((name, dfd))
        tmp = _foreign(name, text, dfd)
        _rename(tmp, name, src_dir_fd=dfd, dst_dir_fd=dfd)

    def _appear(spec, dfd):
        name, text = spec
        try:
            os.stat(name, dir_fd=dfd, follow_symlinks=False)
            return
        except OSError:
            pass
        fd = _open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644, dir_fd=dfd)
        _write(fd, text.encode().decode("unicode_escape").encode())
        os.close(fd)

    os.write, os.open, os.rename, os.link, os.unlink, os.mkdir, os.fsync = write, open_, rename, link, unlink, mkdir, fsync

    if _E.get("R11_EIO_LSTAT"):
        _stat = os.stat

        def stat_(path, *, dir_fd=None, follow_symlinks=True):
            if not follow_symlinks and str(path).startswith(_E["R11_EIO_LSTAT"]):
                raise OSError(5, "Input/output error")
            return _stat(path, dir_fd=dir_fd, follow_symlinks=follow_symlinks)

        os.stat = stat_
