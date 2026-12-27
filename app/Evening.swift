import AppKit

/// Small things a real evening needs: "I'm done for today" (what's still due), "open it", "read me the last paragraph",
/// "wake me at 7:30", playing a found movie full screen, and "like this video" in the browser.
enum Evening {
    static var mentioned: Item?
    static var mentionedAt = Date.distantPast

    // MARK: "I'm done for today"

    static func check(_ tracker: Tracker, name: String) -> String {
        tracker.load()
        let cal = Calendar.current, now = Date()
        let endTomorrow = cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: now))!
        let open = tracker.items.filter { !$0.done && ($0.due.map { $0 < endTomorrow } ?? false) }
        // lead with what's coming up next; things already overdue come after
        let soon = open.filter { $0.due! >= now }.sorted { $0.due! < $1.due! } + open.filter { $0.due! < now }.sorted { $0.due! > $1.due! }
        guard let first = soon.first, let due = first.due else {
            mentioned = nil
            return "Nothing is due tomorrow. Good night" + (name.isEmpty ? "." : ", \(name).")
        }
        mentioned = first; mentionedAt = now
        var title = first.title
        for p in ["my ", "your ", "the "] where title.lowercased().hasPrefix(p) { title = String(title.dropFirst(p.count)) }
        let hasTime = cal.component(.hour, from: due) != 0 || cal.component(.minute, from: due) != 0
        let tf = DateFormatter(); tf.dateFormat = cal.component(.minute, from: due) == 0 ? "h a" : "h:mm a"
        let when = due < now ? "is overdue" : (cal.isDateInToday(due) ? "is due today" : "is due tomorrow") + (hasTime ? " at \(tf.string(from: due))" : "")
        var s = "Before you go, your \(title) \(when). It's not finished."
        let late = soon.dropFirst().filter { $0.due! < now }.count, more = soon.count - 1 - late
        if more > 0 { s += " And \(more) more thing\(more == 1 ? " is" : "s are") due by tomorrow." }
        if late > 0 { s += " \(late) \(late == 1 ? "thing is" : "things are") overdue." }
        return s
    }

    /// "Open it" right after the check: the item's link or file, or the document that matches its name.
    static func openMentioned() -> String {
        guard let it = mentioned else { return "(Open what? Tell me the name.)" }
        if let m = it.note.firstMatch(of: /https?:\/\/\S+/), let u = URL(string: String(m.0)) { NSWorkspace.shared.open(u); return "" }
        if let m = it.note.firstMatch(of: /(?:~|\/Users)\/[^\n]+/) {
            let p = NSString(string: String(m.0).trimmingCharacters(in: .whitespaces)).expandingTildeInPath
            if FileManager.default.fileExists(atPath: p) { NSWorkspace.shared.open(URL(fileURLWithPath: p)); return "" }
        }
        let doc = Capabilities.findDocument(it.title); jlog("open it: \(it.title) -> \(doc ?? "no file by name")")
        if let p = doc { NSWorkspace.shared.open(URL(fileURLWithPath: p)); return "" }   // a file named after it
        let hits = SmartFind.search(it.title).filter { !videoExts.contains(URL(fileURLWithPath: $0.path).pathExtension.lowercased()) }
        guard let h = hits.first else { return "(I couldn't find a file for “\(it.title)”. Say “find my \(it.title)”.)" }
        NSWorkspace.shared.open(URL(fileURLWithPath: h.path)); return ""
    }

    // MARK: "read me the last paragraph"

    /// Picks a paragraph of the front document, selects it on screen (so it is highlighted) and returns its text.
    static func paragraph(_ part: String) -> String? {
        Capabilities.focusTarget()
        if let app = Capabilities.lastExternal ?? NSWorkspace.shared.frontmostApplication {
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            if let w = Capabilities.attr(ax, kAXFocusedWindowAttribute as String) {
                // the biggest editable text in the window (TextEdit, Pages, Notes, Word)
                var best: (AXUIElement, String)?, queue = [w as! AXUIElement], seen = 0
                while !queue.isEmpty, seen < 3000 {
                    let e = queue.removeFirst(); seen += 1
                    let role = Capabilities.attr(e, kAXRoleAttribute as String) as? String ?? ""
                    if role == "AXTextArea", let v = Capabilities.attr(e, kAXValueAttribute as String) as? String, v.count > (best?.1.count ?? 40) { best = (e, v) }
                    if let kids = Capabilities.attr(e, kAXChildrenAttribute as String) as? [AXUIElement] { queue += kids }
                }
                if let (el, text) = best, let (range, para) = pick(text, part) {
                    var r = CFRange(location: range.location, length: range.length)
                    if let v = AXValueCreate(.cfRange, &r) { AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, v) }
                    if app.bundleIdentifier == "com.apple.TextEdit" { Thread.sleep(forTimeInterval: 0.15); Capabilities.press(38, .maskCommand) }   // Edit > Find > Jump to Selection
                    return para
                }
            }
        }
        guard let t = Capabilities.documentText() else { return nil }
        return pick(t, part)?.1
    }

    static func pick(_ text: String, _ part: String) -> (NSRange, String)? {
        let ns = text as NSString; var paras: [(NSRange, String)] = []; var loc = 0
        for line in text.components(separatedBy: "\n") {
            let len = (line as NSString).length
            let t = line.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { paras.append((NSRange(location: loc, length: len), t)) }
            loc += len + 1
        }
        _ = ns
        guard !paras.isEmpty else { return nil }
        let body = paras.filter { $0.1.count > 40 }   // skip titles and headings
        let list = body.isEmpty ? paras : body
        switch part {
        case "first": return list.first
        case "second": return list.count > 1 ? list[1] : list.last
        default: return list.last
        }
    }

    // MARK: "wake me at 7:30"

    static func next(h: Int, m: Int, ampm: String?, morning: Bool) -> Date? {
        var hh = h
        if let a = ampm { if a.hasPrefix("p"), h < 12 { hh += 12 }; if a.hasPrefix("a"), h == 12 { hh = 0 } }
        else if !morning, h < 12 {   // "remind me at 8" in the evening means 8 pm
            let cal = Calendar.current
            if let pm = cal.date(bySettingHour: h + 12, minute: m, second: 0, of: Date()), pm > Date(),
               (cal.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? .distantPast) <= Date() { return pm }
        }
        guard hh < 24, m < 60, var d = Calendar.current.date(bySettingHour: hh, minute: m, second: 0, of: Date()) else { return nil }
        while d <= Date() { d = Calendar.current.date(byAdding: .day, value: 1, to: d)! }
        return d
    }

    static var alarms: [Timer] = []
    /// A notification, and while Jiyan is running a sound that repeats until you notice.
    static func alarm(at date: Date, text: String, onFire: @escaping (String) -> Void) {
        ReminderCenter.schedule(at: date, text: text)
        let t = Timer(fire: date, interval: 0, repeats: false) { _ in
            for i in 0..<6 { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.6) { NSSound(named: "Glass")?.play() } }
            onFire(text)
        }
        RunLoop.main.add(t, forMode: .common); alarms.append(t)
    }

    // MARK: play a movie full screen

    static let videoExts: Set<String> = ["mp4", "mkv", "mov", "avi", "m4v", "webm", "wmv"]
    static func playFullscreen(_ path: String) {
        guard videoExts.contains(URL(fileURLWithPath: path).pathExtension.lowercased()) else { return }
        DispatchQueue.global().async {
            Thread.sleep(forTimeInterval: 2.5)
            let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
            if id == "com.apple.QuickTimePlayerX" {
                _ = Capabilities.osa(["tell application \"QuickTime Player\"", "tell front document", "set presenting to true", "play", "end tell", "end tell"])
            } else if id.lowercased().contains("vlc") { Capabilities.press(3, .maskCommand) }                      // VLC: ⌘F
            else { Capabilities.press(3, [.maskCommand, .maskControl]) }                                          // IINA and most players: ⌃⌘F
            _ = Capabilities.osa(["set v to output volume of (get volume settings)", "if v < 60 then", "set volume output volume 60", "else", "set volume output volume (v + 15)", "end if"])
        }
    }

    // MARK: "like this video"

    /// Finds the like button nearest the middle of the page, glides the real cursor to it and clicks.
    static func like() -> String {
        guard let b = Capabilities.browserName() else { return "(Open the video in Chrome or Safari first.)" }
        NSWorkspace.shared.runningApplications.first { $0.localizedName == b }?.activate()
        Thread.sleep(forTimeInterval: 0.5)
        let find = """
        (function(){
          var vh=innerHeight,best=null,bd=1e9;
          var sels=['svg[aria-label="Like"]','svg[aria-label="Unlike"]','button[aria-label^="like this video" i]','like-button-view-model button','#like-button button'];
          sels.forEach(function(s){document.querySelectorAll(s).forEach(function(e){var r=e.getBoundingClientRect();if(r.width<4||r.bottom<0||r.top>vh)return;var d=Math.abs(r.top+r.height/2-vh/2);if(d<bd){bd=d;best=e}})});
          if(!best)return 'NONE';
          var t=best.closest('[role=button],button')||best;
          if(best.getAttribute('aria-label')==='Unlike'||t.getAttribute('aria-pressed')==='true')return 'LIKED';
          window.__jiyanLike=t;var r=t.getBoundingClientRect();
          return Math.round(window.screenX+(outerWidth-innerWidth)/2+r.left+r.width/2)+','+Math.round(window.screenY+(outerHeight-innerHeight)+r.top+r.height/2);
        })()
        """
        let check = "(function(){var t=window.__jiyanLike;if(!t)return '?';var s=t.querySelector&&t.querySelector('svg[aria-label]');return (s&&s.getAttribute('aria-label')==='Unlike')||t.getAttribute('aria-pressed')==='true'?'Y':'N'})()"
        for attempt in 0..<2 {   // the first click can just bring the window forward: look again and click once more
            guard let res = Capabilities.runJS(find) else { return "(I can't reach the browser page. Check “Allow JavaScript from Apple Events” in the browser's Developer menu.)" }
            if res == "LIKED" { return attempt == 0 ? "Already liked." : "Liked." }
            let xy = res.split(separator: ",").compactMap { Double($0) }
            guard xy.count == 2 else { return "(I can't see a like button on this page.)" }
            glide(to: CGPoint(x: xy[0], y: xy[1]))
            Thread.sleep(forTimeInterval: 0.9)
            if Capabilities.runJS(check) != "N" { return "Liked." }
        }
        return "(I clicked the like button, but it doesn't look liked. Check the page.)"
    }

    /// Moves the real cursor smoothly (so you can see it travel), then clicks.
    static func glide(to p: CGPoint) {
        let start = CGEvent(source: nil)?.location ?? p
        let steps = 40
        for i in 1...steps {
            let t = Double(i) / Double(steps), e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            let q = CGPoint(x: start.x + (p.x - start.x) * e, y: start.y + (p.y - start.y) * e)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: q, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(18_000)
        }
        usleep(150_000)
        for t in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(60_000) }
    }
}

/// "Go dark": a black screen over everything (cursor hidden) so the laptop looks off; a double clap fades it into Jiyan.
/// Made for filming. Press Esc, click, or clap twice to leave.
final class Standby {
    static let shared = Standby()
    private var win: NSWindow?
    private var monitor: Any?
    var isOn: Bool { win != nil }
    var onWake: (() -> Void)?

    func on() {
        guard win == nil, let screen = NSScreen.main else { return }
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = .screenSaver; w.backgroundColor = .black; w.isOpaque = true; w.ignoresMouseEvents = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.alphaValue = 0; w.orderFrontRegardless(); win = w
        NSAnimationContext.runAnimationGroup { $0.duration = 0.8; w.animator().alphaValue = 1 }
        NSCursor.hide()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] e in
            if e.type == .leftMouseDown || e.keyCode == 53 { self?.off(fade: 0.3) }; return e }
        w.makeKey()
    }
    /// fade: how long the black takes to melt away (the orb is already behind it).
    func off(fade: Double = 1.6) {
        guard let w = win else { return }
        win = nil; NSCursor.unhide()
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        NSAnimationContext.runAnimationGroup({ $0.duration = fade; w.animator().alphaValue = 0 }, completionHandler: { w.orderOut(nil) })
    }
}
