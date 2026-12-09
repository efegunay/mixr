# Mixr

macOS menu bar app (SwiftUI `MenuBarExtra`, `LSUIElement = true`) for per-app volume, mute and
output device routing via Core Audio process taps. Personal-use tool for Efe; a minimal, free
SoundSource alternative. Target: macOS 14.2+.

## Status
Milestone 1 (skeleton, permission flow, live app list) is done. Work goes milestone by milestone (1 skeleton + permission + live app list,
2 per-app volume/mute, 3 per-app output device, 4 robustness). Stop after each milestone and
wait for Efe to test. Do not add features that are not in the milestone list (no EQ, effects,
recording).

## Layout
- `Mixr.xcodeproj`, scheme `Mixr`: the app. CI and the pre-commit hook build this exact name.
- `Mixr/`: app sources and `Info.plist` (folder-synced group; new files join the target
  automatically). No App Sandbox; hardened runtime on, ad-hoc signed,
  `Mixr.entitlements` (repo root, outside the synced folder) holds only `device.audio-input`.
  `CoreAudio/` HAL property helpers, `Apps/` process monitor and app resolution,
  `Permission/` audio capture permission, `UI/` SwiftUI views.
- `MixrTests/`: unit tests (XCTest or Swift Testing), run by the `Mixr` scheme.

## Commands
- Build + test (macOS with Xcode only):
  `xcodebuild -project Mixr.xcodeproj -scheme Mixr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test`
- Lint/format: none configured.
- Cloud (Linux) sessions cannot build or test this app (no Xcode, no Core Audio). Write
  "not built or tested; CI runs it" in the PR instead of claiming it works.

## Done means
- Run the brief's acceptance command (or let CI run it) and quote the result in the PR.
- The PR's CI is green. Red: fix it, at most 2 rounds, then stop and report what fails.
- Audio behavior (no double sound, routing, hot-plug) cannot be proven by CI: list what Efe
  must check by hand on the Mac in the PR.
- Existing tests are locked (`.claude/hooks/test-lock.sh`). Fix code, not tests, unless the
  brief says "Tests: may change". New test files are fine.

## Risky areas (say so in the brief; reviewer looks harder)
- Real-time audio: the IOProc / tap render callback. No allocation, locks, Swift async,
  logging or Objective-C messaging on the audio thread.
- Process taps and aggregate devices: create/destroy them in pairs; a leaked aggregate
  device or tap stays in the system until removed.
- Permissions: `Info.plist` (`NSAudioCaptureUsageDescription`, `LSUIElement`). There is no public API for the audio
  capture permission; `TCCBridge` uses private TCC calls via `dlsym` and must degrade safely.

## Rules that are easy to get wrong
- Do not write Core Audio code from memory. Read the current headers or Apple docs
  (`CoreAudio/AudioHardwareTapping.h`, `CATapDescription.h`, `AudioHardware.h`) first and
  name the ones you checked in the PR. If unsure, say so instead of guessing.
- Use the process tap API (`CATapDescription`, `AudioHardwareCreateProcessTap`, aggregate
  device). Never a virtual audio driver / HAL plugin.
- FineTune (github.com/ronitsingh10/finetune) is a reference only: ideas are fine, but tell
  Efe and check its license before copying any code verbatim.

## Compact instructions
When compacting, keep: the brief and its acceptance command, the latest failing test output,
the current diff summary and open review findings. Drop file dumps already acted on.

## Code style
- Swift + SwiftUI, Swift's standard style; match the surrounding code.
- Keep Core Audio calls in their own small types, out of SwiftUI views.

## Git
- Branch: `type/short-description`, type one of feat, fix, chore, docs, refactor, test
  (e.g. `fix/tap-teardown`). If the platform assigns the branch name and you cannot pick
  your own, keep the assigned name.
- Commit subject and PR title: Conventional Commits, `type: imperative summary` in English,
  at most 70 chars (e.g. `feat: add per-app mute`). Same types as branches, plus
  ci/build/perf; an optional scope is fine (`fix(audio): ...`). Body says what and why.
  One logical change per commit.
- Work on a branch and open a PR; never force-push or rewrite main.
- Before opening a PR, run the `reviewer` agent on the diff and fix BLOCKING findings.
