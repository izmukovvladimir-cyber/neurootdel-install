# #2068: доктор в каждой сборке и выбор ролей TEAM

Решения Владимира от 17.12.2026 (сообщения 12600, 12601, 12603):

1. Доктор сервера (роль `richard`: следит за сервером и поднимает его) есть в каждой сборке.
2. TEAM ставится под запрос клиента: только выбранные роли. Первый клиент: Руководитель (`lead`) и доктор (`richard`) в режиме GPT, без Jarvis, Coder и Auditor.

## Доктор по сборкам

| Сборка / запуск | Доктор ставится? | Движок | Токен бота доктора |
|---|---|---|---|
| Курс, `--stage workshop` (без ключа) | да | Claude: `claude-richard` (`install_richard`) | обязателен |
| Курс, `--stage intensive` (без ключа) | да | Claude: `claude-richard`; второго движка нет (без квитанции переключателя нет) | обязателен |
| «Агент за вечер», `--solo` (тариф SOLO) | да | Claude: `claude-richard` | обязателен: без токена (без tty: нет `NEUROOTDEL_RICHARD_BOT_TOKEN` и нет токена на сервере) отказ «Доктор обязателен» до первой записи (`solo_doctor_guard`, решение Владимира 12741, снято #1902) |
| TEAM: `--solo --tariff TEAM` или интенсив с квитанцией | да | оба: `claude-richard` (основной) + `hermes-richard` (второй движок, Hermes на входе ChatGPT, `install_second_engines`) | обязателен |
| AGENCY | да, как TEAM | оба: `claude-richard` + `hermes-richard` | обязателен |
| TEAM с `--roles` (новое) | да, всегда: `richard` обязан быть в списке, иначе отказ «Доктор обязателен» | оба: `claude-richard` + `hermes-richard`; в режиме GPT работает `hermes-richard` | обязателен |
| `--update` (обновление «Агента за вечер») | как было на сервере: обновление ничего не добавляет и не убирает | как было | хранится на сервере |
| `--azv-owner-rules`, `--rollback`, `--update-rollback` | не ставят ролей (только правила / откат) | — | — |
| `--profile gpt-only` и сборка SOLO GPT (`scripts/build-solo-gpt.sh`) | было: нет («GPT-версии нет»). Стало: да | GPT: `hermes-richard`, свой дом Hermes `~/.hermes-richard`, вход ChatGPT владельца (`openai-codex`); ни одного Claude-юнита | обязателен: без него установка отказывает до первой записи (`NEUROOTDEL_RICHARD_BOT_TOKEN`) |

`--solo` на Claude, как и SOLO на GPT, ставится вместе с доктором (Владимир 12741, 17.12): без токена его бота установка
отказывает до первой записи. `--update` сервера, поставленного без доктора (решение #1902), идёт как раньше: доктор не добавляется, `RICHARD_SKIPPED=1`,
`neurootdel-verify` пишет ⚠ «Richard не ставился».

## Выбор ролей TEAM: `--roles`

```bash
# первый клиент: Руководитель + доктор
sudo NEUROOTDEL_LEAD_BOT_TOKEN=<токен> NEUROOTDEL_RICHARD_BOT_TOKEN=<токен> \
    bash install.sh --solo --tariff TEAM --roles lead,richard
# то же из env-файла (неинтерактивно): NEUROOTDEL_ROLES=lead,richard
```

- Имена ролей как в коде: `jarvis` (главный агент), `coder`, `richard` (доктор), `auditor`, `lead` (Руководитель).
- Без `--roles` установка прежняя: все роли этапа (проверено: `guard.conf` побайтно тот же, прежние тесты зелёные).
- Обязательны токены только выбранных ролей. Невыбранная роль не ставится совсем: ни юнитов (основного и второго
  движка), ни каталогов (`~/.claude-lab/<роль>`, `/etc/<plugin>/<роль>`, дом Hermes), ни бота. Без Jarvis не ставятся и
  его навыки, ротация памяти и личные материалы «Агента за вечер» (они живут в его рабочей папке); общие файлы
  (`~/.claude-lab/shared`, скрипты канала, хуки, сторожа) ставятся как раньше.
- `richard` обязателен: `--roles lead` → отказ «Доктор обязателен», ничего не изменено. Неизвестное имя, роль без своего
  бота, `--stage`, который спорит с ролями, `--roles` вместе с `--profile gpt-only`, `--update` или `--azv-owner-rules`
  — тоже отказ до первого изменения.
- Выбор записывается в `guard.conf` (`TEAM_ROLES=...`). Повторный запуск без `--roles` берёт его оттуда.
- Добавить роли позже: повторный запуск с расширенным списком, например `--roles lead,richard,coder` и токеном Coder.
  Новые роли ставятся, у стоящих не меняются юниты, токены, вход и память (тест R4). Роли установщик не удаляет:
  более узкий список оставляет уже стоящие (с предупреждением).
- На сервере, поставленном раньше со всеми ролями (в `guard.conf` нет `TEAM_ROLES`), `--roles` отказывает: сузить
  такой сервер нельзя.
- `neurootdel-verify`: невыбранные роли не проверяются и не считаются ошибкой (строка ℹ); Руководитель проверяется,
  если выбран; доктор в режиме GPT (`hermes-richard`) считается работающим.

## Переключатель `mode gpt` / `mode claude` без Jarvis

`lib/agent-mode-switch.sh` всегда считал главным агентом Jarvis: его движок записан в файле режима, он всегда в
команде, переключается первым. Теперь главный агент берётся из `guard.conf`: без `TEAM_ROLES` или с `jarvis` в нём —
Jarvis, как раньше; иначе первая выбранная роль в порядке `lead`, `coder`, `auditor`, `richard`. Для `lead,richard`
главный — Руководитель:

- `mode gpt` → `hermes-lead` и `hermes-richard` включены и работают, `claude-lead` и `claude-richard` выключены и
  остановлены;
- `mode claude` → наоборот; `mode status` начинается с режима Руководителя, Jarvis показан как «not installed».

Сразу после установки Руководитель уже на GPT (это его основной движок), доктор на Claude; один `mode gpt` переводит
доктора на GPT, и вся команда в режиме GPT (нужна квитанция TEAM, как и для любого переключения).

## Проверка

- `bash tests/test_team_roles.sh` — установка `--roles lead,richard` через настоящий `main()`, переключатель
  на заглушке systemctl, отказы, добавление Coder поверх, без выбора всё как раньше.
- `bash tests/test_verify_stage.sh` — разделы «roles lead,richard».
- `bash tests/test_gpt_only_doctor.sh` — доктор в профиле gpt-only.

## GPT-путь: паритет с нашими агентами (G1-G7)

Что получает каждая роль на движке GPT (Hermes: `lead`, `richard`, GPT-движок `jarvis` и `coder`, `auditor`):

| Пункт | Что ставит установщик | Где |
|---|---|---|
| G1 модель | одна константа `GPT_MODEL_DEFAULT=gpt-6.3-astra` для всех ролей и профиля gpt-only; дом на старом умолчании установщика (`gpt-6.1-sol`) переводится на новое, модель, выбранная владельцем, остаётся | `install.sh` (`_role_hermes_config`, `_auditor_config`), `lib/gpt-only-profile.sh` |
| G2 скиллы по роли | активны скиллы роли и `meta/*`, остальное в `<дом>/skills-archive` с `INDEX.md` и скиллом `meta/skills-archive`; один проход на дом (метка `.first-pass-done`), потом ничего не переносится: скилл, который владелец вернул или агент создал позже, остаётся активным | `lib/hermes-skills-archive.py`, cron `/etc/cron.d/<user>-hermes-skills` (раз в час: первый проход после того, как движок разложил свои скиллы) |
| G3 знакомство | скилл `meta/onboarding` (сначала изучает материалы, спрашивает только пробелы, `~/business/PROFILE.md` с источниками, подтверждение), раздел «Знакомство с владельцем» в SOUL, каталог `~/business` (700) | Руководитель всегда; GPT-движок Jarvis, когда Jarvis главный |
| G4 SOUL по составу | таблица команды только из стоящих ролей; без Маркетолога и Программиста Руководитель делает работу сам с самопроверкой; без Аудитора проверяет сам и прямо пишет, что независимой проверки не было; Доктор называет настоящего главного агента (на `lead,richard`: Руководитель, `hermes-lead`) | `templates/lead-SOUL.md` (строки `{{?условие}}`), `_role_set_filter`, `_doctor_main_agent` |
| G5 бэкап | ночной архив берёт из каждого дома Hermes `memories`, `SOUL.md`, `AGENTS.md`, `handoff.md`, `decisions.md`, `skills`, `skills-archive` и `~/business`; копия вне сервера: то же без архива скиллов, из скиллов только `SKILL.md`; строка в `neurootdel-verify` | `lib/memory-backup.sh`, `lib/memory-offsite.sh`, `lib/verify-stage.sh` |
| G6 правила и память о работе | `AGENTS.md` (сжатые правила команды), `handoff.md` и `decisions.md` в доме роли (ставятся один раз, агент ведёт их сам, потолок 15 КБ), ссылка на них в SOUL | `templates/hermes-AGENTS.md`, `hermes-handoff.md`, `hermes-decisions.md`, `hermes-soul-rules.md` |
| G7 продолжение после сброса | плагин `continuity`: первая реплика новой сессии получает открытые пункты `handoff.md`, раз в 15 ходов напоминание обновить файл, предупреждение при файле больше 15 КБ | `templates/hermes-plugins/continuity` |

Не сделано в этом шаге: сброс сессии по порогу и ночное сохранение памяти для `lead` / `richard` (инструменты
`hermes-session-reset.py` / `hermes-memory-flush.py` работают через api_server, его у этих ролей нет), детектор
поправок и блок опасных команд для Hermes, поднятые лимиты встроенной памяти Hermes.

Проверка: `bash tests/test_gpt_parity.sh`, `python3 tests/test_gpt_parity.py`, разделы G5 в
`tests/test_verify_stage.sh` и `tests/test_memory_offsite.sh`, R2 в `tests/test_plugin_install.sh`.
