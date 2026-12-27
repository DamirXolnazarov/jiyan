import Foundation
import AppKit

// MARK: shared types

struct Act {
    var type: String
    var args: [String: Any] = [:]
    init(_ t: String, _ a: [String: Any] = [:]) { type = t; args = a }
    init?(json: [String: Any]) {
        guard let t = json["type"] as? String else { return nil }
        type = t; args = json; args["type"] = nil
    }
    func s(_ k: String) -> String? { args[k] as? String }
}

/// Actions waiting for a click. Voice can never confirm: only a trusted click or key press in the UI does.
struct Pending {
    let id = UUID().uuidString
    var acts: [Act]
    var lines: [String]          // plain-language description of exactly what will happen
    var destination: String?     // where data would leave the Mac, if anywhere
    var preview: String?         // text that would be sent
    var continuation: ((@escaping (Reply) -> Void) -> Void)?   // for confirmations that are not plain actions (e.g. sending a screenshot online)
    var isPlan = false
    var voiceOK = true           // false when the action came from text on the screen or a page: then only a click counts
}

struct Reply {
    var display: String
    var spoken: String
    var quick = false            // short command: a sound or a few words, not a sentence
    var pending: Pending?
    var choices: [String] = []      // file paths to pick from (search results)
    init(_ d: String, spoken: String? = nil, quick: Bool = false, pending: Pending? = nil) {
        display = d; self.spoken = spoken ?? d; self.quick = quick; self.pending = pending
    }
}

// MARK: language

enum Lang: String { case uz, ru, en }

func detectLang(_ t: String) -> Lang {
    if t.range(of: "\\p{Cyrillic}", options: .regularExpression) != nil {
        // Uzbek Cyrillic has letters Russian lacks
        return t.range(of: "[ўқғҳЎҚҒҲ]", options: .regularExpression) != nil ? .uz : .ru
    }
    let low = t.lowercased()
    let uzMarks = ["ni ", "ga ", "och", "yop", "qo'sh", "qosh", "bajar", "vazifa", "imtihon", "bugun", "ertaga", "qidir", "ovoz", "yangi", "kerak", "iltimos", "nima", "qachon", "ko'rsat", "korsat", "men ", "bor", "yo'q", "salom", "rahmat", "ha,", "soat", "nechi", "sana", "qaysi", "qani", "bugun", "ertaga", "eslat", "daqiqa", "ko'tar", "pasayt"]
    return uzMarks.contains(where: { low.contains($0) }) ? .uz : .en
}

/// Localized string helper: L("Opening", "Ochilmoqda", "Открываю", lang)
func L(_ en: String, _ uz: String, _ ru: String, _ l: Lang) -> String { l == .uz ? uz : l == .ru ? ru : en }

// MARK: settings (JSON in Application Support, editable by hand)

struct SettingsData: Codable {
    var language = "uz"            // interface + default reply language: uz | ru | en
    var brain = "local"            // local (Ollama) | claude (online, your own account)
    var localOnly = true           // nothing leaves the Mac while this is on
    var voiceReplies = true
    var onlineVoice = false        // allow Microsoft neural voices (online) when localOnly is off
    var wakeWords = ["jiyan"]
    var wakeEnabled = false
    var clapEnabled = false
    var hotkeyEnabled = true       // hold Option+Space to talk
    var widgets = false            // dashboard panels are optional
    var startAtLogin = false
    var onboarded = false
    var sttModel = "auto"          // auto | small | uz-small | uz-medium
    var localModel = "qwen3-vl:4b-instruct"
    var checkUpdates = true         // once a day, asks GitHub whether a newer version exists
    var voiceApproval = true        // say "yes" / "send it" to approve; actions suggested by screen or web text still need a click
    var morningBriefing = true      // the first double clap (or open) of the day reads out the day
    var lastBriefing = ""           // yyyy-MM-dd of the last briefing
}

final class Settings {
    static let shared = Settings()
    var d = SettingsData()
    private var url: URL { dataDir().appendingPathComponent("settings.json") }
    init() { load() }
    func load() {
        // overlay the file on the defaults so older files without new keys still decode
        guard let enc = try? JSONEncoder().encode(SettingsData()),
              var merged = (try? JSONSerialization.jsonObject(with: enc)) as? [String: Any] else { return }
        if let data = try? Data(contentsOf: url), let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { merged.merge(file) { $1 } }
        if let m = try? JSONSerialization.data(withJSONObject: merged), let s = try? JSONDecoder().decode(SettingsData.self, from: m) { d = s }
    }
    func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? e.encode(d) { try? data.write(to: url, options: .atomic) }
    }
    func asJSON() -> String { (try? JSONEncoder().encode(d)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}" }
}

// MARK: process helper

enum Proc {
    static var current: Process?    // so Stop can kill whatever is running

    @discardableResult
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 20, cwd: String? = nil, env: [String: String]? = nil) -> (ok: Bool, out: String) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        if let env { p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 } }
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (false, "") }
        current = p
        var data = Data()
        let g = DispatchGroup(); g.enter()
        DispatchQueue(label: "proc.read").async { data = pipe.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        p.waitUntilExit(); killer.cancel(); g.wait()
        current = nil
        return (p.terminationStatus == 0, String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }
    static func killCurrent() { current?.terminate() }
}

func parseJSONObject(_ s: String) -> [String: Any]? {
    guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8))) as? [String: Any]
}

func parseDay(_ s: String) -> Date? {
    if s.count >= 16, s.contains("T") {   // "2026-12-28T09:00": a time was given
        let t = DateFormatter(); t.dateFormat = "yyyy-MM-dd'T'HH:mm"; t.locale = Locale(identifier: "en_US_POSIX")
        if let d = t.date(from: String(s.prefix(16))) { return d }
    }
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
    guard let d = f.date(from: String(s.prefix(10))) else { return nil }
    return Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: d)
}
