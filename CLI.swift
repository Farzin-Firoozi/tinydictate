import Foundation

enum CLI {
    static let help = """
    Usage: tinydictate [--lang CODE] [--save] FILE...

    Turns audio or video files into text, on this Mac.

      --lang CODE   language, such as en or fa (default: detected among your downloaded languages)
      --save        write a .txt next to each file instead of printing
      --languages   list your downloaded languages
      --version     print the version
      --help        print this help

    Download languages in the TinyDictate app.
    """

    /// The exit code, or nil to start the app.
    static func run(_ arguments: [String]) -> Int32? {
        var args = Array(arguments.dropFirst())
        if args.isEmpty {
            // Started as the "tinydictate" command rather than opened as an app.
            guard (arguments[0] as NSString).lastPathComponent == "tinydictate" else { return nil }
            print(help)
            return 0
        }
        var lang = "auto", save = false, files: [String] = []
        while !args.isEmpty {
            let a = args.removeFirst()
            switch a {
            case "--help", "-h": print(help); return 0
            case "--version":
                let plist = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist"))
                print(plist?["CFBundleShortVersionString"] as? String ?? "unknown")
                return 0
            case "--languages":
                ModelStore.installedLanguages().forEach { print("\($0)\t\(Languages.name($0))") }
                return 0
            case "--save": save = true
            case "--lang":
                guard !args.isEmpty else { return fail("--lang needs a language code", 2) }
                lang = args.removeFirst()
            case "--": files += args; args = []
            default:
                if a.hasPrefix("-") { return fail("unknown option \(a). See tinydictate --help", 2) }
                files.append(a)
            }
        }
        guard !files.isEmpty else { return fail("no file given. See tinydictate --help", 2) }
        var code: Int32 = 0
        for path in files {
            let url = URL(fileURLWithPath: path)
            do {
                guard FileManager.default.fileExists(atPath: url.path) else { throw AppError("file not found") }
                let text = try engine.transcribe(file: url, lang: lang)
                guard !text.isEmpty else { throw AppError("no speech found") }
                if save { print(try self.save(text, beside: url).path) }
                else { print(files.count > 1 ? "== \(path)\n\(text)\n" : text) }
            } catch { code = fail("\(path): \(error.localizedDescription)", 1) }
        }
        return code
    }

    /// Never overwrites: adds a number when the name is taken.
    static func save(_ text: String, beside file: URL) throws -> URL {
        let base = file.deletingPathExtension()
        var out = base.appendingPathExtension("txt")
        var n = 2
        while FileManager.default.fileExists(atPath: out.path) {
            out = URL(fileURLWithPath: "\(base.path) \(n).txt")
            n += 1
        }
        try (text + "\n").write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    private static func fail(_ message: String, _ code: Int32) -> Int32 {
        FileHandle.standardError.write(Data("tinydictate: \(message)\n".utf8))
        return code
    }
}
