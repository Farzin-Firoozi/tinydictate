import AppKit
import AVFoundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// Homebrew starts the app through a link, so find the resources from the real location.
let contents = Bundle.main.executableURL!.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
let engine = Engine(sharedDir: contents.appendingPathComponent("Resources/models"))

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

if let code = CLI.run(CommandLine.arguments) { exit(code) }

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private let queue = DispatchQueue(label: "tinyasr", qos: .userInitiated)
    private let recorder = Recorder()
    private var item: NSStatusItem!
    private let keys = KeyListener()
    private let bubble = Bubble()
    private let caretQueue = DispatchQueue(label: "caret", qos: .userInitiated)
    private var current: Dictation?
    private var recording: Bool { current?.listening ?? false }
    private var jobs = 0
    private let state = AppState()
    private let store = ModelStore()
    private let popover = NSPopover()
    private var window: NSWindow?
    private var clickMonitor: Any?
    private var lastText: String {
        get { state.lastText }
        set { state.lastText = newValue }
    }
    private var lang: String {
        get { UserDefaults.standard.string(forKey: "language") ?? "auto" }
        set { UserDefaults.standard.set(newValue, forKey: "language") }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        keys.hotkey = Hotkey.load()
        setUpPanel()
        updateIcon()
        NSApp.mainMenu = makeMainMenu()
        waitForAccessibility()
        preload()
        if !UserDefaults.standard.bool(forKey: "setupDone") { openSetup() }
    }

    /// The key listener can only start once Accessibility access has been granted.
    private func waitForAccessibility() {
        guard AXIsProcessTrusted(), keys.start() else {
            if state.accessibilityAllowed { refresh() }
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
            open(.access)
            return
        }
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        popover.performClose(nil)
        guard let lang = dictationLanguage() else { open(.languages); return }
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
        if d.pid != getpid() { caretQueue.async { Caret.prepare(pid: d.pid) } }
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

    /// The chosen language, or the one matching the keyboard layout. nil when nothing is downloaded.
    private func dictationLanguage() -> String? {
        let installed = ModelStore.installedLanguages()
        return installed.contains(lang) ? lang : Languages.match(Keyboard.layoutLanguage(), in: installed)
    }

    private func preload() {
        guard let lang = dictationLanguage() else { return }
        work({ try engine.preload(lang); return "" }) { _ in }
    }

    private func updateIcon() {
        let name = recording ? "mic.fill" : jobs > 0 ? "ellipsis.circle" : AXIsProcessTrusted() ? "mic" : "mic.slash"
        item.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "TinyDictate")
        item.button?.contentTintColor = recording ? .systemRed : nil
        refresh()
    }

    private func show(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "TinyDictate"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    // MARK: Popover

    private func setUpPanel() {
        store.onChange = { [weak self] in
            guard let self else { return }
            // Free the memory of removed languages.
            self.queue.async { Catalog.packs.filter { !ModelStore.isInstalled($0) }.forEach { engine.unload($0.file) } }
            if self.lang != "auto", !ModelStore.installedLanguages().contains(self.lang) { self.lang = "auto" }
            self.refresh()
            self.preload()
        }
        state.allowMicrophone = { [weak self] in
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self?.refresh() } }
            } else { self?.openSystemSettings("Privacy_Microphone") }
        }
        state.allowAccessibility = { [weak self] in
            // Asking adds the app to the list in System Settings.
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            self?.openSystemSettings("Privacy_Accessibility")
        }
        state.openSettings = { [weak self] in guard let self else { return }; self.open(self.state.tab) }
        state.openSetup = { [weak self] in self?.openSetup() }
        state.finishSetup = { [weak self] in
            UserDefaults.standard.set(true, forKey: "setupDone")
            self?.window?.close()
        }
        state.setLanguage = { [weak self] in self?.lang = $0; self?.refresh(); self?.preload() }
        state.toggleKeyRecording = { [weak self] in
            guard let self else { return }
            self.recordKey(!self.state.recordingKey)
        }
        state.copyLast = { [weak self] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(self?.lastText ?? "", forType: .string)
        }
        state.transcribeFiles = { [weak self] in self?.popover.performClose(nil); self?.transcribeFiles() }
        state.setOpenAtLogin = { [weak self] on in
            do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { self?.show(error) }
            self?.refresh()
        }
        state.quit = { NSApp.terminate(nil) }
        let host = NSHostingController(rootView: PanelView(state: state, store: store))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.delegate = self
    }

    private func refresh() {
        state.microphoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        state.accessibilityAllowed = AXIsProcessTrusted()
        state.language = lang
        state.layoutLanguage = Keyboard.layoutLanguage()
        state.keyName = keys.hotkey.name
        state.openAtLogin = SMAppService.mainApp.status == .enabled
        state.status = recording ? .listening
            : !state.microphoneAllowed || !state.accessibilityAllowed ? .needsAccess
            : jobs > 0 ? .working : .ready
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item.button else { return }
        refresh()
        // The app is not activated, so the text field you were in keeps its focus.
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.popover.performClose(nil)
        }
    }

    func popoverDidClose(_ note: Notification) {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        recordKey(false)
    }

    private func recordKey(_ on: Bool) {
        state.recordingKey = on
        keys.onRecorded = !on ? nil : { [weak self] key in
            guard let self, self.state.recordingKey else { return }
            if let key { self.keys.hotkey = key; key.save() }
            self.recordKey(false)
            self.refresh()
        }
    }

    private func openSystemSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    // MARK: Window

    private func open(_ tab: SettingsView.Tab) {
        state.tab = tab
        showWindow(SettingsView(state: state, store: store), title: "TinyDictate Settings")
    }

    private func openSetup() { showWindow(SetupView(state: state, store: store), title: "Set Up TinyDictate") }

    /// The Dock icon is shown only while a window is open.
    private func showWindow<V: View>(_ view: V, title: String) {
        popover.performClose(nil)
        refresh()
        let w = window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        if w.title != title || !w.isVisible {
            w.contentViewController = NSHostingController(rootView: view)
            w.title = title
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
        }
        window = w
        NSApp.setActivationPolicy(.regular)
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ note: Notification) {
        recordKey(false)
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidBecomeActive(_ note: Notification) { refresh() }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { open(.general) }
        return true
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ entries: [(String, Selector, String)]) {
            let menu = NSMenu(title: title)
            for (name, action, key) in entries { menu.addItem(withTitle: name, action: action, keyEquivalent: key) }
            let i = NSMenuItem()
            i.submenu = menu
            main.addItem(i)
        }
        add("TinyDictate", [("Quit TinyDictate", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit", [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                     ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        add("Window", [("Close", #selector(NSWindow.performClose(_:)), "w")])
        return main
    }

    private func transcribeFiles() {
        guard dictationLanguage() != nil else { open(.languages); return }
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
                return try CLI.save(text, beside: url).path
            }) { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
