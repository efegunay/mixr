#!/bin/bash
# PreToolUse hook (Bash): when Claude runs the test command on its own, rewrite it so only the
# last KEEP lines of output reach the model (the summary is at the end; XCTest and some pytest
# modes print failures as they happen, so raise KEEP for large suites there).
# Why: a full test log can be tens of thousands of tokens and is re-sent on every later turn.
# The exit status is kept (pipefail in a subshell), so a red run still reads as red.
# Never blocks. Leaves the command alone when jq is missing or the command already has a pipe,
# redirect, `;`, `&&` or substitution: to see the full log, pipe it yourself (`... | tail -n 400`).
# Set during setup:
TEST_RE='^xcodebuild'                                   # xcodebuild build/test from CLAUDE.md
KEEP=200                                              # xcodebuild prints errors before its summary
input="$(cat)"
command -v jq > /dev/null || exit 0
cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty')"
# Whole command = one test invocation with plain arguments only (no shell metacharacters).
pattern="${TEST_RE}( [^;&|<>\`\$#\\\\()]*)?\$"
printf '%s' "$cmd" | grep -Eq "$pattern" || exit 0
case "$cmd" in *$'\n'*) exit 0 ;; esac
new="(set -o pipefail; $cmd 2>&1 | tail -n $KEEP)"
printf '%s' "$input" | jq -c --arg c "$new" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", updatedInput: (.tool_input + {command: $c})}}'
exit 0
