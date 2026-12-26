import AppKit

/// Once a day, downloads a tiny latest.json from the newest GitHub release to see whether a newer version exists.
/// Nothing about you is sent (no ID, no usage); GitHub counts the download, which is how the author can see roughly
/// how many copies are in use. Turn it off in Settings ("Check for updates").
enum Update {
    static let feed = URL(string: "https://github.com/DamirXolnazarov/jiyan/releases/latest/download/latest.json")!
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    static var available: (version: String, url: URL)?

    static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) { let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0; if p != q { return p > q } }
        return false
    }
    static func check(_ done: @escaping () -> Void) {
        guard Settings.shared.d.checkUpdates else { return }
        var req = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("Jiyan/\(current)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let v = j["version"] as? String, let u = (j["url"] as? String).flatMap(URL.init(string:)) else { return }
            jlog("update check: latest \(v), running \(current)")
            if newer(v, than: current) { available = (v, u); DispatchQueue.main.async(execute: done) }
        }.resume()
    }
    /// Checks now and then every 24 hours.
    static func schedule(_ done: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { check(done) }
        Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { _ in check(done) }
    }
}
