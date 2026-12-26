import AppKit
import AVFoundation
import Speech
import UserNotifications

/// First-run setup: permission status/requests and model downloads with progress.
enum Setup {
    private static var cache: [String: Any] = [:]
    private static var notifStatus = "unknown"

    struct Model { let id: String; let label: String; let file: String; let url: String?; let sizeMB: Int; var dir: URL = LocalSTT.modelsDir }
    static let release = "https://github.com/DamirXolnazarov/jiyan/releases/download/v0.1.0/"
    static let voiceBase = "https://huggingface.co/rhasspy/piper-voices/resolve/main/"
    static let models: [Model] = [
        Model(id: "stt-multi", label: "Speech recognition (English, Russian, Uzbek)", file: "ggml-small-q5_1.bin", url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin", sizeMB: 190),
        // The Uzbek fine-tune is converted with scripts/convert_uz_model.sh and must be hosted by the project (see docs/BLOCKED.md).
        Model(id: "stt-uz", label: "Uzbek speech model", file: "ggml-uz-small-q5_1.bin", url: ProcessInfo.processInfo.environment["JIYAN_UZ_MODEL_URL"] ?? release + "ggml-uz-small-q5_1.bin", sizeMB: 190),
        Model(id: "tts-en", label: "English voice", file: "en.onnx", url: voiceBase + "en/en_US/joe/medium/en_US-joe-medium.onnx", sizeMB: 63, dir: LocalTTS.dir.appendingPathComponent("voices")),
        Model(id: "tts-en-cfg", label: "English voice settings", file: "en.onnx.json", url: voiceBase + "en/en_US/joe/medium/en_US-joe-medium.onnx.json", sizeMB: 1, dir: LocalTTS.dir.appendingPathComponent("voices")),
        Model(id: "tts-ru", label: "Russian voice", file: "ru.onnx", url: voiceBase + "ru/ru_RU/denis/medium/ru_RU-denis-medium.onnx", sizeMB: 63, dir: LocalTTS.dir.appendingPathComponent("voices")),
        Model(id: "tts-ru-cfg", label: "Russian voice settings", file: "ru.onnx.json", url: voiceBase + "ru/ru_RU/denis/medium/ru_RU-denis-medium.onnx.json", sizeMB: 1, dir: LocalTTS.dir.appendingPathComponent("voices")),
    ]

    static func status() -> [String: Any] {
        refreshAsync()
        var s = cache
        s["mic"] = { switch AVCaptureDevice.authorizationStatus(for: .audio) { case .authorized: return "granted"; case .notDetermined: return "ask"; default: return "denied" } }()
        s["speech"] = SFSpeechRecognizer.authorizationStatus() == .authorized
        s["accessibility"] = AXIsProcessTrusted()
        s["screen"] = CGPreflightScreenCaptureAccess()
        s["notifications"] = notifStatus
        s["sttMulti"] = LocalSTT.installed().multi != nil
        s["sttUz"] = LocalSTT.installed().uz != nil
        s["ttsEn"] = LocalTTS.voiceFile(.en) != nil && LocalTTS.binary != nil
        s["ttsRu"] = LocalTTS.voiceFile(.ru) != nil && LocalTTS.binary != nil
        s["ttsUz"] = LocalTTS.voiceFile(.uz) != nil && LocalTTS.binary != nil
        s["ramGB"] = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
        var size = 0; sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var chip = [CChar](repeating: 0, count: max(1, size)); sysctlbyname("machdep.cpu.brand_string", &chip, &size, nil, 0)
        s["chip"] = String(cString: chip)
        return s
    }
    private static var refreshing = false
    private static func refreshAsync() {
        guard !refreshing else { return }; refreshing = true
        DispatchQueue.global().async {
            let running = OllamaBackend.call("/api/tags", nil, timeout: 1) != nil
            let has = running && OllamaBackend.hasModel(Settings.shared.d.localModel)
            DispatchQueue.main.async { cache["ollama"] = running; cache["llm"] = has; refreshing = false }
        }
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().getNotificationSettings { st in
                notifStatus = st.authorizationStatus == .authorized ? "granted" : st.authorizationStatus == .notDetermined ? "ask" : "denied"
            }
        }
    }

    static func handle(_ action: String, host: UIHost) {
        switch action {
        case "perm:mic": AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { host.pushData() } }
        case "perm:speech": SFSpeechRecognizer.requestAuthorization { _ in DispatchQueue.main.async { host.pushData() } }
        case "perm:accessibility": _ = Capabilities.trusted; openPane("Privacy_Accessibility")
        case "perm:screen": CGRequestScreenCaptureAccess(); openPane("Privacy_ScreenCapture")
        case "perm:notifications": UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in DispatchQueue.main.async { host.pushData() } }
        case "perm:automation": openPane("Privacy_Automation")
        case "refresh": host.pushData()
        case "perm:accessibility:open": openPane("Privacy_Accessibility")
        case "perm:screen:open": openPane("Privacy_ScreenCapture")
        case "perm:mic:open": openPane("Privacy_Microphone")
        case "perm:notifications:open": NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
        case "perm:reset:accessibility": Proc.run("/usr/bin/tccutil", ["reset", "Accessibility", Bundle.main.bundleIdentifier ?? "uz.jiyan.app"]); _ = Capabilities.trusted; openPane("Privacy_Accessibility")
        case "perm:reset:screen": Proc.run("/usr/bin/tccutil", ["reset", "ScreenCapture", Bundle.main.bundleIdentifier ?? "uz.jiyan.app"]); CGRequestScreenCaptureAccess(); openPane("Privacy_ScreenCapture")
        case "perm:reset:mic": Proc.run("/usr/bin/tccutil", ["reset", "Microphone", Bundle.main.bundleIdentifier ?? "uz.jiyan.app"]); AVCaptureDevice.requestAccess(for: .audio) { _ in }
        case "download:stt": for m in models where m.id.hasPrefix("stt") || m.id.hasPrefix("tts") { download(m, host: host) }
        case "download:llm": pullLLM(host: host)
        default: break
        }
    }
    static func openPane(_ p: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(p)")!) }

    // MARK: downloads with progress

    private static var tasks: [Int: (Model, UIHost)] = [:]
    private static let session = URLSession(configuration: .default, delegate: Delegate.shared, delegateQueue: nil)
    private final class Delegate: NSObject, URLSessionDownloadDelegate {
        static let shared = Delegate()
        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
            guard let (m, host) = Setup.tasks[t.taskIdentifier], e > 0 else { return }
            host.json("jiyan.setupProgress", ["id": m.id, "label": m.label, "pct": Int(Double(w) / Double(e) * 100)])
        }
        func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
            guard let (m, host) = Setup.tasks[t.taskIdentifier] else { return }
            try? FileManager.default.createDirectory(at: m.dir, withIntermediateDirectories: true)
            let dst = m.dir.appendingPathComponent(m.file)
            try? FileManager.default.removeItem(at: dst); try? FileManager.default.moveItem(at: loc, to: dst)
            Setup.tasks[t.taskIdentifier] = nil
            host.json("jiyan.setupProgress", ["id": m.id, "label": m.label, "pct": 100, "done": true]); host.pushData(); LocalSTT.shared.warmUp()
        }
        func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError e: Error?) {
            if e != nil, let (m, host) = Setup.tasks[t.taskIdentifier] { host.json("jiyan.setupProgress", ["id": m.id, "label": m.label, "error": "Download failed. Check your internet and try again."]) }
        }
    }
    static func download(_ m: Model, host: UIHost) {
        guard !FileManager.default.fileExists(atPath: m.dir.appendingPathComponent(m.file).path) else { return }
        guard let u = m.url, let url = URL(string: u) else { host.json("jiyan.setupProgress", ["id": m.id, "label": m.label, "error": "This model isn't published yet."]); return }
        let t = session.downloadTask(with: url); tasks[t.taskIdentifier] = (m, host); t.resume()
    }

    /// `ollama pull` over its HTTP API, streaming progress.
    static func pullLLM(host: UIHost) {
        let model = Settings.shared.d.localModel
        DispatchQueue.global().async {
            guard OllamaBackend.ensureRunning() else { host.json("jiyan.setupProgress", ["id": "llm", "label": "Local brain", "error": "I couldn't start the local model engine."]); return }
            var req = URLRequest(url: URL(string: OllamaBackend.base + "/api/pull")!); req.httpMethod = "POST"; req.timeoutInterval = 3600
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["name": model, "stream": true])
            let sem = DispatchSemaphore(value: 0)
            let d = PullDelegate { pct, done in host.json("jiyan.setupProgress", ["id": "llm", "label": "Local brain (\(model))", "pct": pct, "done": done]); if done { host.pushData() } }
            URLSession(configuration: .default, delegate: d, delegateQueue: nil).dataTask(with: req) { _, _, _ in sem.signal() }.resume()
            sem.wait()
        }
    }
    private final class PullDelegate: NSObject, URLSessionDataDelegate {
        let cb: (Int, Bool) -> Void; var buf = Data()
        init(_ c: @escaping (Int, Bool) -> Void) { cb = c }
        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            buf.append(data)
            while let nl = buf.firstIndex(of: 10) {
                let line = buf.subdata(in: buf.startIndex..<nl); buf.removeSubrange(buf.startIndex...nl)
                guard let j = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                if (j["status"] as? String) == "success" { cb(100, true) }
                else if let t = j["total"] as? Double, t > 0, let c = j["completed"] as? Double { cb(Int(c / t * 100), false) }
            }
        }
    }
}
