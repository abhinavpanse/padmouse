import AppKit
import GameController

/// Turns DualSense input into pointer, scroll, click and key events. Tuned for browsers and chat apps.
@MainActor
final class Mapper: NSObject {
    static let speeds: [(name: String, value: Double)] = [("Slow", 0.6), ("Normal", 1.0), ("Fast", 1.6)]

    /// Shown in the menu; keep in sync with `press(_:_:)`.
    static var cheatSheet: [String] {
        var lines = [
            "Left stick — move pointer (hold L2 slow, R2 fast)",
            "Touchpad — trackpad: press to click, 2 fingers scroll",
            "Right stick — scroll",
            "✕ click / drag    R3 middle-click (new tab)",
            "○ Back    △ Return / send    □ Delete    L3 Esc",
            "L1 / R1 — previous / next tab    D-pad — arrow keys",
            "Options — switch app (hold + D-pad to pick)",
            "Create — address bar",
        ]
        switch MicMode.current {
        case .fluidVoice:
            lines += ["Hold mic — talk (FluidVoice), release to type", "L2 or R2 + hold mic — FluidVoice command mode"]
        case .rightOption: lines.append("Hold mic — holds Right Option (push-to-talk)")
        case .fn: lines.append("Hold mic — holds Fn / 🌐 (push-to-talk)")
        case .off: break
        }
        lines += ["PS — macOS controller shortcut (System Settings)", "L3 + R3 together — pause / resume"]
        return lines
    }

    var onStateChange: (() -> Void)?
    private(set) var enabled = true
    private(set) var controllerName: String?
    private(set) var talking: Hotkey?
    private var commanding = false  // `talking` is FluidVoice's Command Mode hotkey
    var micMode: MicMode {
        get { MicMode.current }
        set { MicMode.current = newValue; onStateChange?() }
    }
    var micMuted: Bool { out.micMuted }
    var speed: Double {
        get { UserDefaults.standard.object(forKey: "speed") as? Double ?? 1.0 }
        set { UserDefaults.standard.set(newValue, forKey: "speed") }
    }

    private let out = Output()
    private let hid = DualSenseHID()
    private var controller: GCController?
    private var pad = PadState()
    private var lastReport = 0.0
    private var lastTick = CACurrentMediaTime()
    private var leftHolders = Set<String>()
    private var heldKeys = Set<CGKeyCode>()
    private var repeatTimers: [CGKeyCode: Timer] = [:]
    private var touchpadClick: CGMouseButton?
    private var previousTouches: (Touch, Touch)?
    private var switcherOpen = false
    private var stickButtons = Set<String>()
    private var stickComboFired = false

    func start() {
        // GameController only supplies the controller's name and light bar; input comes from raw HID.
        NotificationCenter.default.addObserver(self, selector: #selector(didConnect(_:)), name: .GCControllerDidConnect, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(didDisconnect(_:)), name: .GCControllerDidDisconnect, object: nil)
        GCController.controllers().forEach(attach)
        hid.onReport = { [weak self] in self?.report($0) }
        hid.onRemoved = { [weak self] in self?.controllerRemoved() }
        hid.start()
        RunLoop.main.add(Timer(timeInterval: 1.0 / 120, target: self, selector: #selector(tick), userInfo: nil, repeats: true), forMode: .common)
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if !on { releaseAll() }
        logLine(on ? "resumed" : "paused")
        NSSound(named: on ? "Pop" : "Bottle")?.play()
        updateLight()
        onStateChange?()
    }

    func toggleMicMute() {
        let muted = out.toggleMicMute()
        logLine("mac mic muted=\(muted)")
        NSSound(named: muted ? "Bottle" : "Pop")?.play()
        onStateChange?()
    }

    // MARK: Controller

    @objc private func didConnect(_ note: Notification) {
        (note.object as? GCController).map(attach)
    }

    @objc private func didDisconnect(_ note: Notification) {
        guard let gone = note.object as? GCController, gone === controller else { return }
        logLine("disconnected: \(controllerName ?? "?")")
        releaseAll()
        controller = nil
        controllerName = nil
        GCController.controllers().first.map(attach)
        onStateChange?()
    }

    private func attach(_ c: GCController) {
        guard controller !== c, let gamepad = c.extendedGamepad else { return }
        controller = c
        controllerName = c.vendorName ?? "Game controller"
        logLine("connected: \(controllerName!)")

        // Ask macOS not to take screenshots on Create/Options. PS is left to macOS
        // (System Settings → Game Controllers → Controller Shortcuts: Spotlight).
        for button in [gamepad.buttonOptions, gamepad.buttonMenu] {
            button?.preferredSystemGestureState = .disabled
        }
        updateLight()
        onStateChange?()
    }

    // MARK: Buttons (raw HID, compared report to report)

    private func report(_ new: PadState) {
        let old = pad
        pad = new
        lastReport = CACurrentMediaTime()
        touches(new.touches.0, new.touches.1)
        for button in Button.allCases where new.pressed.contains(button) != old.pressed.contains(button) {
            press(button, new.pressed.contains(button))
        }
    }

    /// Unplugged or out of Bluetooth range: let go of everything, and start the next
    /// connection from a clean slate.
    private func controllerRemoved() {
        logLine("HID controller removed")
        releaseAll()
        pad = PadState()
        previousTouches = nil
        stickButtons = []
        stickComboFired = false
    }

    private func press(_ button: Button, _ down: Bool) {
        // While paused only L3/R3 (the resume combo) and the mic release get through.
        guard enabled || [.l3, .r3, .mic].contains(button) else { return }
        switch button {
        case .cross: leftButton("cross", down)
        case .touchpad: touchpadPress(down)
        case .l3: stickButton("L3", down)
        case .r3: stickButton("R3", down)
        case .circle: if down { out.tap(Key.leftBracket, flags: .maskCommand) }
        case .triangle: key(Key.return, down)
        case .square: key(Key.delete, down, repeats: true)
        case .create: if down { out.tap(Key.l, flags: .maskCommand) }
        case .options: appSwitcher(down)
        case .up: key(Key.up, down, repeats: true)
        case .down: key(Key.down, down, repeats: true)
        case .left: arrowOrPick(Key.left, down)
        case .right: arrowOrPick(Key.right, down)
        case .l1: tabOrPick(next: false, down)
        case .r1: tabOrPick(next: true, down)
        case .mic: micButton(down)
        }
    }

    private func updateLight() {
        controller?.light?.color = !enabled ? GCColor(red: 0.15, green: 0.15, blue: 0.15)
            : commanding ? GCColor(red: 0.6, green: 0.1, blue: 1)
            : talking != nil ? GCColor(red: 1, green: 0.1, blue: 0.05)
            : GCColor(red: 0, green: 0.35, blue: 1)
    }

    // MARK: Sticks (polled at 120 Hz)

    @objc private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(now - lastTick, 0.05)
        lastTick = now
        // Reports stream at 250 Hz; a stick reading older than that is stale (controller gone
        // or asleep), and acting on it would leave the pointer drifting.
        guard enabled, now - lastReport < 0.5 else { return }

        let gain = (1 - 0.75 * pad.l2) * (1 + 1.5 * pad.r2)

        let (mx, my) = shaped(pad.leftStick, deadzone: 0.12)
        if mx != 0 || my != 0 {
            out.moveBy(dx: mx * 1600 * speed * gain * dt, dy: -my * 1600 * speed * gain * dt)
        }
        let (sx, sy) = shaped(pad.rightStick, deadzone: 0.15)
        if sx != 0 || sy != 0 {
            out.scroll(dx: -sx * 2000 * gain * dt, dy: sy * 2000 * gain * dt)
        }
    }

    /// Radial dead zone plus a squared response curve, so small tilts give fine control.
    private func shaped(_ stick: (x: Double, y: Double), deadzone: Double) -> (Double, Double) {
        let (x, y) = stick
        let magnitude = min(1, (x * x + y * y).squareRoot())
        guard magnitude > deadzone else { return (0, 0) }
        let curved = pow((magnitude - deadzone) / (1 - deadzone), 2)
        return (x / magnitude * curved, y / magnitude * curved)
    }

    // MARK: Touchpad and mic

    private func touches(_ first: Touch, _ second: Touch) {
        defer { previousTouches = (first, second) }
        guard enabled, let (before1, before2) = previousTouches else { return }
        let tracked = [(first, before1), (second, before2)].filter { $0.0.active && $0.1.active && $0.0.id == $0.1.id }
        let fingers = [first, second].filter(\.active).count

        if tracked.count == 2 {
            // Two fingers scroll, following the Mac's natural-scrolling setting.
            let natural = UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
            let k = natural ? 1.2 : -1.2
            let dx = Double(first.x - before1.x + second.x - before2.x) / 2
            let dy = Double(first.y - before1.y + second.y - before2.y) / 2
            out.scroll(dx: dx * k, dy: dy * k)
        } else if tracked.count == 1, fingers == 1 {
            let (now, before) = tracked[0]
            let dx = Double(now.x - before.x), dy = Double(now.y - before.y)
            let gain = 0.35 * (1 + min((dx * dx + dy * dy).squareRoot() / 12, 2.5)) * speed
            out.moveBy(dx: dx * gain, dy: dy * gain)
        }
    }

    private func touchpadPress(_ down: Bool) {
        if down {
            let fingers = [previousTouches?.0, previousTouches?.1].filter { $0?.active == true }.count
            let button: CGMouseButton = fingers >= 2 ? .right : .left
            touchpadClick = button
            if button == .left { leftButton("touchpad", true) } else { out.mouse(.right, down: true) }
        } else if let button = touchpadClick {
            touchpadClick = nil
            if button == .left { leftButton("touchpad", false) } else { out.mouse(.right, down: false) }
        }
    }

    /// Holds the push-to-talk key (by default FluidVoice's dictation hotkey) while the mic button
    /// is held; the dictation app types on release. With L2 or R2 held as well, holds FluidVoice's
    /// Command Mode hotkey instead.
    private func micButton(_ down: Bool) {
        guard enabled || !down else { return }
        if down, talking == nil {
            let wantsCommand = pad.l2 > 0.5 || pad.r2 > 0.5
            let command = wantsCommand && micMode == .fluidVoice ? Hotkey.fluidVoiceCommand() : nil
            guard let hotkey = command ?? micMode.hotkey(command: false) else { return }
            out.press(hotkey, down: true)
            talking = hotkey
            commanding = command != nil
            logLine("talk: holding \(micMode.rawValue) \(commanding ? "command" : "dictation") hotkey \(hotkey.keyCode)")
        } else if !down, let hotkey = talking {
            out.press(hotkey, down: false)
            talking = nil
            commanding = false
        }
        updateLight()
        onStateChange?()
    }

    // MARK: App switcher

    /// Options works like holding ⌘ and pressing Tab: a tap jumps to the last app;
    /// while it's held, D-pad left/right or L1/R1 move through the switcher; releasing switches.
    private func appSwitcher(_ down: Bool) {
        if down {
            switcherOpen = true
            out.press(.leftCommand, down: true)
            out.tap(Key.tab, flags: .maskCommand)
        } else if switcherOpen {
            switcherOpen = false
            out.press(.leftCommand, down: false)
        }
    }

    private func pick(next: Bool) {
        out.tap(Key.tab, flags: next ? .maskCommand : [.maskCommand, .maskShift])
    }

    private func arrowOrPick(_ code: CGKeyCode, _ down: Bool) {
        if down, switcherOpen {
            pick(next: code == Key.right)
        } else if down || heldKeys.contains(code) {
            // An arrow held before Options was pressed still gets its key-up (and its repeat stops).
            key(code, down, repeats: true)
        }
    }

    private func tabOrPick(next: Bool, _ down: Bool) {
        guard down else { return }
        if switcherOpen {
            pick(next: next)
        } else {
            out.tap(Key.tab, flags: next ? .maskControl : [.maskControl, .maskShift])
        }
    }

    // MARK: Buttons and keys

    /// L3 (Esc) and R3 (middle-click) act on release, so pressing both together
    /// can pause/resume PadMouse without also sending either.
    private func stickButton(_ name: String, _ down: Bool) {
        if down {
            stickButtons.insert(name)
            if stickButtons.count == 2 {
                stickComboFired = true
                setEnabled(!enabled)
            }
            return
        }
        stickButtons.remove(name)
        if !stickComboFired, enabled {
            if name == "L3" {
                out.tap(Key.escape)
            } else {
                out.mouse(.center, down: true)
                out.mouse(.center, down: false)
            }
        }
        if stickButtons.isEmpty { stickComboFired = false }
    }

    /// ✕ and the touchpad both drive the left button; only the first press and last release count.
    private func leftButton(_ source: String, _ down: Bool) {
        let wasDown = !leftHolders.isEmpty
        if down { leftHolders.insert(source) } else { leftHolders.remove(source) }
        if wasDown != !leftHolders.isEmpty { out.mouse(.left, down: down) }
    }

    private func key(_ code: CGKeyCode, _ down: Bool, repeats: Bool = false) {
        repeatTimers.removeValue(forKey: code)?.invalidate()
        if down { heldKeys.insert(code) } else { heldKeys.remove(code) }
        out.key(code, down: down)
        guard down, repeats else { return }
        let timer = Timer(fireAt: Date().addingTimeInterval(0.4), interval: 0.05, target: self, selector: #selector(repeatKey(_:)), userInfo: code, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        repeatTimers[code] = timer
    }

    @objc private func repeatKey(_ timer: Timer) {
        if let code = timer.userInfo as? CGKeyCode { out.key(code, down: true, autorepeat: true) }
    }

    private func releaseAll() {
        repeatTimers.values.forEach { $0.invalidate() }
        repeatTimers = [:]
        heldKeys.forEach { out.key($0, down: false) }
        heldKeys = []
        leftHolders = []
        touchpadClick = nil
        out.releaseButtons()
        if switcherOpen { appSwitcher(false) }
        if talking != nil { micButton(false) }
    }

    // MARK: Self-test

    /// `open PadMouse.app --args --selftest move|switch|talk|combo|mute|hotkeys|flags` exercises the outputs
    /// without touching the controller; results go to the log.
    func selfTest(_ name: String) async {
        logLine("selftest \(name): accessibility=\(AXIsProcessTrusted()) controller=\(controllerName ?? "none")")
        let frontmost = { NSWorkspace.shared.frontmostApplication?.localizedName ?? "?" }
        switch name {
        case "move":
            let before = out.location
            for _ in 0..<20 {
                out.moveBy(dx: 5, dy: 0)
                try? await Task.sleep(for: .milliseconds(10))
            }
            logLine("selftest move: \(before) -> \(out.location)")
        case "switch":
            let before = frontmost()
            appSwitcher(true)
            try? await Task.sleep(for: .milliseconds(150))
            appSwitcher(false)
            try? await Task.sleep(for: .milliseconds(600))
            logLine("selftest switch: \(before) -> \(frontmost())")
        case "talk":
            micButton(true)
            try? await Task.sleep(for: .seconds(4))
            logLine("selftest talk: mic in use while holding=\(Output.micInUse)")
            micButton(false)
        case "combo":
            for _ in 0..<2 {
                stickButton("L3", true)
                stickButton("R3", true)
                stickButton("R3", false)
                stickButton("L3", false)
                logLine("selftest combo: enabled=\(enabled)")
                try? await Task.sleep(for: .milliseconds(500))
            }
        case "hotkeys":
            // Which keys the mic button would hold in each mode, without pressing them.
            let code = { (key: Hotkey?) in key.map { "\($0.keyCode)" } ?? "none" }
            logLine("selftest hotkeys: current=\(micMode.rawValue) fluidVoiceInstalled=\(Hotkey.fluidVoiceInstalled)")
            for mode in MicMode.allCases {
                logLine("selftest hotkeys: \(mode.rawValue) dictation=\(code(mode.hotkey(command: false))) command=\(code(mode == .fluidVoice ? Hotkey.fluidVoiceCommand() : nil))")
            }
        case "flags":
            // ⌃⇧F16, then ⇧F16 while ⌘ is held as in the app switcher (F16 is unbound):
            // macOS's modifier state must come back to exactly what PadMouse still holds.
            let held = { () -> String in
                let f = CGEventSource.flagsState(.hidSystemState)
                let names: [(String, CGEventFlags)] = [("⌘", .maskCommand), ("⌃", .maskControl), ("⇧", .maskShift), ("⌥", .maskAlternate)]
                return names.filter { f.contains($0.1) }.map(\.0).joined()
            }
            out.tap(106, flags: [.maskControl, .maskShift])
            try? await Task.sleep(for: .milliseconds(80))
            logLine("selftest flags: after ⌃⇧ tap held=[\(held())] want=[]")
            out.press(.leftCommand, down: true)
            out.tap(106, flags: [.maskCommand, .maskShift])
            try? await Task.sleep(for: .milliseconds(80))
            logLine("selftest flags: ⌘ down + ⇧ tap held=[\(held())] want=[⌘]")
            out.press(.leftCommand, down: false)
            try? await Task.sleep(for: .milliseconds(80))
            logLine("selftest flags: after ⌘ up held=[\(held())] want=[]")
        case "mute":
            logLine("selftest mute: muted=\(out.toggleMicMute())")
            try? await Task.sleep(for: .seconds(1))
            logLine("selftest mute: muted=\(out.toggleMicMute())")
        default:
            logLine("selftest: unknown test \(name)")
        }
    }
}
