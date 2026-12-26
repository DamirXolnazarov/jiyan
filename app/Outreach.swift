import AppKit

/// Cold-email tracking and ChatGPT-written batches.
/// Mail is read through Apple Mail (works with Gmail, iCloud, Outlook… whatever account is added in Mail).
/// Batches: Jiyan gives ChatGPT (in Chrome, your own account) the next contacts and your prompt, reads the emails it writes,
/// and saves them as drafts in Mail. It never sends: you review each draft and press Send.
enum Outreach {
    struct Entry: Codable { var email: String; var name: String; var org: String; var sent: String; var status: String; var reply: String = ""; var replyDate: String = "" }
    static var url: URL { dataDir().appendingPathComponent("outreach.json") }
    static var promptURL: URL { dataDir().appendingPathComponent("outreach_prompt.txt") }
    /// Your contact lists (CSV with a header: name,email,…; optional title,university,research_area,status) and send logs.
    static var folder: URL { let u = dataDir().appendingPathComponent("outreach"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }
    static func load() -> [Entry] { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? [] }
    static func save(_ e: [Entry]) { let enc = JSONEncoder(); enc.outputFormatting = .prettyPrinted; try? enc.encode(e).write(to: url, options: .atomic) }

    static func csvRows(_ path: String) -> [[String: String]] {
        guard let t = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        var lines = t.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n").map(String.init); guard !lines.isEmpty else { return [] }   // Excel/Sheets CSVs use CRLF
        func split(_ l: String) -> [String] { var out: [String] = [], cur = "", q = false; for ch in l { if ch == "\"" { q.toggle() } else if ch == "," && !q { out.append(cur); cur = "" } else { cur.append(ch) } }; out.append(cur); return out }
        let head = split(lines.removeFirst()).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        return lines.map { l in var d: [String: String] = [:]; for (i, v) in split(l).enumerated() where i < head.count { d[head[i]] = v }; return d }
    }

    /// Imports send logs from the outreach folder (any CSV whose name contains "sent" or "log": email,name,university,status,date).
    static func importLog() -> Int {
        var list = load(); var known = Set(list.map { $0.email.lowercased() }); var added = 0
        let logs = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".csv") && ($0.contains("sent") || $0.contains("log")) }
        for r in logs.flatMap({ csvRows(folder.appendingPathComponent($0).path) }) where ["SENT", ""].contains((r["status"] ?? "").uppercased()) {
            guard let e = r["email"]?.lowercased(), e.contains("@"), !known.contains(e) else { continue }
            list.append(Entry(email: e, name: r["name"] ?? "", org: r["university"] ?? "", sent: r["date"] ?? "", status: "sent")); known.insert(e); added += 1
        }
        save(list); return added
    }

    /// Reads the last `days` of the inbox through Apple Mail: (unread count, [(sender email, name, subject)]).
    static func inbox(days: Int = 14) -> (unread: Int, msgs: [(email: String, name: String, subject: String)])? {
        let script = ["tell application \"Mail\"", "set d to (current date) - (\(days) * days)", "set out to \"\"", "set u to 0",
                      "repeat with a in accounts", "try", "set b to mailbox \"INBOX\" of a", "set u to u + (unread count of b)",
                      "set msgs to (messages of b whose date received > d)",
                      "repeat with i from 1 to (count of msgs)", "if i > 400 then exit repeat", "set m to item i of msgs",
                      "set out to out & (sender of m) & tab & (subject of m) & linefeed", "end repeat", "end try", "end repeat",
                      "return (u as text) & linefeed & out", "end tell"]
        let r = Proc.run("/usr/bin/osascript", script.flatMap { ["-e", $0] }, timeout: 60); guard r.ok else { jlog("mail read failed: \(r.out.prefix(200))"); return nil }
        var lines = r.out.split(separator: "\n").map(String.init); guard !lines.isEmpty else { return nil }
        let unread = Int(lines.removeFirst()) ?? 0
        let msgs = lines.compactMap { l -> (String, String, String)? in
            let p = l.split(separator: "\t", maxSplits: 1).map(String.init); guard p.count == 2 else { return nil }
            let s = p[0]; let email = s.firstMatch(of: /<([^>]+)>/).map { String($0.1) } ?? s
            let name = s.split(separator: "<").first.map { $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\""))) } ?? ""
            return (email.lowercased(), name, p[1])
        }
        return (unread, msgs)
    }

    /// Marks who replied, and says what needs attention.
    static func sync() -> String? {
        guard let box = inbox() else { return nil }
        var list = load(); var newReplies: [String] = []
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        for i in list.indices where list[i].status != "replied" {
            if let m = box.msgs.first(where: { $0.email == list[i].email }) {
                list[i].status = "replied"; list[i].reply = m.subject; list[i].replyDate = f.string(from: Date()); newReplies.append(list[i].name.isEmpty ? m.email : list[i].name)
            }
        }
        save(list)
        let due = list.filter { $0.status == "sent" && (f.date(from: $0.sent).map { Date().timeIntervalSince($0) > 14 * 86400 } ?? false) }
        var parts = ["\(box.unread) unread email\(box.unread == 1 ? "" : "s")."]
        if !newReplies.isEmpty { parts.append("New replies to your cold emails from " + newReplies.prefix(5).joined(separator: ", ") + (newReplies.count > 5 ? " and \(newReplies.count - 5) more" : "") + ".") }
        let replied = list.filter { $0.status == "replied" }.count
        if !list.isEmpty { parts.append("Outreach: \(list.count) emailed, \(replied) replied.") }
        if !due.isEmpty { parts.append("\(due.count) are two weeks old with no reply: time for one follow-up.") }
        return parts.joined(separator: " ")
    }

    // MARK: ChatGPT batches

    /// Used when outreach_prompt.txt doesn't exist: built from your profile.
    static var defaultPrompt: String {
        let p = loadProfile(); let name = (p["name"] as? String) ?? "me"; let about = (p["about"] as? String) ?? ""
        return """
        Write cold emails for \(name). About \(name): \(about)
        For each person below write one short, specific email (under 150 words): mention their actual work in one concrete sentence, say what \(name) can offer, make one small clear ask, and thank them. No flattery, no clichés.
        Return ONLY a JSON array, no other text: [{"to": "email", "name": "name", "subject": "subject", "body": "email text"}]
        People:
        """
    }
    static func nextContacts(_ n: Int) -> [[String: String]] {
        let done = Set(load().map { $0.email.lowercased() })
        var seen = Set<String>(), out: [[String: String]] = []
        let lists = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".csv") && !$0.contains("sent") && !$0.contains("log") }.sorted()
        for f in lists {
            for r in csvRows(folder.appendingPathComponent(f).path) {
                guard let e = r["email"]?.lowercased(), e.contains("@"), !done.contains(e), !seen.contains(e), !(r["status"] ?? "").lowercased().contains("sent") else { continue }
                seen.insert(e); out.append(r); if out.count >= n { return out }
            }
        }
        return out
    }

    /// Opens ChatGPT in Chrome, asks for the batch, waits for the answer and returns the emails it wrote.
    static func chatgpt(_ prompt: String, progress: (String) -> Void) -> [[String: String]]? {
        NSWorkspace.shared.open(URL(string: "https://chatgpt.com/")!)
        progress("Opening ChatGPT…")
        var ready = false
        for _ in 0..<30 { Thread.sleep(forTimeInterval: 1); if Capabilities.runJS("document.querySelector('#prompt-textarea')?'Y':'N'") == "Y" { ready = true; break } }
        guard ready else { return nil }
        let send = "(function(p){var el=document.querySelector('#prompt-textarea');el.focus();document.execCommand('insertText',false,p);setTimeout(function(){var b=document.querySelector('[data-testid=\"send-button\"]');if(b)b.click()},600);return 'OK'})(\(Capabilities.jsString(prompt)))"
        guard Capabilities.runJS(send) == "OK" else { return nil }
        progress("ChatGPT is writing…")
        Thread.sleep(forTimeInterval: 4)
        var last = ""
        for _ in 0..<120 {   // up to 4 minutes
            Thread.sleep(forTimeInterval: 2)
            let busy = Capabilities.runJS("document.querySelector('[data-testid=\"stop-button\"]')?'B':'I'") == "B"
            let text = Capabilities.runJS("(function(){var a=document.querySelectorAll('[data-message-author-role=\"assistant\"]');return a.length?a[a.length-1].innerText:''})()") ?? ""
            if !busy, !text.isEmpty, text == last { break }
            last = text
        }
        guard let a = last.firstIndex(of: "["), let b = last.lastIndex(of: "]"), a < b,
              let arr = (try? JSONSerialization.jsonObject(with: Data(last[a...b].utf8))) as? [[String: Any]] else { return nil }
        return arr.map { d in d.compactMapValues { $0 as? String } }
    }

    /// Saves one email as a draft in Mail (never sends).
    static func draft(to: String, subject: String, body: String) -> Bool {
        let r = Capabilities.osa(["on run {t, s, b}", "tell application \"Mail\"", "set m to make new outgoing message with properties {subject:s, content:b, visible:false}",
                                  "tell m to make new to recipient at end of to recipients with properties {address:t}", "save m", "end tell", "end run"], args: [to, subject, body])
        return r.ok
    }
}
