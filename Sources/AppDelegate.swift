import AppKit
import ServiceManagement

/// Menu-bar shell: icon, menu, Accessibility permission and login item.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let mapper = Mapper()
    private var statusItem: NSStatusItem!
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        logLine("launched, accessibility=\(AXIsProcessTrusted())")
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        mapper.onStateChange = { [weak self] in self?.refreshIcon() }
        mapper.start()

        // Start at login by default; the menu can turn it off.
        if !UserDefaults.standard.bool(forKey: "didRegisterLoginItem") {
            UserDefaults.standard.set(true, forKey: "didRegisterLoginItem")
            do { try SMAppService.mainApp.register() } catch { logLine("login item: \(error)") }
        }

        // Posting mouse and keyboard events needs Accessibility access, which only the user can grant.
        if !AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) {
            let timer = Timer(timeInterval: 1, target: self, selector: #selector(checkPermission), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            permissionTimer = timer
        }
        refreshIcon()

        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest"), i + 1 < args.count {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                await mapper.selfTest(args[i + 1])
            }
        }
    }

    @objc private func checkPermission() {
        guard AXIsProcessTrusted() else { return }
        permissionTimer?.invalidate()
        permissionTimer = nil
        logLine("accessibility granted")
        refreshIcon()
    }

    private func refreshIcon() {
        let symbol = !AXIsProcessTrusted() ? "exclamationmark.triangle"
            : mapper.talking != nil ? "waveform"
            : mapper.micMuted ? "mic.slash.fill"
            : mapper.controllerName == nil ? "gamecontroller"
            : mapper.enabled ? "gamecontroller.fill" : "pause.circle"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "PadMouse")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(label(mapper.controllerName.map { "\($0) connected" } ?? "No controller connected"))
        if !AXIsProcessTrusted() {
            menu.addItem(item("Allow Accessibility Access…", #selector(openAccessibilitySettings)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Control the Mac (L3 + R3)", #selector(toggleEnabled), on: mapper.enabled))
        let speed = NSMenuItem(title: "Pointer Speed", action: nil, keyEquivalent: "")
        speed.submenu = NSMenu()
        for (index, option) in Mapper.speeds.enumerated() {
            let choice = item(option.name, #selector(chooseSpeed(_:)), on: mapper.speed == option.value)
            choice.tag = index
            speed.submenu?.addItem(choice)
        }
        menu.addItem(speed)
        let mic = NSMenuItem(title: "Mic Button", action: nil, keyEquivalent: "")
        mic.submenu = NSMenu()
        for (index, mode) in MicMode.allCases.enumerated() {
            let choice = item(mode.title, #selector(chooseMicMode(_:)), on: mapper.micMode == mode)
            choice.tag = index
            if mode == .fluidVoice, !Hotkey.fluidVoiceInstalled { choice.title += " — not installed" }
            mic.submenu?.addItem(choice)
        }
        menu.addItem(mic)
        menu.addItem(item("Mute Mac Microphone", #selector(toggleMute), on: mapper.micMuted))
        menu.addItem(item("Open at Login", #selector(toggleLoginItem), on: SMAppService.mainApp.status == .enabled))
        menu.addItem(.separator())
        Mapper.cheatSheet.forEach { menu.addItem(label($0)) }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit PadMouse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func label(_ title: String) -> NSMenuItem {
        NSMenuItem(title: title, action: nil, keyEquivalent: "")
    }

    private func item(_ title: String, _ action: Selector, on: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        return item
    }

    @objc private func toggleEnabled() { mapper.setEnabled(!mapper.enabled) }
    @objc private func toggleMute() { mapper.toggleMicMute() }
    @objc private func chooseSpeed(_ sender: NSMenuItem) { mapper.speed = Mapper.speeds[sender.tag].value }
    @objc private func chooseMicMode(_ sender: NSMenuItem) { mapper.micMode = MicMode.allCases[sender.tag] }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            logLine("login item: \(error)")
        }
    }

    @objc private func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

/// Appends to ~/Library/Logs/PadMouse.log (visible in Console.app).
func logLine(_ message: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/PadMouse.log")
    let line = Data("\(Date().formatted(.iso8601)) \(message)\n".utf8)
    if let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile()
        handle.write(line)
        try? handle.close()
    } else {
        try? line.write(to: url)
    }
}
