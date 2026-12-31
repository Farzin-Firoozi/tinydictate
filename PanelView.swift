import SwiftUI

/// Everything the popover shows. Main thread only.
final class AppState: ObservableObject {
    enum Status { case ready, listening, working, needsAccess }
    @Published var status = Status.working
    @Published var microphoneAllowed = true
    @Published var accessibilityAllowed = true
    @Published var language = "auto"
    @Published var layoutLanguage = "en"
    @Published var keyName = ""
    @Published var recordingKey = false
    @Published var lastText = ""
    @Published var openAtLogin = false

    var allowMicrophone = {}
    var allowAccessibility = {}
    var setLanguage: (String) -> Void = { _ in }
    var toggleKeyRecording = {}
    var copyLast = {}
    var transcribeFiles = {}
    var setOpenAtLogin: (Bool) -> Void = { _ in }
    var quit = {}
    @Published var tab = SettingsView.Tab.general
    var openSettings = {}
    var openSetup = {}
    var finishSetup = {}
}

struct PanelView: View {
    @ObservedObject var state: AppState
    @ObservedObject var store: ModelStore
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !state.microphoneAllowed {
                access("mic.fill", "Microphone", "Needed to hear you", state.allowMicrophone)
            }
            if !state.accessibilityAllowed {
                access("keyboard", "Accessibility", "Needed to type for you", state.allowAccessibility)
            }
            HotkeyView(state: state)
            if store.languages.isEmpty {
                Button(store.isDownloading ? "Downloading a language…" : "Download a Language…") {
                    state.tab = .languages
                    state.openSettings()
                }.buttonStyle(.borderedProminent)
            } else { LanguagePicker(state: state, store: store) }
            lastDictation
            fileButton
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 320)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Style.badge("waveform", size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text("TinyDictate").font(.headline)
                HStack(spacing: 5) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(action: state.openSettings) { Image(systemName: "gearshape").font(.title3) }
                .buttonStyle(.borderless).help("Settings").accessibilityLabel("Settings")
        }
    }

    private var statusText: String {
        switch state.status {
        case .ready: return "Ready"
        case .listening: return "Listening…"
        case .working: return "Working…"
        case .needsAccess: return "Needs access"
        }
    }
    private var statusColor: Color {
        switch state.status {
        case .ready: return .green
        case .listening: return .red
        case .working: return .blue
        case .needsAccess: return .orange
        }
    }

    private func access(_ icon: String, _ title: String, _ detail: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.orange).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Allow…", action: action)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.13)))
    }

    private var lastDictation: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Last dictation").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !state.lastText.isEmpty {
                        Button {
                            state.copyLast()
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                        } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption) }
                        .buttonStyle(.borderless)
                    }
                }
                Text(state.lastText.isEmpty ? "Your words will appear here." : state.lastText)
                    .font(.callout).lineLimit(4)
                    .foregroundStyle(state.lastText.isEmpty ? .tertiary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, isRightToLeft(state.lastText) ? .rightToLeft : .leftToRight)
            }
        }
    }

    private func isRightToLeft(_ text: String) -> Bool {
        text.unicodeScalars.first { $0.properties.isAlphabetic }.map { (0x590...0x8FF).contains($0.value) } ?? false
    }

    private var fileButton: some View {
        Button(action: state.transcribeFiles) {
            Label("Transcribe Audio or Video…", systemImage: "film").frame(maxWidth: .infinity)
        }
        .controlSize(.large)
    }

    private var footer: some View {
        HStack {
            Toggle("Open at login", isOn: Binding(get: { state.openAtLogin }, set: { state.setOpenAtLogin($0) }))
                .toggleStyle(.checkbox)
            Spacer()
            Button("Quit", action: state.quit).buttonStyle(.borderless)
        }
        .font(.callout)
    }
}
