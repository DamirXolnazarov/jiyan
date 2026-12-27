import AppKit
import IOKit.pwr_mgt
import WebKit
import Carbon.HIToolbox

/// Static personal info lives in Application Support (never in the repo). A fresh install gets this invented example.
private let defaultProfile = """
{"name":"Aziza","academics":[],"projects":[],"research":[],"stats":[],"contacts":{}}
"""

func loadProfile() -> [String: Any] {
    let url = dataDir().appendingPathComponent("profile.json")
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !FileManager.default.fileExists(atPath: url.path) { try? defaultProfile.write(to: url, atomically: true, encoding: .utf8) }
    return ((try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
}

final class ClickThroughWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FullWindow: NSWindow {
    var allowKey = true
    override var canBecomeKey: Bool { allowKey }
    var onHide: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onHide?() }
}

// MARK: global hotkeys (hold Option+Space to talk, Control+Option+Command+. to stop everything)

enum HotKeys {
    static var onTalkDown: (() -> Void)?, onTalkUp: (() -> Void)?, onStop: (() -> Void)?
    static var talkEnabled = true
    private static var refs: [EventHotKeyRef?] = [nil, nil]
    fileprivate static var talking = false
    static func register() {
        var spec = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                    EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, ev, _ in
            var hk = EventHotKeyID()
            GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let pressed = GetEventKind(ev) == UInt32(kEventHotKeyPressed)
            DispatchQueue.main.async {
                if hk.id == 1 { guard HotKeys.talkEnabled else { return }
                    if pressed, !HotKeys.talking { HotKeys.talking = true; HotKeys.onTalkDown?() } else if !pressed, HotKeys.talking { HotKeys.talking = false; HotKeys.onTalkUp?() } }
                if hk.id == 2, pressed { HotKeys.onStop?() }
            }
            return noErr
        }, 2, &spec, nil, nil)
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), EventHotKeyID(signature: OSType(0x4A495941), id: 1), GetApplicationEventTarget(), 0, &refs[0])
        RegisterEventHotKey(UInt32(kVK_ANSI_Period), UInt32(cmdKey | optionKey | controlKey), EventHotKeyID(signature: OSType(0x4A495941), id: 2), GetApplicationEventTarget(), 0, &refs[1])
    }
}

// MARK: the window + voice loop

final class UIHost: NSObject, WKScriptMessageHandler {
    let tracker: Tracker
    let agent: Agent
    let recorder = UtteranceRecorder()
    let speaker = Speaker()
    let wake = WakeListener()
    let wwake = WhisperWake()
    let web: WKWebView
    let window: FullWindow
    enum Mode { case full, island, mini }   // mini: a small orb that stays at the top so Jiyan never just vanishes
    private(set) var mode = Mode.full
    private var busy = false, conversation = true, closeAfterReply = false, muted = false
    private var islandHeight: CGFloat = 128
    private var uzNotice = false
    private var idleHide: DispatchWorkItem?
    /// The island leaves 12 s after the last thing it said, so it never sits in your way.
    private func armIdleHide() {
        idleHide?.cancel()
        let w = DispatchWorkItem { [weak self] in if let self, self.mode == .island, !self.busy, self.agent.pending == nil { self.recorder.cancel(); self.js("jiyan.setState('idle')"); self.hide() } }   // back up into the notch
        idleHide = w; DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: w)
    }
    private var pendingShown = Date.distantPast
    var onVisible: ((Bool) -> Void)?
    var onMuteChanged: ((Bool) -> Void)?
    var onSettingsChanged: (() -> Void)?

    init(tracker: Tracker) {
        self.tracker = tracker
        agent = Agent(tracker: tracker)
        let cfg = WKWebViewConfiguration()
        web = ClickThroughWebView(frame: .zero, configuration: cfg)
        window = FullWindow(contentRect: NSScreen.main!.visibleFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        cfg.userContentController.add(self, name: "jiyan")
        agent.onUI = { [weak self] m in DispatchQueue.main.async { self?.uiRequest(m) } }
        agent.onProgress = { [weak self] p in self?.json("jiyan.progress", p) }
        // Jiyan on Telegram: shared tracker + commands from the phone
        Cloud.start(tracker: tracker, run: { [weak self] text, done in
            guard let a = self?.agent else { return }
            a.viaTelegram = true
            a.handle(text) { r in a.viaTelegram = false; done(r) }
        }, confirm: { [weak self] pid, yes, done in
            guard let a = self?.agent else { return }
            if yes { a.confirm(pid, completion: done) } else { a.cancelPending(); done(Reply("Cancelled.")) }
        })
        agent.onSpecial = { [weak self] s in DispatchQueue.main.async { if s == "stop" { self?.stopAll() } else if s == "mute" { self?.setMuted(true) } else if s == "standby" { self?.hide(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { Standby.shared.on() } } else if s == "briefing" { if self?.window.isVisible == false { self?.showIsland() }; self?.briefing() } } }
        web.setValue(false, forKey: "drawsBackground")
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]   // stay visible over full-screen apps and other desktops
        window.contentView = web; window.level = .floating; window.backgroundColor = .black; window.isReleasedWhenClosed = false
        window.onHide = { [weak self] in self?.hide() }
        // clicking another app while the full screen is up shrinks Jiyan out of the way
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            guard let self, self.mode == .full, self.window.isVisible, self.agent.pending == nil else { return }
            self.recorder.cancel(); self.setMode(.island); self.armIdleHide()
        }
        let res = Bundle.main.resourceURL!.appendingPathComponent("ui")
        web.loadFileURL(res.appendingPathComponent("index.html"), allowingReadAccessTo: res)
    }

    // MARK: window modes

    private var islandFrame: NSRect {
        let f = NSScreen.main!.frame, w: CGFloat = 380   // flush with the top of the screen, so the drop comes out of the camera notch
        return NSRect(x: f.midX - w / 2, y: f.maxY - islandHeight, width: w, height: islandHeight)
    }

    private var miniFrame: NSRect { let v = NSScreen.main!.visibleFrame; return NSRect(x: v.midX - 46, y: v.maxY - 100 + 22, width: 92, height: 100) }   // just the orb and its glow, so it never covers what you click

    func setMode(_ m: Mode) {
        jlog("mode -> \(m)")
        mode = m
        window.allowKey = (m == .full)
        window.isOpaque = (m == .full); window.backgroundColor = m == .full ? .black : .clear; window.hasShadow = (m == .full)
        window.level = m == .full ? .floating : .statusBar   // the island sits over the menu bar, under the notch
        window.setFrame(m == .full ? NSScreen.main!.visibleFrame : islandFrame, display: true)
        js("jiyan.setMode('\(m == .full ? "full" : m == .mini ? "mini" : "island")')")
        if m == .mini {
            if Settings.shared.d.wakeEnabled && !muted { startWake() }
            let w = DispatchWorkItem { [weak self] in if self?.mode == .mini { self?.hide() } }   // the orb leaves after 30 s of nothing
            idleHide?.cancel(); idleHide = w; DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
        } else { wake.stop(); wwake.stop() }
        if m == .full { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); window.makeFirstResponder(web) }
        else { window.orderFrontRegardless(); if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Bundle.main.bundleIdentifier { Capabilities.lastExternal?.activate() } }
        js("jiyan.setActive(true)"); onVisible?(true)
    }

    func uiRequest(_ m: String) {
        switch m { case "island": setMode(.island); case "full": setMode(.full); default: closeAfterReply = true }
    }

    /// Woken by voice: show the pill; if a command came in the same breath, run it straight away.
    func woke(_ rest: String) {
        jlog("wake (whisper): '\(rest)'")
        wwake.stop(); pushData(); setMode(.island); conversation = true
        if rest.count > 2 { js("jiyan.user(\(quote(rest)))"); ask(rest) } else { listen(preroll: true) }   // include what was said while the wake word was being checked
    }

    func show(fromWake: Bool = false) {
        // the wake word only brings up the small pill and listens; the full screen is for a double clap or a click on the orb
        if fromWake { pushData(); setMode(.island); conversation = true; listen(preroll: true); return }
        if mode == .mini && window.isVisible {   // from the small orb: open the pill and listen, not the full screen
            pushData(); setMode(.island); conversation = true; listen(preroll: fromWake); return
        }
        wake.stop(); pushData(); setMode(.full); conversation = true
        if fromWake { listen(preroll: true) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in if self?.window.isVisible == true { self?.listen() } } }
    }
    func openFull() {
        var a: IOPMAssertionID = 0; IOPMAssertionDeclareUserActivity("Jiyan opened" as CFString, kIOPMUserActiveLocal, &a)   // wake the display if it slept
        let fromDark = Standby.shared.isOn
        wake.stop(); wwake.stop(); pushData(); setMode(.full); conversation = true
        if fromDark { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { Standby.shared.off() } }
        if fromDark { DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in if self?.window.isVisible == true, self?.busy == false { self?.listen() } }; return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; let today = f.string(from: Date())
        if Settings.shared.d.morningBriefing && Settings.shared.d.lastBriefing != today {   // first open of the day: tell me what I need to hear
            Settings.shared.d.lastBriefing = today; Settings.shared.save()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.briefing() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in if self?.window.isVisible == true, self?.busy == false { self?.listen() } }
    }
    /// A wake-up / reminder alarm firing: show the pill and say it.
    func alarm(_ text: String) { if !window.isVisible { showIsland() }; deliver(Reply(text, spoken: text)) }
    func briefing() {
        let b = Briefing.text(tracker: tracker, name: (loadProfile()["name"] as? String) ?? ""); deliver(Reply(b.display, spoken: b.spoken))
        DispatchQueue.global().async { [weak self] in   // then the email part (reading Mail takes a few seconds)
            if Outreach.load().isEmpty { _ = Outreach.importLog() }
            guard let m = Outreach.sync() else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self?.js("jiyan.reply(\(self?.quote(m) ?? "\"\""))") }
        }
    }
    func showIsland() { wake.stop(); wwake.stop(); pushData(); setMode(.island) }
    func hide() {
        recorder.cancel(); speaker.stop(); busy = false; closeAfterReply = false; mode = .full
        js("jiyan.setState('idle')"); js("jiyan.setActive(false)"); window.orderOut(nil); onVisible?(false)
        if Settings.shared.d.wakeEnabled { startWake() }
    }
    /// Whisper wake word when the local speech model is installed (far more reliable for "Jiyan"), Apple recognizer otherwise.
    func startWake() { if LocalSTT.available { wwake.start() } else { wake.start() } }
    func toggle() { window.isVisible ? hide() : show() }

    // MARK: stop + mute

    func stopAll() {
        agent.stop(); recorder.cancel(); speaker.stop(); LocalTTS.stop(); busy = false; closeAfterReply = false
        js("jiyan.stopped()")
        if mode == .island { DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in self?.hide() } }
    }
    func setMuted(_ m: Bool) {
        muted = m; if m { recorder.cancel(); wake.stop(); wwake.stop() } else if !window.isVisible, Settings.shared.d.wakeEnabled { startWake() }
        onMuteChanged?(m); js("jiyan.setMuted(\(m))")
    }
    var isMuted: Bool { muted }
    var isMini: Bool { mode == .mini && window.isVisible }

    // MARK: push-to-talk

    let barge = BargeIn()
    private(set) var isTalking = false
    /// You spoke (or clapped) over Jiyan: stop talking and listen.
    func interrupt() {
        jlog("interrupted"); barge.disarm(); isTalking = false
        speaker.stop(); LocalTTS.stop(); busy = false; conversation = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.listen(preroll: true) }
    }

    func talkDown() {
        guard !muted else { js("jiyan.notice(\(quote("Microphone is muted. Unmute it from the menu bar.")))"); return }
        speaker.stop(); LocalTTS.stop(); agent.cancelPending(); busy = false; conversation = false
        if !window.isVisible || mode == .mini { showIsland() }
        js("jiyan.setState('listening')")
        recorder.start(manual: true) { [weak self] url in self?.heard(url) }
    }
    func talkUp() { recorder.finishNow() }

    // MARK: voice loop: listen → transcribe → route/think → show text at once → speak without blocking

    func listen(preroll: Bool = false) {
        guard window.isVisible, !busy, !muted else { return }
        js("jiyan.setState('listening')")
        recorder.start(preroll: preroll) { [weak self] url in self?.heard(url) }
    }

    private func heard(_ url: URL?) {
        guard let url else {
            js("jiyan.setState('idle')"); if mode == .island { armIdleHide() }
            return
        }
        busy = true; js("jiyan.setState('thinking')")
        let t0 = Date()
        Transcriber.transcribe(url, locale: "en-US") { [weak self] text in
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async {
                guard let self else { return }
                jlog("stt \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
                guard let text, !text.isEmpty else { self.busy = false; if self.conversation { self.listen() } else { self.hide() }; return }
                self.js("jiyan.user(\(self.quote(text)))")
                self.ask(text)
            }
        }
    }

    static let yesWords: Set<String> = ["yes", "yes send it", "send it", "send", "yes send", "confirm", "yes confirm", "do it", "yes do it", "go ahead", "yes go ahead", "yep", "yeah", "yeah send it", "sure", "ok send it", "okay send it", "yes please", "ok do it", "okay do it", "ha", "ha yubor", "yubor", "xa", "da", "да", "да отправь", "отправь", "давай", "подтверждаю"]
    static let noWords: Set<String> = ["no", "nope", "cancel", "don't", "dont", "don't send it", "do not send it", "no don't", "stop", "never mind", "nevermind", "yo'q", "yoq", "нет", "отмена", "не надо"]
    // Any short answer counts, not only the exact phrases above: "I confirm", "sure, show it", "okay go", "no wait".
    // The answer must START with a yes word ("I confirm", "sure, show it", "okay go"), so a short new command
    // like "go to YouTube" never approves the card by accident. Verbs count only as "go ahead", "send it", "show it".
    static let yesTokens: Set<String> = ["yes", "yeah", "yep", "yup", "sure", "confirm", "confirmed", "ok", "okay", "alright", "approve", "approved", "proceed", "correct", "absolutely", "definitely",
                                         "ha", "xa", "mayli", "albatta", "tasdiqlayman", "da", "да", "давай", "подтверждаю", "конечно", "ага", "угу"]
    static let yesVerbs: Set<String> = ["go", "send", "show", "do", "yubor", "ko'rsat", "отправь", "покажи"]
    static let verbTails: Set<String> = ["ahead", "it", "on", "that", "this", "them", "please", "now"]
    static let fillers: Set<String> = ["i", "please", "um", "uh", "so", "well", "and", "jiyan"]
    static let noTokens: Set<String> = ["no", "nope", "nah", "cancel", "don't", "dont", "not", "stop", "never", "wait", "yo'q", "yoq", "kerakmas", "нет", "не", "отмена", "стоп"]
    enum Answer { case yes, no, unclear, command }
    /// Reads a spoken reply to a confirmation card. Long sentences are new commands, not answers.
    static func answer(_ t: String) -> Answer {
        let all = t.split(separator: " ").map(String.init)
        if all.isEmpty { return .unclear }
        if all.count > 6 { return .command }
        if noWords.contains(t) || all.contains(where: noTokens.contains) { return .no }
        if yesWords.contains(t) { return .yes }
        let words = Array(all.drop(while: fillers.contains))
        guard let first = words.first else { return .unclear }
        if yesTokens.contains(first) { return .yes }
        if yesVerbs.contains(first), words.dropFirst().allSatisfy(verbTails.contains) { return .yes }
        return words.count <= 2 ? .unclear : .command
    }
    var awaiting: (id: String, at: Date, retried: Bool)?

    func ask(_ text: String) {
        idleHide?.cancel()
        // a spoken answer to the card on screen
        if let a = awaiting {
            awaiting = nil
            let t = Router.norm(Agent.stripWake(text)).trimmingCharacters(in: .whitespaces)
            let ans = Date().timeIntervalSince(a.at) < 60 ? Self.answer(t) : .command
            if ans == .unclear && !a.retried {   // keep the card up and ask once more instead of dropping the request
                jlog("unclear answer: \(t)"); awaiting = (a.id, Date(), true)
                if !speaker.speak("Sorry, yes or no?", onStart: {}, done: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.listen() } }) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.listen() }
                }
                return
            }
            js("hideConfirm()"); islandHeight = 128; if mode == .island { window.setFrame(islandFrame, display: true) }
            if ans == .yes {
                jlog("approved by voice: \(t)"); busy = true; js("jiyan.setState('thinking')")
                agent.confirm(a.id) { [weak self] r in self?.deliver(r) }; return
            }
            agent.cancelPending()
            if ans != .command { deliver(Reply("Cancelled.", spoken: "Okay, I won't.")); return }
        }
        busy = true; js("jiyan.setState('thinking')")
        let t0 = Date(); jlog("user: \(text)")
        agent.handle(text) { [weak self] reply in
            guard let self else { return }
            jlog("agent \(Int(Date().timeIntervalSince(t0) * 1000)) ms -> \(reply.display.prefix(120))")
            self.deliver(reply)
        }
    }

    func deliver(_ r: Reply) {
        pushData()
        if !r.display.isEmpty { js("jiyan.reply(\(quote(r.display)))") }   // text never waits for audio
        if let p = r.pending {
            showConfirm(p); busy = false
            guard Settings.shared.d.voiceApproval, p.voiceOK else { return }
            awaiting = (p.id, Date(), false); conversation = true   // listen for "yes" / "no"
            let q = r.spoken.isEmpty ? "Should I go ahead?" : r.spoken
            if !speaker.speak(q, onStart: {}, done: { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.listen() } }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.listen() }
            }
            return
        }
        if !r.choices.isEmpty {   // search results: a card with Open buttons, and the pill stays until you choose
            idleHide?.cancel()
            islandHeight = CGFloat(150 + min(5, r.choices.count) * 34); if mode == .island { window.setFrame(islandFrame, display: true) }
            let items = r.choices.prefix(5).map { p -> [String: Any] in ["name": URL(fileURLWithPath: p).lastPathComponent, "where": URL(fileURLWithPath: p).deletingLastPathComponent().lastPathComponent] }
            json("jiyan.choices", ["items": Array(items)])
        }
        let next: () -> Void = { [weak self] in
            guard let self else { return }
            self.busy = false
            if self.closeAfterReply { self.hide(); return }
            if self.mode == .island { self.armIdleHide() }
            if self.conversation { self.listen() }
        }
        if r.spoken.isEmpty { if r.quick { NSSound(named: "Tink")?.play() }; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: next); return }
        isTalking = true; barge.onBarge = { [weak self] in self?.interrupt() }
        let started = speaker.speak(r.spoken, onStart: { [weak self] in self?.barge.arm() }, done: { [weak self] in
            guard let self, self.isTalking else { return }   // interrupted: interrupt() already took over
            self.isTalking = false; self.barge.disarm()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: next) })
        if !started {
            isTalking = false
            if detectLang(r.spoken) == .uz, Settings.shared.d.voiceReplies, !uzNotice { uzNotice = true; js("jiyan.notice(\(quote("There is no local Uzbek voice yet, so Uzbek replies are text only. English and Russian are spoken.")))") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: next)   // no local voice for this language: text only
        }
    }

    private func showConfirm(_ p: Pending) {
        pendingShown = Date()
        islandHeight = CGFloat(220 + p.lines.count * 22 + (p.preview == nil ? 0 : 70))
        if mode == .island { window.setFrame(islandFrame, display: true) } else if !window.isVisible { showIsland() }
        json("jiyan.confirm", ["id": p.id, "lines": p.lines, "dest": p.destination as Any, "preview": p.preview as Any, "plan": p.isPlan, "voice": Settings.shared.d.voiceApproval && p.voiceOK])
    }

    // MARK: messages from the page

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let b = m.body as? [String: Any] else { return }
        if b["ready"] != nil { pushData() }
        if b["close"] != nil { hide() }
        if b["expand"] != nil { islandHeight = 128; setMode(.full) }   // clicking the orb or the pill opens the full screen
        if b["stop"] != nil { stopAll() }
        if b["mute"] != nil { setMuted(!muted) }
        if let h = b["islandHeight"] as? Double, mode == .island { islandHeight = CGFloat(h); window.setFrame(islandFrame, display: true) }   // never in mini
        if b["mic"] != nil { if busy { stopAll() } else { recorder.cancel(); conversation = true; listen() } }
        if let id = b["toggle"] as? String, let i = tracker.items.firstIndex(where: { $0.id.uuidString == id }) { tracker.items[i].done.toggle(); tracker.save(); pushData() }
        if let q = b["cmd"] as? String { recorder.cancel(); speaker.stop(); conversation = false; ask(q) }
        // Confirmation only counts as a real click or key press in the page (isTrusted), after the card has been visible a moment.
        if let id = b["confirm"] as? String {
            guard b["trusted"] as? Bool == true, Date().timeIntervalSince(pendingShown) > 0.6 else { jlog("confirm ignored (untrusted or too fast)"); return }
            islandHeight = 128; if mode == .island { window.setFrame(islandFrame, display: true) }
            busy = true; js("jiyan.setState('thinking')")
            awaiting = nil
            agent.confirm(id) { [weak self] r in self?.deliver(r) }
        }
        if let n = b["openFound"] as? Int { islandHeight = 128; if mode == .island { window.setFrame(islandFrame, display: true) }; agent.handle("open number \(n + 1)") { [weak self] r in self?.deliver(r) } }
        if b["cancel"] != nil { awaiting = nil; agent.cancelPending(); islandHeight = 128; if mode == .island { window.setFrame(islandFrame, display: true) }; js("jiyan.reply(\(quote("Cancelled.")))") }
        if let s = b["set"] as? [String: Any] { applySettings(s) }
        if let a = b["setup"] as? String { Setup.handle(a, host: self) }
    }

    func applySettings(_ s: [String: Any]) {
        var d = Settings.shared.d
        for (k, v) in s {
            switch k {
            case "language": d.language = v as? String ?? d.language
            case "brain": d.brain = v as? String ?? d.brain
            case "localOnly": d.localOnly = v as? Bool ?? d.localOnly
            case "voiceReplies": d.voiceReplies = v as? Bool ?? d.voiceReplies
            case "onlineVoice": d.onlineVoice = v as? Bool ?? d.onlineVoice
            case "wakeEnabled": d.wakeEnabled = v as? Bool ?? d.wakeEnabled
            case "clapEnabled": d.clapEnabled = v as? Bool ?? d.clapEnabled
            case "hotkeyEnabled": d.hotkeyEnabled = v as? Bool ?? d.hotkeyEnabled
            case "widgets": d.widgets = v as? Bool ?? d.widgets
            case "startAtLogin": d.startAtLogin = v as? Bool ?? d.startAtLogin; LoginItem.set(d.startAtLogin)
            case "onboarded": d.onboarded = v as? Bool ?? d.onboarded
            case "sttModel": d.sttModel = v as? String ?? d.sttModel
            case "wakeWords": d.wakeWords = (v as? [String]) ?? d.wakeWords
            case "morningBriefing": d.morningBriefing = v as? Bool ?? d.morningBriefing
            case "voiceApproval": d.voiceApproval = v as? Bool ?? d.voiceApproval
            case "checkUpdates": d.checkUpdates = v as? Bool ?? d.checkUpdates
            default: break
            }
        }
        Settings.shared.d = d; Settings.shared.save()
        HotKeys.talkEnabled = d.hotkeyEnabled
        if d.wakeEnabled && !window.isVisible && !muted { startWake() } else if !d.wakeEnabled { wake.stop(); wwake.stop() }
        recorder.keepRing = d.wakeEnabled
        onSettingsChanged?(); pushData()
    }

    // MARK: data to the page

    func pushData() {
        tracker.load()
        var d = loadProfile()
        d["today"] = tracker.today.prefix(12).map { ["id": $0.id.uuidString, "title": $0.title, "done": $0.done] as [String: Any] }
        let f = DateFormatter(); f.dateFormat = "MMM dd"
        d["deadlines"] = tracker.upcoming.prefix(5).map { [f.string(from: $0.due!).uppercased(), $0.title] }
        d["settings"] = (try? JSONSerialization.jsonObject(with: Data(Settings.shared.asJSON().utf8))) ?? [:]
        d["muted"] = muted
        d["reduceMotion"] = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        d["system"] = SystemStats.read()
        d["setup"] = Setup.status()
        d["topCommands"] = Usage.top()
        json("jiyan.setData", d)
    }

    func json(_ fn: String, _ obj: Any) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed]), let s = String(data: data, encoding: .utf8) else { return }
        js("\(fn)(\(s))")
    }
    func level(_ v: Float) { js("jiyan.setLevel(\(v))") }
    func bands(_ a: [Float]) { js("jiyan.setBands([\(a.map { String(format: "%.3f", $0) }.joined(separator: ","))])") }
    func js(_ s: String) { DispatchQueue.main.async { self.web.evaluateJavaScript(s) } }
    func quote(_ s: String) -> String {
        (try? JSONSerialization.data(withJSONObject: [s])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }
}

// MARK: real system numbers (no placeholders)

enum SystemStats {
    static func read() -> [String: Any] {
        var out: [String: Any] = [:]
        var load = [Double](repeating: 0, count: 3); getloadavg(&load, 3)
        out["cpu"] = min(100, Int(load[0] / Double(ProcessInfo.processInfo.activeProcessorCount) * 100))
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        var vm = vm_statistics64_data_t()
        let ok = withUnsafeMutablePointer(to: &vm) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size) } }
        if ok == KERN_SUCCESS {
            let page = Double(vm_kernel_page_size), used = (Double(vm.active_count) + Double(vm.wire_count) + Double(vm.compressor_page_count)) * page
            out["ram"] = Int(used / Double(ProcessInfo.processInfo.physicalMemory) * 100)
        }
        if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let t = v.volumeTotalCapacity, let a = v.volumeAvailableCapacityForImportantUsage { out["ssd"] = Int((1 - Double(a) / Double(t)) * 100) }
        return out
    }
}

enum LoginItem {
    static var plist: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/uz.jiyan.app.plist") }
    /// Start at login; restart only after a crash (a normal Quit stays quit).
    static func set(_ on: Bool) {
        if !on { try? FileManager.default.removeItem(at: plist); return }
        let exe = Bundle.main.executablePath ?? ""
        let d: [String: Any] = ["Label": "uz.jiyan.app", "ProgramArguments": [exe], "RunAtLoad": true, "KeepAlive": ["SuccessfulExit": false]]
        try? FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        (d as NSDictionary).write(to: plist, atomically: true)
    }
}
