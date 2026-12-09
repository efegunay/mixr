#!/bin/bash
# PreToolUse hook (Edit|Write|MultiEdit|NotebookEdit): keep workers from changing existing tests
# to make them pass. Creating a NEW test file is allowed (new logic needs a new test).
# Escape hatch, only when the brief says "Tests: may change" or the user asked for it:
#   touch .claude/allow-test-edits     (gitignore it; delete it when done)
#   or start Claude with CLAUDE_ALLOW_TEST_EDITS=1
# Exit 2 blocks the edit and shows the message to Claude.
# Adjust TEST_RE to the repo's test layout during setup.
TEST_RE='(^|/)[A-Za-z0-9_]*Tests/'   # MixrTests/, MixrUITests/
input="$(cat)"
path="$(printf '%s' "$input" | grep -oE '"(file_path|notebook_path)" *: *"[^"]*"' | head -1 | sed -E 's/.*: *"([^"]*)"/\1/')"
[ -n "$path" ] || exit 0
root="${CLAUDE_PROJECT_DIR:-.}"
# Match the path relative to the repo, so a repo that lives under e.g. ~/test/ is not all "tests".
rel="${path#"$root"/}"
printf '%s' "$rel" | grep -Eq "$TEST_RE" || exit 0
case "$path" in /*) ;; *) path="$root/$path" ;; esac
[ -e "$path" ] || exit 0
[ "${CLAUDE_ALLOW_TEST_EDITS:-}" = "1" ] && exit 0
[ -e "$root/.claude/allow-test-edits" ] && exit 0
cat >&2 <<MSG
Blocked: $path is an existing test file and tests are locked.
Fix the code, not the test. Only if the brief says "Tests: may change" or the user asked,
run: touch .claude/allow-test-edits, retry, and say in the PR which tests changed and why.
MSG
exit 2
