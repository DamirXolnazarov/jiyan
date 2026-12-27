import Foundation

/// The shared brain with Jiyan on Telegram (the cloud database the bot uses):
/// - the tracker syncs both ways (tasks and applications added on the phone show up here, and the other way round),
/// - facts learned on either side are shared,
/// - commands sent from Telegram run here while the Mac is on, and the answer goes straight back to the phone.
/// Config lives in cloud.json in the data folder (keys, never committed). Without it nothing here runs.
enum Cloud {
    struct Config: Codable { var url: String; var anon: String; var key: String; var botToken: String?; var ownerChat: Int64? }
    static let config: Config? = (try? Data(contentsOf: dataDir().appendingPathComponent("cloud.json"))).flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
    static var enabled: Bool { config != nil && ProcessInfo.processInfo.environment["JIYAN_DATA"] == nil && ProcessInfo.processInfo.environment["JIYAN_DRY"] == nil }

    // MARK: transport

    /// Calls the key-checked `jiyan` database function. Blocking: call from a background queue.
    @discardableResult
    static func call(_ action: String, _ args: [String: Any] = [:]) -> Any? {
        guard let c = config, let u = URL(string: c.url + "/rest/v1/rpc/jiyan") else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 15); req.httpMethod = "POST"
        req.setValue(c.anon, forHTTPHeaderField: "apikey"); req.setValue("Bearer \(c.anon)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["p_key": c.key, "p_action": action, "p_args": args])
        var out: Any?; let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { d, r, _ in
            if (r as? HTTPURLResponse)?.statusCode == 200, let d { out = try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed) }
            else if let d { jlog("cloud \(action) failed: \(String(data: d, encoding: .utf8)?.prefix(160) ?? "")") }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 20)
        return out
    }

    /// Sends a message to the owner's Telegram chat through the bot (used for replies to commands sent from the phone).
    static func telegram(_ text: String, buttons: [[String: String]] = []) {
        guard let c = config, let t = c.botToken, let chat = c.ownerChat, let u = URL(string: "https://api.telegram.org/bot\(t)/sendMessage") else { return }
        var body: [String: Any] = ["chat_id": chat, "text": String(text.prefix(4000))]
        if !buttons.isEmpty { body["reply_markup"] = ["inline_keyboard": [buttons]] }
        var req = URLRequest(url: u, timeoutInterval: 20); req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req).resume()
    }

    /// Sends a file from the Mac to the owner's Telegram (only regular files in the home folder, up to 49 MB).
    static func sendFile(_ path: String) -> String? {
        guard let c = config, let t = c.botToken, let chat = c.ownerChat else { return "(Telegram isn't connected)" }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard url.path.hasPrefix(home + "/"), let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular else { return "(I can only send files from your home folder)" }
        guard (attrs[.size] as? Int ?? 0) < 49_000_000, let data = try? Data(contentsOf: url) else { return "(That file is too big for Telegram: 49 MB max)" }
        let boundary = "jiyan-\(UUID().uuidString)"
        var body = Data()
        func part(_ s: String) { body.append(s.data(using: .utf8)!) }
        part("--\(boundary)\r\nContent-Disposition: form-data; name=\"chat_id\"\r\n\r\n\(chat)\r\n")
        part("--\(boundary)\r\nContent-Disposition: form-data; name=\"document\"; filename=\"\(url.lastPathComponent.replacingOccurrences(of: "\"", with: ""))\"\r\nContent-Type: application/octet-stream\r\n\r\n")
        body.append(data); part("\r\n--\(boundary)--\r\n")
        var req = URLRequest(url: URL(string: "https://api.telegram.org/bot\(t)/sendDocument")!, timeoutInterval: 120); req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var ok = false; let sem = DispatchSemaphore(value: 0)
        URLSession.shared.uploadTask(with: req, from: body) { _, r, _ in ok = (r as? HTTPURLResponse)?.statusCode == 200; sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + 130)
        return ok ? nil : "(Sending the file to Telegram failed)"
    }

    // MARK: tracker sync

    private struct State: Codable { var lastPull = "1970-01-01T00:00:00Z"; var pushed: [String: String] = [:] }
    private static var stateURL: URL { dataDir().appendingPathComponent("cloud_state.json") }
    private static var state: State = (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    private static func saveState() { try? JSONEncoder().encode(state).write(to: stateURL, options: .atomic) }
    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()
    private static func date(_ s: Any?) -> Date? {
        guard let s = s as? String else { return nil }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? iso.date(from: s) ?? iso.date(from: s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
    }
    private static func fingerprint(_ i: Item) -> String { "\(i.title)|\(i.kind.rawValue)|\(i.note)|\(i.due.map { iso.string(from: $0) } ?? "")|\(i.done)" }
    private static let queue = DispatchQueue(label: "jiyan.cloud")

    /// Pull what changed in the cloud, then push what changed here. Safe to call often.
    static func sync(_ tracker: Tracker) {
        guard enabled else { return }
        queue.async {
            // 1. pull
            if let rows = call("tasks_since", ["since": state.lastPull]) as? [[String: Any]], !rows.isEmpty {
                DispatchQueue.main.sync {
                    tracker.load()
                    for r in rows {
                        guard let cid = r["id"] as? Int else { continue }
                        let status = r["status"] as? String ?? "open"
                        let idx = tracker.items.firstIndex { $0.cloudID == cid || (r["ext_id"] as? String) == $0.id.uuidString }
                        if let i = idx {
                            tracker.items[i].cloudID = cid; tracker.items[i].cloudStatus = status
                            // local edits not pushed yet win; otherwise take the cloud version
                            guard state.pushed[tracker.items[i].id.uuidString] == fingerprint(tracker.items[i]) || state.pushed[tracker.items[i].id.uuidString] == nil else { continue }
                            tracker.items[i].title = r["title"] as? String ?? tracker.items[i].title
                            tracker.items[i].note = r["notes"] as? String ?? ""
                            tracker.items[i].due = date(r["due_at"])
                            let done = status != "open"
                            if tracker.items[i].done != done { tracker.items[i].done = done; if done { tracker.items[i].doneAt = date(r["done_at"]) ?? Date() } }
                            state.pushed[tracker.items[i].id.uuidString] = fingerprint(tracker.items[i])
                        } else if status == "open" {   // new on the phone: bring it here
                            var it = Item(kind: Kind(rawValue: r["kind"] as? String ?? "task") ?? .task, title: r["title"] as? String ?? "(untitled)", due: date(r["due_at"]), note: r["notes"] as? String ?? "")
                            it.cloudID = cid; it.cloudStatus = status
                            tracker.items.append(it); state.pushed[it.id.uuidString] = fingerprint(it)
                            pendingExt.append((cid, it.id.uuidString))
                        }
                    }
                    tracker.save()
                }
                if let newest = rows.compactMap({ $0["updated_at"] as? String }).max() { state.lastPull = newest }
            }
            // link phone-made tasks to their id here
            for (cid, ext) in pendingExt { call("upsert_task", ["id": cid, "ext_id": ext]) }
            pendingExt.removeAll()
            // 2. push
            let items = DispatchQueue.main.sync { tracker.items }
            var changed = false
            for it in items where state.pushed[it.id.uuidString] != fingerprint(it) {
                var a: [String: Any] = ["ext_id": it.id.uuidString, "title": it.title, "kind": it.kind.rawValue, "notes": it.note,
                                        "status": it.done ? (it.cloudStatus == "dropped" ? "dropped" : "done") : "open"]
                if let c = it.cloudID { a["id"] = c }
                a["due_at"] = it.due.map { iso.string(from: $0) } ?? NSNull()
                a["done_at"] = (it.done ? it.doneAt ?? Date() : nil).map { iso.string(from: $0) } ?? NSNull()
                guard let row = call("upsert_task", a) as? [String: Any], let cid = row["id"] as? Int else { continue }
                state.pushed[it.id.uuidString] = fingerprint(it); changed = true
                if it.cloudID != cid { DispatchQueue.main.sync { if let i = tracker.items.firstIndex(where: { $0.id == it.id }) { tracker.items[i].cloudID = cid; tracker.save() } } }
                if let u = row["updated_at"] as? String, u > state.lastPull { state.lastPull = u }   // our own write: don't pull it back
            }
            // 3. shared memory (facts learned on Telegram) for the prompt
            if let mem = call("memories") as? [[String: Any]] {
                let lines = mem.compactMap { m -> String? in (m["text"] as? String).map { "(\(m["kind"] as? String ?? "fact")) \($0)" } }
                try? lines.joined(separator: "\n").write(to: dataDir().appendingPathComponent("cloud_memories.txt"), atomically: true, encoding: .utf8)
            }
            _ = changed; saveState()
        }
    }
    private static var pendingExt: [(Int, String)] = []
    private static var soonWork: DispatchWorkItem?
    /// After a local change: sync a few seconds later (coalesces bursts of saves).
    static func soon(_ tracker: Tracker) {
        guard enabled else { return }
        soonWork?.cancel()
        let w = DispatchWorkItem { sync(tracker) }; soonWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }

    /// Facts from the Telegram side, for the prompt (newest last, capped).
    static func memories() -> String {
        guard let t = try? String(contentsOf: dataDir().appendingPathComponent("cloud_memories.txt"), encoding: .utf8) else { return "" }
        return t.split(separator: "\n").suffix(45).joined(separator: "\n")
    }

    /// A fact learned here goes to the shared memory too.
    static func addFact(_ text: String, topic: String) {
        guard enabled else { return }
        let kind = ["goal": "goal", "inspiration": "fact", "application": "deadline", "value": "preference"][topic] ?? "fact"
        queue.async { call("add_memory", ["text": text, "kind": kind]) }
    }

    // MARK: commands from Telegram

    private static var started = false
    /// Every few seconds: is there a command from the phone? Every minute: sync the tracker.
    static func start(tracker: Tracker, run: @escaping (_ text: String, _ done: @escaping (Reply) -> Void) -> Void,
                      confirm: @escaping (_ pendingID: String, _ yes: Bool, _ done: @escaping (Reply) -> Void) -> Void) {
        guard enabled, !started else { return }
        started = true
        sync(tracker)
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in sync(tracker) }
        let poll = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        var busy = false
        poll.schedule(deadline: .now() + 3, repeating: 4)
        poll.setEventHandler {
            guard !busy, let cmd = call("mac_next") as? [String: Any], let id = cmd["id"] as? Int, let text = cmd["text"] as? String else { return }
            busy = true
            jlog("telegram command \(id): \(text.prefix(80))")
            let finish: (Reply) -> Void = { r in
                var msg = r.display
                var buttons: [[String: String]] = []
                if let p = r.pending {
                    msg += "\n\n" + p.lines.map { "• \($0)" }.joined(separator: "\n") + (p.destination.map { "\n(sends to \($0))" } ?? "")
                    buttons = [["text": "✅ Yes", "callback_data": "macok:\(p.id)"], ["text": "❌ No", "callback_data": "macno:\(p.id)"]]
                }
                if !r.choices.isEmpty { msg += "\n" + r.choices.prefix(5).enumerated().map { "\($0.offset + 1). \(($0.element as NSString).lastPathComponent)" }.joined(separator: "\n") + "\nSay \"send me number 1\" to get one here." }
                telegram("💻 " + (msg.isEmpty ? "Done." : msg), buttons: buttons)
                DispatchQueue.global().async { call("mac_done", ["id": id, "status": "done", "result": msg]); busy = false }
            }
            if let m = text.firstMatch(of: /^__(confirm|cancel)__ (.+)$/) {
                DispatchQueue.main.async { confirm(String(m.2), m.1 == "confirm", finish) }
            } else {
                DispatchQueue.main.async { run(text, finish) }
            }
            // never stay stuck if a reply never comes
            DispatchQueue.global().asyncAfter(deadline: .now() + 240) { if busy { call("mac_done", ["id": id, "status": "failed", "result": "timed out"]); busy = false } }
        }
        poll.resume()
        pollTimer = poll
    }
    private static var pollTimer: DispatchSourceTimer?
}
