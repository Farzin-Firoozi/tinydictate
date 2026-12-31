import AVFoundation
import Foundation

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A loaded language pack. Live sessions keep it alive, so it can be dropped from the cache at any time.
final class Model {
    let pointer: OpaquePointer
    init(_ pointer: OpaquePointer) { self.pointer = pointer }
    deinit { tinyasr_free(pointer) }
}

/// Wraps the TinyASR C library. Call it from one queue only.
final class Engine {
    private let dir: URL // the small files every language needs
    private var loaded: [(file: String, model: Model)] = [] // most recent last
    private var lid: OpaquePointer?

    init(sharedDir: URL) { dir = sharedDir }

    private func model(_ lang: String) throws -> Model {
        guard let pack = ModelStore.installedPack(for: lang) else {
            throw AppError("\(Languages.name(lang)) is not downloaded yet.")
        }
        if let i = loaded.firstIndex(where: { $0.file == pack.file }) {
            let hit = loaded.remove(at: i)
            loaded.append(hit)
            return hit.model
        }
        var err = [CChar](repeating: 0, count: 512)
        guard let m = tinyasr_load_file(ModelStore.url(pack).path,
                                        dir.appendingPathComponent("silero_vad.onnx").path, &err, err.count)
        else { throw AppError("Could not load the model: \(String(cString: err))") }
        tinyasr_set_threads(m, 4)
        // Paragraph splitting is optional: transcription still works without it.
        _ = tinyasr_set_para_file(m, dir.appendingPathComponent("tinypar.tpar").path, &err, err.count)
        // Each pack takes about 120 MB of memory, so keep only two.
        if loaded.count > 1 { loaded.removeFirst() }
        loaded.append((pack.file, Model(m)))
        return loaded.last!.model
    }

    func preload(_ lang: String) throws { _ = try model(lang) }
    func unload(_ file: String) { loaded.removeAll { $0.file == file } }

    private func detector() throws -> OpaquePointer {
        if let lid { return lid }
        let bin = [UInt8](try Data(contentsOf: dir.appendingPathComponent("tinylid.bin")))
        let vad = [UInt8](try Data(contentsOf: dir.appendingPathComponent("silero_vad.onnx")))
        guard let l = tinylid_load(bin, bin.count) else { throw AppError("Could not load language detection") }
        guard tinylid_set_vad(l, vad, vad.count) == 0 else {
            tinylid_free(l); throw AppError("Could not load voice detection")
        }
        tinylid_set_threads(l, 4)
        lid = l
        return l
    }

    /// nil when there is no speech.
    private func detect(_ pcm: [Float]) throws -> String? {
        let installed = ModelStore.installedLanguages()
        guard !installed.isEmpty else { throw AppError("Download a language first.") }
        var out = [CChar](repeating: 0, count: 32)
        let r = tinylid_detect(try detector(), pcm, pcm.count, installed.joined(separator: ","), &out, out.count, nil)
        if r < 0 { throw AppError("Language detection failed") }
        return r == 1 ? String(cString: out) : nil
    }

    func live(lang: String) throws -> LiveSession { try LiveSession(model: try model(lang), lang: lang) }

    /// Reads audio or video in chunks, so long files do not fill memory.
    func transcribe(file: URL, lang: String) throws -> String {
        let asset = AVURLAsset(url: file)
        guard let track = asset.tracks(withMediaType: .audio).first else {
            throw AppError("No readable audio in \(file.lastPathComponent). macOS may not support this format; convert it to MP4 first.")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? AppError("Could not read the file") }
        return try run(lang: lang) {
            guard let sample = output.copyNextSampleBuffer() else {
                if reader.status == .failed { throw reader.error ?? AppError("Could not read the file") }
                return nil
            }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { return [] }
            var pcm = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            let status = pcm.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            guard status == noErr else { throw AppError("Could not read the audio") }
            return pcm
        }
    }

    private func run(lang: String, next: () throws -> [Float]?) throws -> String {
        var lang = lang
        var head: [Float] = []
        if lang == "auto" {
            // One minute is enough to tell which language is spoken.
            while head.count < 60 * 16000, let chunk = try next() { head += chunk }
            guard let found = try detect(head) else { return "" }
            lang = found
        }
        var err = [CChar](repeating: 0, count: 512)
        let model = try self.model(lang)
        guard let f = tinyasr_file_new(model.pointer, lang, 0, &err, err.count)
        else { throw AppError(String(cString: err)) }
        defer { tinyasr_file_free(f); withExtendedLifetime(model) {} }
        var text = ""
        func drain() throws {
            while let json = tinyasr_file_next(f) {
                let words = try JSONSerialization.jsonObject(with: Data(String(cString: json).utf8)) as? [[String: Any]] ?? []
                for w in words {
                    guard let t = w["text"] as? String else { continue }
                    let join = w["join"] as? Bool ?? false
                    if !join, !text.isEmpty, !text.hasSuffix("\n") { text += " " }
                    text += t
                }
            }
        }
        if !head.isEmpty { tinyasr_file_push(f, head, head.count); try drain() }
        while let chunk = try next() {
            if chunk.isEmpty { continue }
            tinyasr_file_push(f, chunk, chunk.count)
            try drain()
        }
        tinyasr_file_finish(f)
        try drain()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Live recognition. Use it on the same queue as its Engine.
final class LiveSession {
    struct Update {
        var confirmed = ""      // final words: safe to type
        var guess: String?      // words that may still change; nil when unchanged
    }
    private let session: OpaquePointer
    private let model: Model // must outlive the session

    fileprivate init(model: Model, lang: String) throws {
        var err = [CChar](repeating: 0, count: 512)
        guard let s = tinyasr_session_new(model.pointer, lang, nil, 0, 0, &err, err.count)
        else { throw AppError(String(cString: err)) }
        session = s
        self.model = model
    }
    deinit { tinyasr_session_free(session) }

    func push(_ pcm: [Float]) -> Update { parse(tinyasr_session_push(session, pcm, pcm.count)) }

    func finish() -> Update {
        var u = parse(tinyasr_session_finish(session))
        // The model ends an unfinished sentence with "..."; nobody dictated that.
        while u.confirmed.hasSuffix(".."), let last = u.confirmed.last, last == "." { u.confirmed.removeLast() }
        if u.confirmed.hasSuffix("…") { u.confirmed.removeLast() }
        return u
    }

    private func parse(_ json: UnsafePointer<CChar>?) -> Update {
        var u = Update()
        guard let json, let events = try? JSONSerialization.jsonObject(with: Data(String(cString: json).utf8)) as? [[String: Any]]
        else { return u }
        for e in events {
            switch e["type"] as? String {
            case "commit":
                let t = Self.join(e["words"])
                u.confirmed += (u.confirmed.isEmpty || t.isEmpty ? "" : " ") + t
                u.guess = ""
            case "partial":
                u.guess = [Self.join(e["open"]), Self.join(e["tail"])].filter { !$0.isEmpty }.joined(separator: " ")
            default: break // "replace" would rewrite text that is already typed
            }
        }
        return u
    }

    /// One line only: a line break could send a chat message.
    private static func join(_ words: Any?) -> String {
        var text = ""
        for w in words as? [[String: Any]] ?? [] {
            guard let t = w["text"] as? String else { continue }
            if !(w["join"] as? Bool ?? false), !text.isEmpty { text += " " }
            text += t
        }
        return text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
}
