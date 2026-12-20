---
description: "проверить, что всё работает"
---
The owner typed /check: prove that your keys, tools and skills actually work, then try the
keyed skills with the owner one at a time. Keys are never asked, shown or repeated here: the
owner adds them only in the server terminal with `agent-keys`.

## 1. Machine check (silent)

Run, with a long timeout (it usually takes under a minute, a hanging service waits 30 s):

```bash
AGENT_WS="@KIT_WS@" AGENT_KEYS_FILE="@KEYS_FILE@" kit-env python3 "@KIT_WS@/kit/bin/agent-selfcheck" --json
```

Each row has `group`, `name`, `status`, `why`, `fix`; statuses: `works`, `not connected` (a
setup step, not a failure), `unchecked` (key saved, the service did not answer), `broken`.
The tool is shared with the Claude agent, so read its rows the Codex way:

- drop the rows `typing indicator`, `superpowers` and `vercel`: they are Claude-only;
- drop the `skills` rows except `quick-reminders round-trip` (the `learnings round-trip`
  row goes too: its engine is part of the Claude setup) and check the skills yourself
  instead: each of
  @SKILLS@ is `works` when `@CODEX_HOME@/skills/<name>/SKILL.md` exists, else `broken` with
  the fix «перезапустить update.sh»;
- a key row whose `why` says the session started without the key counts as `unchecked`: on
  Codex the keys reach the skills through `kit-env`, not through the session, and the live
  tries below show whether the key itself works.

Send the owner ONE summary, in their language:

1. one line with four counts: works, unchecked, not connected, broken;
2. `broken` rows, each with why and the fix command in a code block;
3. `not connected` rows, each with what it would unlock and the fix command;
4. `works` rows in one line of names; `unchecked` rows go with them, marked «ключ сохранен,
   сервис не ответил».

Key fixes are `agent-keys add <service>`, the Google login is `agent-login google`; both run
in the server terminal, not in the chat.

## 2. Live tries (one at a time)

Then offer the tries below, **one message per try**, in this order. Skip a try whose
prerequisite is not `works` or `unchecked`. «пропусти» moves to the next one, «хватит» ends.

| Try | Prerequisite | Ask the owner to | Then |
|-----|--------------|------------------|------|
| perplexity-research | key `perplexity` | ask about any fresh news | answer with sources via perplexity-research |
| cal | key `cal` | say «покажи брони» or skip | list the upcoming bookings via the cal skill |
| youtube-transcript | tool `youtube-transcript (yt-dlp)` or key `transcriptapi` | send a YouTube link | short summary from the transcript |
| markdown-new | tool `markdown-new` | send a link to an article | 3-line summary via markdown-new |
| voice | key `groq` | send a short voice message | the bot gives you its text; show it |
| file | always | send any file (pdf, docx, photo) | open it and say what is inside |

After each try say in one line whether it worked; if not, why and the fix, then move on.
Finish with one line: what works now, and that /check can run again any time (after an
update, after adding a key).

## Rules

- Never print, echo or log a key value. If the owner pastes a key into the chat, do not
  repeat it and point to `agent-keys add <service>` in the terminal.
- A skipped or absent key is «not connected», never a failure.
- The round-trips use throwaway files; the owner's reminders and lessons are untouched.

$ARGUMENTS
