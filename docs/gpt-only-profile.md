# Профиль gpt-only: агент и доктор сервера на GPT, без Claude

Установка: `sudo bash install.sh --profile gpt-only`. Снять: `--profile gpt-only --uninstall`.
Доктор сервера (Richard) обязателен: ему нужен свой Telegram-бот, не бот агента. Токен: `NEUROOTDEL_RICHARD_BOT_TOKEN`, при повторе
берётся из `~/.hermes-richard/.env`, с терминалом установщик спросит. Без терминала и без токена, или с ботом агента, установщик
останавливается до первой записи.
Профиль для чистого сервера: если на нём стоит стек Claude (`channel-jarvis`, `~/.claude` и т.п.) или уже есть `~/.hermes`, `~/.hermes-richard`, служба `hermes-richard`, `~/.claude-lab` и файлы профиля, которых он не делал, установщик останавливается до первой записи. Удаление трогает только то, что поставил профиль. Исключение для `~/.claude-lab`: каталог состояния ночного сохранения (`shared/state/hermes-auditor-reset` с `run.lock`, `reset.log` крона и `STOP` владельца), который оставляет `--uninstall`, новая установка принимает и берёт как есть.

## Что ставится

| Что | Где |
|---|---|
| Hermes (закреплённый коммит), вход через ChatGPT владельца (провайдер `openai-codex`) | `~/.hermes`, `install.sh:_install_hermes_engine` |
| Роль агента | `~/.hermes/SOUL.md` из `templates/gpt-only-SOUL.md` |
| Плагины `factcheck` (критик фактов) и `secretguard` | `~/.hermes/plugins/` |
| Служба `hermes-gpt` | `/etc/systemd/system/hermes-gpt.service` |
| Доктор сервера (Richard): тот же Hermes, свой вход ChatGPT владельца, свой бот, раскладка его GPT-движка из TEAM | `~/.hermes-richard`, `lib/gpt-only-profile.sh:_gpt_doctor_apply` |
| Роль доктора | `~/.hermes-richard/SOUL.md` из `templates/gpt-only-DOCTOR.md` |
| `.env` доктора: его бот и владелец, без api_server (порт 8642 у агента) | `~/.hermes-richard/.env` |
| Плагины доктора `factcheck` и `secretguard`, провайдер `openai-codex`, модель `gpt-*` | `~/.hermes-richard/plugins/`, `~/.hermes-richard/config.yaml` (пишет движок) |
| Служба `hermes-richard` (включается, когда в `~/.hermes-richard` есть вход ChatGPT) | `/etc/systemd/system/hermes-richard.service` |
| Ночное сохранение памяти (03:xx по часам владельца) | `/etc/cron.d/<user>-gpt-memory`, `lib/hermes-auditor-reset.sh --nightly-flush` |
| Метка профиля и что создал установщик | `<lib dir>/profile`: один файл, пишется одним действием, хранит что создано и пути установки (по нему работает `--uninstall`; при других путях откажет) |

Не ставится: Claude CLI, Node, Bun, Telegram-плагин канала, главный агент/Coder, Richard на Claude (`claude-richard`), хуки и `settings.json` Claude Code, сторожа и сброс сессий Claude,
носитель root-заявок, мост аудитора. Anthropic-ключей в профиле нет нигде, запасного Claude нет.

## Границы переключения из чата

| Из чата | Можно |
|---|---|
| Модель внутри семейства GPT (`/model`, только `gpt-*` через вход ChatGPT) | да |
| Тон, длина ответов, имя, напоминания | да |
| Движок или провайдер (любая не-GPT модель, запасной вариант) | нет, отказ |
| Профиль, `SOUL.md`, `.env`, службы, расписание | нет, только установщиком на сервере |
| Ключи других провайдеров в чат | не принимаются |

Что держит границу: пул ключей Hermes должен содержать только `openai-codex` и в `.env` не должно быть ключей Anthropic (проверка до и после настройки, иначе отказ); установщик отказывает модели не из семейства `gpt-*` (`gpt_only_model_ok`), на каждом запуске возвращает провайдер
`openai-codex`, профиль `default` на сервере с меткой gpt-only не стартует (`profile_guard`), в профиле нет носителя root-заявок, через который в основном профиле
меняют модель агента. В `SOUL.md` граница записана текстом. Чат-слой самого Hermes (`/model`) принадлежит движку, установщик его не подменяет и запрет в самом движке не проверен: держит его отсутствие ключей не-GPT провайдеров.

## Блокеры: в профиль не вошло, GPT-пути нет

| Компонент | Где Claude | Почему не вошло |
|---|---|---|
| Основной канальный агент, плагин Telegram | `install.sh:927`, `:1512`, `templates/channel-jarvis.service:17` | плагин это MCP-канал Claude Code; роль основного агента в профиле у Hermes |
| Coder | `install.sh:1587` | на Claude Code, GPT-версии в этом профиле нет (доктор сервера Richard вошёл: Hermes на GPT, см. «Что ставится») |
| Хуки Claude Code: owner-gate (кнопки «разрешить»), block-dangerous, correction-*, paragraph/rule-stitch | `install.sh:3910`, `lib/hooks/*` | живут в `settings.json` Claude Code; у Hermes из них есть только factcheck и secretguard |
| Сторож и сброс сессий Claude | `lib/agents-guard.py:93`, `lib/agents-reset.sh:59`, `lib/agent_running_job.py:76` | читают JSONL и tmux-панель Claude |
| Носитель root-заявок (перезапуск, смена модели) | `lib/agents-root-requests.sh:87`, `:92`, `:439` | таблица юнитов и список моделей Claude; из-за него в профиле нет сброса сессии по порогу 250k (`hermes-auditor-reset.sh` без `--nightly-flush`), остаётся ночное сохранение памяти |
| Учёт входа и расхода Claude | `lib/claude-auth-watch.sh:133`, `lib/claude-usage-digest.py:39` | нечего считать |
| Резервная копия и копия вне сервера памяти | `lib/memory-backup.sh:49`, `lib/memory-offsite.sh:180` | собирают `~/.claude/projects` и рабочие папки Claude; память Hermes в `~/.hermes` не покрыта (кроме `SOUL.md` и `memories` в offsite) |
| Проверка этапа `neurootdel-verify` | `lib/verify-stage.sh` (57 упоминаний) | проверяет стек Claude; для gpt-only проверки нет |
| Скиллы установщика, `codex-check`, `text-critics.sh` | `skills/*/SKILL.md`, `lib/text-critics.sh:38` | рассчитаны на раскладку `.claude/skills` и схему «Claude делает, Codex проверяет»; `codex-check` сам вызывает только `codex`, портировать можно отдельно |
| Скрипты ротации памяти `trim-hot`, `rotate-warm`, `compress-warm`, `memory-rotate`, `agent-handoff-flush` | `install.sh:3576`, `scripts/*` | без LLM, но работают с раскладкой `.claude-lab/jarvis/.claude`; у Hermes память в `~/.hermes/memories` |

## SOLO GPT build

`bash scripts/build-solo-gpt.sh [OUT_DIR]` packs `OUT_DIR/solo-gpt-<version>/` and `.tar.gz` from the exact file list in
`scripts/solo-gpt.files` (15 files: the gpt-only profile, the Python ownership module, its lib files, the agent's and the doctor's role
templates, the unit template, two Hermes plugins). The doctor's unit `hermes-richard` is rendered from `templates/hermes-gpt.service` (same
body as the TEAM `templates/hermes-richard.service`), so the artifact ships one unit template.
No coder, jarvis, channel unit, Claude Richard, team/agency template, skill or hook is in it. `install.sh` inside carries
`readonly SOLO_GPT_BUILD=1` (one baked line); `solo_gpt_guard` then refuses `--profile default`, every other flag
(`--solo`, `--update`, `--stage`, `--rollback`, ...) and environment variables that would enable team parts or point the
installer at another template tree; preflight never clones the full installer repo. Licence hook:
`lib/solo-gpt-license.sh`, function `SOLO_LICENSE_CHECK`, refuses unless `SOLO_LICENSE_TEST_OK=1`; the real check is
server-side (Hermes) and replaces that file; it is not asked for `--uninstall`. Test: `tests/test_solo_gpt_build.sh`.
`install.sh` is still the shared monolith: the default-profile code is in its text but unreachable in this build and has
no templates to work with.

## Ownership accounting (lib/gpt_ownership.py)

The marker `<lib dir>/profile` and the manifest in it are written only by `lib/gpt_ownership.py` (Python 3.8+, checked before any change;
without it the installer refuses and changes nothing). Ownership is only what the installer itself wrote, recorded at write time with its
sha256; nothing is claimed by comparing directory listings. Every path is walked component by component from a trusted root with
`dir_fd` and `O_NOFOLLOW` (symlinks and `..` are refused). Any read or stat error stops the run and keeps the marker so a retry can finish.
Uninstall removes a regular file only if its sha256 is still the recorded one, and a directory only if the installer made it and it is empty.
What the Hermes engine itself makes under `~/.hermes` (`hermes-agent`, config) is the engine's: it stays, and a new install refuses a
`~/.hermes` it did not make until the owner removes it. The same holds for the doctor's `~/.hermes-richard` (its `config.yaml` and the
owner's ChatGPT login there are the engine's and the owner's).
What the installed cron writes into its state dir (`run.lock`, `reset.log`) and the owner's `STOP` there are not the installer's
writes: they stay, and so does `~/.claude-lab/shared/state/hermes-auditor-reset` with its parents. A new install accepts exactly that
leftover (nothing else in `~/.claude-lab`, only those names, each a plain regular file) and uses the dir as it is, without claiming it.

### The uninstall plan journal

An uninstall never works from memory. Before its first change it writes the whole plan to one journal file:

    <parent of the lib dir>/.<lib dir name>.gpt-uninstall-plan      (default: /usr/local/lib/.<agent user>.gpt-uninstall-plan)

**Why there.** The journal must outlive both the marker (`<lib dir>/profile`) and the lib dir itself, which the last steps remove,
so it cannot live inside either. Its parent is the directory in which the lib dir is removed, so one directory fsync covers the
final `rmdir` and the journal. It is a root-only system directory (the agent user cannot write there, unlike `~`), it is persistent
(the lock lives in `/run`, which a reboot empties), and its name follows from the configured lib path alone: a retry finds it
without the marker. No new directory is made for it, so there is nothing extra to clean up.

**Format.** Text, one line per item: `gpt-only-uninstall-plan 1`, the four roots as `ROOT_<name>=<path>` (a retry with other paths is
refused), then one step per line `S <status> <kind> <root> <sha256> <dev:ino> <private name> <rel> <reason>` (tab-separated).
Kinds: `f` a file, `d` a directory, `info` a path that is kept or gone already at planning time, `marker` the marker (its sha256 and
identity), `lib` the lib dir (its identity). Status: `todo`, `removed`, `kept`, `gone`. The private name of each step
(`.<name>.rm.<10 hex>`) is chosen at planning time and written into the plan; nothing is ever found by a name pattern.
The last line is `END <number of steps>`: a plan without it, or with another count, is a cut write and is refused.

**Only a plan the run can write is used.** Before anything changes (the unit stop included: the shell runs `plan-check` first) a
pending journal is parsed in full and refused as malformed, left byte-identical, unless it is exactly what the planner and the runs
write: the head, the four roots once and in order, every step well-formed for its kind, object and `info` steps (each object, a root and
a rel, named by one step only; `lib/profile` by none of them: it is the marker step's alone), then one marker step,
then at most one lib step, and the `END` count. A plan built from the marker is held to the same rules before it is saved, and a
manifest line for `lib/profile` makes the marker malformed (refused before the unit stop, no journal written). The statuses follow the run: the steps that execute (`f`, `d`, the marker, a lib step
planned `todo`) run in order and each is marked right after it ran, so a done step never follows a `todo` one; no intermediate status
is ever written (a step half done is recognised from the disk, below). An `info` step is never `todo`; a lib step kept at planning time
has no identity (`-`), an executed one keeps the `dev:ino` it was planned with; the private name is the one the planner makes for that
rel; only a `kept` step carries a reason. A journal written by an older version (without `END`) is refused the same way and stays.

**Order of writes.** The plan is written to a new temp file (unnamed `O_TMPFILE`, given a fresh random name `<journal>.new.<10 hex>`
by `link()` right before the rename; without `O_TMPFILE` created under such a name with `O_EXCL`; an existing file is never opened or
truncated), fsynced, read back, renamed over the journal, and the directory is fsynced: only then the first change happens. The stop
and disable of the unit are changes too: under the same lock the plan is saved (or a pending one confirmed) first, so a journal that
cannot be saved or confirmed leaves an active, enabled unit as it was. Each step re-checks its object against the plan (type, `dev:ino`, sha256 for a file), renames it to
its private name, checks the object it now holds, removes it (or puts a foreign object back with `RENAME_NOREPLACE`), fsyncs the
touched directory, and only then marks the step done with the same durable replace of the journal. Order of steps: the manifest in
reverse (files before their directories), then the marker, then the lib dir; the journal is removed last and its directory fsynced.
An install refuses while a journal is there (finish the uninstall first).

**What a cut guarantees** (a crash or `kill -9` at any point, also during a retry): the retry continues from the first
step that is not marked; a step that was half done is recognised from what is on disk: the object still under its name, under its
private name, under both names as one inode of any non-directory type (a regular file, a symlink or a FIFO; a cut inside an older
two-call put-back), or under neither (removed, not yet marked). A retry first fsyncs the journal directory, and it fsyncs the directory
of every step it finds already done by the cut run (removed, put back) before it marks that step.
Our own object is removed, anything else is put back. When a foreign object under the private name meets another object under the
original name, both stay, the journal stays and the run is refused with exit 4 naming both paths; every repeat refuses the same way
until the owner moves one away. Nothing outside the plan is touched, and a file is never deleted without the sha256 and identity the
plan recorded. Tests: `tests/test_gpt_only_no_claude.sh`, round 14 (a cut after every traced transition, double cuts, external
`kill -9` at the key boundaries, the fsync order from a trace of the run) and round 15 (retry fsyncs, symlink/FIFO under two names).

**Exit codes of an uninstall.** 0 done (`Kept` lines name what stayed); 4 refused: the module names the cause (a conflict of two
objects, as above, or a marker that changed after the plan was made), the shell names a conflict only for a real one, the journal
stays and nothing more is changed; 5 every step is done and the journal is removed, but the fsync of its directory failed, so that
removal is not confirmed on disk; any other non-zero: stopped, the journal (or the marker) stays, a repeat continues.

**The repeat after exit 5** finds neither marker nor journal and still fsyncs the journal directory before it says there is nothing to
do: through the module, or without Python through coreutils `sync <dir>` (8.24 or newer; an older `sync` ignores its operands and is
not used). If that fsync fails or no such `sync` is there, the repeat is not a success: a message and exit 1. The repeat cannot tell
this state from a server that never had the profile, so it confirms the directory every time.

**No directory fsync of the uninstall is skipped.** The fsync of the journal directory (after the plan is saved, when a plan is resumed,
after each step is marked, after the journal is removed, and on the repeat above) and of every directory a step changed must succeed,
whatever the error (`EIO`, and also `EBADF`, `EINVAL`, `ENOTSUP` that file systems without a directory fsync answer): otherwise the run
stops before its next change and reports no success (a saved plan that is not confirmed is never acted on; it stays and a repeat
resumes it). On such a file system the uninstall therefore cannot finish. Only the install's own writes tolerate those three errors:
there the entry is as durable as that file system makes it, and every object is re-checked by sha256 and `dev:ino` before an
uninstall removes it. Without Python a check of the journal directory that fails is not taken for "no such directory".

**Limits on a power loss.** The order above (data fsynced, then the rename, then the directory fsynced, and only then the next change)
is what the installer does and what its tests check, from traces and with cuts in a live process. What survives a real power loss
then depends on the file system and the disk honouring `fsync` (write caches, barriers, a disk that acknowledges early): that part is
not tested here and not promised beyond "the same order of durable writes, as far as the system honours fsync". Known open points
(round 15): a staged install temp that a cut leaves before its `D` record is durable stays under its temp name; an uninstall does not
remove what a `D` record names; a step whose parent directory is already gone is marked `gone` without an fsync of a parent; a reader
of round 14 or older does not read the `D` record of a newer marker.

**Install temp names.** A replacement or a new file is staged under a temp name `.<name>.tmp.<10 hex>`. Before `link()` or
`RENAME_EXCHANGE` the exact temp name and the two objects it may hold (the staged file; the object it displaces) are saved in the
marker in the same durable write as the pending entry: `D <root> <temp name> <staged sha256> <staged dev:ino> <displaced sha256>
<displaced dev:ino> <rel>` (tab-separated). A retry of that path removes only that exact name and only while it holds one of those
two objects; a hardlink of the same object under any other name (also one with the `.tmp.` prefix) is the owner's and stays. The
record goes only after the temp name is confirmed removed: when the unlink of the temp of a just published new file, or of the
object an exchange displaced into it, fails, the run fails and the pending entry and the `D` record stay, so the retry removes it;
the same holds for an interrupt (KeyboardInterrupt) once `link()` or the exchange may have taken effect (also after the temp unlink),
whichever object the temp name then holds or none; an interrupt before that rolls the write back and removes the temp name only while it
holds the staged object, never an object put on that name meanwhile. Its `D` record goes only when the name is confirmed free (absent,
or the staged object removed and the directory fsynced) or confirmed to hold a foreign object (left untouched, as the retry does); when
the check or the unlink fails (a read or unlink error) the record stays, so the retry removes the staged file. A cut
between staging and that save leaves the staged file, never published, under its temp name (it is not proven ours and stays).

**Merge over the owner's file (round 25).** The `.env` merge also replaces a file that is not ours (foreign, or ours and then edited by
the owner). Its temp gets the same durable record before the exchange, with the letter `F` instead of `D` (same fields): a retry
removes that name only while it holds the staged object; the displaced object is the owner's and is never removed by a retry or a
handler. When the unlink of that displaced object fails after the exchange, or a retry finds it under the temp name after a cut, it
stays where it is and is recorded as kept in the same save that drops the temp record: `K <root> <sha256> <dev:ino> <rel of the
target> <path of the kept object>`; stderr names the full path, and the uninstall lists it as `Kept` and leaves it. A handler says a
temp "stays recorded" only after it re-read the marker from the disk and found that record; when the record could not be saved it
says the file is NOT recorded and names its full path.

**An uninstall settles unfinished merges (round 26).** A direct `--uninstall` after a cut merge (no repeat install between) reads every
`F` record before the marker goes. It looks at the temp name with the proof an install repeat uses (regular file, sha256, dev:ino):
the staged object is removed by a step of the durable plan (the directory is synced before the step is marked done); the owner's
displaced object stays and is listed as `Kept home:<path>`; an absent name is settled by the same kind of step (it syncs the
directory). Anything else under that name, or an error while checking it, stops the uninstall before the journal exists: nothing is
removed, the marker and the `F` record stay, and the error names the full path. `D` records are not settled by the uninstall (an
install write over our own file; the repeat install sweeps them). The `F` record becomes `K` only after the directory of the object is
synced (a fatal fsync error there leaves `F`), and "recorded as kept" is said only when the marker re-read from the disk holds the `K`
line; with only `F` left the message says so, with neither it says NOT recorded and names the path.

## Threat model of the ownership accounting

**Out of the guarantees:** active adversarial interference by the SAME uid, that is, an attacker that runs as the agent user (or as the
installer's uid) in the same file system and races the installer between two of its steps (swaps a directory, a file or a temp name at
the right moment). The installer does not claim to survive that; the checks that exist against it (identity of the displaced or
renamed object, `link()` instead of `rename()` for new files) are best effort and are not part of the guarantee.

**Also out of the guarantees (write restriction):** a write by the owner or by a running process through a file descriptor that was
opened BEFORE the installer's check, landing between the check of the sha256 and the exchange or removal (a file cannot be locked
against it). The check-then-replace window is closed for ordinary edits (re-read, identity and sha256 compared), not for an
already open descriptor.

**In the model (each has tests):**
- ordinary I/O errors (a failing read, a failing stat, a short write, a write that returns 0, a directory that does not support fsync);
- interruptions and crashes at any point (between the intent and the `mkdir`, between the publish and the confirmation, in the middle of an uninstall);
- links and symlinks that already exist (in the configured paths, inside the managed tree, as the lock file);
- the owner's normal concurrent edits (an edited file is kept, an edit between our read and our write stops the write);
- the root/user boundary (the installer runs as root, the agent as its own uid; the ownership module never follows a link on the agent's side).

**What follows:** nothing is deleted without a recorded, confirmed object whose device:inode and sha256 still match; an error while
checking is a failure and the marker (or, once the uninstall has started, its plan journal) stays; the displaced object of a replacement and a foreign `SOUL.md` are always preserved (a copy
named `SOUL.md.bak-install`, then `.1` ... `.9`, never recorded as ours and never deleted by an uninstall); the lib dir is removed only
if it is the directory this install made.
