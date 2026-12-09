---
name: onboard
description: Get oriented in this repo before a task, or check that CLAUDE.md still matches the code. Use at the start of a new thread on this repo or when asked to refresh CLAUDE.md.
---
1. Read CLAUDE.md, README, the build manifest and the folders the task touches. Do not open
   secrets (keys, tokens, `.env`, signing credentials).
2. Check that each CLAUDE.md fact still holds: paths exist, commands match the manifest and
   scripts, listed rules still apply. Run a command only if it is safe (no sudo, no install,
   no signing, no network side effects); otherwise mark it "not verified".
3. Summarize in a few lines: what the task touches, which tests cover it, and any risk from
   "Risky areas" and "Rules that are easy to get wrong".
4. If CLAUDE.md is out of date, propose the exact edit (keep it short; no placeholders, no
   invented commands) and include it in the PR rather than a separate change.
