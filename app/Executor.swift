import AppKit

/// Every action Jiyan can take is in this table. Nothing outside it runs, and there is no free-form shell.
/// `confirm` actions always wait for a click. When the request was influenced by untrusted text
/// (screen, web page, file, message) every side-effecting action is forced to wait for a click too.
final class Executor {
    struct Meta { var confirm: Bool; var describe: (Act) -> String; var run: (Act, Executor) -> String? }
    static var table: [String: Meta] = [:]
    static func register(_ type: String, confirm: Bool = false, describe: @escaping (Act) -> String, run: @escaping (Act, Executor) -> String?) {
        table[type] = Meta(confirm: confirm, describe: describe, run: run)
    }

    let tracker: Tracker
    var onUI: ((String) -> Void)?
    var cancelled = false
    let dry = ProcessInfo.processInfo.environment["JIYAN_DRY"] != nil
    private(set) var undoStack: [() -> Void] = []
    init(tracker: Tracker) { self.tracker = tracker; Self.registerCore() }

    func pushUndo(_ f: @escaping () -> Void) { undoStack.append(f); if undoStack.count > 20 { undoStack.removeFirst() } }
    func undoLast() -> String { guard let f = undoStack.popLast() else { return "Nothing to undo." }; f(); return "Undone." }

    func describe(_ a: Act) -> String { Self.table[a.type]?.describe(a) ?? a.type }

    /// Split into actions that may run now and actions that must wait for a click.
    func plan(_ acts: [Act], untrusted: Bool) -> (now: [Act], wait: [Act], rejected: [String]) {
        var now: [Act] = [], wait: [Act] = [], bad: [String] = []
        for a in acts {
            guard let m = Self.table[a.type] else { bad.append(a.type); continue }
            if m.confirm || (untrusted && a.type != "ui") { wait.append(a) } else { now.append(a) }
        }
        return (now, wait, bad)
    }

    func run(_ acts: [Act]) -> [String] {
        var notes: [String] = []
        for a in acts {
            if cancelled { notes.append("Stopped."); break }
            if let n = Self.table[a.type]?.run(a, self), !n.isEmpty { notes.append(n) }
        }
        return notes
    }

    // MARK: core actions

    static var coreDone = false
    static func registerCore() {
        guard !coreDone else { return }; coreDone = true
        register("add_item", describe: { "Add \($0.s("kind") ?? "item"): \($0.s("title") ?? "")" }) { a, x in
            guard let k = a.s("kind").flatMap({ Kind(rawValue: $0) }), let t = a.s("title"), !t.isEmpty else { return "(couldn't add: bad item)" }
            let due = a.s("due").flatMap(parseDay)
            x.tracker.add(Item(kind: k, title: t, due: due, note: a.s("note") ?? ""))
            if let due, !x.dry { ReminderCenter.deadline(t, due: due) }   // reminders the day before and on the day
            return nil
        }
        register("update_item", describe: { "Edit item “\($0.s("match") ?? "")”" }) { a, x in
            let q = (a.s("match") ?? "").lowercased()
            guard let i = x.tracker.items.firstIndex(where: { !$0.done && $0.title.lowercased().contains(q) }) else { return "(nothing matches “\(q)”)" }
            let old = x.tracker.items[i]
            if let t = a.s("title") { x.tracker.items[i].title = t }
            if let d = a.s("due").flatMap(parseDay) { x.tracker.items[i].due = d }
            if let n = a.s("note") { x.tracker.items[i].note = n }
            x.tracker.save(); x.pushUndo { if let j = x.tracker.items.firstIndex(where: { $0.id == old.id }) { x.tracker.items[j] = old; x.tracker.save() } }
            return nil
        }
        register("complete", describe: { "Mark done: \($0.s("match") ?? "")" }) { a, x in
            let q = (a.s("match") ?? "").lowercased()
            guard let i = x.tracker.items.firstIndex(where: { !$0.done && $0.title.lowercased().contains(q) }) else { return "(nothing open matches “\(q)”)" }
            x.tracker.items[i].done = true; x.tracker.save()
            let id = x.tracker.items[i].id; x.pushUndo { if let j = x.tracker.items.firstIndex(where: { $0.id == id }) { x.tracker.items[j].done = false; x.tracker.save() } }
            return nil
        }
        register("delete_item", confirm: true, describe: { "Delete “\($0.s("match") ?? "")” from your tracker" }) { a, x in
            let q = (a.s("match") ?? "").lowercased()
            guard let i = x.tracker.items.firstIndex(where: { $0.title.lowercased().contains(q) }) else { return "(nothing matches “\(q)”)" }
            let it = x.tracker.items.remove(at: i); x.tracker.save()
            x.pushUndo { x.tracker.items.append(it); x.tracker.save() }; return nil
        }
        register("open_url", describe: { "Open \($0.s("url") ?? "")" }) { a, x in
            guard let s = a.s("url"), let u = URL(string: s), ["http", "https"].contains(u.scheme) else { return "(bad address)" }
            x.onUI?("island"); if x.dry { print("DRY open_url \(s)") } else { NSWorkspace.shared.open(u) }; return nil
        }
        register("search_web", describe: { "Search the web for “\($0.s("query") ?? "")”" }) { a, x in
            guard let q = a.s("query")?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), let u = URL(string: "https://www.google.com/search?q=\(q)") else { return nil }
            x.onUI?("island"); if x.dry { print("DRY search \(q)") } else { NSWorkspace.shared.open(u) }; return nil
        }
        register("open_app", describe: { "Open the app “\($0.s("name") ?? "")”" }) { a, x in
            guard let n = a.s("name"), let path = Self.findApp(n) else { return "(I couldn't find an app called “\(a.s("name") ?? "")”)" }
            x.onUI?("island"); if x.dry { print("DRY open_app \(path)") } else { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }; return nil
        }
        register("open_path", describe: { "Open \($0.s("path") ?? "")" }) { a, x in
            let p = NSString(string: a.s("path") ?? "").expandingTildeInPath
            let bad = ["command", "terminal", "sh", "zsh", "bash", "scpt", "workflow", "pkg", "dmg", "app"]
            guard FileManager.default.fileExists(atPath: p) else { return "(no such file)" }
            if bad.contains(URL(fileURLWithPath: p).pathExtension.lowercased()) { return "(I don't open that kind of file)" }
            x.onUI?("island"); if x.dry { print("DRY open_path \(p)") } else { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }; return nil
        }
        register("ui", describe: { _ in "Change the Jiyan window" }) { a, x in
            if let m = a.s("mode"), ["island", "full", "hide"].contains(m) { x.onUI?(m) }; return nil
        }
        register("undo_last", describe: { _ in "Undo the last thing Jiyan did" }) { _, x in x.undoLast() }
        register("look_screen", describe: { _ in "Look at your screen" }) { _, _ in nil }   // handled by the Agent (needs a second pass)
        register("set_volume", describe: { "Set the volume (\($0.s("mode") ?? "")\($0.args["level"].map { " \($0)" } ?? ""))" }) { a, x in
            var script: String
            switch a.s("mode") ?? "" {
            case "mute": script = "set volume output muted true"
            case "unmute": script = "set volume output muted false"
            case "up": script = "set volume output volume ((output volume of (get volume settings)) + 12)"
            case "down": script = "set volume output volume ((output volume of (get volume settings)) - 12)"
            case "set": script = "set volume output volume \(max(0, min(100, (a.args["level"] as? Int) ?? 50)))"
            default: return nil }
            if x.dry { print("DRY volume \(script)") } else { Proc.run("/usr/bin/osascript", ["-e", script]) }; return nil
        }
    }

    /// Only apps from the standard application folders, matched by name.
    static func findApp(_ name: String) -> String? {
        let want = normalizeName(name)
        guard !want.isEmpty else { return nil }
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications", "/Applications/Utilities"]
        var best: (Int, String)?
        // apps can sit one folder down too ("Adobe Acrobat DC/Adobe Acrobat.app")
        var all: [(String, String)] = []
        for d in dirs {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [] {
                if f.hasSuffix(".app") { all.append((d, f)) }
                else if d == "/Applications", !f.hasPrefix(".") { for g in (try? FileManager.default.contentsOfDirectory(atPath: d + "/" + f)) ?? [] where g.hasSuffix(".app") && !g.lowercased().contains("uninstall") { all.append((d + "/" + f, g)) } }
            }
        }
        do {
            for (d, f) in all {
                let n = normalizeName(String(f.dropLast(4)))
                var score = n == want ? 4 : n.hasPrefix(want) ? 3 : (want.count >= 4 && n.contains(want)) ? 2 : 0
                // speech recognition spells names loosely ("notyon" for Notion): allow a small edit distance on longer names
                if score == 0, want.count >= 5, editDistance(n.prefix(want.count + 1).description, want) <= (want.count >= 7 ? 2 : 1) { score = 1 }
                if score > (best?.0 ?? 0) { best = (score, d + "/" + f) }
            }
        }
        return best?.1
    }
    /// A running app whose name fits what was said ("adobe" -> Adobe Acrobat).
    static func runningApp(_ name: String) -> NSRunningApplication? {
        let want = normalizeName(name); guard want.count >= 2 else { return nil }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
        return apps.first { normalizeName($0.localizedName ?? "") == want }
            ?? apps.first { normalizeName($0.localizedName ?? "").hasPrefix(want) }
            ?? apps.first { let n = normalizeName($0.localizedName ?? ""); return (want.count >= 4 && n.contains(want)) || (want.count >= 5 && editDistance(n, want) <= 1) }
    }
    static func normalizeName(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
}

func editDistance(_ a: String, _ b: String) -> Int {
    let a = Array(a), b = Array(b)
    if a.isEmpty { return b.count }; if b.isEmpty { return a.count }
    var prev = Array(0...b.count)
    for i in 1...a.count {
        var cur = [i] + Array(repeating: 0, count: b.count)
        for j in 1...b.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)) }
        prev = cur
    }
    return prev[b.count]
}
