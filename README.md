# Mixr

A small macOS menu bar app for per-app sound: change each app's volume, mute it, or send it to a
different output device. It also has the system output volume and output device picker, so it can
replace the Sound menu. Built on Core Audio process taps; no virtual audio driver.

- Per-app volume (0–100%) and mute
- Per-app output device (e.g. Music on the speakers, a call on headphones)
- System output volume, mute and output device
- Settings are saved per app and come back when the app plays sound again

Requires **macOS 14.2 or newer**.

## Install

### Option 1: download (recommended, no Xcode)

Download **Mixr.dmg** from the [latest release](https://github.com/efegunay/mixr/releases/latest),
open it and drag Mixr to Applications. It is signed with Developer ID and notarized by Apple, so
it opens without warnings. Updates come inside the app: Mixr menu → **Check for Updates…** (it
also checks once a day and always asks before installing).

Moving from an older ad-hoc build (scripts/install.sh, the old cask): macOS sees the signed copy
as a new app once, so allow **Screen & System Audio Recording** again when asked.

### Option 1b: one command (build from source)

Needs **Xcode 16 or newer** (from the App Store; open it once so it finishes setup).
Paste this into Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/efegunay/mixr/main/scripts/install.sh | bash
```

The script clones the repo into a temporary folder, builds a Release build, quits Mixr if it is
running, copies `Mixr.app` to `/Applications` and opens it. Because the app is built on your Mac,
Gatekeeper does not block it. Run the same command again to update (a copy built this way does
not update itself).

Already have a clone? Run `./scripts/install.sh` from the repo folder instead.
To install somewhere else, set `MIXR_INSTALL_DIR`, e.g.
`curl -fsSL https://raw.githubusercontent.com/efegunay/mixr/main/scripts/install.sh | MIXR_INSTALL_DIR=~/Applications bash`.

If the script says `xcodebuild` does not work, point it at Xcode:

```sh
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

### Option 2: Homebrew

Works once a release exists on the
[Releases page](https://github.com/efegunay/mixr/releases) (no Xcode needed):

```sh
brew tap efegunay/mixr https://github.com/efegunay/mixr
brew install --cask efegunay/mixr/mixr
```

The cask lives in this repo (`Casks/mixr.rb`), so the tap uses the repo URL. Installing with the
full name `efegunay/mixr/mixr` also marks the cask as trusted, which Homebrew 6 asks for with
third-party taps.

The cask installs the same notarized Mixr.dmg as Option 1.

Update: Mixr's **Check for Updates…**, or `brew upgrade --cask --greedy mixr`. Remove: `brew uninstall --cask mixr`.

### Option 3: by hand in Xcode

```sh
git clone https://github.com/efegunay/mixr.git
cd mixr
xcodebuild -project Mixr.xcodeproj -scheme Mixr -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build CODE_SIGN_IDENTITY=- build
ditto build/Build/Products/Release/Mixr.app /Applications/Mixr.app
open /Applications/Mixr.app
```

Or open `Mixr.xcodeproj` in Xcode and press Run.

## First launch: allow System Audio Recording

Mixr changes an app's sound by tapping its audio, so macOS asks for permission once.

1. Click the slider icon in the menu bar.
2. Click **Allow Access** and allow Mixr in the macOS prompt.
3. If you turned it off by hand: System Settings → Privacy & Security →
   **Screen & System Audio Recording**, switch Mixr on, then quit Mixr and open it again
   (macOS applies the change only after a relaunch).

Mixr is ad-hoc signed, so after an update macOS may ask for the permission again. Allow it again;
if Mixr still says the permission is off, remove Mixr from that list with the **–** button and
start over from step 1.

To reset the permission completely:

```sh
tccutil reset AudioCapture dev.efegunay.Mixr
```

## Use

- **Sound Output** at the top sets the system volume, mute and output device.
- Under **Apps**, every app that is playing sound gets a row.
- Drag an app's slider to change its volume; click the speaker button next to it to mute it.
- Pick an output device in the app's row to send only that app there.
- **Quit Mixr** (⌘Q) at the bottom closes the app.

## Control from deckOS (local API)

While Mixr runs it listens on a local socket, `~/Library/Application Support/Mixr/control.sock`,
so [deckOS](https://github.com/efegunay/deckOS) keys, faders and knobs can change app volume,
mute and output, and the system output. Only apps of your own user account can connect; no
network port is opened. Changes made this way show up in Mixr's menu as usual. The format is
described in deckOS `docs/protocol.md`, section 9.

deckOS can also mute and unmute the default microphone (input device): a "microphones off" key,
and push-to-talk, where the microphone is open only while the key is held. A push-to-talk hold is
a short lease that deckOS keeps renewing; Mixr mutes the microphone again by itself when the
renewals stop, when deckOS disconnects, or after 60 seconds at the latest. Microphones without a
settable mute (some USB microphones) are reported as not supported.

## Start at login

System Settings → General → **Login Items & Extensions** (macOS 14: **Login Items**) → **Open at Login** → **+** → choose
`Mixr.app`.

## Uninstall

1. Click the slider icon and quit Mixr (or `osascript -e 'quit app "Mixr"'`).
2. Delete the app: `rm -rf /Applications/Mixr.app` (Homebrew: `brew uninstall --cask --zap mixr`).
3. Optional, remove saved settings and the permission:

   ```sh
   defaults delete dev.efegunay.Mixr
   tccutil reset AudioCapture dev.efegunay.Mixr
   ```

## Development

- Project: `Mixr.xcodeproj`, scheme `Mixr`. Sources in `Mixr/`, tests in `MixrTests/`.
- Build and test:

  ```sh
  xcodebuild -project Mixr.xcodeproj -scheme Mixr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
  ```

- Code layout: `Mixr/CoreAudio` (HAL helpers), `Mixr/Audio` (taps, volume, routing, saved settings),
  `Mixr/Apps` (running audio apps), `Mixr/Permission`, `Mixr/UI` (SwiftUI menu).

## Making a release (maintainer)

On the Mac, from a clean, up-to-date `main`: `./scripts/release.sh [version] [--dry-run] [--install]`.
It builds with Developer ID, notarizes and staples `Mixr.dmg`, signs it and a one-item Sparkle
feed (`appcast.xml`) with the EdDSA key in the login Keychain (shared with deckOS; back it up as
deckOS `docs/release.md` says), tags `v<version>` and publishes both to this repo's releases.
Installed copies check `https://github.com/efegunay/mixr/releases/latest/download/appcast.xml`.
The feed and the .dmg must verify against the copy's built-in key, or Sparkle refuses them
(deckOS `docs/security.md` 14.2). The build number is the commit count of `main`.

## License

[MIT](LICENSE).
