import Foundation

enum Kind: String, Codable, CaseIterable { case exam, assignment, application, activity, grade, reflection, project, task }

struct Item: Codable, Identifiable {
    var id = UUID()
    var kind: Kind
    var title: String
    var due: Date?
    var note: String = ""
    var done = false
    var created = Date()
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
    }

    func add(_ item: Item) { items.append(item); save() }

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
