#!/bin/bash
# Publish a Mixr release from the Mac: a Developer ID signed, notarized Mixr.dmg that anyone opens
# and drags to Applications, and the signed Sparkle feed that installed copies check for updates.
#
#   ./scripts/release.sh            version = MARKETING_VERSION major.minor + build number
#   ./scripts/release.sh 0.3.0      this version (also raise MARKETING_VERSION in the project,
#                                   or the next default version goes back)
#   ./scripts/release.sh --dry-run  build, sign, notarize and write the feed, but publish nothing
#   ./scripts/release.sh --install  also install the build to /Applications on this Mac
#
# Runs from a clean main that matches origin/main. Needs Xcode 16+ signed in to the team's paid
# account, the "Developer ID Application" certificate, a notarytool profile (MIXR_NOTARY_PROFILE,
# default deckos-notary: the same one as deckOS, docs/release.md there) and gh signed in.
# The Sparkle key lives in the login Keychain (shared with deckOS; made here if missing; back it
# up). The release goes to this public repo; installed copies read
#   https://github.com/efegunay/mixr/releases/latest/download/appcast.xml
# The Homebrew cask downloads releases/latest/download/Mixr.dmg.
set -euo pipefail

say() { printf '\033[1m==> %s\033[0m\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

REPO="efegunay/mixr"
TEAM="${MIXR_TEAM:-6XMZB5TC3G}"
NOTARY_PROFILE="${MIXR_NOTARY_PROFILE:-deckos-notary}"
FEED="https://github.com/$REPO/releases/latest/download/appcast.xml"

dry_run=0
install=0
version=""
for arg in "$@"; do
    case "$arg" in
        --dry-run) dry_run=1 ;;
        --install) install=1 ;;
        -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*) die "unknown option: $arg (see --help)" ;;
        *) [ -z "$version" ] || die "only one version, please."; version="$arg" ;;
    esac
done

[ "$(uname)" = "Darwin" ] || die "Run this on the Mac."
command -v gh > /dev/null || die "gh is missing. Run: brew install gh && gh auth login"
xcodebuild -version > /dev/null 2>&1 || die "xcodebuild does not work; install and open Xcode once."
[[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || die "MIXR_TEAM must be a 10-character team ID."

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
[ -d Mixr.xcodeproj ] || die "Run this from a Mixr clone."
[ -z "$(git status --porcelain)" ] || die "The tree is not clean; commit or stash first."
[ "$(git rev-parse --abbrev-ref HEAD)" = "main" ] || die "Release from main (git switch main)."
git fetch --quiet origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] \
    || die "main is not origin/main. Run: git pull --ff-only"

build="$(git rev-list --count HEAD)"
commit="$(git rev-parse --short HEAD)"
if [ -z "$version" ]; then
    base="$(awk -F' = ' '/MARKETING_VERSION = /{gsub(/[;"]/, "", $2); print $2; exit}' \
        Mixr.xcodeproj/project.pbxproj)"
    version="$(cut -d. -f1-2 <<< "$base.0").$build"
fi
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "The version must look like 1.2.3 (got: $version)."
tag="v$version"

identities="$(security find-identity -v -p codesigning 2> /dev/null || true)"
sign_hash="$(awk -v t="($TEAM)\"" '/"Developer ID Application: / && index($0, t) {print $2}' \
    <<< "$identities" | tail -1)"
[ -n "$sign_hash" ] || die "No \"Developer ID Application\" certificate for team $TEAM in the Keychain."
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" > /dev/null 2>&1 \
    || die "The notarytool profile '$NOTARY_PROFILE' is missing (deckOS docs/release.md, step 3)."
if [ "$dry_run" -eq 0 ]; then
    gh auth status > /dev/null 2>&1 || die "gh is not signed in. Run: gh auth login"
    ! gh release view "$tag" --repo "$REPO" > /dev/null 2>&1 || die "$REPO already has $tag."
    ! git ls-remote --exit-code --tags origin "refs/tags/$tag" > /dev/null 2>&1 \
        || die "The tag $tag already exists on origin."
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
log="$work/build.log"
spm="$root/build/spm"

say "Fetching Swift packages (Sparkle)"
xcodebuild -resolvePackageDependencies -project Mixr.xcodeproj -scheme Mixr \
    -clonedSourcePackagesDirPath "$spm" > "$log" 2>&1 \
    || { tail -20 "$log" >&2; die "Could not fetch the Swift packages (network?)."; }
bin="$spm/artifacts/sparkle/Sparkle/bin"
[ -x "$bin/sign_update" ] || die "Sparkle's sign_update is missing in $bin."
if ! "$bin/generate_keys" -p > /dev/null 2>&1; then
    say "Making the Sparkle signing key (once; it stays in the login Keychain)"
    "$bin/generate_keys" > /dev/null
    echo "Back it up now: $bin/generate_keys -x ~/Desktop/sparkle-key.txt (password manager, then delete)."
fi
key="$("$bin/generate_keys" -p 2> /dev/null | tail -1)"
[[ "$key" =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "Could not read the Sparkle key (Keychain prompt denied?)."

build_failed() {
    grep -E "error:|Signing|provisioning|[Pp]rofile" "$log" | head -20 >&2 || true
    tail -15 "$log" >&2
    die "$1 failed (lines above). Is Xcode signed in to team $TEAM (Settings > Accounts)?"
}

say "Building Mixr $version (build $build, $commit)"
archive="$work/Mixr.xcarchive"
xcodebuild -project Mixr.xcodeproj -scheme Mixr -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work/build" \
    -clonedSourcePackagesDirPath "$spm" -archivePath "$archive" -allowProvisioningUpdates \
    DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_IDENTITY="Apple Development" \
    CURRENT_PROJECT_VERSION="$build" MARKETING_VERSION="$version" MIXR_SPARKLE_PUBLIC_KEY="$key" \
    archive > "$log" 2>&1 || build_failed "The build"

say "Signing with Developer ID"
cat > "$work/export.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>developer-id</string>
    <key>signingStyle</key><string>automatic</string>
    <key>teamID</key><string>$TEAM</string>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$work/export.plist" \
    -exportPath "$work/export" -allowProvisioningUpdates > "$log" 2>&1 || build_failed "Signing"
app="$work/export/Mixr.app"
[ -d "$app" ] || die "Export finished but $app is missing."
codesign --verify --strict --deep "$app" 2> /dev/null || die "The app's signature does not verify."
sig="$(codesign -dvv "$app" 2>&1)"
[ "$(awk -F= '/^TeamIdentifier=/{print $2}' <<< "$sig")" = "$TEAM" ] || die "The app is not signed by $TEAM."
case "$(awk -F= '/^Authority=/{print $2; exit}' <<< "$sig")" in
    "Developer ID Application:"*) ;;
    *) die "The app is not signed with Developer ID." ;;
esac
plist="$app/Contents/Info"
[ "$(defaults read "$plist" SUPublicEDKey)" = "$key" ] || die "The app lacks the Sparkle key."
[ "$(defaults read "$plist" SUFeedURL)" = "$FEED" ] || die "The app's feed URL is not $FEED."
[ "$(defaults read "$plist" CFBundleVersion)" = "$build" ] || die "The app's build is not $build."

out="$root/build/release-$version"
rm -rf "$out"
mkdir -p "$out/dmg"
dmg="$out/Mixr.dmg"
say "Making Mixr.dmg"
ditto "$app" "$out/dmg/Mixr.app"
ln -s /Applications "$out/dmg/Applications"
hdiutil create -quiet -volname Mixr -srcfolder "$out/dmg" -fs HFS+ -format UDZO "$dmg" \
    || die "hdiutil could not make the .dmg."
rm -rf "$out/dmg"
codesign --sign "$sign_hash" --timestamp "$dmg" || die "Could not sign the .dmg."

say "Notarizing (Apple's check usually takes a few minutes)"
if ! xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait \
        > "$work/notary.log" 2>&1 || ! grep -q "status: Accepted" "$work/notary.log"; then
    cat "$work/notary.log" >&2
    id="$(awk '/^ *id:/{print $2; exit}' "$work/notary.log")"
    [ -z "$id" ] || xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    die "Notarization failed (log above)."
fi
xcrun stapler staple -q "$dmg" || die "Could not staple the .dmg."
xcrun stapler staple -q "$app" || die "Could not staple the app."
spctl --assess --type execute "$app" 2> /dev/null || die "Gatekeeper rejects the notarized app."

say "Signing the .dmg and the feed with the Sparkle key"
enclosure="$("$bin/sign_update" "$dmg")" || die "sign_update failed (Keychain access?)."
[[ "$enclosure" =~ ^sparkle:edSignature=\"[A-Za-z0-9+/=]+\"\ length=\"[0-9]+\"$ ]] \
    || die "Unexpected sign_update output: $enclosure"
min_os="$(awk -F' = ' '/MACOSX_DEPLOYMENT_TARGET = /{gsub(/[;"]/, "", $2); print $2; exit}' \
    Mixr.xcodeproj/project.pbxproj)"
cat > "$out/appcast.xml" << XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Mixr</title>
    <item>
      <title>Mixr $version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <link>https://github.com/$REPO/releases/tag/$tag</link>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${min_os:-14.2}</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/$REPO/releases/download/$tag/Mixr.dmg" type="application/octet-stream" $enclosure/>
    </item>
  </channel>
</rss>
XML
"$bin/sign_update" "$out/appcast.xml" > /dev/null || die "Could not sign the feed."
"$bin/sign_update" --verify "$out/appcast.xml" > /dev/null || die "The signed feed does not verify."

if [ "$install" -eq 1 ]; then
    say "Installing to /Applications/Mixr.app"
    pkill -x Mixr 2> /dev/null && sleep 1 || true
    rm -rf /Applications/Mixr.app.new
    ditto "$app" /Applications/Mixr.app.new
    rm -rf /Applications/Mixr.app
    mv /Applications/Mixr.app.new /Applications/Mixr.app
    open /Applications/Mixr.app
fi

if [ "$dry_run" -eq 1 ]; then
    say "Dry run: nothing published. Files: $out"
    exit 0
fi

say "Publishing $tag"
gh release create "$tag" "$dmg" "$out/appcast.xml" --repo "$REPO" --latest \
    --target "$(git rev-parse HEAD)" \
    --title "Mixr $version" \
    --notes "Mixr $version (build $build). Open Mixr.dmg and drag Mixr to Applications. Installed copies update from the menu: Check for Updates…" \
    > /dev/null
echo
echo "Published: https://github.com/$REPO/releases/tag/$tag"
