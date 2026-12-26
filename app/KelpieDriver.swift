import AppKit

/// Jiyan's hands for other apps: Kelpie's macOS driver (Apache-2.0, https://github.com/HenriGrimm/Kelpie, unmodified),
/// run as a child process in `--stdio` mode (JSON lines). Being Jiyan's child, it uses Jiyan's Accessibility and
/// Screen Recording permissions. It gives stable element ids, verified presses/typing, and hard limits
/// (password fields, password managers, security settings) enforced inside the driver.
final class KDriver {
    static let shared = KDriver()
    private var proc: Process?
    private var input: FileHandle?
    private var buf = Data()
    private var nextId = 1
    private var waiting: [Int: (DispatchSemaphore, [String: Any]?)] = [:]
    private let lock = NSLock()
    /// labels from the last snapshot, so presses can be checked against send/pay/delete words
    private(set) var lastLabels: [Int: String] = [:]

    static var binary: String? {
        let b = Bundle.main.resourceURL?.appendingPathComponent("bin/KelpieDriver").path
        let dev = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("jiyan/vendor/compare/Kelpie/native/driver-macos/.build/release/KelpieDriver").path
        return [b, dev].compactMap { $0 }.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }
    var available: Bool { Self.binary != nil }

    private func start() -> Bool {
        if proc?.isRunning == true { return true }
        guard let bin = Self.binary else { return false }
        let p = Process(); p.executableURL = URL(fileURLWithPath: bin); p.arguments = ["--stdio"]
        let i = Pipe(), o = Pipe(); p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        o.fileHandleForReading.readabilityHandler = { [weak self] h in self?.read(h.availableData) }
        do { try p.run() } catch { return false }
        proc = p; input = i.fileHandleForWriting
        return true
    }
    private func read(_ d: Data) {
        lock.lock(); buf.append(d)
        while let nl = buf.firstIndex(of: 10) {
            let line = buf.subdata(in: buf.startIndex..<nl); buf.removeSubrange(buf.startIndex...nl)
            if let j = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let id = j["id"] as? Int, let w = waiting[id] {
                waiting[id] = (w.0, j); w.0.signal()
            }
        }
        lock.unlock()
    }

    /// Calls one driver method. Returns (result, error message).
    func call(_ method: String, _ params: [String: Any] = [:], timeout: TimeInterval = 10) -> (Any?, String?) {
        lock.lock(); guard start() else { lock.unlock(); return (nil, "driver unavailable") }
        let id = nextId; nextId += 1
        let sem = DispatchSemaphore(value: 0); waiting[id] = (sem, nil)
        let msg = ["id": id, "method": method, "params": params] as [String: Any]
        let data = (try? JSONSerialization.data(withJSONObject: msg)) ?? Data()
        input?.write(data + Data([10])); lock.unlock()
        let ok = sem.wait(timeout: .now() + timeout) == .success
        lock.lock(); let r = waiting.removeValue(forKey: id)?.1; lock.unlock()
        guard ok, let r else { return (nil, "timed out") }
        if let e = r["error"] as? [String: Any] { return (nil, (e["code"] as? String ?? "error") + ": " + (e["message"] as? String ?? "")) }
        return (r["result"], nil)
    }

    /// The window as a short numbered list the brain can act on: "#12 button “Save”".
    func snapshot(pid: pid_t?) -> String? {
        var p: [String: Any] = ["maxNodes": 300]; if let pid { p["pid"] = Int(pid) }
        guard let r = call("ax.snapshot", p).0 as? [String: Any], let nodes = r["nodes"] as? [[String: Any]] else { return nil }
        let app = (r["app"] as? [String: Any])?["name"] as? String ?? "?"
        var lines: [String] = [], labels: [Int: String] = [:]
        for n in nodes {
            guard let id = n["id"] as? Int, let role = n["role"] as? String else { continue }
            let label = (n["label"] as? String) ?? (n["placeholder"] as? String) ?? ""
            let value = (n["value"] as? String).map { " = “\($0.prefix(60))”" } ?? ""
            let acts = (n["actions"] as? [String]) ?? []
            let interesting = !acts.isEmpty || role.contains("Text") || role.contains("Field") || role == "AXRow" || role == "AXCell" || role == "AXLink"
            guard interesting || (!label.isEmpty && role == "AXStaticText") else { continue }
            labels[id] = label
            lines.append("#\(id) \(role.replacingOccurrences(of: "AX", with: "").lowercased()) “\(label.prefix(70))”\(value)\((n["focused"] as? Bool) == true ? " (focused)" : "")\((n["enabled"] as? Bool) == false ? " (disabled)" : "")")
            if lines.count >= 80 { break }
        }
        lastLabels = labels
        return "FRONT APP: \(app)\nELEMENTS (use their #id):\n" + lines.joined(separator: "\n")
    }

    /// Finds the best element matching words ("Save", "Send") and presses it. nil on success, or a reason.
    func pressText(_ query: String, pid: pid_t?) -> String? {
        var p: [String: Any] = ["query": query, "maxResults": 5]; if let pid { p["pid"] = Int(pid) }
        guard let r = call("ax.find", p).0 as? [String: Any], let nodes = r["nodes"] as? [[String: Any]], !nodes.isEmpty else { return "not found" }
        let pick = nodes.first(where: { (($0["actions"] as? [String]) ?? []).contains("Press") && ($0["enabled"] as? Bool) != false }) ?? nodes[0]
        guard let id = pick["id"] as? Int else { return "not found" }
        let label = (pick["label"] as? String ?? "").lowercased()
        if Capabilities.commitWords.contains(where: { label.contains($0) }) { return "I never press buttons that submit, pay or send: please do that one yourself" }
        let (_, e) = call("ax.perform", ["id": id, "fp": pick["fp"] as Any])
        return e
    }
}
