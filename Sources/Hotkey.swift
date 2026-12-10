import AppKit
import CoreGraphics

/// What the controller's mic button does: hold a push-to-talk key for a dictation app.
enum MicMode: String, CaseIterable {
    case fluidVoice, rightOption, fn, off

    var title: String {
        switch self {
        case .fluidVoice: "FluidVoice (reads its shortcut)"
        case .rightOption: "Hold Right Option"
        case .fn: "Hold Fn / 🌐"
        case .off: "Off"
        }
    }

    /// The key the mic button holds, or nil when it does nothing. `command` asks for
    /// FluidVoice's Command Mode key (L2 or R2 held), which only FluidVoice has.
    func hotkey(command: Bool) -> Hotkey? {
        switch self {
        case .fluidVoice: (command ? Hotkey.fluidVoiceCommand() : nil) ?? Hotkey.fluidVoice()
        case .rightOption: .rightOption
        case .fn: .modifier(63)
        case .off: nil
        }
    }

    /// Saved choice; until one is made, FluidVoice when it's installed, otherwise off.
    static var current: MicMode {
        get {
            UserDefaults.standard.string(forKey: "micMode").flatMap(MicMode.init(rawValue:))
                ?? (Hotkey.fluidVoiceInstalled ? .fluidVoice : .off)
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "micMode") }
    }
}

/// A key or modifier to hold down. `fluidVoice()` reads FluidVoice's hold-to-talk dictation hotkey
/// from its preferences (com.FluidApp.app) on every press, so changes there apply without a rebuild.
struct Hotkey {
    let keyCode: CGKeyCode
    let flags: CGEventFlags  // while held
    let isModifierOnly: Bool

    static let leftCommand = modifier(55)
    static let rightOption = modifier(61)

    static func modifier(_ keyCode: CGKeyCode) -> Hotkey {
        Hotkey(keyCode: keyCode, flags: modifierFlags(keyCode), isModifierOnly: true)
    }

    static var fluidVoiceInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.FluidApp.app") != nil
    }

    /// FluidVoice's dictation shortcut, or nil when FluidVoice isn't installed. Prefers one other
    /// than 🌐 (fn), which macOS treats specially, though a synthetic 🌐 hold does start FluidVoice dictation.
    static func fluidVoice() -> Hotkey? {
        guard fluidVoiceInstalled else { return nil }
        let prefs = UserDefaults(suiteName: "com.FluidApp.app")
        var shortcuts = decode([Stored].self, prefs?.data(forKey: "PrimaryDictationShortcuts")) ?? []
        if let single = decode(Stored.self, prefs?.data(forKey: "HotkeyShortcutKey")) { shortcuts.append(single) }
        let hotkeys = shortcuts.filter { $0.kind == "keyboard" }.map(hotkey)
        return hotkeys.first { $0.keyCode != 63 } ?? hotkeys.first ?? rightOption
    }

    /// FluidVoice's Command Mode shortcut (spoken commands that act on the Mac), or nil when it's off.
    static func fluidVoiceCommand() -> Hotkey? {
        guard fluidVoiceInstalled else { return nil }
        let prefs = UserDefaults(suiteName: "com.FluidApp.app")
        guard prefs?.object(forKey: "CommandModeShortcutEnabled") as? Bool ?? true,
              let stored = decode(Stored.self, prefs?.data(forKey: "CommandModeHotkeyShortcut")),
              stored.kind == "keyboard" else { return nil }
        return hotkey(stored)
    }

    private static func hotkey(_ stored: Stored) -> Hotkey {
        modifierKeyCodes.contains(stored.keyCode)
            ? modifier(stored.keyCode)
            : Hotkey(keyCode: stored.keyCode, flags: CGEventFlags(rawValue: stored.modifierFlagsRawValue), isModifierOnly: false)
    }

    private struct Stored: Decodable {
        let kind: String
        let keyCode: CGKeyCode
        let modifierFlagsRawValue: UInt64
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data?) -> T? {
        data.flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private static let modifierKeyCodes: Set<CGKeyCode> = [54, 55, 56, 58, 59, 60, 61, 62, 63]

    /// Flags a real press of that modifier carries, including the left/right device bit.
    private static func modifierFlags(_ keyCode: CGKeyCode) -> CGEventFlags {
        let device: [CGKeyCode: (CGEventFlags, UInt64)] = [
            55: (.maskCommand, 0x08), 54: (.maskCommand, 0x10),
            56: (.maskShift, 0x02), 60: (.maskShift, 0x04),
            58: (.maskAlternate, 0x20), 61: (.maskAlternate, 0x40),
            59: (.maskControl, 0x01), 62: (.maskControl, 0x2000),
            63: (.maskSecondaryFn, 0),
        ]
        guard let (flag, bit) = device[keyCode] else { return [] }
        return flag.union(CGEventFlags(rawValue: bit)).union(.maskNonCoalesced)
    }
}
