import AVFoundation
import Speech

/// Local speech-to-text: whisper.cpp servers keep the models loaded between requests.
/// "multi" is multilingual Whisper (auto language). "uz" is an Uzbek fine-tune; it is used when the language is detected as Uzbek.
/// Falls back to Apple on-device recognition (English/Russian only) when no local model is installed.
final class LocalSTT {
    static let shared = LocalSTT()
    struct Server { let name: String; let port: Int; var model: String; var proc: Process? }
    private var servers: [String: Server] = [:]
    private let lock = NSLock()

    /// Models live in the real Application Support folder even when JIYAN_DATA points tests at a scratch directory (override: JIYAN_MODELS).
    static var modelsDir: URL {
        if let p = ProcessInfo.processInfo.environment["JIYAN_MODELS"] { return URL(fileURLWithPath: p) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Jiyan/models")
    }
    static func path(_ f: String) -> String { modelsDir.appendingPathComponent(f).path }
    static func exists(_ f: String) -> Bool { FileManager.default.fileExists(atPath: path(f)) }

    /// (multilingual model, Uzbek model) file names that are installed
    static var choice: String { ProcessInfo.processInfo.environment["JIYAN_STT"] ?? Settings.shared.d.sttModel }   // auto | both | multi | uz-small | uz-medium
    static func installed() -> (multi: String?, uz: String?) {
        let multi = ["ggml-small-q5_1.bin", "ggml-small.bin"].first(where: exists)
        let uzFiles = choice == "uz-small" ? ["ggml-uz-small-q5_1.bin"] : choice == "uz-medium" ? ["ggml-uz-medium-q5_0.bin"] : ["ggml-uz-small-q5_1.bin", "ggml-uz-medium-q5_0.bin"]   // small first: faster and no worse in the benchmark
        return (choice.hasPrefix("uz-") ? nil : multi, uzFiles.first(where: exists))
    }
    /// Words the recogniser should expect: your wake words, apps you have, and command words.
    static let hints: String = {
        let apps = ((try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []).filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }.prefix(40)
        return (Settings.shared.d.wakeWords.map { $0.capitalized } + ["Jiyan", "Telegram", "Notion", "Safari", "Chrome", "Lichess", "knight", "bishop", "castle"] + apps).joined(separator: ", ")
    }()

    static var available: Bool { installed().multi != nil || installed().uz != nil }

    static var serverBinary: String? {
        let b = Bundle.main.resourceURL?.appendingPathComponent("bin/whisper-server").path
        return [b, "/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"].compactMap { $0 }.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    private func start(_ key: String, port: Int, model: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let s = servers[key], s.proc?.isRunning == true { return true }
        if ping(port) { return true }   // another Jiyan process (or an earlier run) already serves this port
        guard let bin = Self.serverBinary, Self.exists(model) else { return false }
        let p = Process(); p.executableURL = URL(fileURLWithPath: bin)
        var a = ["-m", Self.path(model), "--host", "127.0.0.1", "--port", "\(port)", "-t", "5", "-nt", "-l", "auto", "--prompt", "Jiyan"]
        // Tried Silero VAD inside whisper.cpp (Kelpie uses Silero): on our short commands it cut words and made results worse (Uzbek action accuracy 72% -> 67%), so it is off.
        p.arguments = a
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        servers[key] = Server(name: key, port: port, model: model, proc: p)
        for _ in 0..<160 { Thread.sleep(forTimeInterval: 0.25); if ping(port) { return true } }   // the first start compiles Metal shaders (~16 s)
        return false
    }
    private func ping(_ port: Int) -> Bool {
        var ok = false; let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:\(port)/")!) { _, r, _ in ok = r != nil; sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + 1); return ok
    }
    func warmUp() { DispatchQueue.global().async { let m = Self.installed(); if let f = m.multi { _ = self.start("multi", port: 8178, model: f) }; if let f = m.uz { _ = self.start("uz", port: 8179, model: f) } } }
    func shutdown() { servers.values.forEach { $0.proc?.terminate() } }

    private func infer(_ port: Int, wav: URL, lang: String) -> (text: String, lang: String, prob: Double)? {
        guard let audio = try? Data(contentsOf: wav) else { return nil }
        let b = "jiyan-\(UUID().uuidString)"; var body = Data()
        func field(_ n: String, _ v: String) { body.append("--\(b)\r\nContent-Disposition: form-data; name=\"\(n)\"\r\n\r\n\(v)\r\n".data(using: .utf8)!) }
        field("response_format", "verbose_json"); field("temperature", "0"); field("language", lang)
        if port == 8178 { field("prompt", Self.hints) }   // English hint words only for the multilingual model: they push the Uzbek model towards English spellings
        body.append("--\(b)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(audio); body.append("\r\n--\(b)--\r\n".data(using: .utf8)!)
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/inference")!); req.httpMethod = "POST"; req.httpBody = body; req.timeoutInterval = 40
        req.setValue("multipart/form-data; boundary=\(b)", forHTTPHeaderField: "Content-Type")
        var out: (String, String, Double)?; let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { d, _, _ in
            if let d, let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                out = (((j["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines), ((j["detected_language"] as? String) ?? (j["language"] as? String) ?? "").lowercased(), (j["detected_language_probability"] as? Double) ?? 0)   // the server reports language names ("english"), not codes
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 42); return out
    }

    /// Fast transcription of a short clip with the multilingual model (used for the wake word).
    func quick(_ url: URL) -> String? {
        guard let wav = Self.to16k(url), let multi = ["ggml-small-q5_1.bin", "ggml-small.bin"].first(where: Self.exists) else { return nil }
        defer { try? FileManager.default.removeItem(at: wav) }
        guard start("multi", port: 8178, model: multi) else { return nil }
        return infer(8178, wav: wav, lang: "auto")?.text
    }

    /// wav: any format AVAudioFile can read; it is converted to 16 kHz mono first.
    func transcribe(_ url: URL, completion: @escaping (String?) -> Void) {
        DispatchQueue.global().async {
            guard let wav = Self.to16k(url) else { completion(nil); return }
            defer { try? FileManager.default.removeItem(at: wav) }
            let m = Self.installed()
            var pref = Self.choice.hasPrefix("uz-") ? "uz" : Self.choice
            // auto: run the multilingual and Uzbek models in parallel and keep the right one by detected language.
            if pref == "auto" { pref = (m.multi != nil && m.uz != nil) ? "both" : (m.uz != nil ? "uz" : "multi") }   // both: so English, Russian and Uzbek all work
            var text: String?
            if pref == "both", let multi = m.multi, let uz = m.uz, self.start("multi", port: 8178, model: multi), self.start("uz", port: 8179, model: uz) {
                // run both at once (about the cost of the slower one): the multilingual model says which language it heard
                var rm: (text: String, lang: String, prob: Double)?, ru: (text: String, lang: String, prob: Double)?
                let g = DispatchGroup()
                g.enter(); DispatchQueue.global().async { rm = self.infer(8178, wav: wav, lang: "auto"); g.leave() }
                g.enter(); DispatchQueue.global().async { ru = self.infer(8179, wav: wav, lang: "uz"); g.leave() }
                g.wait()
                let multiWins = ["english", "russian"].contains(rm?.lang ?? "") && (rm?.prob ?? 0) > 0.5
                jlog("stt multi=\(rm?.lang ?? "-") \(Int((rm?.prob ?? 0) * 100))% uz=\(ru?.lang ?? "-") -> \(multiWins ? "multi" : "uz")")
                text = multiWins ? rm?.text : (ru?.text ?? rm?.text)
            } else if pref != "uz", let multi = m.multi, self.start("multi", port: 8178, model: multi) {
                text = self.infer(8178, wav: wav, lang: "auto")?.text
            } else if let uz = m.uz, self.start("uz", port: 8179, model: uz) { text = self.infer(8179, wav: wav, lang: "uz")?.text }
            if let t = text, !t.isEmpty, !Self.isNoise(t) { completion(t) } else { completion(nil) }
        }
    }

    /// Whisper hallucinates on silence; drop the usual junk.
    static func isNoise(_ t: String) -> Bool {
        let l = t.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        return l.isEmpty || ["you", "thank you", "thanks for watching", "bye", "subtitles by the amara.org community"].contains(l) || t.hasPrefix("[") && t.hasSuffix("]") || t.hasPrefix("(") && t.hasSuffix(")")
    }

    static func to16k(_ url: URL) -> URL? {
        guard let f = try? AVAudioFile(forReading: url), let out = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let conv = AVAudioConverter(from: f.processingFormat, to: out) else { return nil }
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("jiyan16-\(UUID().uuidString).wav")
        guard let o = try? AVAudioFile(forWriting: dst, settings: out.settings, commonFormat: .pcmFormatInt16, interleaved: true) else { return nil }
        let inBuf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 16384)!
        // a quarter second of silence before the speech: Whisper clips words that start right at the edge
        if let pad = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: 4000) { pad.frameLength = 4000; memset(pad.int16ChannelData![0], 0, 8000); try? o.write(from: pad) }
        var done = false
        while !done {
            let outBuf = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: 8192)!
            var err: NSError?
            conv.convert(to: outBuf, error: &err) { _, status in
                if (try? f.read(into: inBuf)) != nil, inBuf.frameLength > 0 { status.pointee = .haveData; return inBuf }
                status.pointee = .endOfStream; done = true; return nil
            }
            if err != nil { return nil }
            if outBuf.frameLength > 0 { try? o.write(from: outBuf) }
            if outBuf.frameLength == 0 { break }
        }
        if let pad = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: 4000) { pad.frameLength = 4000; memset(pad.int16ChannelData![0], 0, 8000); try? o.write(from: pad) }
        return dst
    }
}

/// Entry point used by the voice loop: local Whisper if installed, else Apple on-device (English/Russian).
enum Transcriber {
    static func transcribe(_ url: URL, locale: String, completion: @escaping (String?) -> Void) {
        if LocalSTT.available { LocalSTT.shared.transcribe(url, completion: completion) } else { apple(url, locale: locale, completion: completion) }
    }
    static func apple(_ url: URL, locale: String, completion: @escaping (String?) -> Void) {
        SFSpeechRecognizer.requestAuthorization { st in
            guard st == .authorized, let r = SFSpeechRecognizer(locale: Locale(identifier: locale)), r.isAvailable else { completion(nil); return }
            let req = SFSpeechURLRecognitionRequest(url: url); req.shouldReportPartialResults = false
            if r.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
            r.recognitionTask(with: req) { res, err in
                if let res, res.isFinal { completion(res.bestTranscription.formattedString) } else if err != nil { completion(nil) }
            }
        }
    }
}
