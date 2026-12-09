#!/bin/bash
# Build Mixr from source and install it to /Applications.
#
#   Inside a clone:  ./scripts/install.sh
#   Without a clone: curl -fsSL https://raw.githubusercontent.com/efegunay/mixr/main/scripts/install.sh | bash
#
# Needs macOS 14.2+ and Xcode 16+ (the full app, not only the Command Line Tools).
# Set MIXR_INSTALL_DIR to install somewhere else (e.g. ~/Applications).
# A local build is not quarantined, so Gatekeeper does not block it.
set -euo pipefail

# Everything runs inside main, called on the last line, so a download cut off midway runs nothing.
main() {

REPO_URL="https://github.com/efegunay/mixr.git"
INSTALL_DIR="${MIXR_INSTALL_DIR:-/Applications}"

say() { printf '\033[1m==> %s\033[0m\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

[ "$(uname)" = "Darwin" ] || die "Mixr is a macOS app; run this on a Mac."

os="$(sw_vers -productVersion)"
IFS=. read -r major minor _ <<< "$os.0"
if [ "$major" -lt 14 ] || { [ "$major" -eq 14 ] && [ "${minor:-0}" -lt 2 ]; }; then
    die "Mixr needs macOS 14.2 or newer (this Mac has $os)."
fi

if ! xcode="$(xcodebuild -version 2> /dev/null)"; then
    die "xcodebuild does not work. Install Xcode from the App Store, open it once, then run:
  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
fi
xcode_major="$(printf '%s\n' "$xcode" | awk '/^Xcode /{split($2, v, "."); print v[1]; exit}')"
if [ -n "$xcode_major" ] && [ "$xcode_major" -lt 16 ]; then
    die "Mixr needs Xcode 16 or newer (found: $(printf '%s\n' "$xcode" | head -1))."
fi

# Run as a file inside a clone: build that clone. Piped (curl | bash): clone main fresh.
src=""
script="${BASH_SOURCE[0]:-}"
if [ -n "$script" ] && [ -f "$script" ]; then
    script_dir="$(cd "$(dirname "$script")" && pwd)"
    if [ -d "$script_dir/../Mixr.xcodeproj" ]; then
        src="$(cd "$script_dir/.." && pwd)"
    fi
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
if [ -z "$src" ]; then
    command -v git > /dev/null || die "git is missing. Run: xcode-select --install"
    say "Cloning $REPO_URL"
    git clone --depth 1 --quiet "$REPO_URL" "$work/mixr"
    src="$work/mixr"
fi

say "Building Mixr (Release). This takes a minute."
log="$work/build.log"
if ! xcodebuild -project "$src/Mixr.xcodeproj" -scheme Mixr -configuration Release \
        -destination 'generic/platform=macOS' -derivedDataPath "$work/build" \
        CODE_SIGN_IDENTITY=- build > "$log" 2>&1; then
    tail -30 "$log" >&2
    die "Build failed (last lines above)."
fi
app="$work/build/Build/Products/Release/Mixr.app"
[ -d "$app" ] || die "Build finished but $app is missing."

if pgrep -x Mixr > /dev/null; then
    say "Quitting the running Mixr"
    osascript -e 'quit app "Mixr"' > /dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Mixr > /dev/null || break; sleep 0.5; done
    pkill -x Mixr 2> /dev/null || true
fi

mkdir -p "$INSTALL_DIR" 2> /dev/null || true
[ -w "$INSTALL_DIR" ] || die "Cannot write to $INSTALL_DIR. Set MIXR_INSTALL_DIR=~/Applications and run again."
say "Installing to $INSTALL_DIR/Mixr.app"
rm -rf "$INSTALL_DIR/Mixr.app"
ditto "$app" "$INSTALL_DIR/Mixr.app"

say "Opening Mixr"
open "$INSTALL_DIR/Mixr.app"
cat << 'MSG'

Mixr is in the menu bar (the slider icon).
First run: click it, press "Allow Access" and allow Mixr when macOS asks
(System Settings > Privacy & Security > Screen & System Audio Recording).
If you change that setting by hand, quit Mixr and open it again.
MSG
}

main "$@"
