import CryptoKit
import Foundation

/// Downloads, checks and removes language packs. Use it on the main thread, except for the static functions.
final class ModelStore: NSObject, ObservableObject, URLSessionDownloadDelegate {
    enum State: Equatable { case available, downloading(Double), installing, installed, failed(String) }

    @Published var states: [String: State] = [:]
    var onChange = {}
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)

    static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("TinyDictate/models", isDirectory: true)

    static func url(_ pack: Pack) -> URL { directory.appendingPathComponent(pack.file) }
    static func isInstalled(_ pack: Pack) -> Bool { FileManager.default.fileExists(atPath: url(pack).path) }
    static func installedPack(for lang: String) -> Pack? { Catalog.packs.first { $0.langs.contains(lang) && isInstalled($0) } }
    static func installedLanguages() -> [String] {
        var seen = Set<String>()
        return Catalog.packs.filter(isInstalled).flatMap(\.langs).filter { seen.insert($0).inserted }
    }

    override init() {
        super.init()
        for p in Catalog.packs { states[p.id] = Self.isInstalled(p) ? .installed : .available }
    }

    var languages: [String] {
        var seen = Set<String>()
        return Catalog.packs.filter { states[$0.id] == .installed }.flatMap(\.langs).filter { seen.insert($0).inserted }
    }
    var isDownloading: Bool {
        states.values.contains { if case .downloading = $0 { return true }; return $0 == .installing }
    }

    /// English and the Mac's own languages first, then the rest by name.
    static func sorted(preferred: [String] = Locale.preferredLanguages) -> (suggested: [Pack], others: [Pack]) {
        let wanted = preferred.map(Languages.base) + ["en"]
        func rank(_ p: Pack) -> Int? { wanted.firstIndex { w in p.langs.contains { Languages.base($0) == w } } }
        let suggested = Catalog.packs.filter { rank($0) != nil }.sorted { rank($0)! < rank($1)! }
        let others = Catalog.packs.filter { rank($0) == nil }.sorted { $0.name < $1.name }
        return (suggested, others)
    }

    func download(_ pack: Pack) {
        guard tasks[pack.id] == nil, states[pack.id] != .installing, states[pack.id] != .installed else { return }
        let url = URL(string: "https://raw.githubusercontent.com/dkaraush/tinyasr/\(Catalog.revision)/models/\(pack.file).gz")!
        let task = session.downloadTask(with: url)
        task.taskDescription = pack.id
        tasks[pack.id] = task
        states[pack.id] = .downloading(0)
        task.resume()
    }

    func cancel(_ pack: Pack) {
        tasks.removeValue(forKey: pack.id)?.cancel()
        states[pack.id] = .available
    }

    func remove(_ pack: Pack) {
        do {
            try FileManager.default.removeItem(at: Self.url(pack))
            states[pack.id] = .available
        } catch { states[pack.id] = .failed(error.localizedDescription) }
        onChange()
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten done: Int64, totalBytesExpectedToWrite _: Int64) {
        guard let pack = pack(t) else { return }
        states[pack.id] = .downloading(min(1, Double(done) / Double(pack.bytes)))
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let pack = pack(t) else { return }
        tasks[pack.id] = nil
        let status = (t.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { states[pack.id] = .failed("The server answered \(status). Try again later."); return }
        // The system deletes the download when this method returns, so move it first.
        let gz = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gz")
        do { try FileManager.default.moveItem(at: location, to: gz) }
        catch { states[pack.id] = .failed(error.localizedDescription); return }
        states[pack.id] = .installing
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Self.install(gz, pack) }
            try? FileManager.default.removeItem(at: gz)
            DispatchQueue.main.async {
                switch result {
                case .success: self.states[pack.id] = .installed
                case .failure(let e): self.states[pack.id] = .failed(e.localizedDescription)
                }
                self.onChange()
            }
        }
    }

    func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let pack = pack(t) else { return }
        tasks[pack.id] = nil
        states[pack.id] = .failed(error.localizedDescription)
    }

    /// nil for a cancelled or replaced task.
    private func pack(_ t: URLSessionTask) -> Pack? {
        guard let id = t.taskDescription, tasks[id] === t else { return nil }
        return Catalog.packs.first { $0.id == id }
    }

    static func install(_ gz: URL, _ pack: Pack) throws {
        let hash = SHA256.hash(data: try Data(contentsOf: gz, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard hash == pack.sha256 else { throw AppError("The download was damaged. Please try again.") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let part = directory.appendingPathComponent(pack.file + ".part")
        FileManager.default.createFile(atPath: part.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: part) }
        let out = try FileHandle(forWritingTo: part)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        unzip.arguments = ["-c", gz.path]
        unzip.standardOutput = out
        try unzip.run()
        unzip.waitUntilExit()
        try out.close()
        guard unzip.terminationStatus == 0 else { throw AppError("Could not unpack the download. Is your disk full?") }
        try? FileManager.default.removeItem(at: url(pack))
        try FileManager.default.moveItem(at: part, to: url(pack))
    }
}

enum Languages {
    static func base(_ code: String) -> String {
        String(code.lowercased().split { $0 == "-" || $0 == "_" }.first ?? "")
    }

    static func name(_ code: String) -> String {
        let english = Locale(identifier: "en")
        let name = english.localizedString(forLanguageCode: base(code)) ?? code
        let rest = code.split { $0 == "-" || $0 == "_" }.dropFirst().map(String.init)
        guard !rest.isEmpty else { return name }
        let variant = rest.map { part -> String in
            if part.count == 2 { return english.localizedString(forRegionCode: part) ?? part }
            if part.count == 4, let script = english.localizedString(forScriptCode: part.capitalized) { return script }
            return part
        }
        return "\(name) (\(variant.joined(separator: ", ")))"
    }

    /// The installed language for a keyboard layout; otherwise English, otherwise any installed language.
    static func match(_ layout: String, in installed: [String]) -> String? {
        let aliases = ["nb": "no-Bokmål", "nn": "no-Nynorsk", "ckb": "ku-Sorani", "kmr": "ku-Kurmanji"]
        let code = aliases[layout] ?? layout
        return installed.first { $0.lowercased() == code.lowercased() }
            ?? installed.first { base($0) == base(code) }
            ?? (installed.contains("en") ? "en" : installed.first)
    }
}
