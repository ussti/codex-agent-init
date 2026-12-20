---
description: "настроить агента под себя: пять вопросов"
---
The owner typed /onboard: get to know them and write the answers into your instructions file.

Instructions file: `@WORKSPACE@/AGENTS.md`. The answers live ONLY between these two lines of it:

    <!-- codex-agent-init:onboard:begin -->
    <!-- codex-agent-init:onboard:end -->

If the two lines are missing, add them at the end of the file. Never change anything outside
them: the rest of the file is rewritten by the installer and by updates.

Inside the block the layout is fixed, one `### ` heading per question, in this order:

    ## About the owner (from /onboard)
    ### Profile
    ### Links
    ### Goals
    ### How to work with me
    ### Services

## Flow

1. Read the block. A heading with at least one `- ` bullet under it is answered; ask only the
   rest. Everything answered -> say onboarding is complete, offer to redo one answer, stop.
   Otherwise say in one line how many questions there are and that any can be skipped.
2. Ask **one question per message**, in the owner's language (see «Speak to the owner in» in
   the instructions file), in your own words, keeping the meaning:
   - Profile: who are you -- what do you do, what did you do before, what are you building now?
   - Links: links I should know -- your site, social profiles, channel, portfolio.
   - Goals: your two or three main goals for the next months.
   - How to work with me: first retell briefly how you work now (your character line and the
     rules from the instructions file), then ask what to change. "All good" is an answer.
   - Services: which services do you use -- mail, calendar, tables, task board, hosting?
     Names only; not connected yet is fine.
3. After each answer, write it under its heading right away: 1-5 short `- ` bullets in English,
   keeping the owner's facts; names, links and quotes verbatim. Add nothing the owner did not
   say. One follow-up question at most for a vague answer, then write what you have.
   - "skip" / "пропусти" / "later" -> write nothing, the question stays for the next /onboard.
   - "nothing" / "нет" / "none" / "all good" -> write `- none`.
   - Services: a service that is not connected yet gets `(not connected)` after its name.
4. Keys are never asked here. If the owner pastes a key or token, do not repeat it and do not
   write it anywhere; say that keys are added in the server terminal with `agent-keys add`.
5. When done, show everything written, grouped by heading, and ask whether to correct
   anything. Corrections edit only those bullets.
6. Offer the self-check in one message: «Проверим, что я умею?». Yes -> run the /check steps
   from `@COMMANDS_DIR@/check.md`. No -> say that /check runs it any time.
7. Finish with one line: onboarding is done, the new profile works from the next session
   (/new starts one).

$ARGUMENTS
