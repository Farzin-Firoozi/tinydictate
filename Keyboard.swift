import AppKit
import Carbon

enum Keyboard {
    /// Marks our own typing, so the key listener ignores it.
    static let marker: Int64 = 0x54444354

    /// Types text without touching the clipboard. Never sends Return.
    static func type(_ text: String) {
        // A private source with no modifiers, so the held shortcut key does not turn letters into shortcuts.
        let source = CGEventSource(stateID: .privateState)
        var chunk: [UniChar] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []
                e.setIntegerValueField(.eventSourceUserData, value: marker)
                e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                e.post(tap: .cgSessionEventTap)
            }
            chunk = []
            usleep(4000)
        }
        for c in text {
            let units = Array((c.isNewline ? " " : String(c)).utf16)
            if chunk.count + units.count > 18 { flush() } // macOS cuts off longer strings
            chunk += units
        }
        flush()
    }

    /// The language of the current keyboard layout, such as "fa". Main thread only.
    static func layoutLanguage() -> String {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else { return "en" }
        return (Unmanaged<CFArray>.fromOpaque(p).takeUnretainedValue() as? [String])?.first ?? "en"
    }

    /// What a key prints on the Latin layout, such as "D". Main thread only.
    static func label(_ code: Int64) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes {
            UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
        }
        let text = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        return status == noErr && !text.isEmpty ? text.uppercased() : nil
    }
}

/// The key to hold: one modifier, a function key, or a combination such as ⌃Space.
struct Hotkey: Equatable {
    var code: Int64
    var modifiers: UInt64 = 0 // for combinations

    static let standard = Hotkey(code: 61)
    static let combining: [(CGEventFlags, String)] = [(.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘")]
    static let mask = combining.reduce(UInt64(0)) { $0 | $1.0.rawValue }

    /// Keys that work alone, with the flag that tells left from right. Shift is left out: it is used in normal typing.
    static let single: [Int64: (name: String, mask: UInt64)] = [
        61: ("⌥ Right Option", 0x40), 58: ("⌥ Left Option", 0x20),
        54: ("⌘ Right Command", 0x10), 55: ("⌘ Left Command", 0x08),
        62: ("⌃ Right Control", 0x2000), 59: ("⌃ Left Control", 0x01), 63: ("fn", 0x800000)]
    static let functionKeys: [Int64: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15"]
    private static let special: [Int64: String] = [
        49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 53: "Esc", 123: "←", 124: "→", 125: "↓", 126: "↑"]

    var isSingleModifier: Bool { Self.single[code] != nil }

    var name: String {
        if let s = Self.single[code] { return s.name }
        let symbols = Self.combining.filter { modifiers & $0.0.rawValue != 0 }.map(\.1).joined()
        return symbols + (Self.functionKeys[code] ?? Self.special[code] ?? Keyboard.label(code) ?? "Key \(code)")
    }

    /// Plain keys and ⌘ shortcuts would get in the way of normal use, so they are refused.
    var isAllowed: Bool {
        isSingleModifier || Self.functionKeys[code] != nil
            || modifiers & (CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue) != 0
    }

    static func load() -> Hotkey {
        let d = UserDefaults.standard
        if let v = d.array(forKey: "hotkey") as? [Int], v.count == 2 {
            let k = Hotkey(code: Int64(v[0]), modifiers: UInt64(v[1]))
            if k.isAllowed { return k }
        }
        return standard
    }
    func save() { UserDefaults.standard.set([Int(code), Int(modifiers)], forKey: "hotkey") }
}

/// Watches the keyboard. It can swallow Esc, so the app underneath never sees it.
final class KeyListener {
    var onKey: (Bool) -> Void = { _ in }
    var onEscape: () -> Void = {}
    var onOtherKey: () -> Void = {}
    var active = false // true while dictating
    var hotkey = Hotkey.standard { didSet { held = false } }
    var onRecorded: ((Hotkey?) -> Void)? { didSet { pending = nil } } // set while choosing a new key; nil means Esc
    private var held = false
    private var pending: Int64?
    private var tap: CFMachPort?
    private var swallowEscapeUp = false

    func start() -> Bool {
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, info in
            let me = Unmanaged<KeyListener>.fromOpaque(info!).takeUnretainedValue()
            return me.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    /// Returns true to swallow the event. Work is deferred: a slow tap would delay all typing on the Mac.
    private func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // The release may have been missed, so stop rather than listen forever.
            held = false
            DispatchQueue.main.async { self.onKey(false) }
            return false
        }
        if e.getIntegerValueField(.eventSourceUserData) == Keyboard.marker { return false }
        let code = e.getIntegerValueField(.keyboardEventKeycode)
        let modifiers = e.flags.rawValue & Hotkey.mask
        if let onRecorded {
            var found: Hotkey?
            if type == .flagsChanged {
                // A modifier alone counts when released, because it may be the start of a combination.
                if let m = Hotkey.single[code], e.flags.rawValue & m.mask != 0 { pending = pending == nil ? code : -1 }
                else if pending == code { found = Hotkey(code: code) }
                if modifiers == 0, e.flags.rawValue & 0x800000 == 0 { pending = nil }
            } else if type == .keyDown {
                pending = -1
                if code == 53, modifiers == 0 { DispatchQueue.main.async { onRecorded(nil) }; return true }
                found = Hotkey(code: code, modifiers: modifiers)
            }
            if let found, found.isAllowed { DispatchQueue.main.async { onRecorded(found) } }
            return type != .flagsChanged
        }
        if !hotkey.isSingleModifier, code == hotkey.code, type != .flagsChanged {
            if type == .keyUp, held {
                held = false
                DispatchQueue.main.async { self.onKey(false) }
                return true
            }
            if type == .keyDown, held { return true } // repeats
            if type == .keyDown, modifiers == hotkey.modifiers, e.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                held = true
                DispatchQueue.main.async { self.onKey(true) }
                return true
            }
        }
        switch type {
        case .flagsChanged where hotkey.isSingleModifier && code == hotkey.code:
            let down = e.flags.rawValue & (Hotkey.single[code]?.mask ?? 0) != 0
            DispatchQueue.main.async { self.onKey(down) }
        case .keyDown where active && code == 53:
            swallowEscapeUp = true
            DispatchQueue.main.async { self.onEscape() }
            return true
        case .keyDown where swallowEscapeUp && code == 53: // Esc still held: repeats
            return true
        case .keyUp where swallowEscapeUp && code == 53:
            swallowEscapeUp = false
            return true
        case .keyDown where active:
            DispatchQueue.main.async { self.onOtherKey() }
        default: break
        }
        return false
    }
}
