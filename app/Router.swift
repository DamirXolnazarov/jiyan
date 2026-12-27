import Foundation

struct Route {
    var acts: [Act] = []
    var display: String
    var spoken: String?
    var special: String?        // "stop" | "mute"
}

/// Local command router: the common commands (English, Uzbek Latin/Cyrillic, Russian) are handled here with no AI model,
/// so they answer in milliseconds. Anything it is not sure about returns nil and goes to the brain.
final class Router {
    let tracker: Tracker
    init(tracker: Tracker) { self.tracker = tracker }

    // MARK: normalisation

    private static let cyr: [Character: String] = ["а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "yo", "ж": "j", "з": "z", "и": "i", "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f", "х": "x", "ц": "ts", "ч": "ch", "ш": "sh", "ъ": "'", "ы": "i", "ь": "", "э": "e", "ю": "yu", "я": "ya", "ў": "o'", "қ": "q", "ғ": "g'", "ҳ": "h"]

    static func spokenDate(_ d: Date, _ timed: Bool) -> String {
        let cal = Calendar.current, f = DateFormatter()
        f.dateFormat = cal.component(.minute, from: d) == 0 ? "h a" : "h:mm a"
        let day = cal.isDateInToday(d) ? "today" : cal.isDateInTomorrow(d) ? "tomorrow" : { let g = DateFormatter(); g.dateFormat = "EEEE d MMMM"; return g.string(from: d) }()
        return timed ? "\(day) at \(f.string(from: d))" : day
    }
    static func norm(_ s: String) -> String {
        var t = s.lowercased()
        for c in ["ʻ", "ʼ", "‘", "’", "`", "´"] { t = t.replacingOccurrences(of: c, with: "'") }
        t = t.map { ch -> Character? in ch.isLetter || ch.isNumber || ch == "'" || ch == "." ? ch : " " }.compactMap { $0 }.map(String.init).joined()
        // keep dots only inside words (youtube.com), drop sentence punctuation
        return t.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
    /// Uzbek written in Cyrillic, transliterated so the Latin keywords match. Only applied when Uzbek-only letters appear.
    static func uzLatin(_ s: String) -> String { String(s.flatMap { cyr[$0].map { Array($0) } ?? [$0] }) }

    static let teachNoComma = try! NSRegularExpression(pattern: "(?:when|if|whenever)\\s+i\\s+say\\s+[\"“']?(.+?)[\"”']?\\s+((?:open|close|quit|mute|unmute|turn|set|play|pause|search|add|click|type|scroll|launch|start|och|yop|ovoz)\\b.+)", options: .caseInsensitive)
    static let teachPattern = try! NSRegularExpression(pattern: "(?:when|if|whenever)\\s+i\\s+say\\s+[\"“']?(.+?)[\"”']?\\s*(?:,|\\bthen\\b|\\byou\\b|\\bplease\\b|\\bjust\\b|\\bI want you to\\b)\\s*(?:to\\s+)?(.+)", options: .caseInsensitive)

    // MARK: vocab (stems; a token matches when it starts with one)

    private let wOpen = ["och", "ochib", "ishga", "open", "launch", "start", "открой", "открыть", "запусти", "включи"]
    private let wClose = ["yop", "close", "hide", "yashir", "закрой", "закрыть", "скрой"]
    private let wSearch = ["qidir", "izla", "search", "google", "найди", "поищи", "загугли"]
    private let wAdd = ["qo'sh", "qosh", "add", "new", "yarat", "create", "добавь", "создай", "запиши", "yangi"]
    private let wTask = ["vazifa", "task", "todo", "reja", "задач", "дело"]
    private let wDone = ["bajarildi", "bajardim", "tugatdim", "tugadi", "done", "finished", "complete", "готово", "выполнен", "сделал", "сделано"]
    private let wList = ["nima", "what's", "whats", "list", "show", "vazifalar", "что", "список", "ko'rsat", "korsat", "qanday"]
    private let sites: [String: String] = ["youtube": "https://www.youtube.com", "gmail": "https://mail.google.com", "google": "https://www.google.com", "github": "https://github.com", "maps": "https://maps.google.com", "chatgpt": "https://chatgpt.com", "claude": "https://claude.ai", "wikipedia": "https://wikipedia.org", "instagram": "https://instagram.com", "linkedin": "https://linkedin.com"]

    private func has(_ toks: [String], _ stems: [String]) -> Bool { toks.contains { t in stems.contains { t.hasPrefix($0) } } }
    private func exact(_ toks: [String], _ words: [String]) -> Bool { toks.contains { words.contains($0) } }

    // MARK: routing

    func route(_ raw: String) -> Route? {
        let lang = detectLang(raw)
        var text = Self.norm(raw)
        if raw.range(of: "[ўқғҳЎҚҒҲ]", options: .regularExpression) != nil { text = Self.norm(Self.uzLatin(raw.lowercased())) }
        let toks = text.split(separator: " ").map(String.init)
        guard !toks.isEmpty, toks.count <= 14 else { return nil }
        let joined = " " + text + " "
        func r(_ en: String, _ uz: String, _ ru: String, _ acts: [Act] = [], speak: Bool = false) -> Route {
            let m = L(en, uz, ru, lang); return Route(acts: acts, display: m, spoken: m)
        }

        // taught phrases first: they are the user's own shortcuts
        if let al = Aliases.match(text) { let m = L("OK.", "Xo'p.", "Хорошо.", lang); return Route(acts: al.acts, display: m, spoken: m) }

        // the evening: "I'm done for today", "goodnight"
        let lraw = raw.lowercased().replacingOccurrences(of: "’", with: "'")
        if lraw.firstMatch(of: /\b(i'?m|i am) (done|finished|off) (for )?(today|tonight|the day|the night)\b/) != nil || lraw.firstMatch(of: /^(\W*(jiyan|jarvis)\W*)?(good ?night|that'?s it for today|i'?m going to (bed|sleep))\b/) != nil {
            return Route(acts: [Act("evening")], display: "", spoken: "")
        }
        // "wake me at 7:30", "remind me at 8 pm to call Mom"
        if let m = lraw.firstMatch(of: /\b(wake me(?: up)?|set (?:an |my )?alarm|remind me)(?: tomorrow)? (?:at|for) (\d{1,2})(?:[:.](\d{2})| (\d{2})(?!\d))? ?(a\.? ?m\.?|p\.? ?m\.?)?(?: tomorrow)?(?: to (.+?))?[.!]?$/) {
            var args: [String: Any] = ["h": Int(m.2) ?? 0, "m": Int(m.3 ?? m.4 ?? "0") ?? 0, "morning": !m.1.hasPrefix("remind")]
            if let a = m.5 { args["ampm"] = String(a).replacingOccurrences(of: ".", with: "").replacingOccurrences(of: " ", with: "") }
            if let t = m.6 { args["text"] = "Reminder: " + String(t) }
            return Route(acts: [Act("wake_at", args)], display: "", spoken: "")
        }
        // "open it" right after Jiyan mentioned something (a deadline)
        let bare = text.replacingOccurrences(of: #"^((ugh|okay|ok|fine|alright|yes|yeah|uh|um|so|then|ha|and)\s+)+"#, with: "", options: .regularExpression)
        if Evening.mentioned != nil, Date().timeIntervalSince(Evening.mentionedAt) < 300, Evening.mentionedAt > Capabilities.foundAt,
           ["open it", "open it up", "open that", "open the file", "open the document", "show me", "show it", "och", "ochib ber", "открой", "открой его"].contains(bare) {
            return r("Opening it.", "Ochyapman.", "Открываю.", [Act("open_mentioned")])
        }
        // "like this video" (the post open in the browser)
        if lraw.firstMatch(of: /\blike (this|the|that) (video|post|reel|photo|short)\b/) != nil, lraw.firstMatch(of: /\b(do|did|would) you like|\bi like\b/) == nil {
            return r("Liking it.", "Layk bosyapman.", "Ставлю лайк.", [Act("like_post")])
        }
        // "text Aziz I can't come tonight"
        if let m = raw.firstMatch(of: /^(?:\W*(?:jiyan|jarvis)\W+)?(?:text|message|tell|write to) ([A-Za-zА-Яа-яЁёʻ'’-]{2,20})(?: on telegram)?[,:]? (?:that |saying )?(.{2,300}?)[.!]?$/.ignoresCase()),
           !["me", "him", "her", "them", "it", "everyone", "the", "my", "a"].contains(m.1.lowercased()) {
            var msg = String(m.2); msg = msg.prefix(1).uppercased() + msg.dropFirst()
            return Route(acts: [Act("telegram_message", ["to": String(m.1), "text": msg])], display: "Send it?", spoken: "Send it?")
        }
        // teaching: "when I say study mode, open Notes and mute the volume"
        if let m = Self.teachPattern.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) ?? Self.teachNoComma.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let pr = Range(m.range(at: 1), in: raw), let cr = Range(m.range(at: 2), in: raw) {
            let phrase = Self.norm(String(raw[pr])), command = String(raw[cr]).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
            if !phrase.isEmpty && !command.isEmpty { return Route(acts: [Act("teach", ["phrase": phrase, "command": command])], display: "", spoken: "") }
        }
        if toks.first == "forget" || toks.first == "unut" || toks.first == "забудь", toks.count >= 2 {
            let ph = toks.dropFirst().filter { !["the", "command", "phrase", "called"].contains($0) }.joined(separator: " ")
            if !ph.isEmpty { return r("Forgotten.", "Unutdim.", "Забыл.", [Act("forget_alias", ["phrase": ph])]) }
        }
        // preferences: "remember that I like short answers", "I prefer ...", "call me ..."
        if toks.first == "remember" || toks.first == "eslab" || toks.first == "запомни" || (toks.first == "i" && toks.count > 2 && ["prefer", "like", "hate", "want", "always", "never"].contains(toks[1])) || (toks.first == "call" && toks.count >= 3 && toks[1] == "me") {
            let note = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return r("I'll remember that.", "Eslab qoldim.", "Запомнил.", [Act("remember_pref", ["text": note])])
        }

        // stop / mute (never need a model)
        if toks.count <= 2, exact(toks, ["stop", "to'xta", "toxta", "bas", "стоп", "хватит", "jim"]) { return Route(display: "", special: "stop") }
        if has(toks, ["mikrofon", "mic", "микрофон"]) && has(toks, ["o'chir", "ochir", "mute", "выключ", "отключ"]) { return Route(display: L("Microphone muted.", "Mikrofon o'chirildi.", "Микрофон выключен.", lang), special: "mute") }

        // read the screen (needs the vision pass)
        if (has(toks, ["ekran", "screen", "экран"])) && has(toks, ["o'qi", "oqi", "read", "look", "ko'r", "tushuntir", "explain", "what's", "whats", "nima", "прочитай", "посмотри", "что", "объясни"]) {
            return r("Let me look.", "Qarab ko'raman.", "Сейчас посмотрю.", [Act("look_screen")], speak: true)
        }

        // "write a message for them" / "reply to this": read the open chat, draft, offer to type it
        if (has(toks, ["write", "draft", "compose", "reply", "respond", "answer", "yoz", "javob", "напиши", "ответь", "ответить"])) && (has(toks, ["them", "him", "her", "this", "message", "text", "reply", "it", "unga", "bunga", "xabar", "ему", "ей", "им", "это", "сообщение"])) && !has(toks, ["telegram", "email", "gmail", "whatsapp"]) && (has(toks, ["them", "him", "her", "this", "unga", "bunga", "ему", "ей", "им", "это", "reply", "javob", "ответь"])) {
            return r("Reading the chat…", "Chatni o'qiyapman…", "Читаю чат…", [Act("read_app")])
        }

        // "open my SuMAC application": an application in the tracker whose note starts with its link opens that link directly
        if has(toks, ["open", "och", "открой"]) && !has(toks, ["check", "requirement", "deadline", "research"]) {
            let skip: Set<String> = ["open", "och", "открой", "my", "the", "application", "applications", "apply", "page", "portal", "form", "link", "please", "jiyan", "ariza", "mening", "заявку", "мою"]
            let words = toks.filter { !skip.contains($0) && $0.count >= 3 }
            let apps = tracker.items.filter { $0.kind == .application && !$0.done && $0.note.hasPrefix("http") }
            if !words.isEmpty, let hit = apps.first(where: { a in let t = Router.norm(a.title); return words.allSatisfy { t.contains($0) } }),
               let link = hit.note.split(separator: " ").first.map(String.init) {
                return r("Opening \(hit.title).", "\(hit.title) ochilmoqda.", "Открываю \(hit.title).", [Act("open_url", ["url": link])])
            }
        }

        // research: "check the requirements and application process for the Blue Ocean competition", "open blueocean.org and check the deadline"
        if has(toks, ["requirement", "application", "apply", "deadline", "eligib", "rules", "research", "look", "talab", "muddat", "требован", "срок", "подать"]) && has(toks, ["check", "find", "research", "look", "what", "tell", "open", "search", "tekshir", "top", "проверь", "найди", "узнай"]) && toks.count >= 4 && !has(toks, ["task", "vazifa", "задач"])
            && !has(toks, ["should", "next", "which", "recommend", "priorit", "kerak", "keyingi", "стоит", "следующ"]) {   // "what should I apply to next" is advice, not a lookup
            var topic = raw
            for w in ["check the", "check", "find out", "find", "look up", "research", "tell me", "what are", "what is", "the requirements and application process for", "requirements and application process for", "the requirements for", "requirements for", "application process for", "the application process for", "the deadline for", "deadline for", "deadlines for", "and check the requirements", "and check", "open", "website", "please", "the", "of", "for"] {
                topic = topic.replacingOccurrences(of: "\\b" + NSRegularExpression.escapedPattern(for: w) + "\\b", with: " ", options: [.regularExpression, .caseInsensitive])
            }
            topic = topic.replacingOccurrences(of: "\\b(requirements?|application|process|deadlines?|rules|and|apply|to|how)\\b", with: " ", options: [.regularExpression, .caseInsensitive])
            topic = topic.split(separator: " ").joined(separator: " ").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            if topic.count >= 3 { return r("Looking it up: \(topic).", "Qidiryapman: \(topic).", "Ищу: \(topic).", [Act("research", ["topic": topic])]) }
        }

        // email: "check my email", "any replies to my cold emails", "write the next batch of 10 emails with ChatGPT"
        if has(toks, ["email", "emails", "mail", "inbox", "pochta", "почт", "письм"]) {
            if has(toks, ["batch", "write", "draft", "chatgpt", "new", "next"]) && (has(toks, ["batch", "chatgpt"]) || has(toks, ["next"])) {
                let n = toks.compactMap { Int($0) }.first ?? 10
                return r("Preparing the next batch.", "Keyingi to'plam tayyorlanmoqda.", "Готовлю следующую партию.", [Act("chatgpt_batch", ["count": n])])
            }
            if has(toks, ["check", "any", "replies", "reply", "replied", "unread", "new", "how", "outreach", "tekshir", "проверь"]) { return r("Checking your email…", "Pochtangizni tekshiryapman…", "Проверяю почту…", [Act("email_summary")]) }
        }
        // "yes, open it" right after a search
        if !Capabilities.lastFound.isEmpty, Date().timeIntervalSince(Capabilities.foundAt) < 180,
           ["yes", "yes open it", "open it", "open", "yeah", "yep", "sure", "ha", "ha och", "och", "да", "открой", "yes please", "ok open it", "okay open it", "play it", "yes play it", "play", "yeah play it", "ok play it", "okay play it", "watch it"].contains(text) {
            return r("Opening it.", "Ochilmoqda.", "Открываю.", [Act("open_found", ["n": 1])])
        }
        // "open number 2" / "the first one" after a file search
        if !Capabilities.lastFound.isEmpty, let m = text.firstMatch(of: /^(?:open )?(?:number |the |result )?(1|2|3|4|5|one|two|three|four|five|first|second|third|fourth|fifth)(?: one| result)?$/) {
            let map = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5]
            let n = Int(String(m.1)) ?? map[String(m.1)] ?? 1
            return r("Opening it.", "Ochilmoqda.", "Открываю.", [Act("open_found", ["n": n])])
        }
        // smart file search: "find the Project Hail Mary movie", "where is my physics essay"
        if has(toks, ["find", "where", "search", "look", "qayerda", "где", "найди"]) && (has(toks, ["movie", "film", "video", "song", "music", "photo", "picture", "file", "files", "document", "pdf", "essay", "presentation", "slides", "spreadsheet", "downloaded", "textbook", "book", "notes", "worksheet", "homework", "assignment", "kino", "fayl", "kitob", "фильм", "файл", "учебник"]) || (has(toks, ["my", "mening", "мой", "мою"]) && !has(toks, ["phone", "iphone", "keys", "location", "email", "emails", "mail"]))) {
            let play = has(toks, ["play", "watch", "qo'y", "включи"])
            return r("Searching your Mac…", "Mac'ingizdan qidiryapman…", "Ищу на Mac…", [Act("smart_find", play ? ["query": raw, "open": true] : ["query": raw])])
        }
        if has(toks, wOpen + ["play", "watch", "start", "qo'y", "включи"]) && has(toks, ["movie", "film", "video", "kino", "фильм"]) {
            return r("Looking for it…", "Qidiryapman…", "Ищу…", [Act("smart_find", ["query": raw, "open": true])])
        }
        // documents: "open my physics essay document", "read this for me", "summarise this page"
        if has(toks, ["read"]) && has(toks, ["paragraph", "abzas", "абзац"]) && toks.count <= 8 {
            let part = has(toks, ["first", "birinchi", "первый"]) ? "first" : has(toks, ["second", "ikkinchi", "второй"]) ? "second" : "last"
            return Route(acts: [Act("read_aloud", ["part": part])], display: "", spoken: "")
        }
        if has(toks, ["read"]) && has(toks, ["this", "it", "page", "document", "aloud", "me", "article", "pdf"]) && toks.count <= 6 && !has(toks, ["screen", "chat", "message"]) { return r("Reading.", "O'qiyapman.", "Читаю.", [Act("read_aloud")]) }
        if has(toks, ["summar", "summaris", "summariz", "xulosa", "кратко", "резюм"]) && toks.count <= 8 { return r("Let me look.", "Qarab ko'raman.", "Сейчас посмотрю.", [Act("look_screen")]) }
        if has(toks, wOpen), has(toks, ["document", "file", "doc", "pdf", "essay", "fayl", "hujjat", "документ", "файл", "presentation", "spreadsheet"]) {
            let q = raw.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)).split(separator: " ").map(String.init).filter { w in let n = Self.norm(w); return !wOpen.contains(where: { n.hasPrefix($0) }) && !["my", "the", "a", "document", "file", "doc", "pdf", "fayl", "hujjat", "документ", "файл", "please", "called", "named", "mening", "ni"].contains(n) && !n.isEmpty }.joined(separator: " ")
            if !q.isEmpty { return r("Opening \(q).", "\(q) ochilmoqda.", "Открываю \(q).", [Act("open_file", ["query": q])]) }
        }

        // chess: best move, play a move, learn a board
        let low = " " + text + " "
        if Chess.calStep > 0, toks.count <= 3, has(toks, ["here", "shu", "bu", "здесь", "тут"]) { return Route(acts: [Act("chess_here")], display: "", spoken: "") }
        if has(toks, ["calibrate", "train", "learn", "o'rgan", "kalibr", "обучи", "откалибруй"]) && has(toks, ["chess", "board", "shaxmat", "доск", "шахмат", "taxta"]) { return Route(acts: [Act("chess_calibrate")], display: "", spoken: "") }
        if (has(toks, ["best", "eng", "лучш", "strongest", "good"]) && has(toks, ["move", "yurish", "ход"])) || (has(toks, ["play", "make", "do", "сделай", "сыграй"]) && has(toks, ["move", "chess", "yurish", "ход", "shaxmat", "шахмат"])) || low.contains(" what should i play ") || low.contains(" nima yuray ") {
            let side: String? = low.contains(" for black ") || low.contains(" black to move ") ? "black" : (low.contains(" for white ") || low.contains(" white to move ") ? "white" : nil)
            var args: [String: Any] = [:]; if let side { args["side"] = side }
            if has(toks, ["play", "make", "do", "yur", "сделай", "сыграй"]) { args["play"] = true }
            return Route(acts: [Act("chess_best", args)], display: "", spoken: "")
        }
        let hasSquare = text.range(of: "\\b[a-h] ?[1-8]\\b", options: .regularExpression) != nil
        if (hasSquare && (has(toks, ["move", "play", "takes", "take", "to", "knight", "bishop", "rook", "queen", "king", "pawn", "ot", "fil", "ruh", "farzin", "shoh", "piyoda", "конь", "слон", "ладья", "ферзь", "король", "пешка", "yur", "сходи"]) || toks.count <= 2))
            || (has(toks, ["castle", "castles", "rokirovka", "рокировка"]) && toks.count <= 4) {
            return Route(acts: [Act("chess_move", ["move": raw])], display: "", spoken: "")
        }

        // time and date
        if (has(toks, ["soat", "time", "время", "который", "час"]) && (toks.count <= 5)) && !has(toks, ["timer", "taymer"]) {
            let f = DateFormatter(); f.dateFormat = "HH:mm"; let t = f.string(from: Date())
            return r("It's \(t).", "Soat \(t).", "Сейчас \(t).", speak: true)
        }
        if has(toks, ["sana", "date", "дата", "число"]) && toks.count <= 5 {
            let f = DateFormatter(); f.dateStyle = .full; f.locale = Locale(identifier: lang == .ru ? "ru_RU" : lang == .uz ? "uz_UZ" : "en_US")
            let d = f.string(from: Date()); return Route(display: d, spoken: d)
        }

        // volume
        if has(toks, ["ovoz", "volume", "звук", "громкост", "sound"]) {
            if has(toks, ["o'chir", "ochir", "mute", "выключ", "отключ", "без"]) { return r("Muted.", "Ovoz o'chirildi.", "Звук выключен.", [Act("set_volume", ["mode": "mute"])]) }
            if has(toks, ["yoq", "yoq", "unmute", "включ"]) { return r("Sound on.", "Ovoz yoqildi.", "Звук включён.", [Act("set_volume", ["mode": "unmute"])]) }
            if has(toks, ["ko'tar", "kotar", "oshir", "balandla", "up", "louder", "increase", "громче", "увелич", "повыс"]) { return r("Louder.", "Balandroq.", "Громче.", [Act("set_volume", ["mode": "up"])]) }
            if has(toks, ["pasay", "kamayt", "down", "quieter", "lower", "decrease", "тише", "уменьш", "понизь"]) { return r("Quieter.", "Pastroq.", "Тише.", [Act("set_volume", ["mode": "down"])]) }
            let words: [String: Int] = ["o'n": 10, "yigirma": 20, "o'ttiz": 30, "qirq": 40, "ellik": 50, "oltmish": 60, "yetmish": 70, "sakson": 80, "to'qson": 90, "yuz": 100, "ten": 10, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90, "десять": 10, "двадцать": 20, "тридцать": 30, "сорок": 40, "пятьдесят": 50, "шестьдесят": 60]
            if let n = toks.compactMap({ Int($0) ?? words[$0] ?? words[String($0.dropLast(2))] ?? words[String($0.dropLast(1))] }).first { return r("Volume \(n).", "Ovoz \(n).", "Громкость \(n).", [Act("set_volume", ["mode": "set", "level": n])]) }
        }

        // undo what Jiyan itself did (renames, task edits)
        if (has(toks, ["undo", "revert", "qaytar", "верни", "откати"]) && (has(toks, ["that", "it", "you", "jiyan", "buni", "bu", "это", "ты"]) || joined.contains("orqaga qaytar"))) {
            return r("Undone.", "Bekor qilindi.", "Отменено.", [Act("undo_last")])
        }

        // click / type in the front app (voice-only control of any app)
        if has(toks, ["click", "tap", "press", "bosh", "bos", "нажми", "кликни"]), !has(toks, wOpen), toks.count >= 2, toks.count <= 7 {
            let target = toks.filter { t in !["click", "tap", "press", "on", "the", "button", "bosh", "bos", "tugmasini", "tugmani", "нажми", "кликни", "кнопку"].contains(t) }.joined(separator: " ")
            if ["return", "enter"].contains(target) { return r("Pressing Return.", "Enter bosilmoqda.", "Нажимаю Enter.", [Act("press_return")]) }
            if !target.isEmpty { return r("Clicking \(target).", "\(target) bosilmoqda.", "Нажимаю \(target).", [Act("ax_click", ["title": target])]) }
        }
        if toks.first == "type" || toks.first == "kiriting" || toks.first == "введи" || toks.first == "напечатай", toks.count >= 2 {
            let body = raw.split(separator: " ", maxSplits: 1).dropFirst().joined(separator: " ")
            if !body.isEmpty { return r("Typing.", "Yozilyapti.", "Печатаю.", [Act("ax_type", ["text": body])]) }
        }
        // more everyday Mac shortcuts (English first)
        let phrases: [(String, [String])] = [
            ("next_tab", ["next tab", "keyingi varaq", "следующая вкладка"]), ("prev_tab", ["previous tab", "last tab", "oldingi varaq", "предыдущая вкладка"]),
            ("minimize", ["minimize", "minimise", "minimize window", "hide window"]), ("fullscreen", ["full screen", "fullscreen", "to'liq ekran", "на весь экран"]),
            ("zoom_in", ["zoom in", "bigger", "kattalashtir", "увеличь"]), ("zoom_out", ["zoom out", "smaller", "kichiklashtir", "уменьши"]),
            ("top", ["go to top", "scroll to top", "to the top", "eng yuqoriga", "в начало"]), ("bottom", ["go to bottom", "scroll to bottom", "to the bottom", "eng pastga", "в конец"]),
            ("new_window", ["new window", "yangi oyna", "новое окно"]), ("find", ["find on page", "find in page", "search this page"]),
            ("mission_control", ["mission control", "show all windows", "barcha oynalar"]), ("lock", ["lock screen", "lock the screen", "lock my mac", "ekranni qulfla", "заблокируй экран"]),
            ("forward", ["go forward", "oldinga", "вперёд"]),
        ]
        for (name, list) in phrases where list.contains(where: { joined.contains(" " + $0 + " ") }) {
            return r("Done.", "Bajarildi.", "Готово.", [Act("key", ["name": name])])
        }

        // keyboard shortcuts / scrolling
        let keyMap: [(String, [String], [String])] = [
            ("copy", ["nusxa", "copy", "скопируй", "копируй"], []), ("paste", ["joylashtir", "paste", "вставь", "вставить"], []),
            ("cut", ["kes", "cut", "вырежи"], []), ("redo", ["redo", "qayta", "повтори"], []), ("undo", ["undo", "bekor", "отмени"], []),
            ("save", ["saqla", "save", "сохрани"], []), ("select_all", ["hammasini", "select", "выдели"], ["all", "hammasini", "все", "всё"]),
            ("refresh", ["yangila", "refresh", "reload", "обнови"], []), ("back", ["orqaga", "back", "назад"], []),
            ("screenshot", ["skrinshot", "screenshot", "скриншот", "снимок"], []),
        ]
        for (name, stems, need) in keyMap where has(toks, stems) && toks.count <= 4 && (need.isEmpty || exact(toks, need) || name == "select_all") {
            return r("Done.", "Bajarildi.", "Готово.", [Act("key", ["name": name])])
        }
        if has(toks, ["yangi", "new", "новая", "новое", "новый"]) && has(toks, ["varaq", "tab", "вкладк"]) { return r("New tab.", "Yangi varaq.", "Новая вкладка.", [Act("key", ["name": "new_tab"])]) }
        if has(toks, ["yop", "close", "закрой"]) && has(toks, ["varaq", "tab", "вкладк"]) { return r("Tab closed.", "Varaq yopildi.", "Вкладка закрыта.", [Act("key", ["name": "close_tab"])]) }
        if has(toks, ["yop", "close", "закрой"]) && has(toks, ["oyna", "window", "окн"]) { return r("Window closed.", "Oyna yopildi.", "Окно закрыто.", [Act("key", ["name": "close_window"])]) }
        if has(toks, ["pastga", "down", "вниз"]) && has(toks, ["sur", "scroll", "tush", "прокрут", "листай"]) { return r("Scrolling.", "Pastga.", "Вниз.", [Act("scroll", ["dir": "down"])]) }
        if has(toks, ["yuqoriga", "up", "вверх"]) && has(toks, ["sur", "scroll", "прокрут", "листай"]) { return r("Scrolling.", "Yuqoriga.", "Вверх.", [Act("scroll", ["dir": "up"])]) }

        // "play lo-fi music on YouTube", "play Shape of You": a YouTube search, not the Music app
        if has(toks, ["play", "ijro", "qo'y", "включи", "поставь"]) && (has(toks, ["youtube", "ютуб"]) || (toks.count >= 4 && !has(toks, ["move", "chess", "yurish", "ход"]))) {
            let q = raw.split(separator: " ").map(String.init).filter { w in let n = Self.norm(w); return !["play", "ijro", "et", "qo'y", "включи", "поставь", "on", "in", "youtube", "ютуб", "da", "jiyan", "please", "some", "me", "a", "random"].contains(n) && !n.isEmpty }.joined(separator: " ")
            if !q.isEmpty { return r("Playing \(q) on YouTube.", "YouTube'da \(q).", "Включаю \(q) на YouTube.", [Act("youtube_play", ["query": q])]) }
        }
        // media
        // "pause the video", "resume the video" too (the media key pauses whatever is playing)
        if has(toks, ["musiqa", "music", "музык", "qo'shiq", "song", "трек", "песн", "spotify", "track", "video", "videoni", "видео"]) && has(toks, ["pause", "resume", "to'xtat", "toxtat", "пауза", "останов"]) && !has(toks, ["play", "find", "open"]) {
            if has(toks, ["resume"]) { return r("Playing.", "Ijro etilmoqda.", "Играю.", [Act("media", ["mode": "play"])]) }
            return r("Paused.", "To'xtatildi.", "Пауза.", [Act("media", ["mode": "pause"])])
        }
        if has(toks, ["musiqa", "music", "музык", "qo'shiq", "song", "трек", "песн", "spotify", "track"]) || (toks.count <= 2 && exact(toks, ["pause", "resume"])) {
            if has(toks, ["to'xtat", "toxtat", "pause", "stop", "останов", "пауза"]) { return r("Paused.", "To'xtatildi.", "Пауза.", [Act("media", ["mode": "pause"])]) }
            if has(toks, ["keyingi", "next", "следующ"]) { return r("Next.", "Keyingisi.", "Дальше.", [Act("media", ["mode": "next"])]) }
            if has(toks, ["ijro", "play", "qo'y", "qoy", "включ", "играй"]) { return r("Playing.", "Ijro etilmoqda.", "Играю.", [Act("media", ["mode": "play"])]) }
        }

        // open a Telegram chat by name: "open the Science Club chat", "open my chat with Ali on Telegram"
        if ["open", "och", "ochib", "открой", "go", "please", "can"].contains(toks.first ?? "") || toks.prefix(3).contains("open"), has(toks, ["open", "och", "открой", "go"]), !has(toks, ["see", "which", "what", "is"]), has(toks, ["chat", "telegram", "чат", "suhbat", "group", "guruh", "группу"]), toks.count >= 3, !toks.contains(where: { t in t.count >= 4 && !["telegram", "chat", "open", "group"].contains(t) && Executor.findApp(t) != nil }) {
            let drop = Set(["open", "och", "ochib", "открой", "go", "to", "the", "my", "chat", "chats", "with", "on", "in", "telegram", "telegramda", "чат", "в", "с", "suhbat", "group", "guruh", "группу", "one", "which", "says", "called", "from", "this", "can", "you", "please", "ber", "ni"])
            let words = raw.split(separator: " ").map { String($0) }.filter { !drop.contains(Self.norm($0)) && !Self.norm($0).isEmpty }
            let name = words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            if !name.isEmpty, Executor.findApp(name) == nil || name.count > 3 { return r("Opening \(name).", "\(name) ochilmoqda.", "Открываю \(name).", [Act("telegram_open", ["name": name])]) }
        }

        // quit an app: "close Telegram", "quit Safari", "Telegramni yop", "закрой Telegram"
        if has(toks, ["close", "quit", "exit", "kill", "yop", "chiq", "закрой", "выйди"]), !has(toks, ["tab", "varaq", "вкладк", "window", "oyna", "окн", "jiyan"]), toks.count >= 2 {
            let skip = Set(["close", "quit", "exit", "yop", "yopib", "chiq", "закрой", "выйди", "the", "app", "ilova", "ni", "please", "iltimos", "my"])
            var target = toks.filter { t in !skip.contains(t) && !["close", "quit", "yop", "закрой"].contains(where: { t.hasPrefix($0) }) }
            if var last = target.last { for suf in ["ni", "ga"] where last.count > suf.count + 2 && last.hasSuffix(suf) { last = String(last.dropLast(suf.count)); break }; if !target.isEmpty { target[target.count - 1] = last } }
            let name = target.joined(separator: " ")
            if !name.isEmpty, let run = Executor.runningApp(name), let n = run.localizedName { return r("Closing \(n).", "\(n) yopilmoqda.", "Закрываю \(n).", [Act("quit_app", ["name": n])]) }
            if !name.isEmpty, Executor.findApp(name) != nil { return r("Closing \(name).", "\(name) yopilmoqda.", "Закрываю \(name).", [Act("quit_app", ["name": name])]) }
        }

        // jiyan window
        if has(toks, ["dashboard", "panel", "панель", "bosh"]) && has(toks, ["ko'rsat", "korsat", "show", "open", "och", "покажи", "открой"]) { return r("Dashboard.", "Panel.", "Панель.", [Act("ui", ["mode": "full"])]) }
        if has(toks, ["kichik", "kichray", "minimi", "island", "свери", "compact"]) { return r("Minimised.", "Kichraytirildi.", "Свёрнуто.", [Act("ui", ["mode": "island"])]) }
        if toks.count <= 3, has(toks, wClose), toks.allSatisfy({ ["jiyan", "window", "oyna", "yop", "close", "hide", "yashir", "закрой", "скрой", "the", "yourself", "it"].contains($0) }), !has(toks, ["varaq", "tab", "вкладк"]) { return r("Bye.", "Xayr.", "Пока.", [Act("ui", ["mode": "hide"])]) }

        // timers / reminders: "remind me in 10 minutes to X", "10 daqiqadan keyin eslat X"
        if has(toks, ["eslat", "remind", "напомни", "timer", "taymer", "таймер"]), let n = toks.compactMap({ Int($0) }).first, has(toks, ["daqiqa", "minute", "min", "минут", "soat", "hour", "час"]) {
            let mins = has(toks, ["soat", "hour", "час"]) ? n * 60 : n
            let skip = Set(["eslat", "eslatib", "remind", "me", "in", "to", "minutes", "minute", "min", "daqiqadan", "daqiqa", "keyin", "через", "минут", "минуты", "напомни", "мне", "timer", "taymer", "таймер", "on", "for", String(n)])
            let what = toks.filter { !skip.contains($0) && !$0.hasPrefix("minut") && !$0.hasPrefix("daqiqa") }.joined(separator: " ")
            let label = what.isEmpty ? L("Timer", "Taymer", "Таймер", lang) : what
            return r("OK, in \(mins) minutes: \(label).", "Xo'p, \(mins) daqiqadan keyin: \(label).", "Хорошо, через \(mins) мин: \(label).", [Act("remind", ["minutes": mins, "text": label])], speak: false)
        }

        // tasks
        let day: Int? = exact(toks, ["bugun", "today", "сегодня"]) ? 0 : exact(toks, ["ertaga", "tomorrow", "завтра"]) ? 1 : exact(toks, ["indinga", "послезавтра"]) ? 2 : nil
        if has(toks, wAdd), has(toks, ["deadline", "exam", "assignment", "application", "imtihon", "topshiriq", "ariza", "экзамен", "задание"]), let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
           let m = det.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)), let date = m.date, let dr = Range(m.range, in: raw) {
            let kind = has(toks, ["exam", "imtihon", "экзамен"]) ? "exam" : has(toks, ["assignment", "topshiriq", "задание", "essay", "homework", "ia", "ee"]) ? "assignment" : "application"
            let timed = raw.range(of: #"\b\d{1,2}(:\d{2})?\s?(am|pm|a\.m\.|p\.m\.)|\b\d{1,2}:\d{2}\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            var title = raw.replacingCharacters(in: dr, with: " ")
            title = title.replacingOccurrences(of: "\\b(add|new|a|an|the|deadline|exam|assignment|application|on|by|due|for|qo'sh|добавь)\\b", with: " ", options: [.regularExpression, .caseInsensitive]).split(separator: " ").joined(separator: " ")
            let f = DateFormatter(); f.dateFormat = timed ? "yyyy-MM-dd'T'HH:mm" : "yyyy-MM-dd"
            if !title.isEmpty { return r("Added \(title), due \(Self.spokenDate(date, timed)). I'll remind you the day before.", "\(title) qo'shildi, muddati \(f.string(from: date)).", "Добавлено: \(title), срок \(f.string(from: date)).", [Act("add_item", ["kind": kind, "title": title, "due": f.string(from: date)])]) }
        }
        if has(toks, wAdd), has(toks, wTask) {
            let drop = Set(["bugun", "today", "сегодня", "ertaga", "tomorrow", "завтра", "indinga", "послезавтра", "for", "uchun", "на", "to", "a", "ni", "ga", "ning"])
            let title = toks.enumerated().filter { _, t in !(wAdd.contains { t.hasPrefix($0) } || wTask.contains { t.hasPrefix($0) } || drop.contains(t)) }.map { $0.element }.joined(separator: " ")
            guard !title.isEmpty else { return nil }
            // keep the user's own words for the title (not the transliterated form)
            let original = raw.split(separator: " ").filter { w in let n = Self.norm(String(w)); return !n.isEmpty && !(wAdd.contains { n.hasPrefix($0) } || wTask.contains { n.hasPrefix($0) } || drop.contains(n)) }.joined(separator: " ")
            var args: [String: Any] = ["kind": "task", "title": original.isEmpty ? title : original]
            if let d = day, let date = Calendar.current.date(byAdding: .day, value: d, to: Date()) { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; args["due"] = f.string(from: date) }
            return r("Added: \(args["title"]!)", "Qo'shildi: \(args["title"]!)", "Добавлено: \(args["title"]!)", [Act("add_item", args)])
        }
        if has(toks, wDone), toks.count >= 2 {
            let q = toks.filter { t in !wDone.contains { t.hasPrefix($0) } && !["task", "vazifa", "ni", "the"].contains(t) }.joined(separator: " ")
            if !q.isEmpty, !has(toks, ["today", "tonight", "bugun"]) { return r("", "", "", [Act("complete", ["match": q])]) }   // the action says what it ticked off
        }
        let asksList = (has(toks, ["что"]) && has(toks, ["сегодня", "дел", "задач", "нужно", "делать"]) && has(toks, ["меня", "мне", "у"])) || (has(toks, ["qilishim", "kerak", "due", "deadline", "muddat", "срок", "дела", "задачи", "vazifalarim", "vazifalar"]) || (has(toks, ["what's", "whats", "what"]) && has(toks, ["todo", "do", "due", "tasks", "list"]))) && !has(toks, wAdd) && !has(toks, ["qo'sh", "add"])
        if asksList && toks.count <= 8 { return listTasks(lang, today: has(toks, ["today", "list", "todo", "bugun", "сегодня", "ro'yxat", "список"]) && !has(toks, ["due", "deadline", "muddat", "срок"])) }

        // several steps in one sentence: "open Notes and write a shopping list" goes to the step-by-step loop
        if has(toks, wOpen), toks.count >= 4, toks.contains(where: { ["and", "then", "va", "keyin", "и", "потом"].contains($0) }) {
            return r("On it.", "Boshladim.", "Приступаю.", [Act("do", ["goal": raw])])
        }

        // open / search / sites
        if has(toks, wSearch) && toks.count >= 2 && !has(toks, wOpen) {
            let q = raw.split(separator: " ").filter { w in !wSearch.contains { Self.norm(String(w)).hasPrefix($0) } && !["haqida", "internetda", "about", "for", "ни", "в", "now", "please", "can", "you", "a", "the", "ok", "okay"].contains(Self.norm(String(w))) }.joined(separator: " ")
            if !q.isEmpty { return r("Searching: \(q)", "Qidiryapman: \(q)", "Ищу: \(q)", [Act("search_web", ["query": q])]) }
        }
        if has(toks, wOpen) && toks.count >= 2 {
            let skip = Set(["ni", "ga", "ilovasini", "app", "application", "the", "please", "iltimos", "sayt", "saytni", "site", "website", "приложение", "сайт", "mening", "my", "ber", "bering", "qilib", "browser", "brauzer", "браузер", "now", "with", "chat", "for", "me", "up", "program", "can", "you", "a"])
            var target = toks.filter { t in !wOpen.contains { t.hasPrefix($0) } && !skip.contains(t) }
            guard !target.isEmpty else { return nil }
            if var last = target.last { for suf in ["ni", "ga", "dan"] where last.count > suf.count + 2 && last.hasSuffix(suf) { last = String(last.dropLast(suf.count)); break }; target[target.count - 1] = last }
            let name = target.joined(separator: " ")
            if let domain = target.first(where: { $0.contains(".") && $0.count > 3 }) { return r("Opening \(domain).", "\(domain) ochilmoqda.", "Открываю \(domain).", [Act("open_url", ["url": "https://" + domain])]) }
            if let path = Executor.findApp(name) { let shown = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent; return r("Opening \(shown).", "\(shown) ochilmoqda.", "Открываю \(shown).", [Act("open_app", ["name": name])]) }
            if let u = sites[name] { return r("Opening \(name).", "\(name) ochilmoqda.", "Открываю \(name).", [Act("open_url", ["url": u])]) }
        }
        return nil
    }

    /// Several commands in one sentence: "open Safari and mute the volume, then next tab".
    /// Only used when every part is a command the router knows; otherwise nil (the whole sentence is handled as one).
    func routeMany(_ raw: String) -> Route? {
        if Self.teachPattern.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil || Self.teachNoComma.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil { return nil }
        let parts = Self.splitter.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "\u{1F}").split(separator: "\u{1F}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard parts.count >= 2, parts.count <= 6 else { return nil }
        var acts: [Act] = [], says: [String] = []
        for p in parts {
            guard let r = route(p), r.special == nil, !r.acts.isEmpty, !r.acts.contains(where: { ["do", "teach", "remember_pref", "look_screen", "read_app"].contains($0.type) }) else { return nil }
            acts += r.acts; says.append(r.display)
        }
        let d = says.joined(separator: " ")
        return Route(acts: acts, display: d, spoken: d)
    }
    static let splitter = try! NSRegularExpression(pattern: "\\s*(?:,|;|\\band then\\b|\\bthen\\b|\\band\\b|\\bva\\b|\\bkeyin\\b|\\bи\\b|\\bпотом\\b|\\bзатем\\b)\\s*", options: .caseInsensitive)

    private func listTasks(_ lang: Lang, today: Bool = false) -> Route {
        if today {   // today's to-do list: what's left, then what's already ticked off
            let list = tracker.today, left = list.filter { !$0.done }, done = list.filter { $0.done }
            if list.isEmpty { let m = L("Nothing on today's list. Say \"plan my day\" and I'll suggest some.", "Bugungi ro'yxat bo'sh.", "На сегодня ничего нет.", lang); return Route(display: m, spoken: m) }
            let lines = (left.map { "○ \($0.title)" } + done.map { "✓ \($0.title)" }).joined(separator: "\n")
            let head = L("Today: \(left.count) left, \(done.count) done.", "Bugun: \(left.count) ta qoldi, \(done.count) ta bajarildi.", "Сегодня: осталось \(left.count), сделано \(done.count).", lang)
            let first = left.prefix(2).map { $0.title }.joined(separator: ", ")
            return Route(display: head + "\n" + lines, spoken: head + (first.isEmpty ? "" : " Next: " + first))
        }
        let open = tracker.items.filter { !$0.done && [.task, .exam, .assignment, .application, .project].contains($0.kind) }
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        if open.isEmpty { let m = L("Nothing on your list.", "Ro'yxatingiz bo'sh.", "Список пуст.", lang); return Route(display: m, spoken: m) }
        let f = DateFormatter(); f.dateFormat = "MMM d"
        let lines = open.prefix(8).map { "• \($0.title)\($0.due.map { " — " + f.string(from: $0) } ?? "")" }.joined(separator: "\n")
        let head = L("\(open.count) open:", "\(open.count) ta ochiq:", "Открыто: \(open.count):", lang)
        let first = open.prefix(2).map { $0.title }.joined(separator: ", ")
        return Route(display: head + "\n" + lines, spoken: head + " " + first)
    }
}
