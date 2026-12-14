# codex-agent-init

Ставит на Linux-сервер Telegram-агента на Codex CLI с готовым набором инструментов.

Основа -- плагин [codex-cli-telegram-plugin](https://github.com/qwwiwi/codex-cli-telegram-plugin): он связывает Codex с ботом в Telegram. Поверх него этот репозиторий добавляет скиллы и сервисы из [tg-agent-init](https://github.com/ussti/tg-agent-init): голосовые сообщения, поиск в интернете, браузер, Google Workspace, напоминания, уроки на ошибках, ежечасный бэкап рабочей папки. Обе части скачиваются при установке на закрепленных версиях из `versions.env`.

Если нужен агент на Claude Code, это другой репозиторий: [tg-agent-init](https://github.com/ussti/tg-agent-init).

## Что нужно заранее

- Linux-сервер и обычный пользователь (не root).
- `git`, `python3`, `crontab`.
- Codex CLI версии 0.177.1 или новее, с выполненным входом (`codex login`).
- Токен бота от @BotFather в файле и твой Telegram ID.

## Установка

```bash
git clone https://github.com/ussti/codex-agent-init.git
cd codex-agent-init
./install.sh --agent-name myagent --token-file ~/bot-token.txt --owner-id 123456789 --start
```

Параметры:

| Флаг | Что делает |
|---|---|
| `--agent-name` | Имя агента (обязательно) |
| `--workspace` | Рабочая папка агента, по умолчанию `~/agent` |
| `--token-file` | Файл с токеном бота |
| `--owner-id` | Твой Telegram ID, бот будет слушать только тебя |
| `--start` | Сразу запустить сервис |
| `--dry-run` | Показать, что будет сделано, ничего не меняя |

Без `--token-file` плагин спросит токен сам.

## Ключи сервисов

Часть скиллов работает через внешние API: Groq (голос), Perplexity, Brave, Jina и другие. Ключи хранятся в `~/.config/codex-agent-init/keys.env` с правами 600. Добавлять их удобнее командой:

```bash
agent-keys
```

Агент получает ключи через обертку `kit-env`, ключ в переписку он не выводит.

## Обновление

```bash
./update.sh
```

Скрипт подтягивает свежую версию репозитория и переустанавливает плагин и набор скиллов на новых закрепленных версиях. Настройки агента сохраняются.

## Что ставится

- Плагин Telegram-моста в `~/.local/share/codex-agent-init/plugin`.
- Скиллы в `~/.codex/skills`, каждый с меткой `.codex-agent-init`. Чужая папка с тем же именем не удаляется, а переносится в `~/.codex/skills-replaced`.
- Блок с описанием инструментов в `AGENTS.md` рабочей папки, между метками `codex-agent-init:begin` и `codex-agent-init:end`.
- Строка в `~/.profile`, которая добавляет `~/.local/bin` в PATH и подгружает ключи.
- Задача в crontab: раз в час рабочая папка сохраняется в git-ветку `auto-snapshots`.

## Проверка

```bash
bash tests/kit-env.test.sh
KIT_CHECKOUT=/путь/к/tg-agent-init bash tests/install.test.sh
```

Тест установки работает в отдельной временной домашней папке и с поддельными `codex` и `crontab`, систему он не трогает.

## Лицензия

Apache License 2.0, текст в [LICENSE](LICENSE). Авторство сторонних частей указано в [NOTICE](NOTICE).
