import SwiftUI

enum Style {
    static let accent = LinearGradient(colors: [Color(red: 0.16, green: 0.62, blue: 0.95), Color(red: 0.36, green: 0.36, blue: 0.93)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
    static func badge(_ icon: String, size: CGFloat) -> some View {
        Image(systemName: icon).font(.system(size: size * 0.47, weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous).fill(accent))
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

// MARK: Languages

struct LanguagesView: View {
    @ObservedObject var store: ModelStore
    @State private var search = ""

    var body: some View {
        let (suggested, others) = ModelStore.sorted()
        VStack(spacing: 10) {
            TextField("Search languages", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    section("Suggested", suggested)
                    section("All languages", others)
                    if (suggested + others).filter(matches).isEmpty {
                        Text("No language found.").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 30)
                    }
                }
            }
        }
    }

    private func matches(_ p: Pack) -> Bool { search.isEmpty || p.name.localizedCaseInsensitiveContains(search) }

    @ViewBuilder private func section(_ title: String, _ packs: [Pack]) -> some View {
        let shown = packs.filter(matches)
        if !shown.isEmpty {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.top, 4)
            ForEach(shown) { PackRow(pack: $0, store: store) }
        }
    }
}

struct PackRow: View {
    let pack: Pack
    @ObservedObject var store: ModelStore

    var body: some View {
        Card {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pack.name).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    if case .failed(let why) = state {
                        Text(why).font(.caption).foregroundStyle(.red)
                    } else {
                        Text("\(Int((Double(pack.bytes) / 1e6).rounded())) MB").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                control
            }
        }
    }

    private var state: ModelStore.State { store.states[pack.id] ?? .available }

    @ViewBuilder private var control: some View {
        switch state {
        case .available: Button("Download") { store.download(pack) }
        case .failed: Button("Try Again") { store.download(pack) }
        case .downloading(let p):
            ProgressView(value: p).frame(width: 80)
            Text("\(Int(p * 100))%").font(.caption.monospacedDigit()).frame(width: 34, alignment: .trailing)
            Button { store.cancel(pack) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless).help("Cancel").accessibilityLabel("Cancel download")
        case .installing:
            ProgressView().controlSize(.small)
            Text("Installing…").font(.caption).foregroundStyle(.secondary)
        case .installed:
            Label("Ready", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
            Button { store.remove(pack) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).help("Remove").accessibilityLabel("Remove \(pack.name)")
        }
    }
}

// MARK: Access and key

struct AccessView: View {
    @ObservedObject var state: AppState
    var body: some View {
        VStack(spacing: 10) {
            row("mic.fill", "Microphone", "Hears you only while you hold the key.", state.microphoneAllowed, state.allowMicrophone)
            row("keyboard", "Accessibility", "Notices your key and types the text into other apps.", state.accessibilityAllowed, state.allowAccessibility)
            if !state.accessibilityAllowed {
                Text("For Accessibility, turn on TinyDictate in the System Settings list. This page updates by itself.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func row(_ icon: String, _ title: String, _ detail: String, _ allowed: Bool, _ action: @escaping () -> Void) -> some View {
        Card {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title3).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout.weight(.medium))
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if allowed { Label("Allowed", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green) }
                else { Button("Allow…", action: action) }
            }
        }
    }
}

struct HotkeyView: View {
    @ObservedObject var state: AppState
    var body: some View {
        Card {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(state.recordingKey ? "Press the new key" : "Hold to dictate").font(.caption).foregroundStyle(.secondary)
                    Text(state.recordingKey ? "Right ⌥, F5, ⌃Space…" : state.keyName)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: .controlBackgroundColor))
                            .shadow(color: .black.opacity(0.25), radius: 0.5, y: 1))
                }
                Spacer()
                Button(state.recordingKey ? "Cancel" : "Change", action: state.toggleKeyRecording)
                    .disabled(!state.accessibilityAllowed)
            }
        }
    }
}

struct LanguagePicker: View {
    @ObservedObject var state: AppState
    @ObservedObject var store: ModelStore
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("Language", selection: Binding(get: { state.language }, set: { state.setLanguage($0) })) {
                Text("Follow keyboard layout").tag("auto")
                Divider()
                ForEach(store.languages, id: \.self) { Text(Languages.name($0)).tag($0) }
            }
            if state.language == "auto", let now = Languages.match(state.layoutLanguage, in: store.languages) {
                Text("Now: \(Languages.name(now))").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: First setup

struct SetupView: View {
    @ObservedObject var state: AppState
    @ObservedObject var store: ModelStore
    @State var step = 0
    @State private var sample = ""
    @FocusState private var typing: Bool
    private let last = 4

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 18) { page }
                .padding(.horizontal, 44).padding(.top, 34)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider()
            HStack {
                Button("Back") { go(step - 1) }.opacity(step == 0 ? 0 : 1).disabled(step == 0)
                Spacer()
                HStack(spacing: 6) {
                    ForEach(0...last, id: \.self) { i in
                        Circle().fill(i == step ? Color.accentColor : Color.primary.opacity(0.2)).frame(width: 7, height: 7)
                    }
                }.accessibilityLabel("Step \(step + 1) of \(last + 1)")
                Spacer()
                Button(nextTitle) { step == last ? state.finishSetup() : go(step + 1) }
                    .keyboardShortcut(step == last ? nil : .defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(step == 1 && store.languages.isEmpty && !store.isDownloading)
            }
            .padding(16)
        }
        .frame(width: 560, height: 540)
    }

    private func go(_ to: Int) {
        if state.recordingKey { state.toggleKeyRecording() }
        step = to
    }

    private var nextTitle: String {
        switch step {
        case 0: return "Get Started"
        case 2 where !(state.microphoneAllowed && state.accessibilityAllowed): return "Skip for Now"
        case last: return "Finish"
        default: return "Continue"
        }
    }

    @ViewBuilder private var page: some View {
        switch step {
        case 0:
            Style.badge("waveform", size: 84).padding(.top, 40)
            title("Welcome to TinyDictate", "Hold a key, speak, and your words are typed wherever your cursor is.")
            Label("Speech is recognised on your Mac. Your voice is never uploaded.", systemImage: "lock.fill")
                .font(.callout).foregroundStyle(.secondary)
        case 1:
            title("Choose your languages", "Download at least one. After that, it works offline.")
            LanguagesView(store: store).padding(.bottom, 12)
        case 2:
            title("Allow access", "macOS needs your permission for two things.")
            AccessView(state: state)
        case 3:
            title("Pick your key", "You hold it while you speak and release it when you're done.")
            HotkeyView(state: state)
            Text(state.accessibilityAllowed
                 ? "Use Option, Command, Control or fn alone, a function key, or a combination with ⌃ or ⌥."
                 : "Allow Accessibility in the previous step to change the key.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        default:
            title("Try it", tryHint)
            TextEditor(text: $sample).font(.title3).focused($typing).padding(8)
                .scrollContentBackground(.hidden)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.15)))
                .frame(height: 170)
                .onAppear { typing = true }
            LanguagePicker(state: state, store: store)
        }
    }

    private var tryHint: String {
        if store.languages.isEmpty { return store.isDownloading ? "Your language is still downloading. One moment…" : "Go back and download a language first." }
        if !state.microphoneAllowed || !state.accessibilityAllowed { return "Go back and allow access first." }
        return "Hold \(state.keyName), say a sentence, then release."
    }

    private func title(_ text: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Text(text).font(.title.bold())
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Settings

struct SettingsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case general = "General", languages = "Languages", access = "Access"
        var id: String { rawValue }
        var icon: String { self == .general ? "gearshape" : self == .languages ? "globe" : "lock.shield" }
    }
    @ObservedObject var state: AppState
    @ObservedObject var store: ModelStore

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) { Style.badge("waveform", size: 28); Text("TinyDictate").font(.headline) }
                    .padding(.bottom, 12)
                ForEach(Tab.allCases) { tab in
                    Button { state.tab = tab } label: {
                        Label(tab.rawValue, systemImage: tab.icon)
                            .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 7).fill(state.tab == tab ? Color.primary.opacity(0.1) : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(state.tab == tab ? .isSelected : [])
                }
                Spacer()
            }
            .padding(14).frame(width: 170).background(Color.primary.opacity(0.04))
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                Text(state.tab.rawValue).font(.title2.bold())
                switch state.tab {
                case .general:
                    HotkeyView(state: state)
                    Card { LanguagePicker(state: state, store: store) }
                    Card {
                        Toggle("Open at login", isOn: Binding(get: { state.openAtLogin }, set: { state.setOpenAtLogin($0) }))
                    }
                    Button("Run Setup Again…", action: state.openSetup)
                case .languages: LanguagesView(store: store)
                case .access: AccessView(state: state)
                }
            }
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 660, height: 480)
    }
}
