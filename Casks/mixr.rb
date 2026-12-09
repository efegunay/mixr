# Homebrew cask for Mixr. Install with:
#   brew tap efegunay/mixr https://github.com/efegunay/mixr
#   brew install --cask efegunay/mixr/mixr
# Downloads the newest GitHub release asset (built by .github/workflows/release.yml).
cask "mixr" do
  version :latest
  sha256 :no_check

  url "https://github.com/efegunay/mixr/releases/latest/download/Mixr.zip"
  name "Mixr"
  desc "Menu bar app for per-app volume, mute and output device"
  homepage "https://github.com/efegunay/mixr"

  depends_on macos: ">= :sonoma"

  app "Mixr.app"

  uninstall quit: "dev.efegunay.Mixr"

  zap trash: "~/Library/Preferences/dev.efegunay.Mixr.plist"

  caveats <<~EOS
    Mixr needs macOS 14.2 or newer.

    Mixr is ad-hoc signed, not notarized, so macOS blocks the first launch.
    Either run:
      xattr -dr com.apple.quarantine #{appdir}/Mixr.app
    or try to open it once, then click "Open Anyway" in
    System Settings > Privacy & Security.

    Then allow Mixr under System Settings > Privacy & Security >
    Screen & System Audio Recording. After an update macOS may ask again.
  EOS
end
