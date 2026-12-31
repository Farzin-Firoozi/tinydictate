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

    /// "fa" for a Persian layout, otherwise "en". Main thread only.
    static func layoutLanguage() -> String {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else { return "en" }
        let codes = Unmanaged<CFArray>.fromOpaque(p).takeUnretainedValue() as? [String] ?? []
        return codes.first?.hasPrefix("fa") == true ? "fa" : "en"
    }
}

/// Watches the keyboard. It can swallow Esc, so the app underneath never sees it.
final class KeyListener {
    var onKey: (Bool) -> Void = { _ in }
    var onEscape: () -> Void = {}
    var onOtherKey: () -> Void = {}
    var active = false // true while dictating
    private let rightOption: Int64 = 61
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
            return false
        }
        if e.getIntegerValueField(.eventSourceUserData) == Keyboard.marker { return false }
        let code = e.getIntegerValueField(.keyboardEventKeycode)
        switch type {
        case .flagsChanged where code == rightOption:
            let down = e.flags.rawValue & 0x40 != 0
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
