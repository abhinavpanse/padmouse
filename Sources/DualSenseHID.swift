import Foundation
import IOKit.hid

struct Touch {
    var active = false
    var id: UInt8 = 0
    var x = 0  // 0–1919
    var y = 0  // 0–1079
}

enum Button: CaseIterable {
    // Options first, so a press of Options and L1/R1 in the same report opens the switcher before picking.
    case options, cross, circle, square, triangle, l1, r1, create, l3, r3, touchpad, mic, up, down, left, right
}

/// The whole controller as one HID report describes it. Every report carries every button,
/// so comparing two reports can never miss a release.
struct PadState {
    var pressed = Set<Button>()
    var leftStick = (x: 0.0, y: 0.0)   // -1…1, y up
    var rightStick = (x: 0.0, y: 0.0)
    var l2 = 0.0, r2 = 0.0             // 0…1
    var touches = (Touch(), Touch())
}

/// Reads the DualSense's raw HID reports. All input comes from here, not from GameController:
/// GameController re-routes controller events every time Chrome or Claude (both GameController
/// clients) gain or lose the foreground, and a release lost there would leave a key held down.
@MainActor
final class DualSenseHID {
    var onReport: ((PadState) -> Void)?
    var onRemoved: (() -> Void)?
    private var manager: IOHIDManager?

    func start() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(manager, [
            [kIOHIDVendorIDKey: 0x054C, kIOHIDProductIDKey: 0x0CE6],  // DualSense
            [kIOHIDVendorIDKey: 0x054C, kIOHIDProductIDKey: 0x0DF2],  // DualSense Edge
        ] as CFArray)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { _, _, _, device in
            // Reading the calibration feature report switches a Bluetooth DualSense from its
            // short "simple" report to the full 0x31 report (the Linux driver does the same).
            var report = [UInt8](repeating: 0, count: 64)
            report[0] = 0x05
            var length = report.count
            IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 0x05, &report, &length)
        }, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, _ in
            let hid = Unmanaged<DualSenseHID>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { hid.onRemoved?() }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerRegisterInputReportCallback(manager, { context, _, _, _, _, report, length in
            guard let state = DualSenseHID.decode(report, length) else { return }
            let hid = Unmanaged<DualSenseHID>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { hid.onReport?(state) }
        }, Unmanaged.passUnretained(self).toOpaque())
        // Common modes so input keeps flowing while the menu-bar menu is open.
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if result != kIOReturnSuccess { logLine("HID open failed: \(result)") }
        self.manager = manager
    }

    nonisolated static func decode(_ r: UnsafePointer<UInt8>, _ length: Int) -> PadState? {
        // USB sends report 0x01 (64 bytes); Bluetooth sends 0x31 with one extra header byte.
        // Offsets follow the Linux hid-playstation driver.
        let base: Int
        switch (r[0], length) {
        case (0x01, 64...): base = 1
        case (0x31, 78...): base = 2
        default: return nil
        }
        let b0 = r[base + 7], b1 = r[base + 8], b2 = r[base + 9]
        var pressed = Set<Button>()
        let bits: [(UInt8, UInt8, Button)] = [
            (b0, 0x20, .cross), (b0, 0x40, .circle), (b0, 0x10, .square), (b0, 0x80, .triangle),
            (b1, 0x01, .l1), (b1, 0x02, .r1), (b1, 0x10, .create), (b1, 0x20, .options),
            (b1, 0x40, .l3), (b1, 0x80, .r3), (b2, 0x02, .touchpad), (b2, 0x04, .mic),
        ]
        for (byte, mask, button) in bits where byte & mask != 0 { pressed.insert(button) }
        // D-pad is a hat switch: 0 = up, clockwise to 7 = up-left, 8 = released.
        switch b0 & 0x0F {
        case 0: pressed.insert(.up)
        case 1: pressed.formUnion([.up, .right])
        case 2: pressed.insert(.right)
        case 3: pressed.formUnion([.down, .right])
        case 4: pressed.insert(.down)
        case 5: pressed.formUnion([.down, .left])
        case 6: pressed.insert(.left)
        case 7: pressed.formUnion([.up, .left])
        default: break
        }
        let axis = { (i: Int) in max(-1, min(1, (Double(r[base + i]) - 128) / 127)) }
        return PadState(
            pressed: pressed,
            leftStick: (axis(0), -axis(1)),
            rightStick: (axis(2), -axis(3)),
            l2: Double(r[base + 4]) / 255, r2: Double(r[base + 5]) / 255,
            touches: (touch(r, base + 32), touch(r, base + 36)))
    }

    private nonisolated static func touch(_ r: UnsafePointer<UInt8>, _ offset: Int) -> Touch {
        Touch(active: r[offset] & 0x80 == 0,
              id: r[offset] & 0x7F,
              x: Int(r[offset + 1]) | Int(r[offset + 2] & 0x0F) << 8,
              y: Int(r[offset + 2] >> 4) | Int(r[offset + 3]) << 4)
    }
}
