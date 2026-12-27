import AppKit
import AVFoundation
import Speech

func jlog(_ s: String) {
    let url = dataDir().appendingPathComponent("logs/jiyan.log")
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let line = "\(Date()) \(s)\n"
    if let h = try? FileHandle(forWritingTo: url) { _ = try? h.seekToEnd(); h.write(Data(line.utf8)); try? h.close() } else { try? line.write(to: url, atomically: true, encoding: .utf8) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let tracker = Tracker()
    let clap = ClapDetector()
    var host: UIHost!
    var status: NSStatusItem!
    private var activity: NSObjectProtocol?
    private var muteItem: NSMenuItem!

    @objc func goDark() { host.hide(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { Standby.shared.on() } }
    @objc func openUpdate() { if let u = Update.available { NSWorkspace.shared.open(u.url) } }
    func applicationWillTerminate(_ n: Notification) { LocalSTT.shared.shutdown(); jlog("terminating (applicationWillTerminate)") }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ n: Notification) {
        jlog("launched; pid \(getpid()); screen access: \(CGPreflightScreenCaptureAccess())")
        // Unexplained quits: log every way the process can end.
        for sig in [SIGTERM, SIGHUP, SIGINT, SIGQUIT] { signal(sig) { s in jlog("terminated by signal \(s)"); exit(128 + s) } }
        NSSetUncaughtExceptionHandler { e in jlog("uncaught exception: \(e.name.rawValue) \(e.reason ?? "")\n\(e.callStackSymbols.prefix(12).joined(separator: "\n"))") }
        ProcessInfo.processInfo.disableAutomaticTermination("always-on listening")
        ProcessInfo.processInfo.disableSuddenTermination()
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "always-on listening")

        host = UIHost(tracker: tracker)
        Capabilities.tracker = tracker
        // finding your files needs macOS to let Jiyan see these folders: touching them makes macOS ask once
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { for d in ["Documents", "Desktop", "Downloads"] { _ = try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/" + d) } }
        Capabilities.onAlarm = { [weak self] t in DispatchQueue.main.async { self?.host.alarm(t) } }
        buildMenu()
        Update.schedule { [weak self] in
            guard let self, let u = Update.available, let menu = self.status.menu else { return }
            let item = NSMenuItem(title: "Update to Jiyan \(u.version)…", action: #selector(AppDelegate.openUpdate), keyEquivalent: ""); item.target = self
            menu.insertItem(item, at: 0)
        }
        host.onMuteChanged = { [weak self] m in self?.muteItem.title = m ? "Unmute microphone" : "Mute microphone"; self?.status.button?.image = AppDelegate.orbIcon(muted: m); if m { self?.clap.pause() } else { self?.clap.resume() } }

        // summon: push-to-talk (default), double clap and wake word are options
        host.onVisible = { [weak self] v in self?.clap.wantSpectrum = v }
        host.recorder.keepRing = Settings.shared.d.wakeEnabled
        HotKeys.talkEnabled = Settings.shared.d.hotkeyEnabled
        HotKeys.onTalkDown = { [weak self] in self?.host.talkDown() }
        HotKeys.onTalkUp = { [weak self] in self?.host.talkUp() }
        HotKeys.onStop = { [weak self] in jlog("stop hotkey"); self?.host.stopAll() }
        HotKeys.register()

        clap.onDoubleClap = { [weak self] in DispatchQueue.main.async {
            guard Settings.shared.d.clapEnabled, self?.host.isMuted == false else { return }
            jlog("double clap, visible=\(self?.host.window.isVisible ?? false)")
            if Standby.shared.isOn { self?.host.openFull(); return }
            if self?.host.isTalking == true { self?.host.interrupt(); return }
            if self?.host.window.isVisible == false || self?.host.isMini == true || self?.host.mode == .island { self?.host.openFull() } } }
        clap.onBuffer = { [weak self] b in self?.host.recorder.feed(b); self?.host.wake.feed(b); self?.host.wwake.feed(b); self?.host.barge.feed(b) }
        host.wwake.onWake = { [weak self] rest in self?.host.woke(rest) }
        host.wake.onWake = { [weak self] in jlog("wake word"); self?.host.show(fromWake: true) }
        DistributedNotificationCenter.default().addObserver(forName: .init("uz.jiyan.show"), object: nil, queue: .main) { [weak self] _ in jlog("show via notification"); self?.host.show() }
        DistributedNotificationCenter.default().addObserver(forName: .init("uz.jiyan.clap"), object: nil, queue: .main) { [weak self] _ in jlog("clap via notification"); self?.clap.onDoubleClap?() }   // self-test hook
        DistributedNotificationCenter.default().addObserver(forName: .init("uz.jiyan.ask"), object: nil, queue: .main) { [weak self] n in
            if let t = n.userInfo?["text"] as? String { jlog("ask: \(t)"); self?.host.ask(t) } }   // self-test hook
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53 || (e.modifierFlags.contains(.command) && e.charactersIgnoringModifiers == "w") { self?.host.hide(); return nil }
            if e.modifierFlags.contains(.command) && e.charactersIgnoringModifiers == "q" { NSApp.terminate(nil) }
            return e
        }

        var last = Date.distantPast, lastB = Date.distantPast
        clap.onLevel = { [weak self] v in
            guard let self, self.host.window.isVisible, Date().timeIntervalSince(last) > 0.033 else { return }
            last = Date(); self.host.level(v)
        }
        clap.onSpectrum = { [weak self] a in
            guard let self, self.host.window.isVisible, Date().timeIntervalSince(lastB) > 0.033 else { return }
            lastB = Date(); self.host.bands(a)
        }
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            jlog("mic access: \(ok)")
            guard ok else { return }
            do { try self.clap.start(); jlog("audio engine started") } catch { jlog("audio engine failed: \(error)") }
            SFSpeechRecognizer.requestAuthorization { st in
                jlog("speech auth: \(st.rawValue)")
                if Settings.shared.d.wakeEnabled { DispatchQueue.main.async { self.host.startWake() } }; _ = st
            }
        }
        LocalSTT.shared.warmUp()
        // the local brain (about 4 GB) is loaded only when a request needs it, and unloaded 5 minutes later: most commands never touch it
        if !Settings.shared.d.onboarded { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.host.show() } }   // first run: show the setup
    }

    func buildMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = Self.orbIcon(muted: false); status.button?.title = ""
        let m = NSMenu()
        func add(_ t: String, _ sel: Selector, _ key: String = "") -> NSMenuItem { let i = m.addItem(withTitle: t, action: sel, keyEquivalent: key); i.target = self; return i }
        _ = add("Open Jiyan", #selector(open))
        _ = add("Stop everything", #selector(stop))
        _ = add("Go dark (for filming)", #selector(goDark))
        muteItem = add("Mute microphone", #selector(toggleMute))
        m.addItem(.separator())
        m.addItem(withTitle: "Quit Jiyan", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = m
    }
    /// Menu-bar icon: the logo's lowercase "j" with its dot; a slash through it when the microphone is muted.
    static func orbIcon(muted: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke(); NSColor.black.setFill()
            let p = NSBezierPath()   // the logo's j, scaled from its 1024 grid (stem x 608, top 440, hook to x 372)
            p.move(to: NSPoint(x: 10.7, y: 7.8)); p.line(to: NSPoint(x: 10.7, y: 11.1))
            p.curve(to: NSPoint(x: 8.5, y: 13.4), controlPoint1: NSPoint(x: 10.7, y: 12.5), controlPoint2: NSPoint(x: 9.8, y: 13.4))
            p.curve(to: NSPoint(x: 6.5, y: 12.4), controlPoint1: NSPoint(x: 7.6, y: 13.4), controlPoint2: NSPoint(x: 6.9, y: 13.0))
            p.lineWidth = 1.9; p.lineCapStyle = .round; p.stroke()
            NSBezierPath(ovalIn: NSRect(x: 9.6, y: 3.6, width: 2.2, height: 2.2)).fill()
            if muted { let m = NSBezierPath(); m.move(to: NSPoint(x: 3, y: 3)); m.line(to: NSPoint(x: 15, y: 15)); m.lineWidth = 1.6; m.stroke() }
            return true
        }
        img.isTemplate = true   // follows the light/dark menu bar
        return img
    }
    @objc func open() { host.show() }
    @objc func stop() { host.stopAll() }
    @objc func toggleMute() { host.setMuted(!host.isMuted) }
}

// MARK: headless self-tests (no UI): used by tests/ and benchmark/

let args = CommandLine.arguments
func arg(_ i: Int) -> String? { args.count > i ? args[i] : nil }
if let mode = arg(1), mode.hasPrefix("--"), let a2 = arg(2) {
    switch mode {
    case "--brief":   // --brief now: the morning briefing (display, then spoken)
        let b = Briefing.text(tracker: Tracker(), name: a2 == "now" ? "" : a2); print(b.display); print("SPOKEN:", b.spoken); exit(0)
    case "--evening":   // --evening check: the evening check, then which file "open it" would open
        let t = Tracker(); print(Evening.check(t, name: "")); print("findDocument:", Capabilities.findDocument(Evening.mentioned?.title ?? a2) ?? "nil"); exit(0)
    case "--outreach":   // --outreach import|sync|next
        if a2 == "import" { print("imported", Outreach.importLog(), "of", Outreach.load().count) }
        if a2 == "sync" { print(Outreach.sync() ?? "Mail not readable") }
        if a2 == "next" { print(Outreach.nextContacts(5).map { $0["email"] ?? "" }) }
        exit(0)
    case "--answer":   // --answer "i confirm": how a spoken reply to a confirmation card is read
        print(UIHost.answer(Router.norm(a2))); exit(0)
    case "--exact":   // exact-phrase commands only
        let r = ExactCommands.match(a2)
        print(r.map { "EXACT: " + ($0.acts.first.map { "\($0.type) \($0.args)" } ?? ($0.special ?? "")) } ?? "EXACT: none"); exit(0)
    case "--route":    // router only: prints JSON of the chosen actions (or null)
        let r = Router(tracker: Tracker()).route(a2)
        let out: [String: Any] = r.map { ["acts": $0.acts.map { ["type": $0.type] .merging($0.args) { $1 } }, "display": $0.display, "special": $0.special as Any] } ?? ["acts": NSNull()]
        print(String(data: try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .fragmentsAllowed]), encoding: .utf8)!); exit(0)
    case "--say":
        let a = Agent(tracker: Tracker())
        a.handle(a2) { r in
            print("REPLY:", r.display); if r.spoken != r.display { print("VOICE:", r.spoken) }
            if let p = r.pending {
                print("PENDING:", p.lines.joined(separator: " | "))
                // test-only: in dry mode a scripted run may click Confirm; it is ignored otherwise
                if ProcessInfo.processInfo.environment["JIYAN_DRY"] != nil, ProcessInfo.processInfo.environment["JIYAN_TEST_CONFIRM"] != nil { a.confirm(p.id) { r2 in print("CONFIRMED:", r2.display); exit(0) }; return }
            }
            exit(0) }
        RunLoop.main.run()
    case "--image":    // --image file.png "question"
        let a = Agent(tracker: Tracker())
        a.askAboutImage(a2, arg(3) ?? "what is on my screen?") { r in print("REPLY:", r.display); if let p = r.pending { print("PENDING:", p.lines.joined(separator: " | ")) }; exit(0) }
        RunLoop.main.run()
    case "--chess-best":   // --chess-best "<fen>"
        if let r = ChessEngine.shared.best(fen: a2, ms: 800) { var b = ChessBoard(); let parts = a2.split(separator: " "); for (ri, row) in parts[0].split(separator: "/").enumerated() { var f = 0; for ch in row { if let n = ch.wholeNumberValue { f += n } else { b.rows[ri][f] = ch; f += 1 } } }; b.whiteToMove = parts.count < 2 || parts[1] == "w"; print("BEST:", r.move, b.spoken(r.move), r.scoreCp ?? 0) } else { print("BEST: nil") }
        exit(0)
    case "--chess-parse":  // --chess-parse "<fen>" "spoken move"
        var b = ChessBoard(); let parts = a2.split(separator: " "); for (ri, row) in parts[0].split(separator: "/").enumerated() { var f = 0; for ch in row { if let n = ch.wholeNumberValue { f += n } else { b.rows[ri][f] = ch; f += 1 } } }; b.whiteToMove = parts.count < 2 || parts[1] == "w"
        let r = MoveParser.resolve(arg(3) ?? "", board: b, legal: ChessEngine.shared.legal(fen: a2)); print("MOVE:", r.move ?? "nil", r.problem ?? ""); exit(0)
    case "--chess-calibrate":  // --chess-calibrate image.png x y side   (image pixels = points)
        let img = NSImage(contentsOfFile: a2)!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let v = (3...5).map { Double(arg($0)!)! }
        print("CAL:", ChessReader.calibrate(image: img, rect: CGRect(x: v[0], y: v[1], width: v[2], height: v[2]), screenWidth: CGFloat(img.width)) ?? "ok"); exit(0)
    case "--chess-read":  // --chess-read image.png  (uses the stored calibration)
        let img = NSImage(contentsOfFile: a2)!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        if let cal = ChessReader.loadCal() { print("FEN:", ChessReader.fromImage(img, screenWidth: CGFloat(img.width), cal: cal).board.placement) } else { print("FEN: no calibration") }
        exit(0)
    case "--transcribe":
        let t0 = Date()
        Transcriber.transcribe(URL(fileURLWithPath: a2), locale: arg(3) ?? "en-US") { print("TEXT:", $0 ?? "nil"); print("MS:", Int(Date().timeIntervalSince(t0) * 1000)); exit(0) }
        RunLoop.main.run()
    case "--listen-test":   // wav -> stt -> router: one JSON line for the benchmark
        let t0 = Date()
        Transcriber.transcribe(URL(fileURLWithPath: a2), locale: "en-US") { text in
            let ms = Int(Date().timeIntervalSince(t0) * 1000), r = text.flatMap { Router(tracker: Tracker()).route($0) }
            let out: [String: Any] = ["text": text ?? "", "stt_ms": ms, "action": r == nil ? "brain" : (r!.acts.first?.type ?? r!.special ?? "answer")]
            print(String(data: try! JSONSerialization.data(withJSONObject: out), encoding: .utf8)!); exit(0) }
        RunLoop.main.run()
    case "--wake":
        SFSpeechRecognizer.requestAuthorization { _ in }
        let w = WakeListener(); w.onWake = { print("WAKE"); exit(0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            w.start()
            let f = try! AVAudioFile(forReading: URL(fileURLWithPath: a2))
            DispatchQueue.global().async {
                while f.framePosition < f.length {
                    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4096)!
                    try? f.read(into: b); w.feed(b); Thread.sleep(forTimeInterval: Double(b.frameLength) / f.processingFormat.sampleRate)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { print("no wake"); exit(1) }
        RunLoop.main.run()
    case "--speak":
        let sp = Speaker(); if !sp.speak(a2, done: { print("spoken"); exit(0) }) { print("no voice for this language"); exit(0) }
        RunLoop.main.run()
    default: break
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
