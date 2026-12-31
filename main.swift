import AppKit
import AVFoundation
import ServiceManagement
import UniformTypeIdentifiers

let engine = Engine(modelDir: Bundle.main.resourceURL!.appendingPathComponent("models"))

// Terminal use: TinyDictate --file video.mp4 [en|fa|auto]
if let i = CommandLine.arguments.firstIndex(of: "--file"), CommandLine.arguments.count > i + 1 {
    let args = CommandLine.arguments
    do {
        print(try engine.transcribe(file: URL(fileURLWithPath: args[i + 1]), lang: args.count > i + 2 ? args[i + 2] : "auto"))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

// Test: feed a file as if spoken live, printing what would be typed and when.
if let i = CommandLine.arguments.firstIndex(of: "--simulate"), CommandLine.arguments.count > i + 2 {
    do {
        let session = try engine.live(lang: CommandLine.arguments[i + 2])
        var fed = 0
        func report(_ u: LiveSession.Update) {
            let t = String(format: "%6.2fs", Double(fed) / 16000)
            if !u.confirmed.isEmpty { print(t, "TYPE ", u.confirmed) }
            if let g = u.guess, !g.isEmpty { print(t, "guess", g) }
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[i + 1])) // 16 kHz mono WAV
        while file.framePosition < file.length {
            let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1600)!
            try file.read(into: b, frameCount: 1600)
            fed += Int(b.frameLength)
            report(session.push(Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))))
        }
        report(session.finish())
        exit(0)
    } catch { print(error.localizedDescription); exit(1) }
}

/// One press of the key.
final class Dictation {
    let pid: pid_t
    var listening = true
    var cancelled = false
    var session: LiveSession? // only touched on the recognition queue
    var finished = false      // same
    var source: Caret.Source?
    init(pid: pid_t) { self.pid = pid }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let queue = DispatchQueue(label: "tinyasr", qos: .userInitiated)
    private let recorder = Recorder()
    private var item: NSStatusItem!
    private let keys = KeyListener()
    private let bubble = Bubble()
    private let caretQueue = DispatchQueue(label: "caret", qos: .userInitiated)
    private var current: Dictation?
    private var recording: Bool { current?.listening ?? false }
    private var jobs = 0
    private var lastText = ""
    private var lang: String {
        get { UserDefaults.standard.string(forKey: "language") ?? "auto" }
        set { UserDefaults.standard.set(newValue, forKey: "language") }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        updateIcon()
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        waitForAccessibility()
        preload()
    }

    /// The key listener can only start once Accessibility access has been granted.
    private func waitForAccessibility() {
        guard AXIsProcessTrusted(), keys.start() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.waitForAccessibility() }
            return
        }
        keys.onKey = { [weak self] down in
            guard let self else { return }
            if down { if self.current == nil { self.begin() } } else { self.finish() }
        }
        keys.onEscape = { [weak self] in self?.cancel("escape") }
        keys.onOtherKey = { [weak self] in self?.cancel("other key") }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, let d = self.current,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier != d.pid else { return }
            self.log("app switched")
            self.finish() // the remaining words go to the menu, not into the other app
        }
        log("ready")
        updateIcon()
    }

    // MARK: Dictation

    private func begin() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            show(AppError("Allow microphone access in System Settings → Privacy & Security → Microphone."))
            return
        }
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let lang = self.lang == "auto" ? Keyboard.layoutLanguage() : self.lang
        let d = Dictation(pid: front.processIdentifier)
        let audio = queue
        do {
            try recorder.start { [weak self] pcm in
                let level = CGFloat((pcm.reduce(0) { $0 + $1 * $1 } / Float(max(pcm.count, 1))).squareRoot()) * 8
                DispatchQueue.main.async { if self?.current === d { self?.bubble.addLevel(level) } }
                audio.async {
                    if d.cancelled || d.finished { return }
                    do {
                        if d.session == nil { d.session = try engine.live(lang: lang) }
                        let u = d.session!.push(pcm)
                        DispatchQueue.main.async { self?.apply(u, to: d) }
                    } catch { DispatchQueue.main.async { self?.fail(error, d) } }
                }
            }
        } catch { recorder.stop(); show(error); return }
        current = d
        keys.active = true
        lastText = ""
        bubble.reset()
        updateIcon()
        log("start app=\(front.bundleIdentifier ?? "?") lang=\(lang)")
        caretQueue.async { Caret.prepare(pid: d.pid) }
        follow(d)
    }

    /// Keeps the bubble beside the cursor while text is being typed.
    private func follow(_ d: Dictation) {
        caretQueue.async {
            let (rect, source) = Caret.locate(pid: d.pid)
            DispatchQueue.main.async {
                guard self.current === d else { return }
                if d.source != source { d.source = source; self.log("bubble at \(source.rawValue)") }
                self.bubble.show(at: rect, source: source)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { if self.current === d { self.follow(d) } }
            }
        }
    }

    private func apply(_ u: LiveSession.Update, to d: Dictation) {
        guard current === d, !d.cancelled else { return }
        if let g = u.guess { bubble.model.guess = g }
        guard !u.confirmed.isEmpty else { return }
        lastText += (lastText.isEmpty ? "" : " ") + u.confirmed
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == d.pid else {
            log("not typed: another app is in front")
            return
        }
        Keyboard.type(u.confirmed + " ")
        log("typed \(u.confirmed.count) characters, key held=\(d.listening)")
    }

    private func finish() {
        guard let d = current, d.listening else { return }
        d.listening = false
        recorder.stop()
        bubble.model.finishing = true
        updateIcon()
        queue.async {
            let u = d.cancelled ? nil : d.session?.finish()
            d.session = nil
            d.finished = true
            DispatchQueue.main.async {
                if let u { self.apply(u, to: d) }
                self.end(d)
            }
        }
    }

    private func cancel(_ why: String) {
        guard let d = current else { return }
        log("cancelled: \(why)")
        d.cancelled = true
        if d.listening { d.listening = false; recorder.stop() }
        queue.async { d.session = nil }
        end(d)
    }

    private func fail(_ error: Error, _ d: Dictation) {
        guard current === d else { return }
        cancel("error")
        show(error)
    }

    private func end(_ d: Dictation) {
        guard current === d else { return }
        current = nil
        keys.active = false
        bubble.hide()
        updateIcon()
        log("end")
    }

    /// Diagnostics for the test version. Never contains dictated words.
    private func log(_ line: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/TinyDictate.log")
        let data = Data("\(ISO8601DateFormatter().string(from: Date())) \(line)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: url) }
    }

    private func work(_ job: @escaping () throws -> String, done: @escaping (String) -> Void) {
        jobs += 1; updateIcon()
        queue.async {
            let result = Result { try job() }
            DispatchQueue.main.async {
                self.jobs -= 1; self.updateIcon()
                switch result {
                case .success(let text): done(text)
                case .failure(let error): self.show(error)
                }
            }
        }
    }

    private func preload() {
        let lang = self.lang
        work({ try engine.preload(lang); return "" }) { _ in }
    }

    private func updateIcon() {
        let name = recording ? "mic.fill" : jobs > 0 ? "ellipsis.circle" : AXIsProcessTrusted() ? "mic" : "mic.slash"
        item.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "TinyDictate")
        item.button?.contentTintColor = recording ? .systemRed : nil
    }

    private func show(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "TinyDictate"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, on: Bool = false, value: String? = nil) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self; i.state = on ? .on : .off; i.representedObject = value
            menu.addItem(i)
        }
        if AXIsProcessTrusted() { add("Hold Right Option (⌥) to dictate", nil) }
        else { add("Allow Accessibility access…", #selector(openAccessibility)) }
        menu.addItem(.separator())
        for (code, name) in [("auto", "Follow Keyboard Layout"), ("en", "English"), ("fa", "Persian")] {
            add(name, #selector(setLanguage(_:)), on: lang == code, value: code)
        }
        menu.addItem(.separator())
        add("Transcribe Audio or Video…", #selector(transcribeFiles))
        if !lastText.isEmpty { add("Copy Last Dictation", #selector(copyLast)) }
        menu.addItem(.separator())
        add("Open at Login", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        add("Quit TinyDictate", #selector(quit))
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func setLanguage(_ i: NSMenuItem) {
        if let code = i.representedObject as? String { lang = code; preload() }
    }
    @objc private func copyLast() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastText, forType: .string)
    }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { show(error) }
    }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func transcribeFiles() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audiovisualContent]
        guard panel.runModal() == .OK else { return }
        let lang = self.lang
        for url in panel.urls {
            work({
                let text = try engine.transcribe(file: url, lang: lang)
                guard !text.isEmpty else { throw AppError("No speech found in \(url.lastPathComponent).") }
                let base = url.deletingPathExtension()
                var out = base.appendingPathExtension("txt")
                var n = 2
                while FileManager.default.fileExists(atPath: out.path) { // never overwrite
                    out = URL(fileURLWithPath: "\(base.path) \(n).txt"); n += 1
                }
                try text.write(to: out, atomically: true, encoding: .utf8)
                return out.path
            }) { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
