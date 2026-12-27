import AVFoundation
import Speech
import NaturalLanguage

/// Records one utterance from the shared mic stream: starts at first voice, ends after ~1.6 s of silence.
final class UtteranceRecorder {
    private var file: AVAudioFile?
    private(set) var url: URL?
    private var started = false, active = false
    private var lastVoice = Date(), began = Date()
    private var floor: Float = 0.004
    private var onDone: ((URL?) -> Void)?
    private var ring: [AVAudioPCMBuffer] = [], ringFrames = 0   // last ~2.5 s, so "Jarvis, add a task…" isn't clipped
    private let lock = NSLock()
    var keepRing = false   // only needed for the wake word

    /// preroll: begin with the buffered audio (used when the wake word just fired mid-sentence).
    private var manual = false
    /// manual: push-to-talk. Recording ends when finishNow() is called, not on silence.
    func start(preroll: Bool = false, manual: Bool = false, onDone: @escaping (URL?) -> Void) {
        lock.lock(); defer { lock.unlock() }
        self.manual = manual; self.onDone = onDone; started = false; file = nil; floor = 0.004
        url = FileManager.default.temporaryDirectory.appendingPathComponent("jiyan-\(UUID().uuidString).wav")
        began = Date(); lastVoice = Date()
        if preroll, let first = ring.first {
            file = try? AVAudioFile(forWriting: url!, settings: first.format.settings)
            for b in ring { try? file?.write(from: b) }
            started = true
        }
        active = true
    }
    private func finishLocked() {
        active = false; file = nil
        let u = started ? url : nil, cb = onDone; onDone = nil
        DispatchQueue.main.async { cb?(u) }
    }
    func finishNow() { lock.lock(); if active { finishLocked() }; lock.unlock() }
    func cancel() { lock.lock(); active = false; file = nil; lock.unlock() }

    private func remember(_ b: AVAudioPCMBuffer) {
        guard let c = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength), let src = b.floatChannelData, let dst = c.floatChannelData else { return }
        c.frameLength = b.frameLength
        for ch in 0..<Int(b.format.channelCount) { memcpy(dst[ch], src[ch], Int(b.frameLength) * MemoryLayout<Float>.size) }
        ring.append(c); ringFrames += Int(b.frameLength)
        while ringFrames > Int(b.format.sampleRate * (keepRing ? 2.5 : 0.6)), let f = ring.first { ringFrames -= Int(f.frameLength); ring.removeFirst() }
    }

    /// Called on the audio thread for every mic buffer.
    func feed(_ buf: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        if !active { remember(buf); return }   // always keep the last moment of audio: the first word must not be cut
        guard let ch = buf.floatChannelData?[0] else { return }
        let n = Int(buf.frameLength); var s: Float = 0
        for i in 0..<n { s += ch[i] * ch[i] }
        let rms = (s / Float(n)).squareRoot(), now = Date()
        // once someone is talking, a quieter level still counts as talking (people trail off, or stand a metre or two away)
        let voice = started ? rms > max(floor * 2.2, 0.006) : rms > max(floor * 3.2, 0.010)
        if !voice { floor = floor * 0.98 + rms * 0.02 }
        if voice { lastVoice = now; if !started { started = true; file = try? AVAudioFile(forWriting: url!, settings: buf.format.settings); for b in ring.suffix(5) { try? file?.write(from: b) } } }   // include ~0.5 s before the voice began
        if manual && !started { started = true; file = try? AVAudioFile(forWriting: url!, settings: buf.format.settings) }
        if started { try? file?.write(from: buf) }
        let silent = now.timeIntervalSince(lastVoice)
        if manual { if now.timeIntervalSince(began) > 30 { finishLocked() }; return }
        if (started && silent > 1.6) || now.timeIntervalSince(began) > 20 || (!started && silent > 5) {
            active = false; file = nil
            let u = started ? url : nil, cb = onDone; onDone = nil
            DispatchQueue.main.async { cb?(u) }
        }
    }
}

/// Notices you talking over Jiyan. Its own voice comes back through the mic too, so this only fires when the level
/// stays well above how loud Jiyan's own speech has been (a loud "stop" or "wait"), for 0.4 s.
final class BargeIn {
    var onBarge: (() -> Void)?
    private var armed = false, since = Date(), loud: TimeInterval = 0, last = Date()
    private var levels: [Float] = []
    private let lock = NSLock()
    func arm() { lock.lock(); armed = true; since = Date(); loud = 0; levels.removeAll(); lock.unlock() }
    func disarm() { lock.lock(); armed = false; lock.unlock() }
    func feed(_ buf: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard armed, let ch = buf.floatChannelData?[0] else { return }
        let n = Int(buf.frameLength); var s: Float = 0
        for i in 0..<n { s += ch[i] * ch[i] }
        let rms = (s / Float(max(1, n))).squareRoot(), now = Date(), dt = now.timeIntervalSince(last); last = now
        levels.append(rms); if levels.count > 400 { levels.removeFirst(levels.count - 400) }
        guard now.timeIntervalSince(since) > 0.7, levels.count > 30 else { return }
        let echo = levels.sorted()[Int(Double(levels.count) * 0.9)]   // how loud Jiyan's own voice is in the mic
        if rms > max(echo * 2.2, 0.05) { loud += min(dt, 0.05) } else { loud = max(0, loud - min(dt, 0.05) * 0.5) }
        if loud > 0.4 { armed = false; DispatchQueue.main.async { self.onBarge?() } }
    }
}

/// Text-to-speech: Microsoft neural voices through edge-tts (free, no key, has Uzbek). Falls back to system voices offline.
final class Speaker: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var done: (() -> Void)?
    private var generation = 0
    private let edge = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("jiyan/.venv/bin/edge-tts").path
    override init() { super.init(); synth.delegate = self }

    /// (neural voice, system fallback language or nil)
    static func pick(_ text: String) -> (String, String?) {
        if text.range(of: "\\p{Cyrillic}", options: .regularExpression) != nil { return ("ru-RU-DmitryNeural", "ru-RU") }
        let rec = NLLanguageRecognizer(); rec.processString(text)
        switch rec.dominantLanguage {
        case .english?: return ("en-US-AndrewMultilingualNeural", "en-US")
        case .russian?: return ("ru-RU-DmitryNeural", "ru-RU")
        default: return ("uz-UZ-SardorNeural", nil)   // Uzbek is often tagged as Turkish/Azerbaijani/etc.
        }
    }

    private var files: [URL?] = [], ready: [Bool] = []
    private var next = 0, total = 0, playing = false, anyPlayed = false, fullText = "", sysLang: String?

    /// Offline/slow fallback must also be male, or the voice would suddenly change. There is no male Russian system voice, so Russian has no fallback.
    static func maleFallback(_ lang: String?) -> AVSpeechSynthesisVoice? {
        guard lang == "en-US" else { return nil }
        let names = ["Daniel", "Reed", "Fred", "Alex"]
        let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        for n in names { if let v = all.first(where: { $0.name.hasPrefix(n) }) { return v } }
        return nil
    }

    /// Long replies are split into sentences that are synthesized in parallel and played in order, so audio starts after the first one.
    static func chunks(_ text: String) -> [String] {
        let parts = text.replacingOccurrences(of: "\n", with: " ").components(separatedBy: CharacterSet(charactersIn: ".!?")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out: [String] = []
        for p in parts { if let l = out.last, l.count < 45 { out[out.count - 1] = l + ". " + p } else { out.append(p) } }
        while out.count > 4 { let l = out.removeLast(); out[out.count - 1] += ". " + l }
        return out.isEmpty ? [text] : out
    }

    private var onStart: (() -> Void)?
    private func started() { let s = onStart; onStart = nil; s?() }

    /// onStart fires when audio actually begins (or after 6 s regardless), so the text can appear in sync with the voice.
    func speak(_ text: String, onStart: @escaping () -> Void = {}, done: @escaping () -> Void) -> Bool {
        let st = Settings.shared.d
        guard st.voiceReplies else { return false }
        let useEdge = !st.localOnly && st.onlineVoice && FileManager.default.isExecutableFile(atPath: edge)
        let (voice, sys) = Self.pick(text)
        if !useEdge, LocalTTS.available(for: text) { return LocalTTS.speak(text, speaker: self, onStart: onStart, done: done) }
        if !useEdge && Self.maleFallback(sys) == nil { return false }   // no local voice for this language: text only
        self.onStart = onStart
        let chunks = Self.chunks(text)
        generation += 1; let gen = generation; self.done = done
        files = Array(repeating: nil, count: chunks.count); ready = Array(repeating: false, count: chunks.count)
        next = 0; total = chunks.count; playing = false; anyPlayed = false; fullText = text; sysLang = sys
        let t0 = Date()
        // Neural TTS is sometimes slow: if the first sentence isn't ready in 4 s, use the instant system voice (en/ru) instead.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, gen == self.generation, !self.anyPlayed, useEdge, let fb = Self.maleFallback(self.sysLang) else { return }
            jlog("tts slow, using system voice")
            self.generation += 1; self.started()
            let u = AVSpeechUtterance(string: self.fullText); u.voice = fb; u.rate = 0.5; self.synth.speak(u)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in if let self, gen == self.generation { self.started() } }
        for (i, c) in chunks.enumerated() {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("jiyan-tts-\(UUID().uuidString).mp3")
            DispatchQueue.global().async {
                let ok = useEdge &&
                    Proc.run(self.edge, ["--voice", voice, "--text=\(c)", "--write-media", out.path], timeout: 25).ok
                DispatchQueue.main.async {
                    guard gen == self.generation else { return }
                    self.files[i] = ok ? out : nil; self.ready[i] = true
                    if i == 0 { Speaker.log("tts chunk 0 ready in \(Int(Date().timeIntervalSince(t0) * 1000)) ms (\(chunks.count) chunks)") }
                    self.advance()
                }
            }
        }
        return true
    }
    private func advance() {
        guard !playing else { return }
        while next < total, ready[next] {
            if let f = files[next], let p = try? AVAudioPlayer(contentsOf: f) { player = p; p.delegate = self; playing = true; anyPlayed = true; p.play(); started(); return }
            next += 1
        }
        guard next >= total else { return }
        if !anyPlayed, let fb = Self.maleFallback(sysLang) { let u = AVSpeechUtterance(string: fullText); u.voice = fb; u.rate = 0.5; started(); synth.speak(u) }
        else { started(); finish() }
    }
    private func finish() { let d = done; done = nil; d?() }
    static func log(_ s: String) { jlog(s) }
    func stop() { generation += 1; player?.stop(); synth.stopSpeaking(at: .immediate); done = nil }
    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) { playing = false; next += 1; advance() }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { finish() }
}

/// Always-on wake word ("Jarvis" / "Jiyan") using Apple's on-device streaming recognizer, active only while the window is hidden.
final class WakeListener {
    var onWake: (() -> Void)?
    private let rec = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var req: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var enabled = false
    private var epoch = 0
    // The recognizer hears "Jiyan" as many things; these are the ones worth waking on.
    static let variants = ["jiyan", "jian", "giyan", "zhiyan", "жиян", "джиян"]   // only close spellings: looser ones fired on normal speech

    /// Words to wake on: the user's wake words, plus how the recognizer tends to mis-hear "Jiyan".
    static func currentWords() -> [String] {
        let mine = Settings.shared.d.wakeWords.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return mine + (mine.contains("jiyan") ? variants : [])
    }
    func start() { DispatchQueue.main.async { guard !self.enabled else { return }; self.enabled = true; self.begin() } }
    func stop() { DispatchQueue.main.async { self.enabled = false; self.epoch += 1; self.end() } }
    func feed(_ b: AVAudioPCMBuffer) { lock.lock(); let r = req; lock.unlock(); r?.append(b) }

    private func begin() {
        guard enabled, let rec, rec.isAvailable else { return }
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.shouldReportPartialResults = true
        r.contextualStrings = Settings.shared.d.wakeWords.flatMap { [$0, "Hey \($0)"] }
        if rec.supportsOnDeviceRecognition { r.requiresOnDeviceRecognition = true }
        lock.lock(); req = r; lock.unlock()
        epoch += 1; let e = epoch
        task = rec.recognitionTask(with: r) { [weak self] res, err in
            DispatchQueue.main.async {
                guard let self, self.enabled, e == self.epoch else { return }
                if let segs = res?.bestTranscription.segments.suffix(2) {
                    let heard = segs.map { $0.substring.lowercased() }
                    if heard.contains(where: { w in WakeListener.currentWords().contains(where: { $0.hasSuffix(" ") ? w == $0.trimmingCharacters(in: .whitespaces) : w.hasPrefix($0) }) }) {
                        self.end(); self.epoch += 1
                        self.onWake?()
                        return
                    }
                }
                if err != nil || res?.isFinal == true { self.end(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.begin() } }
            }
        }
        // sessions are capped at ~1 minute by the system: recycle before that
        DispatchQueue.main.asyncAfter(deadline: .now() + 50) { [weak self] in
            guard let self, self.enabled, e == self.epoch else { return }
            self.end(); self.begin()
        }
    }
    private func end() { lock.lock(); req?.endAudio(); req = nil; lock.unlock(); task?.cancel(); task = nil }
}


/// Wake word with Whisper instead of Apple's recognizer: every short burst of speech (under 4.5 s) is transcribed by the
/// local multilingual model, and "Jiyan ..." / "Jarvis ..." at the start wakes Jiyan. Whatever follows the wake word is
/// handed over as the command, so "Jiyan, open Telegram" works in one breath. Only runs while the window is hidden or small.
final class WhisperWake {
    var onWake: ((String) -> Void)?
    private var enabled = false, busy = false, inSpeech = false
    private var file: AVAudioFile?, url: URL?
    private var started = Date(), lastVoice = Date(), floor: Float = 0.004
    private var pre: [AVAudioPCMBuffer] = []
    private let lock = NSLock()
    func start() { lock.lock(); enabled = true; lock.unlock() }
    func stop() { lock.lock(); enabled = false; file = nil; inSpeech = false; lock.unlock() }

    func feed(_ b: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard enabled, !busy, let ch = b.floatChannelData?[0] else { return }
        let n = Int(b.frameLength); var sum: Float = 0
        for i in 0..<n { sum += ch[i] * ch[i] }
        let rms = (sum / Float(max(1, n))).squareRoot(), now = Date()
        let voice = rms > max(floor * 4, 0.012)
        if !voice { floor = floor * 0.98 + rms * 0.02 }
        if !inSpeech {
            if let c = copy(b) { pre.append(c); if pre.count > 6 { pre.removeFirst() } }   // ~0.3 s before speech starts
            guard voice else { return }
            inSpeech = true; started = now; lastVoice = now
            url = FileManager.default.temporaryDirectory.appendingPathComponent("jiyan-wake-\(UUID().uuidString).wav")
            file = try? AVAudioFile(forWriting: url!, settings: b.format.settings)
            for p in pre { try? file?.write(from: p) }; pre.removeAll()
        }
        try? file?.write(from: b)
        if voice { lastVoice = now }
        let len = now.timeIntervalSince(started)
        if now.timeIntervalSince(lastVoice) > 0.9 || len > 6 {   // a short pause after "Jiyan" stays in the same clip
            inSpeech = false; file = nil
            guard let u = url, len > 0.35, len <= 6.1 else { if let u = url { try? FileManager.default.removeItem(at: u) }; return }
            busy = true
            DispatchQueue.global().async {
                let text = LocalSTT.shared.quick(u) ?? ""
                try? FileManager.default.removeItem(at: u)
                self.lock.lock(); self.busy = false; self.lock.unlock()
                if let rest = Self.match(text) { DispatchQueue.main.async { self.onWake?(rest) } }
            }
        }
    }
    /// "Jiyan, open Telegram" -> "open Telegram"; nil when the speech doesn't start with a wake word.
    static func match(_ text: String) -> String? {
        let wake = Set(Settings.shared.d.wakeWords.map { $0.lowercased() } + ["jiyan", "jian", "jiyaan", "giyan", "jeyan", "jayan", "jarvis", "jarvas", "jervis"])
        let all = text.split(separator: " ", omittingEmptySubsequences: true)
        guard let j = all.prefix(3).firstIndex(where: { wake.contains($0.lowercased().trimmingCharacters(in: .punctuationCharacters)) }) else { return nil }
        return all[(j + 1)...].joined(separator: " ").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }
    private func copy(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let c = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength), let s = b.floatChannelData, let d = c.floatChannelData else { return nil }
        c.frameLength = b.frameLength
        for k in 0..<Int(b.format.channelCount) { memcpy(d[k], s[k], Int(b.frameLength) * MemoryLayout<Float>.size) }
        return c
    }
}
