import AppKit

// Exact-phrase commands, ported from Opensky (MIT, Copyright (c) 2026 Saad Kamal and Opensky contributors;
// https://github.com/saadkamal/opensky, app/commands.js, app/shortcuts.js, app/phrases.json). See THIRD_PARTY_NOTICES.
//
// The idea taken from it: a command only fires when the WHOLE sentence is a known phrase ("open notes",
// "next tab", "scroll down a little"). Anything else is left intact for the brain, so a stray word can never
// trigger the wrong action.

enum ExactCommands {
    /// program name -> macOS app (Opensky's `programs` table, macOS column)
    static let programs: [String: String] = [
        "calendar": "Calendar", "mail": "Mail", "calculator": "Calculator", "notes": "Notes", "files": "Finder",
        "browser": "Safari", "settings": "System Settings", "music": "Music", "camera": "Photo Booth", "spotify": "Spotify",
        "chrome": "Google Chrome", "slack": "Slack", "discord": "Discord", "textedit": "TextEdit", "notepad": "TextEdit",
        // added for Jiyan
        "telegram": "Telegram", "notion": "Notion", "safari": "Safari", "terminal": "Terminal", "preview": "Preview", "zoom": "zoom.us",
    ]
    /// names models and people often use for the same programs (Opensky's `aliases`)
    static let aliases: [String: String] = [
        "web browser": "browser", "default browser": "browser", "google chrome": "chrome", "chrome browser": "chrome",
        "microsoft edge": "edge", "microsoft word": "word", "microsoft excel": "excel", "microsoft teams": "teams",
        "visual studio code": "vscode", "vs code": "vscode", "finder": "files", "file explorer": "files",
        "system settings": "settings", "system preferences": "settings", "photo booth": "camera", "apple music": "music",
    ]
    static let folders = ["desktop", "downloads", "documents", "pictures", "videos"]

    /// spoken shortcut -> key combo (Opensky's `keys` and macOS `navigation`)
    static let keys: [String: String] = [
        "new tab": "cmd+t", "open a new tab": "cmd+t", "open new tab": "cmd+t", "next tab": "ctrl+tab", "previous tab": "ctrl+shift+tab",
        "last tab": "cmd+9", "reopen closed tab": "cmd+shift+t", "reopen the last tab": "cmd+shift+t", "address bar": "cmd+l",
        "select the address bar": "cmd+l", "focus the address bar": "cmd+l", "find on page": "cmd+f", "find on this page": "cmd+f",
        "zoom in": "cmd+=", "zoom out": "cmd+-", "reset zoom": "cmd+0", "actual size": "cmd+0", "page down": "pagedown", "page up": "pageup",
        "select all": "cmd+a", "copy selection": "cmd+c", "copy the selection": "cmd+c", "copy selected text": "cmd+c",
        "bold the selection": "cmd+b", "bold selected text": "cmd+b", "italicize the selection": "cmd+i", "italicize selected text": "cmd+i",
        "underline the selection": "cmd+u", "underline selected text": "cmd+u",
        "go back": "cmd+[", "go forward": "cmd+]", "switch apps": "cmd+tab", "scroll to the top": "cmd+up", "scroll to the bottom": "cmd+down",
        "start of line": "cmd+left", "end of line": "cmd+right", "select to the start of the line": "cmd+shift+left",
        "select to the end of the line": "cmd+shift+right", "select previous word": "alt+shift+left", "select next word": "alt+shift+right",
    ]
    /// Opensky's phrases.json rows for the languages Jiyan speaks
    static let phrases: [String: [String]] = [
        "down": ["scroll down", "прокрути вниз", "прокрути страницу вниз", "листай вниз", "pastga aylantir"],
        "up": ["scroll up", "прокрути вверх", "прокрути страницу вверх", "листай вверх", "yuqoriga aylantir"],
        "calculator": ["open calculator", "открой калькулятор", "kalkulyatorni och"],
        "browser": ["open browser", "открой браузер", "brauzerni och"],
        "stop": ["stop", "stop listening", "стоп", "остановись", "to'xta", "toʻxta", "to‘xta"],
    ]

    static func normalize(_ s: String) -> String {
        var t = s.lowercased().replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        while let last = t.last, ".!?,;:".contains(last) { t.removeLast() }   // Opensky's withoutTrailingPunctuation
        return t.replacingOccurrences(of: "’", with: "'")
    }
    static func appName(_ text: String) -> String {
        let n = text.lowercased().replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).replacingOccurrences(of: ".app", with: "")
        return aliases[n] ?? n
    }

    /// Returns a route only when the whole sentence is a known command.
    static func match(_ raw: String) -> Route? {
        let t = normalize(raw)
        func done(_ msg: String, _ acts: [Act]) -> Route { Route(acts: acts, display: msg, spoken: msg) }
        for (k, list) in phrases where list.contains(t) {
            switch k {
            case "down": return done("Scrolling.", [Act("scroll", ["dir": "down"])])
            case "up": return done("Scrolling.", [Act("scroll", ["dir": "up"])])
            case "calculator": return done("Opening Calculator.", [Act("open_app", ["name": "Calculator"])])
            case "browser": return done("Opening the browser.", [Act("open_app", ["name": "Safari"])])
            default: return Route(display: "", special: "stop")
            }
        }
        if ["go dark", "standby", "stand by", "lights out", "go to standby", "black screen"].contains(t) { return Route(display: "", special: "standby") }
        if ["good morning", "brief me", "morning briefing", "what's my day", "what is my day", "plan my day", "xayrli tong", "доброе утро"].contains(t) { return Route(display: "", special: "briefing") }
        if let combo = keys[t] { return done("Done.", [Act("keys", ["combo": combo])]) }
        if let m = t.firstMatch(of: /^(?:go|switch) to (?:the )?((?:next|previous|last) tab)$/), let combo = keys[String(m.1)] { return done("Done.", [Act("keys", ["combo": combo])]) }
        if let m = t.firstMatch(of: /^(?:go to |switch to )?tab ([1-9])$/) { return done("Done.", [Act("keys", ["combo": "cmd+" + m.1])]) }
        if let m = t.firstMatch(of: /^press (?:the )?(left|right|up|down) arrow(?: key)?$/) { return done("Done.", [Act("keys", ["combo": String(m.1)])]) }
        if let m = t.firstMatch(of: /^scroll (up|down)(?: (a (?:little(?: bit)?|bit)(?: more)?|more|again))?$/) { return done("Scrolling.", [Act("scroll", ["dir": String(m.1)])]) }
        if t.firstMatch(of: /^(?:now |please |ok |okay |can you )*(?:take|snap) (?:a |me a |my )?(?:photo|picture|pic|selfie)(?: of me)?(?: please)?$/) != nil || ["rasmga ol", "rasm ol", "сфотографируй", "сделай фото"].contains(t) { return done("Taking a photo.", [Act("take_photo")]) }
        if t.firstMatch(of: /^(?:take a |copy a )?screenshot$/) != nil { return done("Done.", [Act("key", ["name": "screenshot"])]) }
        // open / close a program or folder: the rest of the sentence must be exactly a name
        if let m = t.firstMatch(of: /^(?:please )?(?:open|launch|start) (?:the |my )?(.+?)(?: app| application)?$/) {
            let name = appName(String(m.1))
            if folders.contains(name) { return done("Opening \(name.capitalized).", [Act("open_path", ["path": "~/" + name.capitalized])]) }
            if let app = programs[name], Executor.findApp(app) != nil { return done("Opening \(app).", [Act("open_app", ["name": app])]) }
            if let path = Executor.findApp(name), Executor.normalizeName(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent).hasPrefix(Executor.normalizeName(name)) {
                return done("Opening \(name.capitalized).", [Act("open_app", ["name": name])])
            }
        }
        if let m = t.firstMatch(of: /^(?:please )?(?:close|quit|exit) (?:the |my )?(.+?)(?: app| application)?$/) {
            let name = appName(String(m.1)), app = programs[name] ?? name
            if let run = Executor.runningApp(app) { return done("Closing \(run.localizedName ?? app).", [Act("quit_app", ["name": run.localizedName ?? app])]) }
            if Executor.findApp(app) != nil { return done("Closing \(app).", [Act("quit_app", ["name": app])]) }
        }
        return nil
    }
}
