import AppKit

/// "Check the requirements and application process for the Blue Ocean competition":
/// find the official page, open it for the user, read it (and its rules/apply/FAQ pages), and summarise.
enum Research {
    static let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    static func get(_ url: URL, timeout: TimeInterval = 12) -> (html: String, final: URL)? {
        var req = URLRequest(url: url); req.timeoutInterval = timeout; req.setValue(ua, forHTTPHeaderField: "User-Agent")
        var out: (String, URL)?; let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { d, r, _ in
            if let d, let s = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) { out = (s, r?.url ?? url) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 1); return out
    }

    /// First real result from DuckDuckGo's plain HTML page (only the search words leave the Mac).
    static func search(_ q: String) -> [URL] {
        guard let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), let u = URL(string: "https://html.duckduckgo.com/html/?q=\(enc)"), let page = get(u)?.html else { return [] }
        let re = try! NSRegularExpression(pattern: "class=\"result__a\"[^>]*href=\"([^\"]+)\"")
        return re.matches(in: page, range: NSRange(page.startIndex..., in: page)).compactMap { m -> URL? in
            guard let r = Range(m.range(at: 1), in: page) else { return nil }
            var h = String(page[r]).replacingOccurrences(of: "&amp;", with: "&")
            if let q = URLComponents(string: h.hasPrefix("//") ? "https:" + h : h)?.queryItems?.first(where: { $0.name == "uddg" })?.value { h = q }
            guard let url = URL(string: h), url.scheme?.hasPrefix("http") == true, !(url.host ?? "").contains("duckduckgo") else { return nil }
            return url
        }
    }

    static func text(_ html: String) -> String {
        var s = html
        for tag in ["script", "style", "noscript", "svg", "nav", "footer"] { s = s.replacingOccurrences(of: "<\(tag)[\\s\\S]*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive]) }
        s = s.replacingOccurrences(of: "<(br|p|div|li|h[1-6]|tr)[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (a, b) in ["&nbsp;": " ", "&amp;": "&", "&quot;": "\"", "&#39;": "'", "&lt;": "<", "&gt;": ">", "&ndash;": "-", "&mdash;": "-"] { s = s.replacingOccurrences(of: a, with: b) }
        s = s.replacingOccurrences(of: "[ \t]+", with: " ", options: .regularExpression).replacingOccurrences(of: "\\s*\n\\s*", with: "\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Same-site links that usually hold the details.
    static func detailLinks(_ html: String, base: URL) -> [URL] {
        let re = try! NSRegularExpression(pattern: "<a[^>]+href=\"([^\"#]+)\"[^>]*>([\\s\\S]{0,120}?)</a>", options: .caseInsensitive)
        let words = ["rule", "requirement", "eligib", "apply", "application", "register", "registration", "deadline", "faq", "guideline", "how-to", "timeline", "dates", "submission"]
        var seen = Set<String>(), out: [URL] = []
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let hr = Range(m.range(at: 1), in: html), let tr = Range(m.range(at: 2), in: html), let u = URL(string: String(html[hr]), relativeTo: base)?.absoluteURL,
                  u.host == base.host, !seen.contains(u.absoluteString) else { continue }
            let hay = (u.absoluteString + " " + text(String(html[tr]))).lowercased()
            if words.contains(where: { hay.contains($0) }) { seen.insert(u.absoluteString); out.append(u) }
            if out.count >= 3 { break }
        }
        return out
    }

    /// Returns (official URL, combined page text) for a topic or address.
    static func gather(_ topic: String) -> (URL, String)? {
        var start: URL?
        if let d = topic.split(separator: " ").first(where: { $0.contains(".") && $0.count > 4 }) { start = URL(string: d.hasPrefix("http") ? String(d) : "https://" + d) }
        if start == nil { start = search(topic + " official site").first ?? search(topic).first }
        guard let s = start, let first = get(s) else { return nil }
        var parts = ["PAGE \(first.final.absoluteString)\n" + String(text(first.html).prefix(6000))]
        for l in detailLinks(first.html, base: first.final) { if let p = get(l, timeout: 8) { parts.append("PAGE \(l.absoluteString)\n" + String(text(p.html).prefix(3500))) } }
        return (first.final, parts.joined(separator: "\n\n"))
    }
}
