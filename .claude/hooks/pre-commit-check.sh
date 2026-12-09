#!/bin/bash
# PreToolUse hook (Bash): before Claude runs `git commit`, build and test.
# Exit 2 blocks the commit and shows the output to Claude. Skips when the toolchain is missing
# here (e.g. a Swift/Xcode repo in a Linux cloud session) or when no source files changed.
# Keep CHECK_CMD under the hook timeout in settings.json (600 s); on timeout the commit is NOT blocked.
# Set during setup:
CHECK_CMD='test ! -d Mixr.xcodeproj || xcodebuild -project Mixr.xcodeproj -scheme Mixr -destination platform=macOS CODE_SIGNING_ALLOWED=NO -quiet test'
NEEDS='xcodebuild'
NEEDS_OS='Darwin'                     # Xcode + Core Audio: macOS only
SRC_RE='\.(swift|plist|entitlements|pbxproj|xcscheme)$'
input="$(cat)"
# git, optional global options (-C dir, -c k=v, --no-pager...), then commit.
echo "$input" | grep -Eq '(^|[;&|(" ])git( +(-[Cc] +[^ ]+|--[a-z-]+(=[^ ]+)?))* +commit( |"|$)' || exit 0
[ -z "$NEEDS_OS" ] || [ "$(uname)" = "$NEEDS_OS" ] || exit 0
command -v "$NEEDS" > /dev/null || exit 0
cd "${CLAUDE_PROJECT_DIR:-.}" || exit 0
git status --porcelain --untracked-files=all | grep -Eq "$SRC_RE" || exit 0
if ! out="$(bash -c "$CHECK_CMD" 2>&1)"; then
    echo "$out" | tail -40 >&2
    echo "Commit blocked: '$CHECK_CMD' failed. Fix it before committing." >&2
    exit 2
fi
exit 0
