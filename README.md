# PadMouse

Control your Mac with a PS5 DualSense controller, from the couch or at your desk.

PadMouse is a small menu-bar app. The left stick moves the pointer, the touchpad works as a trackpad, the right stick scrolls, and the buttons click, go back, switch tabs and switch apps. Hold the controller's mic button to talk, and your words get typed through a dictation app such as [FluidVoice](https://github.com/altic-dev/FluidVoice).

It is tuned for browsing and chat apps (Chrome, Safari, Claude, ChatGPT, Slack), and it works anywhere macOS accepts a mouse and keyboard.

## Controls

| Input | Action |
|---|---|
| Left stick | Move the pointer (hold L2 to slow down, R2 to speed up) |
| Touchpad | Trackpad: move, press to click, two fingers to scroll, two-finger press to right-click |
| Right stick | Scroll |
| ✕ | Click, or hold to drag |
| ○ | Back (⌘[) |
| △ | Return / send |
| □ | Delete (repeats while held) |
| D-pad | Arrow keys |
| L1 / R1 | Previous / next tab (⌃⇧⇥ / ⌃⇥) |
| Options | Switch app: tap for the last app; hold, pick with D-pad or L1/R1, release |
| Create | Address bar (⌘L) |
| L3 | Esc |
| R3 | Middle-click (opens links in a new tab) |
| Hold mic | Push-to-talk for your dictation app (see [Voice typing](#voice-typing)) |
| L2 or R2 + hold mic | FluidVoice Command Mode (light bar turns purple) |
| L3 + R3 together | Pause / resume PadMouse (pause it before you play a game) |
| PS | Left to macOS (see [The PS button](#the-ps-button)) |

The light bar shows the state: blue means active, red means talking, purple means Command Mode and grey means paused. The same cheat sheet is in the menu-bar menu.

## Requirements

- macOS 14 Sonoma or later. The app is universal; it has been used on Apple silicon, and Intel Macs should work but are untested.
- A PS5 DualSense controller, over USB or Bluetooth. The DualSense Edge is recognised but untested.
- To build from source: Apple's Command Line Tools (`xcode-select --install`). Xcode itself is not needed.

## Install

### From source (recommended)

```bash
git clone https://github.com/abhinavpanse/padmouse.git
cd padmouse
./build.sh
```

`build.sh` compiles a universal app, installs it to `~/Applications/PadMouse.app` and starts it. A controller icon appears in the menu bar.

### Prebuilt download

Every [release](https://github.com/abhinavpanse/padmouse/releases) has a `PadMouse.zip`. Unzip it and move `PadMouse.app` to `/Applications` or `~/Applications`.

The download is not notarized by Apple, so macOS blocks the first launch. To allow it, open the app once, then go to **System Settings → Privacy & Security** and click **Open Anyway**. You can also clear the quarantine flag in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/PadMouse.app
```

## First run

1. **Grant Accessibility access.** PadMouse moves the pointer and types keys, so macOS asks for this. Open **System Settings → Privacy & Security → Accessibility** and turn PadMouse on. The menu-bar icon shows a warning triangle until you do. Reading the controller needs no permission.
2. **Connect the controller.** Plug it in by USB, or pair it over Bluetooth: hold **Create + PS** until the light bar flashes, then pick it in **System Settings → Bluetooth**.
3. **Open at Login** is on by default. Turn it off in the PadMouse menu if you prefer.

If you build from source without an Apple Development signing identity, the app is signed ad hoc, and macOS asks for Accessibility again after each rebuild. Remove the old PadMouse entry from the Accessibility list and add the new one.

## Voice typing

macOS's own dictation can't be started from another app, so PadMouse holds a dictation app's push-to-talk key while you hold the mic button. Choose what it holds in the menu under **Mic Button**:

- **FluidVoice** (the default when it is installed): PadMouse reads FluidVoice's dictation shortcut from its settings on every press, so you can change the shortcut in FluidVoice without touching PadMouse. Set FluidVoice to *hold* (push-to-talk) mode. Holding L2 or R2 before the mic button uses FluidVoice's Command Mode shortcut instead. FluidVoice is free and open source: `brew install --cask fluidvoice`.
- **Hold Right Option** or **Hold Fn / 🌐**: for other dictation apps with a hold-to-talk key, such as Superwhisper, Wispr Flow or VoiceInk (these should work but are untested). Set that app's push-to-talk key to the same key.
- **Off** (the default when FluidVoice isn't installed): the mic button does nothing.

**The controller's own microphone works only over USB.** macOS exposes the DualSense mic as a USB audio device ("DualSense Wireless Controller"). Over Bluetooth it doesn't appear at all, and your dictation app uses the Mac's microphone instead. To use the controller mic, plug in the cable and pick it in your dictation app's microphone setting. To check that macOS sees it:

```bash
system_profiler SPAudioDataType | grep -i dualsense
```

## The PS button

macOS takes the PS button for itself and never passes it to apps running in the background. You choose what it does in **System Settings → Game Controllers → Controller Shortcuts** ("Press Home Button to Open"). Spotlight works well with PadMouse.

## Tips and troubleshooting

- **Every press makes a sound, or something happens on your PlayStation.** The controller is still paired to the console over Bluetooth, so both act on every press. A DualSense remembers one Bluetooth host: with the Mac's Bluetooth on, plugging the controller into the Mac by USB makes the Mac its host. Plugging it back into the PS5 and pressing PS returns it to the console.
- **Nothing happens when you press buttons.** Check that the menu-bar icon isn't a warning triangle (Accessibility) or a pause symbol (press L3 + R3 to resume).
- **Pointer too fast or too slow.** Use **Pointer Speed** in the menu, and hold L2 or R2 while moving for fine or fast control.
- **Logs** are in `~/Library/Logs/PadMouse.log`. You can open them in Console.app.

## Self-tests

These exercise PadMouse's outputs without the controller. Results go to the log.

```bash
./build.sh --selftest flags     # checks that no modifier key stays stuck after shortcuts
./build.sh --selftest hotkeys   # logs which key the mic button holds in each mode
./build.sh --selftest move      # moves the pointer 100 points right
./build.sh --selftest switch    # one ⌘Tab
./build.sh --selftest combo     # pauses, then resumes
./build.sh --selftest mute      # mutes, then unmutes the Mac microphone
./build.sh --selftest talk      # holds the push-to-talk key for 4 s (put a scratch text field in front first)
```

`./build.sh --no-install` only builds `build/PadMouse.app`. Set `SIGN_IDENTITY="<identity>"` to sign with a specific certificate, or `SIGN_IDENTITY=-` for an ad-hoc signature.

## How it works

PadMouse reads the controller's raw HID reports through IOKit instead of Apple's GameController framework. Every report carries the state of every button, so comparing one report with the previous one can never miss a release. A missed release could leave ⌘ or the mouse button held down. GameController is used only for the controller's name and light bar. Pointer, scroll, click and key events are posted as CGEvents. Shortcuts press and release their modifier keys the way a real keyboard does: if a key event only carries a modifier flag, macOS keeps treating that modifier as held. See [CLAUDE.md](CLAUDE.md) for the developer notes.

The code is about 1,000 lines of Swift in `Sources/`, built with plain `swiftc`. There is no Xcode project and there are no dependencies.

## Contributing

Issues and pull requests are welcome. Other controllers (Xbox, DualShock 4, Switch Pro) would need their own HID report decoder next to `Sources/DualSenseHID.swift`.

## License

[MIT](LICENSE)
