/// Decoding of `NX_SYSDEFINED` media key events, as plain integer arithmetic so it is testable
/// without an event tap.
enum MediaKeyDecoding {
    /// `NX_SYSDEFINED`, the CGEventType raw value carrying media keys.
    static let systemDefinedEventType: UInt32 = 14
    /// `NX_SUBTYPE_AUX_CONTROL_BUTTONS`: media / special keys.
    static let auxControlButtonsSubtype: Int16 = 8

    /// `NX_KEYTYPE_*` codes.
    enum KeyCode {
        static let soundUp = 0
        static let soundDown = 1
        static let mute = 7
    }

    struct Press: Equatable {
        var keyCode: Int
        var isDown: Bool
        var isRepeat: Bool
    }

    /// Decodes `NSEvent.subtype` / `NSEvent.data1`. Returns nil for other subtypes and for states
    /// that are neither key down (0x0A) nor key up (0x0B).
    static func press(subtype: Int16, data1: Int) -> Press? {
        guard subtype == auxControlButtonsSubtype else { return nil }
        let keyCode = (data1 & 0xFFFF_0000) >> 16
        let flags = data1 & 0xFFFF
        let isDown: Bool
        switch (flags & 0xFF00) >> 8 {
        case 0x0A: isDown = true
        case 0x0B: isDown = false
        default: return nil
        }
        return Press(keyCode: keyCode, isDown: isDown, isRepeat: flags & 0x1 != 0)
    }

    static func volumeKey(forKeyCode keyCode: Int) -> VolumeKey? {
        switch keyCode {
        case KeyCode.soundUp: .up
        case KeyCode.soundDown: .down
        case KeyCode.mute: .mute
        default: nil
        }
    }
}

/// The modifier keys that matter for volume keys, independent of AppKit/CoreGraphics types.
struct VolumeKeyModifiers: OptionSet, Hashable {
    let rawValue: UInt8

    static let shift = Self(rawValue: 1 << 0)
    static let control = Self(rawValue: 1 << 1)
    static let option = Self(rawValue: 1 << 2)
    static let command = Self(rawValue: 1 << 3)

    /// From `CGEventFlags` raw bits (same values as `NSEvent.ModifierFlags`).
    init(eventFlags: UInt64) {
        var result: Self = []
        if eventFlags & 0x0002_0000 != 0 { result.insert(.shift) }    // maskShift
        if eventFlags & 0x0004_0000 != 0 { result.insert(.control) }  // maskControl
        if eventFlags & 0x0008_0000 != 0 { result.insert(.option) }   // maskAlternate
        if eventFlags & 0x0010_0000 != 0 { result.insert(.command) }  // maskCommand
        self = result
    }

    init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    /// Option alone + a volume key opens Sound settings in macOS; that must keep working.
    var isSystemShortcut: Bool { self == .option }

    /// Option+Shift: macOS's quarter step.
    var isFineStep: Bool { contains([.option, .shift]) }
}
