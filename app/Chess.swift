import AppKit

// MARK: engine (Stockfish, a separate GPL-3.0 process kept running between questions)

final class ChessEngine {
    static let shared = ChessEngine()
    private var proc: Process?
    private var input: FileHandle?
    private var lines: [String] = []
    private let lock = NSLock()
    private let sem = DispatchSemaphore(value: 0)

    static var binary: String? {
        let b = Bundle.main.resourceURL?.appendingPathComponent("bin/stockfish").path
        return [b, "/opt/homebrew/bin/stockfish", "/usr/local/bin/stockfish"].compactMap { $0 }.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    private func start() -> Bool {
        if proc?.isRunning == true { return true }
        guard let bin = Self.binary else { return false }
        let p = Process(); p.executableURL = URL(fileURLWithPath: bin)
        let i = Pipe(), o = Pipe(); p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            guard let self, let s = String(data: h.availableData, encoding: .utf8), !s.isEmpty else { return }
            self.lock.lock(); self.lines += s.split(separator: "\n").map(String.init); self.lock.unlock(); self.sem.signal()
        }
        do { try p.run() } catch { return false }
        proc = p; input = i.fileHandleForWriting
        send("uci"); _ = wait(for: "uciok", timeout: 5)
        send("setoption name Threads value 4"); send("setoption name Hash value 128"); send("isready"); _ = wait(for: "readyok", timeout: 5)
        return true
    }
    private func send(_ s: String) { input?.write(Data((s + "\n").utf8)) }
    private func wait(for prefix: String, timeout: TimeInterval) -> [String] {
        let end = Date().addingTimeInterval(timeout); var out: [String] = []
        while Date() < end {
            lock.lock(); let got = lines; lines.removeAll(); lock.unlock()
            out += got
            if out.contains(where: { $0.hasPrefix(prefix) }) { return out }
            _ = sem.wait(timeout: .now() + 0.2)
        }
        return out
    }

    struct Result { var move: String; var scoreCp: Int?; var mate: Int?; var pv: [String] }

    func best(fen: String, ms: Int = 1500) -> Result? {
        guard start() else { return nil }
        send("ucinewgame"); send("position fen \(fen)"); send("go movetime \(ms)")
        let out = wait(for: "bestmove", timeout: Double(ms) / 1000 + 5)
        guard let bm = out.last(where: { $0.hasPrefix("bestmove") })?.split(separator: " ").dropFirst().first.map(String.init), bm != "(none)" else { return nil }
        var r = Result(move: bm, scoreCp: nil, mate: nil, pv: [])
        if let info = out.last(where: { $0.hasPrefix("info") && $0.contains(" pv ") }) {
            let t = info.split(separator: " ").map(String.init)
            if let i = t.firstIndex(of: "cp"), i + 1 < t.count { r.scoreCp = Int(t[i + 1]) }
            if let i = t.firstIndex(of: "mate"), i + 1 < t.count { r.mate = Int(t[i + 1]) }
            if let i = t.firstIndex(of: "pv") { r.pv = Array(t[(i + 1)...].prefix(6)) }
        }
        return r
    }

    /// Legal moves in UCI form ("e2e4", "e7e8q") from Stockfish's perft 1.
    func legal(fen: String) -> [String] {
        guard start() else { return [] }
        send("position fen \(fen)"); send("go perft 1")
        return wait(for: "Nodes searched", timeout: 5).compactMap { l -> String? in
            let parts = l.split(separator: ":"); guard parts.count == 2, parts[0].count >= 4, parts[0].count <= 5 else { return nil }
            let m = String(parts[0]); return m.range(of: "^[a-h][1-8][a-h][1-8][qrbn]?$", options: .regularExpression) != nil ? m : nil
        }
    }
}

// MARK: board model

struct ChessBoard {
    /// rows[0] is rank 8, rows[7] is rank 1; "P" white pawn, "p" black pawn, nil empty.
    var rows: [[Character?]] = Array(repeating: Array(repeating: nil, count: 8), count: 8)
    var whiteToMove = true
    var whiteAtBottom = true

    static func idx(_ sq: String) -> (r: Int, f: Int)? {
        let c = Array(sq); guard c.count == 2, let f = "abcdefgh".firstIndex(of: c[0]), let rank = Int(String(c[1])), (1...8).contains(rank) else { return nil }
        return (8 - rank, "abcdefgh".distance(from: "abcdefgh".startIndex, to: f))
    }
    func at(_ sq: String) -> Character? { Self.idx(sq).flatMap { rows[$0.r][$0.f] } }

    var placement: String {
        rows.map { row -> String in
            var s = "", n = 0
            for c in row { if let c { if n > 0 { s += "\(n)"; n = 0 }; s.append(c) } else { n += 1 } }
            return n > 0 ? s + "\(n)" : s
        }.joined(separator: "/")
    }
    /// Castling rights are guessed from kings and rooks still on their starting squares; en passant is unknown.
    var fen: String {
        var c = ""
        if at("e1") == "K" { if at("h1") == "R" { c += "K" }; if at("a1") == "R" { c += "Q" } }
        if at("e8") == "k" { if at("h8") == "r" { c += "k" }; if at("a8") == "r" { c += "q" } }
        return "\(placement) \(whiteToMove ? "w" : "b") \(c.isEmpty ? "-" : c) - 0 1"
    }
    var pieceCount: Int { rows.flatMap { $0 }.compactMap { $0 }.count }
    var looksValid: Bool { rows.flatMap { $0 }.filter { $0 == "K" }.count == 1 && rows.flatMap { $0 }.filter { $0 == "k" }.count == 1 }

    static let names: [Character: String] = ["k": "king", "q": "queen", "r": "rook", "b": "bishop", "n": "knight", "p": "pawn"]
    /// "knight to f3", "pawn takes d5", "castles short"
    func spoken(_ uci: String) -> String {
        let from = String(uci.prefix(2)), to = String(uci.dropFirst(2).prefix(2))
        guard let p = at(from) else { return uci }
        let kind = Character(p.lowercased())
        if kind == "k" && abs((Self.idx(from)?.f ?? 0) - (Self.idx(to)?.f ?? 0)) == 2 { return to.hasPrefix("g") ? "castle short" : "castle long" }
        let promo = uci.count == 5 ? ", promote to \(Self.names[Character(String(uci.last!))] ?? "queen")" : ""
        return "\(Self.names[kind] ?? "piece") \(at(to) != nil ? "takes" : "to") \(to)\(promo)"
    }
}

// MARK: where the board is on screen and how to read it

struct BoardOnScreen {
    var board: ChessBoard
    var rect: CGRect          // screen points, top-left origin
    var source: String        // "lichess", "chess.com", "screen"
    func center(_ sq: String) -> CGPoint? {
        guard let i = ChessBoard.idx(sq) else { return nil }
        let s = rect.width / 8
        let col = board.whiteAtBottom ? i.f : 7 - i.f, row = board.whiteAtBottom ? i.r : 7 - i.r
        return CGPoint(x: rect.minX + (CGFloat(col) + 0.5) * s, y: rect.minY + (CGFloat(row) + 0.5) * s)
    }
}

enum ChessReader {
    // --- 1) chess websites: read the exact position from the page (needs "Allow JavaScript from Apple Events") ---
    static var domScript: String {
        (Bundle.main.resourceURL.flatMap { try? String(contentsOf: $0.appendingPathComponent("ui/chess_dom.js"), encoding: .utf8) }) ?? ""
    }
    static func fromBrowser() -> BoardOnScreen? {
        let js = domScript; guard !js.isEmpty, let out = Capabilities.runJS(js), let j = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any],
              let pieces = j["pieces"] as? [[String: Any]], let r = j["rect"] as? [String: Double] else { return nil }
        var b = ChessBoard(); b.whiteAtBottom = (j["orientation"] as? String) != "black"
        for p in pieces { if let sq = p["sq"] as? String, let c = (p["p"] as? String)?.first, let i = ChessBoard.idx(sq) { b.rows[i.r][i.f] = c } }
        if let ply = j["ply"] as? Int, ply >= 0 { b.whiteToMove = ply % 2 == 0 } else { b.whiteToMove = b.whiteAtBottom }
        let rect = CGRect(x: r["x"] ?? 0, y: r["y"] ?? 0, width: r["w"] ?? 0, height: r["h"] ?? 0)
        guard b.looksValid, rect.width > 50 else { return nil }
        return BoardOnScreen(board: b, rect: rect, source: (j["site"] as? String) ?? "web")
    }

    // --- 2) any app: a picture of the board, read with templates learned from the starting position ("training") ---
    struct Calibration: Codable { var rect: [Double]; var whiteAtBottom: Bool; var templates: [String: [Float]]; var emptyThreshold: Float }
    static var calURL: URL { dataDir().appendingPathComponent("chess/calibration.json") }
    static func loadCal() -> Calibration? { (try? Data(contentsOf: calURL)).flatMap { try? JSONDecoder().decode(Calibration.self, from: $0) } }

    static let N = 32
    /// Edge map of one square (background-colour independent), normalised for correlation.
    /// How much "drawing" is in a square: near zero on an empty square, high where a piece is.
    static func energy(_ img: CGImage, _ r: CGRect) -> Float {
        let inset = r.insetBy(dx: r.width * 0.12, dy: r.height * 0.12)
        guard let crop = img.cropping(to: inset) else { return 0 }
        var px = [UInt8](repeating: 0, count: N * N)
        guard let ctx = CGContext(data: &px, width: N, height: N, bitsPerComponent: 8, bytesPerRow: N, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: N, height: N))
        let v = px.map { Float($0) }, m = v.reduce(0, +) / Float(v.count)
        return (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Float(v.count)).squareRoot()   // spread of brightness: flat colour = empty
    }

    static func features(_ img: CGImage, _ r: CGRect) -> [Float] {
        let inset = r.insetBy(dx: r.width * 0.08, dy: r.height * 0.08)
        guard let crop = img.cropping(to: inset) else { return [] }
        let cs = CGColorSpaceCreateDeviceGray()
        var px = [UInt8](repeating: 0, count: N * N)
        guard let ctx = CGContext(data: &px, width: N, height: N, bitsPerComponent: 8, bytesPerRow: N, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        ctx.interpolationQuality = .medium; ctx.draw(crop, in: CGRect(x: 0, y: 0, width: N, height: N))
        var g = [Float](repeating: 0, count: N * N)
        for y in 1..<(N - 1) { for x in 1..<(N - 1) {
            let i = y * N + x
            let gx = Float(px[i + 1]) - Float(px[i - 1]), gy = Float(px[i + N]) - Float(px[i - N])
            g[i] = (gx * gx + gy * gy).squareRoot()
        } }
        // brightness of the piece body matters too (white vs black pieces): append a coarse 8x8 brightness map
        var b = [Float](repeating: 0, count: 64)
        for y in 0..<N { for x in 0..<N { b[(y / 4) * 8 + x / 4] += Float(px[y * N + x]) / 16 } }
        return normalise(g) + normalise(b).map { $0 * 0.6 }
    }
    static func normalise(_ v: [Float]) -> [Float] {
        let m = v.reduce(0, +) / Float(max(1, v.count)); let d = v.map { $0 - m }
        let s = (d.reduce(0) { $0 + $1 * $1 } / Float(max(1, v.count))).squareRoot()
        return s < 1e-3 ? d.map { _ in 0 } : d.map { $0 / s }
    }
    static func corr(_ a: [Float], _ b: [Float]) -> Float { guard a.count == b.count, !a.isEmpty else { return -1 }; return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } / Float(a.count) }

    /// Image pixels per screen point, plus the square rects in pixels.
    static func squares(_ img: CGImage, _ rectPts: CGRect, screenWidth: CGFloat) -> [[CGRect]] {
        let k = CGFloat(img.width) / screenWidth, s = rectPts.width * k / 8
        return (0..<8).map { row in (0..<8).map { col in CGRect(x: rectPts.minX * k + CGFloat(col) * s, y: rectPts.minY * k + CGFloat(row) * s, width: s, height: s) } }
    }

    static let start: [[Character?]] = {
        let back: [Character] = ["r", "n", "b", "q", "k", "b", "n", "r"]
        var r: [[Character?]] = Array(repeating: Array(repeating: nil, count: 8), count: 8)
        for f in 0..<8 { r[0][f] = back[f]; r[1][f] = "p"; r[6][f] = "P"; r[7][f] = Character(String(back[f]).uppercased()) }
        return r
    }()

    /// Learn what each piece looks like from a picture of the starting position. Returns a reason on failure.
    static func calibrate(image: CGImage, rect: CGRect, screenWidth: CGFloat) -> String? {
        let sq = squares(image, rect, screenWidth: screenWidth)
        // which side is at the bottom: white pieces are brighter than black ones
        func bright(_ row: Int) -> Float {
            var t: Float = 0
            for col in 0..<8 { if let c = image.cropping(to: sq[row][col].insetBy(dx: sq[row][col].width * 0.3, dy: sq[row][col].height * 0.3)) { t += meanBrightness(c) } }
            return t
        }
        let whiteBottom = bright(7) + bright(6) >= bright(0) + bright(1)
        var samples: [String: [[Float]]] = [:]
        var emptyE: [Float] = [], pieceE: [Float] = []
        for row in 0..<8 { for col in 0..<8 {
            let (r, f) = whiteBottom ? (row, col) : (7 - row, 7 - col)
            let key = start[r][f].map(String.init) ?? (((r + f) % 2 == 0) ? "light" : "dark")
            samples[key, default: []].append(features(image, sq[row][col]))
            let e = energy(image, sq[row][col]); if start[r][f] == nil { emptyE.append(e) } else { pieceE.append(e) }
        } }
        guard let eMax = emptyE.max(), let pMin = pieceE.min(), pMin > eMax else { return "(I can't tell empty squares from pieces on this board: try a plainer board theme)" }
        let threshold = max(1, (max(eMax, 0.5) * pMin).squareRoot())
        var templates: [String: [Float]] = [:]
        for (k, v) in samples { guard let first = v.first else { continue }; templates[k] = (0..<first.count).map { i in v.reduce(0) { $0 + $1[i] } / Float(v.count) } }
        guard templates.count == 14 else { return "(I couldn't learn all the pieces: is the board in the starting position?)" }
        let cal = Calibration(rect: [rect.minX, rect.minY, rect.width, rect.height], whiteAtBottom: whiteBottom, templates: templates, emptyThreshold: threshold)
        try? FileManager.default.createDirectory(at: calURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(cal).write(to: calURL)
        return nil
    }
    static func meanBrightness(_ c: CGImage) -> Float {
        var px = [UInt8](repeating: 0, count: 64)
        guard let ctx = CGContext(data: &px, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        ctx.draw(c, in: CGRect(x: 0, y: 0, width: 8, height: 8)); return Float(px.reduce(0) { $0 + Int($1) }) / 64
    }

    static func fromImage(_ image: CGImage, screenWidth: CGFloat, cal: Calibration) -> BoardOnScreen {
        let rect = CGRect(x: cal.rect[0], y: cal.rect[1], width: cal.rect[2], height: cal.rect[3])
        let sq = squares(image, rect, screenWidth: screenWidth)
        var b = ChessBoard(); b.whiteAtBottom = cal.whiteAtBottom; b.whiteToMove = cal.whiteAtBottom
        for row in 0..<8 { for col in 0..<8 {
            let (r, c) = cal.whiteAtBottom ? (row, col) : (7 - row, 7 - col)
            if energy(image, sq[row][col]) < cal.emptyThreshold { b.rows[r][c] = nil; continue }
            let f = features(image, sq[row][col])
            b.rows[r][c] = cal.templates.filter { $0.key != "light" && $0.key != "dark" }.max(by: { corr(f, $0.value) < corr(f, $1.value) })?.key.first
        } }
        return BoardOnScreen(board: b, rect: rect, source: "screen")
    }

    static func fromScreen() -> BoardOnScreen? {
        guard let cal = loadCal(), CGPreflightScreenCaptureAccess() else { return nil }
        let path = NSTemporaryDirectory() + "jiyan-chess-\(UUID().uuidString).png"
        Proc.run("/usr/sbin/screencapture", ["-x", "-m", "-t", "png", path]); defer { try? FileManager.default.removeItem(atPath: path) }
        guard let img = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil), let screen = NSScreen.screens.first else { return nil }
        return fromImage(img, screenWidth: screen.frame.width, cal: cal)
    }

    /// The board in front of the user: a chess website first (exact), then the trained screen reader.
    static func current() -> BoardOnScreen? {
        if Capabilities.browserName() != nil, let b = fromBrowser() { return b }   // a chess site open in Chrome/Safari: exact position
        return fromScreen()
    }
}

// MARK: understanding spoken moves

enum MoveParser {
    static let pieceWords: [String: Character] = [
        "knight": "n", "night": "n", "horse": "n", "bishop": "b", "rook": "r", "castle rook": "r", "queen": "q", "king": "k", "pawn": "p",
        "ot": "n", "fil": "b", "ruh": "r", "tura": "r", "farzin": "q", "vazir": "q", "shoh": "k", "piyoda": "p",
        "конь": "n", "слон": "b", "ладья": "r", "ферзь": "q", "король": "k", "пешка": "p",
    ]
    static let numberWords = ["one": "1", "two": "2", "three": "3", "four": "4", "for": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "ate": "8"]

    /// Normalises speech ("E 4", "e four", "knight to F3") and returns the legal UCI move it means, or a question.
    static func resolve(_ text: String, board: ChessBoard, legal: [String]) -> (move: String?, problem: String?) {
        var t = " " + text.lowercased().replacingOccurrences(of: "-", with: " ") + " "
        for (w, d) in numberWords { t = t.replacingOccurrences(of: " \(w) ", with: " \(d) ") }
        t = t.replacingOccurrences(of: "([a-h])\\s+([1-8])", with: "$1$2", options: .regularExpression)
        let re = try! NSRegularExpression(pattern: "[a-h][1-8]")
        let squares = re.matches(in: t, range: NSRange(t.startIndex..., in: t)).compactMap { Range($0.range, in: t).map { String(t[$0]) } }
        let mine = legal.filter { m in let p = board.at(String(m.prefix(2))); return p.map { $0.isUppercase == board.whiteToMove } ?? false }
        if t.contains("castle") || t.contains("castles") || t.contains("o o") || t.contains("рокировк") || t.contains("rokirovka") {
            let long = t.contains("long") || t.contains("queen side") || t.contains("queenside") || t.contains("длинн") || t.contains("uzun")
            let target = board.whiteToMove ? (long ? "e1c1" : "e1g1") : (long ? "e8c8" : "e8g8")
            return mine.contains(target) ? (target, nil) : (nil, "Castling isn't legal here.")
        }
        let promo = t.contains("queen") && squares.count >= 1 && (squares.last!.hasSuffix("8") || squares.last!.hasSuffix("1")) && t.contains("promot") ? "q" : ""
        if squares.count >= 2 {
            let m = squares[0] + squares[1]
            if let hit = mine.first(where: { $0 == m || $0 == m + "q" }) { return (promo.isEmpty ? hit : m + promo, nil) }
            return (nil, "\(squares[0]) to \(squares[1]) isn't a legal move.")
        }
        guard let to = squares.last else { return (nil, "Say the move like “knight to f3” or “e2 e4”.") }
        let kind = pieceWords.first(where: { t.contains(" \($0.key) ") })?.value ?? "p"
        let cands = mine.filter { m -> Bool in
            guard String(m.dropFirst(2).prefix(2)) == to, let p = board.at(String(m.prefix(2))) else { return false }
            return Character(String(p).lowercased()) == kind
        }
        let unique = Array(Set(cands.map { String($0.prefix(4)) }))
        if unique.count == 1 { return (unique[0] + (cands.contains(unique[0] + "q") ? "q" : ""), nil) }
        if unique.isEmpty { return (nil, "No \(ChessBoard.names[kind] ?? "piece") can go to \(to).") }
        return (nil, "Which one? " + unique.map { String($0.prefix(2)) }.joined(separator: " or ") + ".")
    }
}

// MARK: actions

enum Chess {
    static var pendingCalibration: CGRect?      // top-left point recorded, waiting for bottom-right
    static var calStep = 0

    static func mouseTopLeft() -> CGPoint { let p = NSEvent.mouseLocation, h = NSScreen.screens.first?.frame.height ?? 0; return CGPoint(x: p.x, y: h - p.y) }

    static func play(_ uci: String, on b: BoardOnScreen) {
        guard let a = b.center(String(uci.prefix(2))), let c = b.center(String(uci.dropFirst(2).prefix(2))) else { return }
        Capabilities.focusTarget()
        Capabilities.clickAt(a); Thread.sleep(forTimeInterval: 0.25); Capabilities.clickAt(c)
        if uci.count == 5 { Thread.sleep(forTimeInterval: 0.4); Capabilities.clickAt(c) }   // the queen is the first choice in the promotion picker
    }

    static func register() {
        Executor.register("chess_best", describe: { _ in "Find the best move on the board" }) { a, x in
            if x.dry { print("DRY chess_best"); return nil }
            guard let b = ChessReader.current() else { return noBoard() }
            var board = b.board
            if let side = a.s("side") { board.whiteToMove = side == "white" }
            guard board.looksValid else { return "(I can see a board but not a legal position: say “calibrate chess” on the starting position to retrain me)" }
            guard let r = ChessEngine.shared.best(fen: board.fen, ms: 1500) else { return "(The chess engine didn't answer)" }
            var eval = ""
            if let m = r.mate { eval = m > 0 ? "mate in \(m)" : "you get mated in \(-m)" }
            else if let cp = r.scoreCp {
                let w = Double(cp) / 100 * (board.whiteToMove ? 1 : -1)   // engine scores are for the side to move; say it from White's side
                eval = abs(w) < 0.3 ? "about equal" : String(format: "%@ is better by %.1f", w > 0 ? "White" : "Black", abs(w))
            }
            if a.args["play"] as? Bool == true { play(r.move, on: BoardOnScreen(board: board, rect: b.rect, source: b.source)) }
            return "Best move: \(board.spoken(r.move))." + (eval.isEmpty ? "" : " \(eval.prefix(1).uppercased() + eval.dropFirst()).")
        }
        Executor.register("chess_move", describe: { "Play the move “\($0.s("move") ?? "")”" }) { a, x in
            if x.dry { print("DRY chess_move \(a.s("move") ?? "")"); return nil }
            guard Capabilities.trusted else { return Capabilities.needAX }
            guard let b = ChessReader.current() else { return noBoard() }
            var board = b.board
            if let side = a.s("side") { board.whiteToMove = side == "white" }
            let legal = ChessEngine.shared.legal(fen: board.fen)
            let (m, problem) = MoveParser.resolve(a.s("move") ?? "", board: board, legal: legal)
            guard let m else { return "(\(problem ?? "I didn't understand the move"))" }
            play(m, on: BoardOnScreen(board: board, rect: b.rect, source: b.source))
            return "Played \(board.spoken(m))."
        }
        Executor.register("chess_calibrate", describe: { _ in "Learn the chess board on screen" }) { _, _ in
            guard CGPreflightScreenCaptureAccess() else { CGRequestScreenCaptureAccess(); return "(I need Screen Recording permission to see the board)" }
            calStep = 1; pendingCalibration = nil
            return "Set the board to the starting position. Put the mouse on the top-left corner of the board and say “here”."
        }
        Executor.register("chess_here", describe: { _ in "Mark a board corner" }) { _, _ in
            let p = mouseTopLeft()
            if calStep == 1 { pendingCalibration = CGRect(origin: p, size: .zero); calStep = 2; return "Now the bottom-right corner, and say “here”." }
            guard calStep == 2, let tl = pendingCalibration?.origin else { return "(Say “calibrate chess” first)" }
            calStep = 0
            let side = min(p.x - tl.x, p.y - tl.y)
            guard side > 80 else { return "(That board looks too small: try again with “calibrate chess”)" }
            let rect = CGRect(x: tl.x, y: tl.y, width: side, height: side)
            let path = NSTemporaryDirectory() + "jiyan-cal-\(UUID().uuidString).png"
            Proc.run("/usr/sbin/screencapture", ["-x", "-m", "-t", "png", path]); defer { try? FileManager.default.removeItem(atPath: path) }
            guard let img = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil), let screen = NSScreen.screens.first else { return "(I couldn't take a picture of the screen)" }
            if let why = ChessReader.calibrate(image: img, rect: rect, screenWidth: screen.frame.width) { return why }
            return "Learned this board. Ask me for the best move, or tell me a move to play."
        }
    }
    static func noBoard() -> String {
        "(I can't see a board. On Lichess or Chess.com allow JavaScript from Apple Events in the browser; for any other app, open the starting position and say “calibrate chess”.)"
    }
}
