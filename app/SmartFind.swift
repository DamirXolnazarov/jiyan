import AppKit

/// File search that copes with not knowing the file's name: "find the Project Hail Mary movie".
/// 1) names: every meaningful word, initials ("PHM"), small typos; 2) if no name fits, the kind of thing you described
/// (a movie = a big, long video), using Spotlight's metadata (type, duration, size). Shows a short numbered list;
/// "open number 2" opens one.
enum SmartFind {
    struct Hit { var path: String; var score: Double; var size: Int64; var duration: Double?; var why: String }

    static let kinds: [(words: [String], type: String, exts: Set<String>)] = [
        (["movie", "film", "video", "series", "episode", "kino", "фильм", "видео"], "public.movie", ["mkv", "mp4", "mov", "avi", "m4v", "webm", "wmv"]),
        (["song", "music", "track", "album", "audio", "podcast", "qo'shiq", "музык", "песн"], "public.audio", ["mp3", "m4a", "wav", "flac", "aac"]),
        (["photo", "picture", "image", "screenshot", "rasm", "фото"], "public.image", ["jpg", "jpeg", "png", "heic", "gif"]),
        (["presentation", "slides", "deck", "taqdimot", "презентац"], "public.presentation", ["key", "ppt", "pptx"]),
        (["spreadsheet", "sheet", "excel", "table", "jadval", "таблиц"], "public.spreadsheet", ["xls", "xlsx", "numbers", "csv"]),
        (["textbook", "book", "kitob", "учебник", "книг"], "public.content", ["pdf", "epub", "djvu", "mobi"]),
        (["document", "pdf", "essay", "doc", "report", "letter", "notes", "hujjat", "документ"], "public.content", ["pdf", "doc", "docx", "pages", "txt", "rtf", "md"]),
    ]
    static let filler: Set<String> = ["the", "a", "an", "my", "file", "find", "search", "for", "where", "is", "open", "it", "that", "i", "have", "downloaded", "called", "named", "on", "mac", "me", "please", "show", "can", "you", "of"]

    static func run(_ args: [String], _ t: TimeInterval = 8) -> [String] {
        Proc.run("/usr/bin/mdfind", ["-onlyin", NSHomeDirectory()] + args, timeout: t).out.split(separator: "\n").map(String.init)
            .filter { !$0.contains("/Library/") && !$0.contains("/.") && !$0.contains("/node_modules/") && !$0.contains(".app/") }
    }
    static func size(_ p: String) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: p)[.size]) as? NSNumber)?.int64Value ?? 0 }
    static func duration(_ p: String) -> Double? { Double(Proc.run("/usr/bin/mdls", ["-name", "kMDItemDurationSeconds", "-raw", p], timeout: 3).out) }

    static func search(_ query: String) -> [Hit] {
        let q = query.lowercased()
        let words = q.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 2 && !filler.contains($0) }
        let kind = kinds.first { k in k.words.contains { w in q.contains(w) } }
        let nameWords = words.filter { w in !(kind?.words.contains(w) ?? false) && !["hour", "hours", "long", "big", "minute", "minutes", "soat"].contains(w) }
        let initials = nameWords.count >= 3 ? String(nameWords.compactMap { $0.first }) : ""   // only 3+ words: "biggest movies" -> "bm" matched too much
        var hits: [String: Hit] = [:]
        func consider(_ p: String, _ base: Double, _ why: String) {
            let name = URL(fileURLWithPath: p).deletingPathExtension().lastPathComponent.lowercased()
            let parts = name.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            var sc = base
            let matched = nameWords.filter { w in parts.contains { $0 == w || ($0.count >= 4 && w.count >= 4 && editDistance($0, w) <= 1) || $0.hasPrefix(w) } }
            sc += nameWords.isEmpty ? 0 : Double(matched.count) / Double(nameWords.count) * 3
            if let k = kind, k.words.contains(where: { w in q.contains(w) && parts.contains(w) }) { sc += 1.5 }
            if initials.count >= 2, parts.contains(where: { $0 == initials }) || name.hasPrefix(initials) { sc += 2.5 }
            if let k = kind, k.exts.contains(URL(fileURLWithPath: p).pathExtension.lowercased()) { sc += 0.8; if k.words[0] == "textbook", size(p) > 8_000_000 { sc += 0.7 } }
            if sc > (hits[p]?.score ?? -1) { hits[p] = Hit(path: p, score: sc, size: 0, duration: nil, why: matched.isEmpty ? why : "name matches “\(matched.joined(separator: " "))”") }
        }
        // 1) by name: each word, and the initials
        for w in nameWords + (initials.count >= 2 ? [initials] : []) { for p in run(["kMDItemFSName == \"*\(w)*\"cd"]).prefix(60) { consider(p, 0, "name") } }
        // 2) by kind: a movie is a big, long video; also any title stored inside the file
        if let k = kind {
            for p in run(["kMDItemContentTypeTree == \"\(k.type)\""], 10).prefix(400) where k.exts.contains(URL(fileURLWithPath: p).pathExtension.lowercased()) {
                var base = 0.3, why = "a \(k.words[0]) on your Mac"
                if k.type == "public.movie" {
                    let sz = size(p), d = duration(p)
                    if let d, d > 70 * 60 { base += 1.6; why = "a \(Int(d / 3600))h \(Int(d.truncatingRemainder(dividingBy: 3600) / 60))m video" }
                    else if sz > 700_000_000 { base += 1.2; why = "a large video (\(ByteCountFormatter.string(fromByteCount: sz, countStyle: .file)))" }
                    else { continue }   // short clips aren't movies
                }
                consider(p, base, why)
            }
            for w in nameWords { for p in run(["kMDItemTitle == \"*\(w)*\"cd"]).prefix(20) { consider(p, 1, "title inside the file") } }
        }
        // when you said what it is (a movie, a song…), only show that kind
        let pool = kind.map { k in hits.values.filter { k.exts.contains(URL(fileURLWithPath: $0.path).pathExtension.lowercased()) } } ?? Array(hits.values)
        let best = pool.sorted { $0.score > $1.score }.prefix(5)
        return best.map { var h = $0; h.size = size(h.path); h.duration = kind?.type == "public.movie" ? duration(h.path) : nil; return h }
    }

    static func describe(_ h: Hit, _ i: Int) -> String {
        let u = URL(fileURLWithPath: h.path)
        var extra = [ByteCountFormatter.string(fromByteCount: h.size, countStyle: .file)]
        if let d = h.duration, d > 60 { extra.append("\(Int(d / 3600))h \(Int(d.truncatingRemainder(dividingBy: 3600) / 60))m") }
        extra.append("in \(u.deletingLastPathComponent().lastPathComponent)")
        return "\(i). \(u.lastPathComponent) — \(extra.joined(separator: ", "))"
    }
}
