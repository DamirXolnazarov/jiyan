import AppKit
import ApplicationServices
import UserNotifications

/// Actions that touch other apps: keyboard, Accessibility, browsers, Telegram, files, reminders, saved skills.
/// Every one is registered in the Executor allowlist; nothing here runs unless the Agent asks for it by name.
enum Capabilities {
    /// Written on the main thread when the user switches apps and read from agent threads, so access is locked
    /// (an unlocked read during a write freed the object and crashed Jiyan in focusTarget).
    private static var _lastExternal: NSRunningApplication?
    private static let externalLock = NSLock()
    static var lastExternal: NSRunningApplication? {
        get { externalLock.lock(); defer { externalLock.unlock() }; return _lastExternal }
        set { externalLock.lock(); _lastExternal = newValue; externalLock.unlock() }
    }
    static var tracker: Tracker?                     // set by the app so actions can read your list
    static var onAlarm: ((String) -> Void)?
    static var lastFound: [String] = []   // results of the last file search, for "open number 2"
    static var foundAt = Date.distantPast
    static weak var agent: Agent?

    static func registerAll(agent a: Agent) {
        agent = a
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier { lastExternal = app }
        }
        lastExternal = NSWorkspace.shared.frontmostApplication.flatMap { $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0 }
        registerKeys(); registerAX(); registerBrowser(); registerTelegram(); registerFiles(); registerMisc(); registerLearning(); Chess.register()
    }

    /// The app the user is working in right now (never Jiyan itself).
    static func frontApp() -> NSRunningApplication? {
        if let f = NSWorkspace.shared.frontmostApplication, f.bundleIdentifier != Bundle.main.bundleIdentifier { lastExternal = f; return f }
        return lastExternal
    }
    /// One line about what the user is looking at: the front app, its window title and, in a browser, the page address.
    static func frontContext() -> String {
        guard let app = frontApp() else { return "(unknown)" }
        let name = app.localizedName ?? "?"
        if name == "Google Chrome" || name == "Safari" {
            let s = name == "Safari" ? ["tell application \"Safari\" to return (name of current tab of front window) & \" | \" & (URL of current tab of front window)"]
                                     : ["tell application \"Google Chrome\" to return (title of active tab of front window) & \" | \" & (URL of active tab of front window)"]
            let r = osa(s); if r.ok, !r.out.isEmpty { return "\(name): \(r.out)" }
        }
        let win = attr(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute as String).flatMap { text($0 as! AXUIElement, kAXTitleAttribute as String) } ?? ""
        return win.isEmpty ? name : "\(name): \(win)"
    }
    /// Gives focus back to the app the user was in before Jiyan opened (keystrokes go to the frontmost app).
    static func focusTarget() {
        // AppKit activation belongs on the main thread; agent loops call this from background queues.
        let activate = { if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Bundle.main.bundleIdentifier { lastExternal?.activate() } }
        if Thread.isMainThread { activate() } else { DispatchQueue.main.sync(execute: activate) }
        Thread.sleep(forTimeInterval: 0.35)
    }
    static var trusted: Bool { AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
    static let needAX = "(Jiyan needs Accessibility permission: Settings, Privacy and Security, Accessibility, switch Jiyan on)"

    // MARK: keyboard + scrolling

    static let keys: [String: (CGKeyCode, CGEventFlags)] = [
        "copy": (8, .maskCommand), "paste": (9, .maskCommand), "cut": (7, .maskCommand), "undo": (6, .maskCommand),
        "redo": (6, [.maskCommand, .maskShift]), "save": (1, .maskCommand), "select_all": (0, .maskCommand),
        "new_tab": (17, .maskCommand), "close_tab": (13, .maskCommand), "close_window": (13, [.maskCommand, .maskShift]),
        "refresh": (15, .maskCommand), "back": (33, .maskCommand), "screenshot": (20, [.maskCommand, .maskShift]),
        "next_tab": (30, [.maskCommand, .maskShift]), "prev_tab": (33, [.maskCommand, .maskShift]), "minimize": (46, .maskCommand),
        "fullscreen": (3, [.maskCommand, .maskControl]), "zoom_in": (24, .maskCommand), "zoom_out": (27, .maskCommand),
        "top": (126, .maskCommand), "bottom": (125, .maskCommand), "new_window": (45, .maskCommand), "find": (3, .maskCommand),
        "mission_control": (126, .maskControl), "lock": (12, [.maskCommand, .maskControl]), "forward": (30, .maskCommand),
    ]
    static func press(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down); e?.flags = flags; e?.post(tap: .cghidEventTap)
        }
    }
    static func registerKeys() {
        Executor.register("key", describe: { "Press the “\($0.s("name") ?? "")” shortcut" }) { a, x in
            guard let k = keys[a.s("name") ?? ""] else { return "(unknown shortcut)" }
            if x.dry { print("DRY key \(a.s("name")!)"); return nil }
            guard trusted else { return needAX }
            x.onUI?("island"); focusTarget(); press(k.0, k.1); return nil
        }
        Executor.register("scroll", describe: { "Scroll \($0.s("dir") ?? "down")" }) { a, x in
            if x.dry { print("DRY scroll"); return nil }
            guard trusted else { return needAX }
            x.onUI?("island"); focusTarget()
            let amount: Int32 = a.s("dir") == "up" ? 12 : -12
            for _ in 0..<5 { CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: amount, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap); Thread.sleep(forTimeInterval: 0.03) }
            return nil
        }
    }

    // MARK: Accessibility (control other apps and check that it worked)

    static func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
    static func text(_ e: AXUIElement, _ a: String) -> String? { attr(e, a) as? String }
    static func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute as String) as? [AXUIElement]) ?? [] }

    struct El { var el: AXUIElement; var role: String; var title: String }
    static func elements(of app: NSRunningApplication, limit: Int = 600) -> [El] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var out: [El] = [], queue: [(AXUIElement, Int)] = [(root, 0)], i = 0
        while i < queue.count, queue.count < limit * 3 {
            let (e, d) = queue[i]; i += 1
            let role = text(e, kAXRoleAttribute as String) ?? ""
            let title = text(e, kAXTitleAttribute as String) ?? text(e, kAXDescriptionAttribute as String) ?? text(e, kAXValueAttribute as String) ?? ""
            if ["AXButton", "AXMenuItem", "AXMenuBarItem", "AXLink", "AXTextField", "AXSearchField", "AXTextArea", "AXRow", "AXCell", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXTab", "AXStaticText"].contains(role), !title.isEmpty || role.hasPrefix("AXText") { out.append(El(el: e, role: role, title: title)) }
            if d < 9 { queue.append(contentsOf: kids(e).map { ($0, d + 1) }) }
        }
        return out
    }
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let pv = attr(e, kAXPositionAttribute as String), let sv = attr(e, kAXSizeAttribute as String) else { return nil }
        var p = CGPoint.zero, z = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p); AXValueGetValue(sv as! AXValue, .cgSize, &z)
        return CGRect(origin: p, size: z)
    }
    static func clickAt(_ p: CGPoint) {
        for t in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap); Thread.sleep(forTimeInterval: 0.05) }
    }

    /// Opens a Telegram chat by name: uses the chat-list search box (not ⌘F, which searches inside the open chat),
    /// then clicks the matching row in the list. Returns nil on success, or a reason.
    static func telegramOpenChat(_ name: String) -> String? {
        guard trusted else { return needAX }
        Proc.run("/usr/bin/open", ["-a", "Telegram"]); Thread.sleep(forTimeInterval: 1.0)
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "ru.keepcoder.Telegram" }) else { return "(Telegram isn't open)" }
        let want = name.lowercased()
        // 1) already visible in the chat list? click it
        func visibleRow() -> CGRect? {
            let els = elements(of: app, limit: 1500)
            let fields = els.filter { $0.role == "AXSearchField" || $0.role == "AXTextField" }.compactMap { frame($0.el) }
            let listRight = (fields.map { $0.maxX }.min() ?? 420) + 30
            return els.filter { $0.role == "AXStaticText" && $0.title.lowercased().contains(want) }.compactMap { frame($0.el) }.filter { $0.minX < listRight }.min(by: { $0.minY < $1.minY })
        }
        if let r = visibleRow() { clickAt(CGPoint(x: r.midX, y: r.midY)); return nil }
        // Telegram draws its chat list itself, so names are often invisible to Accessibility: look for them on screen instead
        let win = (attr(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute as String)).flatMap { frame($0 as! AXUIElement) }
        func listRegion(below y: CGFloat) -> CGRect? { win.map { CGRect(x: $0.minX, y: y, width: min(460, $0.width * 0.45), height: $0.maxY - y) } }
        if CGPreflightScreenCaptureAccess(), let w = win, let p = Screen.findText(name, in: listRegion(below: w.minY + 60)) { clickAt(p); return nil }
        // 2) search the chat list
        press(53); press(53); Thread.sleep(forTimeInterval: 0.3)   // Esc: close any search inside a chat
        let els = elements(of: app, limit: 1500)
        guard let field = els.filter({ $0.role == "AXSearchField" || $0.role == "AXTextField" }).compactMap({ e in frame(e.el).map { (e, $0) } }).min(by: { $0.1.minX < $1.1.minX }) else { return "(I can't find Telegram's search box)" }
        clickAt(CGPoint(x: field.1.midX, y: field.1.midY)); Thread.sleep(forTimeInterval: 0.3)
        press(0, .maskCommand)                                       // select what is there
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(name, forType: .string)
        press(9, .maskCommand); Thread.sleep(forTimeInterval: 1.6)
        if let r = visibleRow() { clickAt(CGPoint(x: r.midX, y: r.midY)); return nil }
        if CGPreflightScreenCaptureAccess(), let p = Screen.findText(name, in: listRegion(below: field.1.maxY + 6)) { clickAt(p); return nil }   // below the search box, so not the typed text itself
        return "(Telegram didn't show a chat called “\(name)”)"
    }

    static func signature(_ app: NSRunningApplication) -> Int { elements(of: app, limit: 250).map { "\($0.role)|\($0.title)" }.joined().hashValue }

    /// Words that mean "this commits something": Jiyan never presses these.
    static let commitWords = ["submit", "pay", "purchase", "buy", "place order", "send", "apply", "confirm payment", "sign in", "log in", "delete account", "yuborish", "to'lash", "to‘lash", "topshirish", "sotib", "kirish", "отправить", "оплатить", "подать", "купить", "войти", "заказать"]

    static func registerAX() {
        Executor.register("ax_list", describe: { _ in "List what's on the screen of the front app" }) { _, x in
            if x.dry { return nil }
            guard trusted else { return needAX }
            focusTarget(); guard let app = lastExternal else { return "(no app to look at)" }
            let els = elements(of: app).filter { $0.role != "AXStaticText" && !$0.title.isEmpty }.prefix(25)
            return els.isEmpty ? "(I can't see any controls in \(app.localizedName ?? "that app"))" : "In \(app.localizedName ?? "the app"): " + els.map { $0.title }.joined(separator: ", ")
        }
        // element-id actions through Kelpie's driver (used by the step-by-step loop)
        Executor.register("press", describe: { "Press element #\($0.args["id"] ?? "?")" }) { a, x in
            guard let id = (a.args["id"] as? Int) ?? Int(a.s("id") ?? "") else { return "(no element id)" }
            if x.dry { print("DRY press \(id)"); return nil }
            let label = (KDriver.shared.lastLabels[id] ?? "").lowercased()
            if commitWords.contains(where: { label.contains($0) }) { return "(I never press buttons that submit, pay or send: please do that one yourself)" }
            focusTarget(); let (_, e) = KDriver.shared.call("ax.perform", ["id": id]); return e.map { "(\($0))" }
        }
        Executor.register("set_value", describe: { "Type “\($0.s("value") ?? "")” into element #\($0.args["id"] ?? "?")" }) { a, x in
            guard let id = (a.args["id"] as? Int) ?? Int(a.s("id") ?? "") else { return "(no element id)" }
            if x.dry { print("DRY set_value \(id)"); return nil }
            focusTarget(); let (_, e) = KDriver.shared.call("ax.setValue", ["id": id, "value": a.s("value") ?? ""]); return e.map { "(\($0))" }
        }
        Executor.register("menu", describe: { "Choose menu \(($0.args["path"] as? [String])?.joined(separator: " › ") ?? "")" }) { a, x in
            guard let path = a.args["path"] as? [String], !path.isEmpty else { return "(no menu path)" }
            if x.dry { print("DRY menu \(path)"); return nil }
            if path.contains(where: { w in commitWords.contains(where: { w.lowercased().contains($0) }) }) { return "(I won't choose that menu item for you)" }
            focusTarget(); let (_, e) = KDriver.shared.call("ax.menu", ["pid": Int(lastExternal?.processIdentifier ?? 0), "path": path]); return e.map { "(\($0))" }
        }
        Executor.register("keys", describe: { "Press \($0.s("combo") ?? "")" }) { a, x in
            guard let c = a.s("combo") else { return nil }
            if x.dry { print("DRY keys \(c)"); return nil }
            if ["return", "enter"].contains(c.lowercased()) { return "(Return can send things: ask me to press Return and I'll ask you first)" }
            focusTarget(); let (_, e) = KDriver.shared.call("input.keys", ["combo": c]); return e.map { "(\($0))" }
        }
        Executor.register("ax_click", describe: { "Click “\($0.s("title") ?? "")” in the front app" }) { a, x in
            let want = (a.s("title") ?? "").lowercased()
            if x.dry { print("DRY ax_click \(want)"); return nil }
            guard trusted else { return needAX }
            if KDriver.shared.available {   // Kelpie's driver: finds the element, presses it and checks it worked
                x.onUI?("island"); focusTarget()
                if commitWords.contains(where: { want.contains($0) }) { return "(I never press buttons that submit, pay or send: please do that one yourself)" }
                let e = KDriver.shared.pressText(want, pid: lastExternal?.processIdentifier)
                if e == nil { return nil }
                if e?.hasPrefix("I never") == true { return "(\(e!))" }
                if Screen.clickText(want) != nil { return nil }   // not an accessible control: find the words on screen
                return "(I couldn't find “\(want)” in \(lastExternal?.localizedName ?? "the app"))"
            }
            if commitWords.contains(where: { want.contains($0) }) { return "(I never press buttons that submit, pay or send: please do that one yourself)" }
            x.onUI?("island"); focusTarget(); guard let app = lastExternal else { return "(no app to click in)" }
            guard let hit = elements(of: app).first(where: { $0.role != "AXStaticText" && $0.title.lowercased().contains(want) }) else {
                // not an Accessibility control (web pages, custom UIs): find the words on screen and click them
                if Screen.clickText(want) != nil { return nil }
                return "(I couldn't find “\(want)” in \(app.localizedName ?? "the app")\(CGPreflightScreenCaptureAccess() ? "" : "; with Screen Recording allowed I could also look for it on screen"))" }
            if commitWords.contains(where: { hit.title.lowercased().contains($0) }) { return "(I never press buttons that submit, pay or send: please do that one yourself)" }
            let before = signature(app)
            AXUIElementPerformAction(hit.el, kAXPressAction as CFString)
            Thread.sleep(forTimeInterval: 0.6)
            return signature(app) == before ? "(I clicked “\(hit.title)” but nothing seems to have changed)" : nil   // verify the step worked
        }
        Executor.register("read_app", describe: { _ in "Read the window you were using" }) { _, _ in nil }   // handled by the Agent (second pass)
        Executor.register("press_return", confirm: true, describe: { _ in "Press Return in the front app (this sends the message if a chat is open)" }) { _, x in
            if x.dry { print("DRY press_return"); return nil }
            guard trusted else { return needAX }
            x.onUI?("island"); focusTarget(); press(36); return nil
        }
        Executor.register("click_text", describe: { "Click “\($0.s("text") ?? "")” on the screen" }) { a, x in
            let want = (a.s("text") ?? "").lowercased()
            if x.dry { print("DRY click_text \(want)"); return nil }
            guard trusted else { return needAX }
            if commitWords.contains(where: { want.contains($0) }) { return "(I never press buttons that submit, pay or send: please do that one yourself)" }
            guard CGPreflightScreenCaptureAccess() else { CGRequestScreenCaptureAccess(); return "(I need Screen Recording permission to see the screen)" }
            x.onUI?("island"); focusTarget()
            return Screen.clickText(want) == nil ? "(I couldn't see “\(want)” on the screen)" : nil
        }
        Executor.register("ax_type", describe: { "Type “\($0.s("text") ?? "")” in the front app" }) { a, x in
            let t = a.s("text") ?? ""
            if x.dry { print("DRY ax_type"); return nil }
            guard trusted else { return needAX }
            if KDriver.shared.available {   // typing through the driver refuses password fields and secure input
                x.onUI?("island"); focusTarget()
                let (_, e) = KDriver.shared.call("input.type", ["text": t]); return e.map { "(\($0))" }
            }
            x.onUI?("island"); focusTarget(); guard let app = lastExternal else { return "(no app to type in)" }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            guard let f = attr(root, kAXFocusedUIElementAttribute as String) else { return "(I don't see a text box to type in)" }
            let el = f as! AXUIElement
            let role = text(el, kAXRoleAttribute as String) ?? "", sub = text(el, kAXSubroleAttribute as String) ?? ""
            if role == "AXSecureTextField" || sub == "AXSecureTextField" { return "(I never type into password fields)" }
            let old = text(el, kAXValueAttribute as String) ?? ""
            AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, (old + t) as CFTypeRef)
            Thread.sleep(forTimeInterval: 0.3)
            return (text(el, kAXValueAttribute as String) ?? "").contains(t) ? nil : "(I tried to type but the text didn't appear)"
        }
    }

    /// Text of the window you were just using (a chat, a document, a form), read through Accessibility: no screenshot needed.
    static func appText() -> String? {
        guard trusted, let app = lastExternal else { return nil }
        let lines = elements(of: app, limit: 1200).filter { $0.role == "AXStaticText" || $0.role == "AXTextArea" || $0.role == "AXTextField" }.map { $0.title }.filter { !$0.isEmpty }
        let text = lines.joined(separator: "\n")
        return text.isEmpty ? nil : "App: \(app.localizedName ?? "?")\n" + String(text.suffix(4000))
    }

    // MARK: browsers (Chrome / Safari). Reading and filling only; never submit.

    static func browserName() -> String? {
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.localizedName }
        if let l = lastExternal?.localizedName, ["Google Chrome", "Safari"].contains(l) { return l }
        return running.contains("Google Chrome") ? "Google Chrome" : running.contains("Safari") ? "Safari" : nil
    }
    static func osa(_ lines: [String], args: [String] = []) -> (ok: Bool, out: String) {
        Proc.run("/usr/bin/osascript", lines.flatMap { ["-e", $0] } + args, timeout: 15)
    }
    static func runJS(_ js: String) -> String? {
        guard let b = browserName() else { return nil }
        let script = b == "Safari" ? ["on run {js}", "tell application \"Safari\" to do JavaScript js in current tab of front window", "end run"]
                                   : ["on run {js}", "tell application \"Google Chrome\" to execute active tab of front window javascript js", "end run"]
        let r = osa(script, args: [js]); return r.ok ? r.out : nil
    }
    static func pageText() -> String? { runJS("document.title + '\\n' + document.body.innerText")?.prefix(6000).description }

    static func registerBrowser() {
        Executor.register("browser_tabs", describe: { _ in "List your open browser tabs" }) { _, x in
            if x.dry { return nil }
            guard let b = browserName() else { return "(no Chrome or Safari is open)" }
            let s = b == "Safari" ? ["tell application \"Safari\" to get name of every tab of front window"] : ["tell application \"Google Chrome\" to get title of every tab of front window"]
            let r = osa(s); return r.ok ? "Tabs in \(b): " + r.out : "(I couldn't read the tabs: allow Jiyan to control \(b) when macOS asks)"
        }
        Executor.register("browser_open", describe: { "Open \($0.s("url") ?? "") in your browser" }) { a, x in
            guard let u = a.s("url"), let url = URL(string: u), ["http", "https"].contains(url.scheme) else { return "(bad address)" }
            x.onUI?("island"); if x.dry { print("DRY browser_open \(u)") } else { NSWorkspace.shared.open(url) }; return nil
        }
        Executor.register("browser_read", describe: { _ in "Read the text of your current browser page" }) { _, x in
            if x.dry { return nil }
            guard let t = pageText() else { return "(I couldn't read the page. In \(browserName() ?? "your browser"): enable Developer, Allow JavaScript from Apple Events)" }
            return t.isEmpty ? "(the page has no text)" : nil
        }
        Executor.register("browser_fill", describe: { a in "Fill in " + ((a.args["fields"] as? [[String: Any]])?.compactMap { $0["label"] as? String }.joined(separator: ", ") ?? "form fields") + " (I won't submit it)" }) { a, x in
            let fields = (a.args["fields"] as? [[String: Any]]) ?? []
            if x.dry { print("DRY browser_fill \(fields.count)"); return nil }
            var notes: [String] = []
            for f in fields {
                guard let label = f["label"] as? String, let value = f["value"] as? String else { continue }
                guard let fn = Bundle.main.resourceURL.flatMap({ try? String(contentsOf: $0.appendingPathComponent("ui/browser_fill.js"), encoding: .utf8) }) else { return "(fill script missing)" }
                let js = "(" + fn + ")(\(Self.jsString(label)),\(Self.jsString(value)))"
                switch runJS(js) {
                case "OK": break
                case "PASSWORD": notes.append("(I never fill password fields: “\(label)” is yours to type)")
                case "NOTFOUND": notes.append("(I couldn't find a field called “\(label)”)")
                case nil: return "(I couldn't reach the page. In \(browserName() ?? "your browser"): enable Developer, Allow JavaScript from Apple Events)"
                default: notes.append("(“\(label)” didn't keep the value I typed)")
                }
            }
            notes.append("Filled in. I did not submit it: check it and press Submit yourself.")
            return notes.joined(separator: " ")
        }
    }
    static func jsString(_ s: String) -> String { (try? JSONSerialization.data(withJSONObject: [s])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\"" }

    // MARK: Telegram (native macOS app): verify the open chat before sending, refuse if unsure

    static func telegramTexts() -> [String] {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "ru.keepcoder.Telegram" }) else { return [] }
        return elements(of: app, limit: 900).filter { $0.role == "AXStaticText" }.map { $0.title }
    }
    /// contacts in PROFILE: "mom": {"username": "x", "name": "Display Name"} (or just a username string, which can't be verified)
    static func contact(_ key: String) -> (user: String, name: String?)? {
        let c = (loadProfile()["contacts"] as? [String: Any]) ?? [:]
        let k = key.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")).lowercased()
        for (name, v) in c {
            if let o = v as? [String: Any], let u = o["username"] as? String, (name.lowercased() == k || u.lowercased() == k) { return (u, o["name"] as? String) }
            if let o = v as? [String: Any], o["username"] == nil, let n = o["name"] as? String, name.lowercased() == k || n.lowercased() == k { return ("", n) }   // known by Telegram name only
            if let u = v as? String, name.lowercased() == k || u.lowercased() == k { return (u, nil) }
        }
        return nil
    }
    /// Small models sometimes write "Ali Karim: Ali Karimov": keep the last part.
    static func cleanName(_ s: String) -> String { (s.split(separator: ":").last.map(String.init) ?? s).trimmingCharacters(in: .whitespaces) }
    static func registerTelegram() {
        Executor.register("telegram_open", describe: { "Open the Telegram chat “\($0.s("name") ?? "")”" }) { a, x in
            let name = cleanName(a.s("name") ?? ""); if name.isEmpty { return nil }
            if x.dry { print("DRY telegram_open \(name)"); return nil }
            x.onUI?("island"); return telegramOpenChat(name)
        }
        Executor.register("telegram_search", describe: { "Find “\($0.s("name") ?? "")” in Telegram" }) { a, x in
            let name = cleanName(a.s("name") ?? ""); if name.isEmpty { return nil }
            if x.dry { print("DRY telegram_search \(name)"); return nil }
            x.onUI?("island"); return telegramOpenChat(name)
        }
        Executor.register("message_open_chat", confirm: true, describe: { "Send in the chat that's open in Telegram: “\($0.s("text") ?? "")”" }) { a, x in
            let text = a.s("text") ?? ""; guard !text.isEmpty else { return nil }
            if x.dry { print("DRY message_open_chat \(text)"); return nil }
            guard trusted else { return needAX }
            guard let tg = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "ru.keepcoder.Telegram" }) else { return "(Telegram isn't open)" }
            x.onUI?("island"); tg.activate(); Thread.sleep(forTimeInterval: 0.5)
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            press(9, .maskCommand); Thread.sleep(forTimeInterval: 0.4); press(36); Thread.sleep(forTimeInterval: 0.9)
            return telegramTexts().contains(where: { $0.contains(text.prefix(30)) }) ? "Sent." : "(I pressed send. Check the chat to be sure it went to the right person.)"
        }
        Executor.register("telegram_message", confirm: true, describe: { a in
            let c = contact(cleanName(a.s("to") ?? ""))
            let who = c.map { "@" + $0.user + ($0.name.map { " (\($0))" } ?? "") } ?? "“\(cleanName(a.s("to") ?? ""))” (I will search Telegram for them and check the chat name before sending)"
            return "Send on Telegram to \(who): “\(a.s("text") ?? "")”" }) { a, x in
            let text = a.s("text") ?? "", to = cleanName(a.s("to") ?? "")
            guard !text.isEmpty, !to.isEmpty else { return "(I need a person and a message)" }
            let c = contact(to)
            // The name the chat header must show: the saved Telegram name if there is one, otherwise what the user called the person.
            let expected = c?.name ?? to.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
            if x.dry { print("DRY telegram [\(expected)]: \(text)"); return nil }
            guard trusted else { return needAX }
            x.onUI?("island")
            if let c, !c.user.isEmpty { NSWorkspace.shared.open(URL(string: "tg://resolve?domain=\(c.user)")!); Thread.sleep(forTimeInterval: 2.2) }
            else {   // no saved username: open the chat by its name from the chat list, then check it really is that person
                if let why = telegramOpenChat(expected) { return why }
                Thread.sleep(forTimeInterval: 1.2)
            }
            let seen = telegramTexts().map { $0.lowercased() }
            if seen.contains(where: { $0.contains("not found") || $0.contains("doesn't exist") || $0.contains("не найден") }) { return "(Telegram can't find them, so I didn't send anything.)" }
            let tokens = expected.lowercased().split(separator: " ").map(String.init)
            // a saved @username opens exactly that person, so the chat name only has to match when we searched by name
            let byUsername = !(c?.user.isEmpty ?? true) && c?.name == nil
            guard byUsername || seen.contains(where: { line in tokens.allSatisfy { line.contains($0) } }) else { return "(The chat that opened doesn't show “\(expected)”, so I didn't send anything. You can open the chat yourself and say it again.)" }
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            press(9, .maskCommand); Thread.sleep(forTimeInterval: 0.5)
            press(36); Thread.sleep(forTimeInterval: 1.0)
            return telegramTexts().contains(where: { $0.contains(text.prefix(30)) }) ? "Sent." : "(I pressed send, but I can't see the message in the chat: please check Telegram.)"
        }
    }

    // MARK: files

    static func registerFiles() {
        Executor.register("find_file", describe: { "Find files named “\($0.s("query") ?? "")”" }) { a, x in
            let q = a.s("query") ?? ""; if q.isEmpty { return nil }
            if x.dry { print("DRY find \(q)"); return nil }
            let r = Proc.run("/usr/bin/mdfind", ["-onlyin", NSHomeDirectory(), "-name", q], timeout: 8)
            let found = r.out.split(separator: "\n").filter { !$0.contains("/Library/") }.prefix(5)
            return found.isEmpty ? "(no files named “\(q)”)" : "Found: " + found.joined(separator: "; ")
        }
        Executor.register("evening", describe: { _ in "Check what's still due before you stop" }) { _, x in
            if x.dry { print("DRY evening"); }
            return Evening.check(Capabilities.tracker ?? Tracker(), name: (loadProfile()["name"] as? String) ?? "")
        }
        Executor.register("open_mentioned", describe: { _ in "Open the thing we just talked about" }) { _, x in
            if x.dry { print("DRY open_mentioned \(Evening.mentioned?.title ?? "-")"); return nil }
            x.onUI?("island"); let r = Evening.openMentioned(); return r.isEmpty ? nil : r
        }
        Executor.register("wake_at", describe: { "Wake you at \($0.args["h"] ?? "?"):\($0.args["m"] ?? "00")" }) { a, x in
            let h = (a.args["h"] as? Int) ?? 0, m = (a.args["m"] as? Int) ?? 0
            guard let d = Evening.next(h: h, m: m, ampm: a.s("ampm"), morning: a.args["morning"] as? Bool ?? false) else { return "(That time doesn't work.)" }
            let what = a.s("text") ?? Evening.mentioned.map { "Good morning. Time to finish your \($0.title)." } ?? "Good morning. Time to get up."
            let f = DateFormatter(); f.dateFormat = Calendar.current.component(.minute, from: d) == 0 ? "h a" : "h:mm a"
            if !x.dry { Evening.alarm(at: d, text: what) { t in Capabilities.onAlarm?(t) } } else { print("DRY wake_at \(d)") }
            return "Reminder set for \(f.string(from: d))."
        }
        Executor.register("like_post", describe: { _ in "Like the video or post on the page" }) { _, x in
            if x.dry { print("DRY like_post"); return nil }
            guard trusted else { return needAX }
            x.onUI?("island"); Thread.sleep(forTimeInterval: 0.4)
            return Evening.like()
        }
        Executor.register("email_summary", describe: { _ in "Check your email and cold-email replies" }) { _, x in
            if x.dry { print("DRY email_summary"); return nil }
            if Outreach.load().isEmpty { _ = Outreach.importLog() }
            return Outreach.sync() ?? "(I can't read Mail yet. Allow Jiyan to control Mail when macOS asks, and make sure your Gmail is added in Mail.)"
        }
        Executor.register("chatgpt_batch", confirm: true, describe: { a in
            let n = (a.args["count"] as? Int) ?? 10
            return "Send your outreach prompt and the next \(n) contacts (names, emails, research areas) to ChatGPT in Chrome, then save the emails it writes as drafts in Mail. Nothing is sent." }) { a, x in
            let n = min(25, max(1, (a.args["count"] as? Int) ?? 10))
            let people = Outreach.nextContacts(n)
            guard !people.isEmpty else { return "(There are no un-emailed contacts left. Put a CSV of contacts in Jiyan's outreach folder: \(Outreach.folder.path))" }
            if x.dry { print("DRY chatgpt_batch \(people.count)"); return nil }
            x.onUI?("island")
            let template = (try? String(contentsOf: Outreach.promptURL, encoding: .utf8)) ?? Outreach.defaultPrompt
            let list = people.map { "- \($0["name"] ?? ""), \($0["title"] ?? ""), \($0["university"] ?? ""), \($0["email"] ?? ""): \($0["research_area"] ?? "")" }.joined(separator: "\n")
            guard let emails = Outreach.chatgpt(template + "\n" + list, progress: { _ in }) else { return "(ChatGPT didn't give me the emails in the format I asked for. Check the ChatGPT tab; you can copy them from there.)" }
            var saved = 0
            for e in emails { if let to = e["to"], let subj = e["subject"], let body = e["body"], Outreach.draft(to: to, subject: subj, body: body) { saved += 1 } }
            return "ChatGPT wrote \(emails.count) emails; \(saved) are saved as drafts in Mail. Review them and press Send yourself."
        }
        Executor.register("smart_find", describe: { "Find “\($0.s("query") ?? "")” on your Mac" }) { a, x in
            let q = a.s("query") ?? ""; if q.isEmpty { return nil }
            let hits = SmartFind.search(q)
            Capabilities.lastFound = hits.map { $0.path }
            if hits.isEmpty { return "(I couldn't find anything like “\(q)”. Tell me roughly what it is: a movie, a song, a document…)" }
            if a.args["open"] as? Bool == true, hits.count == 1 || hits[0].score > hits[1].score + 0.5 {   // "play the movie": no need to ask when one clearly fits
                if !x.dry { x.onUI?("island"); NSWorkspace.shared.open(URL(fileURLWithPath: hits[0].path)); Evening.playFullscreen(hits[0].path) }
                return "Opened \(URL(fileURLWithPath: hits[0].path).lastPathComponent)."
            }
            if !x.dry { DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hits[0].path)]) } }   // show it in Finder
            return "I found \(URL(fileURLWithPath: hits[0].path).lastPathComponent)\(hits.count > 1 ? " and \(hits.count - 1) other match\(hits.count == 2 ? "" : "es")" : ""). Should I open it?"
        }
        Executor.register("open_found", describe: { "Open result number \($0.args["n"] ?? "?")" }) { a, x in
            let n = (a.args["n"] as? Int) ?? 1
            guard n >= 1, n <= Capabilities.lastFound.count else { return "(There's no result number \(n). Search again first.)" }
            let p = Capabilities.lastFound[n - 1]
            if x.dry { print("DRY open_found \(p)"); return nil }
            x.onUI?("island"); NSWorkspace.shared.open(URL(fileURLWithPath: p)); Evening.playFullscreen(p)
            return Evening.videoExts.contains(URL(fileURLWithPath: p).pathExtension.lowercased()) ? "Playing." : "Opened \(URL(fileURLWithPath: p).lastPathComponent)."
        }
        Executor.register("open_file", describe: { "Open the file “\($0.s("query") ?? "")”" }) { a, x in
            let q = (a.s("query") ?? "").trimmingCharacters(in: .whitespaces); if q.isEmpty { return nil }
            guard let path = findDocument(q) else {
                let hits = SmartFind.search(q); Capabilities.lastFound = hits.map { $0.path }
                if hits.isEmpty { return "(I couldn't find a file like “\(q)”)" }
                if !x.dry { DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hits[0].path)]) } }
                return "No file has exactly that name. The closest is \(URL(fileURLWithPath: hits[0].path).lastPathComponent). Should I open it?"
            }
            if x.dry { print("DRY open_file \(path)"); return nil }
            x.onUI?("island"); NSWorkspace.shared.open(URL(fileURLWithPath: path)); return "Opened \(URL(fileURLWithPath: path).lastPathComponent)."
        }
        Executor.register("read_aloud", describe: { _ in "Read the front document aloud" }) { _, _ in nil }   // handled by the Agent (it needs the voice)
        Executor.register("rename_file", confirm: true, describe: { "Rename \($0.s("path") ?? "") to “\($0.s("new_name") ?? "")”" }) { a, x in
            let p = NSString(string: a.s("path") ?? "").expandingTildeInPath, n = a.s("new_name") ?? ""
            guard FileManager.default.fileExists(atPath: p), !n.isEmpty, !n.contains("/") else { return "(I can't rename that)" }
            let dst = URL(fileURLWithPath: p).deletingLastPathComponent().appendingPathComponent(n).path
            guard !FileManager.default.fileExists(atPath: dst) else { return "(a file with that name already exists)" }
            if x.dry { print("DRY rename \(p) -> \(dst)"); return nil }
            do { try FileManager.default.moveItem(atPath: p, toPath: dst) } catch { return "(rename failed)" }
            x.pushUndo { try? FileManager.default.moveItem(atPath: dst, toPath: p) }; return "Renamed. Say “undo” to put it back."
        }
    }

    /// Best matching document in your home folder: name contains the words, most recently used first.
    static func findDocument(_ q: String) -> String? {
        let words = q.lowercased().split(separator: " ").filter { !["my", "the", "a", "file", "document", "doc", "pdf", "called", "named"].contains($0) }
        guard let first = words.max(by: { $0.count < $1.count }) else { return nil }
        let r = Proc.run("/usr/bin/mdfind", ["-onlyin", NSHomeDirectory(), "kMDItemFSName == \"*\(first)*\"cd && kMDItemContentTypeTree == \"public.content\""], timeout: 8)
        // documents only (never scripts or code), and not inside app/build folders
        let docs: Set<String> = ["pdf", "doc", "docx", "pages", "txt", "md", "rtf", "key", "ppt", "pptx", "xls", "xlsx", "numbers", "csv", "epub", "odt", "png", "jpg", "jpeg", "heic"]
        let cands = r.out.split(separator: "\n").map(String.init).filter { p in
            !p.contains("/Library/") && !p.contains("/.") && !p.contains("/node_modules/") && !p.contains("/vendor/") && !p.contains("/build/")
                && docs.contains(URL(fileURLWithPath: p).pathExtension.lowercased()) && words.allSatisfy { p.lowercased().contains($0) } }
        func used(_ p: String) -> Date { ((try? URL(fileURLWithPath: p).resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate) ?? .distantPast }
        return cands.prefix(30).max(by: { used($0) < used($1) })
    }

    /// Text of the document in front: the browser page, a text area through the driver/Accessibility, or what is visible on screen.
    static func documentText() -> String? {
        focusTarget()
        if let b = browserName(), lastExternal?.localizedName == b, let t = pageText(), t.count > 200 { return t }
        if let app = lastExternal {
            let els = elements(of: app, limit: 1500)
            let big = els.filter { $0.role == "AXTextArea" || $0.role == "AXStaticText" }.map { $0.title }.filter { $0.count > 20 }
            let t = big.joined(separator: "\n"); if t.count > 200 { return t }
        }
        if CGPreflightScreenCaptureAccess(), let img = Screen.capture() { defer { try? FileManager.default.removeItem(atPath: img) }; let t = Screen.ocr(img); return t.isEmpty ? nil : t }
        return nil
    }

    // MARK: reminders, media, skills

    static func registerMisc() {
        Executor.register("remind", describe: { "Remind you in \($0.args["minutes"] ?? "?") min: \($0.s("text") ?? "")" }) { a, x in
            let mins = (a.args["minutes"] as? Int) ?? Int((a.args["minutes"] as? Double) ?? 0), text = a.s("text") ?? "Jiyan"
            guard mins > 0, mins <= 60 * 24 * 7 else { return "(that reminder time doesn't work)" }
            if x.dry { print("DRY remind \(mins) \(text)"); return nil }
            ReminderCenter.schedule(minutes: mins, text: text); return nil
        }
        Executor.register("quit_app", describe: { "Quit the app “\($0.s("name") ?? "")”" }) { a, x in
            let want = Executor.normalizeName(a.s("name") ?? "")
            guard !want.isEmpty else { return nil }
            guard let app = Executor.runningApp(want) else { let n = a.s("name") ?? "that app"; return "(\(n.prefix(1).uppercased() + n.dropFirst()) isn't open)" }
            if x.dry { print("DRY quit_app \(app.localizedName ?? "")"); return nil }
            app.terminate(); return nil   // a normal quit: the app still asks about unsaved work
        }
        Executor.register("take_photo", describe: { _ in "Take a photo with Photo Booth" }) { _, x in
            if x.dry { print("DRY take_photo"); return nil }
            guard trusted else { return needAX }
            x.onUI?("island")
            let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.PhotoBooth" })
            if running == nil { Proc.run("/usr/bin/open", ["-a", "Photo Booth"]); Thread.sleep(forTimeInterval: 3.0) }   // the camera needs a moment to start
            else { running?.activate(); Thread.sleep(forTimeInterval: 0.6) }
            // Photo Booth: File > Take Photo is ⌘T (it counts down 3, 2, 1)
            if KDriver.shared.available, let pb = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.PhotoBooth" }),
               KDriver.shared.call("ax.menu", ["pid": Int(pb.processIdentifier), "path": ["File", "Take Photo"]]).1 == nil { return "Smile: 3, 2, 1." }
            press(17, .maskCommand); return "Smile: 3, 2, 1."
        }
        Executor.register("youtube_play", describe: { "Play “\($0.s("query") ?? "")” on YouTube" }) { a, x in
            let q = a.s("query") ?? ""
            guard let e = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), let results = URL(string: "https://www.youtube.com/results?search_query=" + e) else { return nil }
            // open the first video so it starts playing, not just the list of results
            var target = results
            if let page = Research.get(results)?.html, let m = page.firstMatch(of: /"videoId":"([A-Za-z0-9_-]{11})"/), let u = URL(string: "https://www.youtube.com/watch?v=\(m.1)") { target = u }
            if x.dry { print("DRY youtube_play \(target.absoluteString)"); return nil }
            x.onUI?("island"); NSWorkspace.shared.open(target); return nil
        }
        Executor.register("media", describe: { "\($0.s("mode") ?? "play") music" }) { a, x in
            let cmd = ["pause": "playpause", "play": "playpause", "next": "next track"][a.s("mode") ?? ""] ?? "playpause"
            if x.dry { print("DRY media \(cmd)"); return nil }
            let running = NSWorkspace.shared.runningApplications.compactMap { $0.localizedName }
            let app = running.contains("Spotify") ? "Spotify" : "Music"
            osa(["tell application \"\(app)\" to \(cmd)"]); return nil
        }
        Executor.register("save_skill", describe: { "Save the last task as “\($0.s("name") ?? "")”" }) { a, _ in
            guard let n = a.s("name"), !n.isEmpty, let ag = agent else { return nil }
            let safe = ag.lastRunnable()
            guard !safe.isEmpty else { return "(nothing to save yet: do the task once first)" }
            Skills.save(n, safe); return "Saved as “\(n)”."
        }
        Executor.register("run_skill", describe: { "Run the saved task “\($0.s("name") ?? "")”" }) { a, x in
            guard let acts = Skills.load(a.s("name") ?? "") else { return "(I don't have a saved task called “\(a.s("name") ?? "")”)" }
            return x.run(acts).joined(separator: " ")
        }
    }
}

enum ReminderCenter {
    /// A notification at a date (used for deadlines: the day before at 9:00 and on the day at 8:00).
    static func schedule(at date: Date, text: String) {
        guard Bundle.main.bundleIdentifier != nil, date > Date() else { return }
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let content = UNMutableNotificationContent(); content.title = "Jiyan"; content.body = text; content.sound = .default
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            c.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
        }
    }
    static func deadline(_ title: String, due: Date) {
        let cal = Calendar.current
        if let before = cal.date(byAdding: .day, value: -1, to: due).flatMap({ cal.date(bySettingHour: 9, minute: 0, second: 0, of: $0) }) { schedule(at: before, text: "Tomorrow: \(title)") }
        if let on = cal.date(bySettingHour: 8, minute: 0, second: 0, of: due) { schedule(at: on, text: "Today: \(title)") }
    }
    static func schedule(minutes: Int, text: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let content = UNMutableNotificationContent(); content.title = "Jiyan"; content.body = text; content.sound = .default
            c.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(minutes * 60), repeats: false)))
        }
    }
}

/// Saved skills: a task that worked can be replayed by name. Only actions that never need a click are stored.
enum Skills {
    private static var url: URL { dataDir().appendingPathComponent("skills.json") }
    private static func all() -> [String: [[String: Any]]] {
        guard let d = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: [[String: Any]]] ?? [:]
    }
    static func save(_ name: String, _ acts: [Act]) {
        var a = all(); a[name.lowercased()] = acts.map { var j = $0.args; j["type"] = $0.type; return j }
        try? JSONSerialization.data(withJSONObject: a, options: .prettyPrinted).write(to: url, options: .atomic)
    }
    static func load(_ name: String) -> [Act]? { all()[name.lowercased()]?.compactMap { Act(json: $0) } }
}


/// Phrases the user taught Jiyan ("when I say study mode, open Notes and mute"). Matched before anything else, so they answer instantly.
enum Aliases {
    struct Alias { var phrase: String; var acts: [Act]; var lines: [String] }
    private static var url: URL { dataDir().appendingPathComponent("aliases.json") }
    static func all() -> [Alias] {
        guard let d = try? Data(contentsOf: url), let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else { return [] }
        return arr.compactMap { j in
            guard let p = j["phrase"] as? String, let a = j["acts"] as? [[String: Any]] else { return nil }
            return Alias(phrase: p, acts: a.compactMap { Act(json: $0) }, lines: (j["lines"] as? [String]) ?? [])
        }
    }
    static func save(_ list: [Alias]) {
        let arr = list.map { a -> [String: Any] in ["phrase": a.phrase, "lines": a.lines, "acts": a.acts.map { var j = $0.args; j["type"] = $0.type; return j }] }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: arr, options: .prettyPrinted).write(to: url, options: .atomic)
    }
    static func add(_ a: Alias) { var l = all().filter { $0.phrase != a.phrase }; l.append(a); save(l) }
    @discardableResult static func remove(_ phrase: String) -> Bool { let key = Router.norm(phrase); let l = all(); let k = l.filter { $0.phrase != key }; save(k); return k.count != l.count }
    /// exact phrase, or the phrase followed by up to two filler words ("study mode please")
    static func match(_ normalized: String) -> Alias? {
        let toks = normalized.split(separator: " ").map(String.init)
        return all().first { a in let p = a.phrase.split(separator: " ").map(String.init); return toks == p || (toks.count <= p.count + 2 && Array(toks.prefix(p.count)) == p) }
    }
}

/// Things the user asked Jiyan to remember about how they like to be helped. They go into every prompt.
enum Preferences {
    static var url: URL { dataDir().appendingPathComponent("preferences.txt") }
    static func read() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    static func add(_ line: String) {
        var lines = read().split(separator: "\n").map(String.init); lines.append(line)
        try? lines.suffix(40).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

extension Capabilities {
    static func registerLearning() {
        Executor.register("research", describe: { "Research \($0.s("topic") ?? "")" }) { _, _ in nil }   // handled by the Agent
        Executor.register("email_draft", describe: { "Open an email to \($0.s("to") ?? "") (you press Send)" }) { a, x in
            var c = URLComponents(); c.scheme = "mailto"; c.path = a.s("to") ?? ""
            c.queryItems = [URLQueryItem(name: "subject", value: a.s("subject") ?? ""), URLQueryItem(name: "body", value: a.s("body") ?? "")]
            guard let u = c.url else { return "(I couldn't build that email)" }
            if x.dry { print("DRY email_draft \(u.absoluteString.prefix(80))"); return nil }
            x.onUI?("island"); NSWorkspace.shared.open(u); return "The email is ready in your mail app. Check it and press Send yourself."
        }
        Executor.register("email_check", describe: { _ in "Check your unread email in Mail" }) { _, x in
            if x.dry { print("DRY email_check"); return nil }
            let r = osa(["tell application \"Mail\"", "set out to \"\"", "set msgs to (messages of inbox whose read status is false)", "set n to count of msgs", "repeat with i from 1 to (n as integer)", "if i > 6 then exit repeat", "set m to item i of msgs", "set out to out & (sender of m) & \": \" & (subject of m) & linefeed", "end repeat", "return (n as text) & \" unread\" & linefeed & out", "end tell"])
            return r.ok ? r.out : "(I can only read email from the Mail app. If you use Gmail in the browser, say “open Gmail”.)"
        }
        Executor.register("forget_alias", describe: { "Forget the phrase “\($0.s("phrase") ?? "")”" }) { a, _ in Aliases.remove(a.s("phrase") ?? "") ? nil : "(I don't know a phrase called “\(a.s("phrase") ?? "")”)" }
        Executor.register("remember_pref", describe: { "Remember: \($0.s("text") ?? "")" }) { a, _ in if let t = a.s("text"), !t.isEmpty { Preferences.add(t) }; return nil }
        Executor.register("send_to_phone", describe: { "Send \((($0.s("path") ?? "") as NSString).lastPathComponent) to your Telegram" }) { a, x in
            guard let p = a.s("path"), !p.isEmpty else { return "(which file?)" }
            if x.dry { print("DRY send_to_phone \(p)"); return nil }
            return Cloud.sendFile(p) ?? "Sent \((p as NSString).lastPathComponent) to your Telegram."
        }
        Executor.register("send_found", describe: { "Send result \($0.args["n"] ?? "1") of the last search to your Telegram" }) { a, x in
            let n = (a.args["n"] as? Int) ?? 1
            guard n >= 1, n <= lastFound.count else { return "(there's no search result \(n))" }
            if x.dry { print("DRY send_found \(lastFound[n - 1])"); return nil }
            return Cloud.sendFile(lastFound[n - 1]) ?? "Sent \((lastFound[n - 1] as NSString).lastPathComponent) to your Telegram."
        }
        // what Jiyan learns about the user in conversation (interviews, people who inspire them): stored in profile.json "facts"
        Executor.register("remember_fact", describe: { "Remember about you: \($0.s("text") ?? "")" }) { a, x in
            guard let t = a.s("text")?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            if x.dry { print("DRY remember_fact [\(a.s("topic") ?? "about")] \(t)"); return nil }
            ProfileFacts.add(t, topic: a.s("topic") ?? "about"); return nil
        }
        Executor.register("teach", describe: { "Learn the phrase “\($0.s("phrase") ?? "")”" }) { _, _ in nil }   // handled by the Agent (it shows what will be stored)
        Executor.register("do", describe: { "Do: \($0.s("goal") ?? "")" }) { _, _ in nil }                      // handled by the Agent (step-by-step loop)
    }
}
