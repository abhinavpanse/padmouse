import AppKit
import CoreAudio

enum Key {
    static let `return`: CGKeyCode = 36
    static let tab: CGKeyCode = 48
    static let delete: CGKeyCode = 51
    static let escape: CGKeyCode = 53
    static let l: CGKeyCode = 37
    static let leftBracket: CGKeyCode = 33
    static let left: CGKeyCode = 123
    static let right: CGKeyCode = 124
    static let down: CGKeyCode = 125
    static let up: CGKeyCode = 126
}

/// Posts synthetic mouse, scroll and keyboard events, and drives dictation and mic mute.
@MainActor
final class Output {
    private let source = CGEventSource(stateID: .hidSystemState)
    private var position: CGPoint?
    private var buttonsDown = Set<CGMouseButton>()
    private var lastClick = (time: 0.0, point: CGPoint.zero, button: CGMouseButton.left, count: Int64(0))
    private var scrollRemainder = (x: 0.0, y: 0.0)
    private var heldModifiers: [CGKeyCode: CGEventFlags] = [:]  // modifier keys PadMouse holds down
    private var modifierFlags: CGEventFlags { heldModifiers.values.reduce(.maskNonCoalesced) { $0.union($1) } }
    private var savedInputVolume: [AudioObjectPropertyElement: Float32] = [:]
    private(set) var micMuted = false

    var location: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    // MARK: Mouse

    func moveBy(dx: Double, dy: Double) {
        // Keep sub-point precision between moves unless the real mouse moved the cursor.
        let actual = location
        var from = position ?? actual
        if hypot(actual.x - from.x, actual.y - from.y) > 2 { from = actual }
        let to = clamped(CGPoint(x: from.x + dx, y: from.y + dy), from: from)
        position = to

        let (type, button): (CGEventType, CGMouseButton) =
            buttonsDown.contains(.left) ? (.leftMouseDragged, .left)
            : buttonsDown.contains(.right) ? (.rightMouseDragged, .right)
            : buttonsDown.contains(.center) ? (.otherMouseDragged, .center)
            : (.mouseMoved, .left)
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: to, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64((to.x - from.x).rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64((to.y - from.y).rounded()))
        event.post(tap: .cghidEventTap)
    }

    func mouse(_ button: CGMouseButton, down: Bool) {
        guard down != buttonsDown.contains(button) else { return }
        let point = location
        position = point
        if down {
            buttonsDown.insert(button)
            let now = CACurrentMediaTime()
            let again = button == lastClick.button
                && now - lastClick.time < NSEvent.doubleClickInterval
                && hypot(point.x - lastClick.point.x, point.y - lastClick.point.y) < 6
            lastClick = (now, point, button, again ? lastClick.count + 1 : 1)
        } else {
            buttonsDown.remove(button)
        }
        let type: CGEventType = switch button {
        case .left: down ? .leftMouseDown : .leftMouseUp
        case .right: down ? .rightMouseDown : .rightMouseUp
        default: down ? .otherMouseDown : .otherMouseUp
        }
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: lastClick.count)
        event?.post(tap: .cghidEventTap)
    }

    func releaseButtons() {
        for button in Array(buttonsDown) { mouse(button, down: false) }
    }

    func scroll(dx: Double, dy: Double) {
        scrollRemainder.x += dx
        scrollRemainder.y += dy
        let x = scrollRemainder.x.rounded(.towardZero), y = scrollRemainder.y.rounded(.towardZero)
        guard x != 0 || y != 0 else { return }
        scrollRemainder.x -= x
        scrollRemainder.y -= y
        CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0)?
            .post(tap: .cghidEventTap)
    }

    /// Stays on the display the pointer is on when the target is off every screen.
    private func clamped(_ point: CGPoint, from: CGPoint) -> CGPoint {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let screens = ids.prefix(Int(count)).map(CGDisplayBounds)
        if screens.contains(where: { $0.contains(point) }) { return point }
        guard let screen = screens.first(where: { $0.contains(from) }) ?? screens.first else { return from }
        return CGPoint(x: min(max(point.x, screen.minX), screen.maxX - 1), y: min(max(point.y, screen.minY), screen.maxY - 1))
    }

    // MARK: Keyboard

    /// Key events carry exactly the modifiers PadMouse holds, never a leftover from macOS's state.
    func key(_ code: CGKeyCode, down: Bool, autorepeat: Bool = false) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        event.flags = modifierFlags
        if autorepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        event.post(tap: .cghidEventTap)
    }

    /// Taps a key with modifiers, pressing and releasing each modifier the way a keyboard does.
    /// A key event that only carries the flag leaves macOS believing the modifier is still down:
    /// after ⌃Tab (L1/R1) every click became a ⌃-click, i.e. a right-click (seen 2026-11-04).
    func tap(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let wrap = Self.modifierKeys.filter { flags.contains($0.flag) && !modifierFlags.contains($0.flag) }.map(\.hotkey)
        wrap.forEach { press($0, down: true) }
        key(code, down: true)
        key(code, down: false)
        wrap.reversed().forEach { press($0, down: false) }
    }

    private static let modifierKeys: [(flag: CGEventFlags, hotkey: Hotkey)] = [
        (.maskCommand, .leftCommand), (.maskControl, .modifier(59)),
        (.maskShift, .modifier(56)), (.maskAlternate, .modifier(58)),
    ]

    /// Presses or releases a hotkey. Modifier-only hotkeys (Right Option, Command…) are sent
    /// as flagsChanged events carrying every modifier still held, the way a real keyboard sends them.
    func press(_ hotkey: Hotkey, down: Bool) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: hotkey.keyCode, keyDown: down) else { return }
        if hotkey.isModifierOnly {
            heldModifiers[hotkey.keyCode] = down ? hotkey.flags : nil
            event.type = .flagsChanged
            event.flags = modifierFlags
        } else {
            event.flags = hotkey.flags
        }
        event.post(tap: .cghidEventTap)
    }

    // MARK: Microphone

    /// Mutes the default input device (or zeroes its volume if it has no mute control). Returns the new state.
    @discardableResult
    func toggleMicMute() -> Bool {
        guard let device = Self.defaultInputDevice() else { return micMuted }
        var mute = Self.inputAddress(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain)
        if Self.isSettable(device, &mute) {
            var value: UInt32 = micMuted ? 0 : 1
            if AudioObjectSetPropertyData(device, &mute, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr {
                micMuted.toggle()
            }
            return micMuted
        }
        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            var volume = Self.inputAddress(kAudioDevicePropertyVolumeScalar, element)
            guard Self.isSettable(device, &volume) else { continue }
            var level: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if micMuted {
                level = savedInputVolume[element] ?? 0.75
            } else {
                AudioObjectGetPropertyData(device, &volume, 0, nil, &size, &level)
                savedInputVolume[element] = level
                level = 0
            }
            AudioObjectSetPropertyData(device, &volume, 0, nil, size, &level)
        }
        micMuted.toggle()
        if !micMuted { savedInputVolume = [:] }
        return micMuted
    }

    /// True while any process is recording from any microphone.
    static var micInUse: Bool {
        var devices = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &devices, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devices, 0, nil, &size, &ids)
        return ids.contains { device in
            var running = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var value: UInt32 = 0
            var valueSize = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(device, &running, 0, nil, &valueSize, &value) == noErr && value != 0
        }
    }

    private static func defaultInputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    private static func inputAddress(_ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeInput, mElement: element)
    }

    private static func isSettable(_ device: AudioDeviceID, _ address: inout AudioObjectPropertyAddress) -> Bool {
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &address)
            && AudioObjectIsPropertySettable(device, &address, &settable) == noErr
            && settable.boolValue
    }
}
