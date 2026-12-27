import Foundation

enum Kind: String, Codable, CaseIterable { case exam, assignment, application, activity, grade, reflection, project, task }

struct Item: Codable, Identifiable {
    var id = UUID()
    var kind: Kind
    var title: String
    var due: Date?
    var note: String = ""
    var done = false { didSet { if done != oldValue { doneAt = done ? Date() : nil } } }   // when it was ticked, for today's list
    var created = Date()
    var doneAt: Date?
    var cloudID: Int?          // the same item in the shared brain (Jiyan on Telegram)
    var cloudStatus: String?
}

/// Plain-JSON store at ~/jiyan/data/tracker.json so other tools (and Claude) can read and edit it.
final class Tracker: ObservableObject {
    @Published var items: [Item] = []
    private let url: URL

    init() {
        let dir = dataDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("tracker.json")
        load()
    }

    func load() {
        guard let d = try? Data(contentsOf: url) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        items = (try? dec.decode([Item].self, from: d)) ?? []
    }

    func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(items) { try? d.write(to: url, options: .atomic) }
        if Thread.isMainThread { Cloud.soon(self) } else { DispatchQueue.main.async { Cloud.soon(self) } }
    }

    func add(_ item: Item) { items.append(item); save() }

    /// The open item the user means by `q`: an exact substring first, otherwise the most shared words ("the SAT questions" -> "SAT practice questions"),
    /// preferring today's tasks on a tie.
    func bestOpenMatch(_ q: String) -> Int? {
        let q = Router.norm(q)
        let todayIDs = Set(today.map { $0.id })
        // exact words first, preferring today's tasks, then other tasks, then the nearest deadline
        let direct = items.indices.filter { !items[$0].done && Router.norm(items[$0].title).contains(q) }
        if let i = direct.min(by: { a, b in
            let ka = (todayIDs.contains(items[a].id) ? 0 : 1, items[a].kind == .task ? 0 : 1, items[a].due ?? .distantFuture)
            let kb = (todayIDs.contains(items[b].id) ? 0 : 1, items[b].kind == .task ? 0 : 1, items[b].due ?? .distantFuture)
            return ka < kb }) { return i }
        let stop: Set<String> = ["the", "my", "a", "an", "i", "to", "of", "and", "with", "for", "on", "just", "all", "ni", "va"]
        let want = Set(q.split(separator: " ").map(String.init).filter { $0.count >= 3 && !stop.contains($0) })
        guard !want.isEmpty else { return nil }
        let scored = items.indices.filter { !items[$0].done }.map { i -> (Int, Int) in
            let words = Set(Router.norm(items[i].title).split(separator: " ").map(String.init))
            let hits = want.filter { w in words.contains { $0.hasPrefix(w) || w.hasPrefix($0) && $0.count >= 3 } }.count
            return (i, hits * 2 + (todayIDs.contains(items[i].id) ? 1 : 0))
        }.filter { $0.1 >= 2 }
        guard let best = scored.max(by: { $0.1 < $1.1 }) else { return nil }
        // need most of the words the user said, so "finished math" doesn't tick a random item
        return Double(best.1 / 2) >= Double(want.count) * 0.5 ? best.0 : nil
    }

    /// Today's to-do list: open tasks due today or earlier (or with no date), then the ones ticked off today.
    var today: [Item] {
        let cal = Calendar.current, end = cal.date(bySettingHour: 23, minute: 59, second: 59, of: Date())!
        let open = items.filter { $0.kind == .task && !$0.done && ($0.due.map { $0 <= end } ?? true) }
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        let finished = items.filter { $0.kind == .task && $0.done && ($0.doneAt.map { cal.isDateInToday($0) } ?? false) }
        return open + finished
    }

    var upcoming: [Item] {
        items.filter { !$0.done && $0.due != nil && [.exam, .assignment, .application, .project, .task].contains($0.kind) }
            .sorted { $0.due! < $1.due! }
    }
}

/// ~/Library/Application Support/Jiyan, or $JIYAN_DATA (used by self-tests so they never touch real data).
func dataDir() -> URL {
    if let p = ProcessInfo.processInfo.environment["JIYAN_DATA"] { return URL(fileURLWithPath: p) }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Jiyan")
}

/// What Jiyan learns about the user in conversation, kept in profile.json "facts" so every request sees it.
enum ProfileFacts {
    static func add(_ text: String, topic: String) {
        let url = dataDir().appendingPathComponent("profile.json")
        var p = loadProfile()
        var facts = p["facts"] as? [[String: String]] ?? []
        if facts.contains(where: { $0["text"]?.lowercased() == text.lowercased() }) { return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        facts.append(["text": text, "topic": topic, "date": f.string(from: Date())])
        p["facts"] = facts
        if let d = try? JSONSerialization.data(withJSONObject: p, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: url, options: .atomic) }
        Cloud.addFact(text, topic: topic)
    }
}

/// The user's opportunity bank (competitions, olympiads, programs) in opportunities.json, imported from their sheet.
/// Only sent to the brain when the request is about applications or opportunities, to keep other requests short.
enum Opportunities {
    static var url: URL { dataDir().appendingPathComponent("opportunities.json") }
    static func load() -> [[String: String]] {
        ((try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]] ?? [])
            .map { $0.compactMapValues { "\($0)" } }
    }
    static let topicWords = ["opportunit", "competition", "olympiad", "program", "summer", "apply", "applica", "deadline", "research", "camp",
                             "fellowship", "internship", "contest", "hackathon", "scholar", "inspire", "inspiring", "activit", "should i", "what next", "interview",
                             "tanlov", "olimpiada", "dastur", "ariza", "конкурс", "олимпиад", "программ", "заявк"]
    static func relevant(_ text: String) -> Bool { let t = text.lowercased(); return topicWords.contains { t.contains($0) } }
    /// One line per opportunity that is still worth pursuing (completed ones are left out).
    static func summary(limit: Int = 140) -> String {
        load().filter { !($0["status"] ?? "").uppercased().contains("COMPLETED") }
            .prefix(limit)
            .map { o in [o["name"], o["priority"].map { "P:\($0)" }, o["window"], o["status"], o["international"].map { "intl:\($0)" }, o["link"]]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " | ") }
            .joined(separator: "\n")
    }
}
