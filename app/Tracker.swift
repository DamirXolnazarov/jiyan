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
