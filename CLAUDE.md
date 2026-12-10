# PadMouse: developer notes

Open-source (MIT) menu-bar app that controls a Mac with a PS5 DualSense: pointer, scroll, clicks, keys, ⌘Tab app switching and hold-to-talk dictation. User docs are in `README.md`. Personal, machine-specific notes live in `CLAUDE.local.md`, which is gitignored and must never be committed.

## Build

```bash
./build.sh                       # compile (universal), sign, install to ~/Applications/PadMouse.app, relaunch in the background
./build.sh --selftest flags      # same, then run a self-test (list in README)
./build.sh --no-install          # build only, into build/PadMouse.app
SIGN_IDENTITY=- ./build.sh       # force an ad-hoc signature
```

- Plain `swiftc` (no Xcode project, no dependencies), Swift 5 language mode, macOS 14+, arm64 + x86_64 merged with `lipo`.
- `build.sh` signs with the first "Apple Development" identity it finds, so the Accessibility grant survives rebuilds. With an ad-hoc signature, macOS asks for the grant again after every build.
- `build.sh` launches with `open -g`. A plain `open` makes PadMouse the active app, so the next keystrokes and dictation output land in the wrong place. It retries once because LaunchServices sometimes refuses with -600 right after the old copy quits.
- CI (`.github/workflows/build.yml`) builds an ad-hoc universal zip on every push. A `v*` tag attaches it to a GitHub release. There is no Developer ID certificate, so releases are not notarized.
- Log file: `~/Library/Logs/PadMouse.log` (connects, pause/resume, talk presses, self-test results).

## How it works

- `Sources/Mapper.swift` holds all button mappings (`press(_:_:)`) and the menu cheat sheet (`cheatSheet`); keep the two in sync. It compares each HID report with the previous one, acts on the buttons that changed, and polls the sticks at 120 Hz from the latest report. GameController is used **only** for the controller's name and light bar.
- `Sources/DualSenseHID.swift`: **all input comes from raw HID reports** (IOHIDManager, Sony 054C:0CE6 DualSense / 0DF2 Edge). `decode` turns one report into a `PadState`. Offsets follow the Linux `hid-playstation` driver: USB report 0x01 has its data at byte 1, Bluetooth report 0x31 at byte 2. On connect it reads feature report 0x05, which switches a Bluetooth controller into the full 0x31 report. Reports stream at 250 Hz even when idle.
- **Why raw HID and not GameController for buttons:** apps that are GameController clients (Chrome, Electron apps) change the session's event delivery policy every time they gain or lose the foreground. A background app relying on `pressedChangedHandler` can lose a release in that switch and leave ⌘ or a mouse button held. Every HID report carries every button, so comparing reports cannot lose a release. On HID removal PadMouse releases everything. A stale report (older than 0.5 s) stops pointer movement but releases nothing; otherwise a busy main thread would undo the L3 + R3 pause.
- `Sources/Output.swift` posts CGEvents (pointer, drags, double-clicks, pixel scrolling, keys, held hotkeys) and mutes the Mac mic through CoreAudio (menu only).
- **Modifiers must be pressed and released as real keys.** An earlier version sent ⌃Tab, ⌘[ and ⌘L as a single key event with the modifier flag set. macOS then kept that modifier marked as held (`CGEventSource.flagsState(.hidSystemState)`) until a real keyboard event cleared it. Every later click became a ⌃-click (a right-click), and a leftover ⇧ reversed tab switching. Now `tap` presses each missing modifier (flagsChanged), taps the key, then releases the modifiers. `press` tracks which modifiers PadMouse holds (⌘ for the switcher, the push-to-talk key), so every event carries exactly those. Never post a key event with modifier flags without the matching modifier key events. The `flags` self-test checks this.
- `Sources/Hotkey.swift`: `MicMode` (menu **Mic Button**, stored as `micMode` in UserDefaults) picks what the mic button holds: FluidVoice's shortcut, Right Option, Fn / 🌐, or nothing. The default is FluidVoice when `com.FluidApp.app` is installed, otherwise off. In FluidVoice mode the dictation key is read from FluidVoice's `PrimaryDictationShortcuts` (or `HotkeyShortcutKey`) on every press, preferring a shortcut other than 🌐; a synthetic 🌐 hold does work. L2 or R2 held past half way plus the mic holds `CommandModeHotkeyShortcut` instead (only if `CommandModeShortcutEnabled`), and the light bar turns purple. Don't self-test Command Mode by holding its key: it acts on whatever it hears.
- macOS's own dictation **cannot** be started from PadMouse. A synthetic 🌐🌐 double-tap and pressing Edit → Start Dictation through the Accessibility API both left the mic off.
- **The controller mic is USB-only.** macOS exposes it as a USB audio device; over Bluetooth there is no controller mic. FluidVoice picks the first connected mic in its `MicrophonePriority` list.
- The app switcher is a real ⌘Tab: Options down sends ⌘ down plus Tab, D-pad/L1/R1 send Tab or ⇧Tab while it is held, Options up sends ⌘ up.
- **The PS button belongs to macOS.** The decoder ignores it (byte 2, bit 0x01). `preferredSystemGestureState = .disabled` doesn't stop macOS's controller shortcut while PadMouse is in the background. Users pick its action in System Settings → Game Controllers. Pause/resume is on **L3 + R3 together**; L3 and R3 act on release so the combo sends neither.
- **A DualSense stores one Bluetooth host.** If it is still paired to a PS5, both act on every press. Plugging it into the Mac by USB with the Mac's Bluetooth on makes the Mac its host. Feature report 0x09 (read-only) holds the controller's MAC (bytes 1–6) and the host's MAC (bytes 10–15), both byte-reversed.

## Self-tests

`move`, `switch`, `talk` (types into the front app: put a scratch text field in front), `combo`, `mute`, `hotkeys` (logs the key each mic mode would hold, without pressing it), `flags` (each line's `held` must equal its `want`).
