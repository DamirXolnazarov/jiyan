import AVFoundation

/// Local neural voice (Piper). Languages without an installed voice return false so the caller shows text only.
enum LocalTTS {
    static var dir: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Jiyan/tts") }
    /// Piper (GPL-3.0, run as a separate process) from a Python environment: bundled in the app, or the dev venv.
    static var binary: String? {
        let b = Bundle.main.resourceURL?.appendingPathComponent("tts-python/bin/python3").path
        let dev = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("jiyan/.venv-tts/bin/python").path
        return [b, dev].compactMap { $0 }.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }
    static func voiceFile(_ lang: Lang) -> String? {
        let f = dir.appendingPathComponent("voices/\(lang.rawValue).onnx").path
        return FileManager.default.fileExists(atPath: f) ? f : nil
    }
    static func lang(of text: String) -> Lang { detectLang(text) }
    static func available(for text: String) -> Bool { binary != nil && voiceFile(lang(of: text)) != nil }

    private static var player: AVAudioPlayer?
    private static var delegateBox: Box?
    private final class Box: NSObject, AVAudioPlayerDelegate {
        let done: () -> Void; init(_ d: @escaping () -> Void) { done = d }
        func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) { done() }
    }

    static func speak(_ text: String, speaker: Speaker, onStart: @escaping () -> Void, done: @escaping () -> Void) -> Bool {
        guard let bin = binary, let voice = voiceFile(lang(of: text)) else { return false }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("jiyan-piper-\(UUID().uuidString).wav")
        DispatchQueue.global().async {
            let p = Process(); p.executableURL = URL(fileURLWithPath: bin); p.arguments = ["-m", "piper", "-m", voice, "-f", out.path]
            let inPipe = Pipe(); p.standardInput = inPipe; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { DispatchQueue.main.async { onStart(); done() }; return }
            inPipe.fileHandleForWriting.write(Data(text.utf8)); try? inPipe.fileHandleForWriting.close(); p.waitUntilExit()
            DispatchQueue.main.async {
                onStart()
                if let a = try? AVAudioPlayer(contentsOf: out) { delegateBox = Box { done() }; a.delegate = delegateBox; player = a; a.play() } else { done() }
            }
        }
        return true
    }
    static func stop() { player?.stop(); player = nil }
}
