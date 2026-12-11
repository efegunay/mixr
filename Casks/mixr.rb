# Homebrew cask for Mixr. Install with:
#   brew tap efegunay/mixr https://github.com/efegunay/mixr
#   brew install --cask efegunay/mixr/mixr
# Downloads the newest GitHub release asset (made by scripts/release.sh on the Mac).
cask "mixr" do
  version :latest
  sha256 :no_check

  url "https://github.com/efegunay/mixr/releases/latest/download/Mixr.dmg"
  name "Mixr"
  desc "Menu bar app for per-app volume, mute and output device"
  homepage "https://github.com/efegunay/mixr"

  depends_on macos: ">= :sonoma"

  app "Mixr.app"

  uninstall quit: "dev.efegunay.Mixr"

  zap trash: [
    "~/Library/Caches/dev.efegunay.Mixr",
    "~/Library/HTTPStorages/dev.efegunay.Mixr",
    "~/Library/Preferences/dev.efegunay.Mixr.plist",
  ]

  auto_updates true

  caveats <<~EOS
    Mixr needs macOS 14.2 or newer. It is notarized and updates itself
    (menu: Check for Updates…).

    Allow Mixr under System Settings > Privacy & Security >
    Screen & System Audio Recording. Coming from an older ad-hoc build,
    macOS asks once more.
  EOS
end
