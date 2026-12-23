import AppKit
import IOKit.pwr_mgt
import RingCore
import ServiceManagement

// MARK: - Settings

enum Prefs {
    static let d = UserDefaults.standard
    static func register() {
        d.register(defaults: ["idleMinutes": 5, "keepAwake": true, "lockMinutes": 5])
    }
    /// 0 = never show automatically
    static var idleMinutes: Int { get { d.integer(forKey: "idleMinutes") } set { d.set(newValue, forKey: "idleMinutes") } }
    static var keepAwake: Bool { get { d.bool(forKey: "keepAwake") } set { d.set(newValue, forKey: "keepAwake") } }
    /// Lock the Mac when the ring is dismissed after showing this long. -1 = never lock.
    static var lockMinutes: Int { get { d.integer(forKey: "lockMinutes") } set { d.set(newValue, forKey: "lockMinutes") } }
    /// Keep Working With Lid Closed.
    static var lidMode: Bool { get { d.bool(forKey: "lidMode") } set { d.set(newValue, forKey: "lidMode") } }
}

/// Locks the screen, the same as Control-Command-Q. Uses the system's login framework,
/// loaded at run time; if it's ever missing, puts the display to sleep instead
/// (which locks too when a password is required after sleep).
enum ScreenLock {
    static func lockNow() {
        typealias Fn = @convention(c) () -> Void
        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let sym = dlsym(h, "SACLockScreenImmediate") {
            unsafeBitCast(sym, to: Fn.self)()
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        try? p.run()
    }
    static var available: Bool {
        guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY) else { return false }
        return dlsym(h, "SACLockScreenImmediate") != nil
    }
}

/// Puts the whole Mac to sleep, the same as Apple menu → Sleep. This works even while other apps
/// ask macOS to stay awake (a terminal printing output, a browser tab playing audio): those only
/// stop the Mac from dozing off by itself. Sleep keeps every app, window and session as it was.
enum MacSleep {
    static func now() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["sleepnow"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil {
            p.waitUntilExit()
            if p.terminationStatus == 0 { return }
        }
        NSAppleScript(source: "tell application \"System Events\" to sleep")?.executeAndReturnError(nil)
    }
}

let amberColor = NSColor(calibratedRed: 1.0, green: 0.65, blue: 0.24, alpha: 1)
let repoURL = URL(string: "https://github.com/carlostarrats/agent-ring")!

// MARK: - Mac screen settings

/// Reads the Mac's own screen settings, to warn when they'd hide the ring.
enum MacScreenSettings {
    /// Minutes until the display turns off, per power source ("AC Power", "Battery Power"). 0 = never.
    static func displaySleep() -> [String: Int] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g", "custom"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [:] }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        var out: [String: Int] = [:], source = ""
        for line in text.split(separator: "\n") {
            if line.hasSuffix(":") && !line.hasPrefix(" ") { source = String(line.dropLast()); continue }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 2, parts[0] == "displaysleep", let m = Int(parts[1]) { out[source] = m }
        }
        return out
    }

    /// Seconds until Apple's screensaver starts. 0 = never. macOS uses 20 minutes if it was never set.
    static func screenSaverDelay() -> Int {
        let v = CFPreferencesCopyValue("idleTime" as CFString, "com.apple.screensaver" as CFString,
                                       kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        return (v as? NSNumber)?.intValue ?? 1200
    }

    /// Plain-language problems, or none if the ring will show as expected.
    static func problems(ringMinutes: Int) -> [String] {
        guard ringMinutes > 0 else { return [] }
        var out: [String] = []
        if screenSaverDelay() > 0 { out.append("Apple's screen saver may cover the ring") }
        let early = displaySleep().filter { $0.value > 0 && $0.value <= ringMinutes }
        if early["AC Power"] != nil && early["Battery Power"] != nil {
            out.append("Screen turns off before the ring appears")
        } else if early["Battery Power"] != nil {
            out.append("On battery, screen turns off before the ring appears")
        } else if early["AC Power"] != nil {
            out.append("When plugged in, screen turns off before the ring appears")
        }
        return out
    }
}

/// True when another app has asked macOS to keep the display on: a video playing, a video call,
/// a presentation. Apple's screensaver stays away then, and so does the ring. (Agent Ring's own
/// request is only active while the ring is showing, so it never counts here.)
func somethingWantsTheScreen() -> Bool {
    var status: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsStatus(&status) == kIOReturnSuccess,
          let dict = status?.takeRetainedValue() as? [String: Int] else { return false }
    return (dict["PreventUserIdleDisplaySleep"] ?? 0) > 0 || (dict["NoDisplaySleepAssertion"] ?? 0) > 0
}

// MARK: - Power assertions

/// Holds a macOS power assertion while `active` is true.
final class PowerAssertion {
    private var id: IOPMAssertionID = 0
    private let type: CFString
    private let reason: String
    init(_ type: String, reason: String) { self.type = type as CFString; self.reason = reason }

    var active = false {
        didSet {
            guard active != oldValue else { return }
            if active {
                IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
            } else if id != 0 {
                IOPMAssertionRelease(id); id = 0
            }
        }
    }
}

// MARK: - Ring overlay

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The fullscreen ring: the page on the main display, plain black on the others.
final class RingOverlay: NSObject {
    private var windows: [NSWindow] = []
    private var ring: RingView?
    private var monitor: Any?
    private var shownAt = Date.distantPast
    private var mouseStart = NSPoint.zero
    private var lastJSON = ""
    /// Called with how long the ring was showing, and whether a person dismissed it
    /// (as opposed to the Mac sleeping, locking or turning the screen off).
    var onHide: ((TimeInterval, Bool) -> Void)?

    var isVisible: Bool { !windows.isEmpty }

    func show(status: CombinedStatus) {
        guard windows.isEmpty else { return }
        for screen in NSScreen.screens {
            let w = OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
            w.level = .screenSaver
            w.backgroundColor = .black
            w.isOpaque = true
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.acceptsMouseMovedEvents = true
            w.setFrame(screen.frame, display: false)
            if screen == NSScreen.main || (NSScreen.main == nil && windows.isEmpty) {
                let v = RingView(frame: NSRect(origin: .zero, size: screen.frame.size))
                v.autoresizingMask = [.width, .height]
                w.contentView = v
                ring = v
            }
            w.orderFrontRegardless()
            windows.append(w)
        }
        windows.first { $0.contentView is RingView }?.makeKeyAndOrderFront(nil)
        // Let other tools know the ring is up (and below, that it closed).
        DistributedNotificationCenter.default().postNotificationName(.init("dev.agentring.didShow"), object: nil, userInfo: nil, deliverImmediately: true)
        NSApp.activate(ignoringOtherApps: true)
        NSCursor.hide()
        shownAt = Date()
        mouseStart = NSEvent.mouseLocation
        lastJSON = ""
        update(status)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel, .otherMouseDown]) { [weak self] e in
            guard let self else { return e }
            if Date().timeIntervalSince(self.shownAt) < 1.0 { return nil }   // ignore the nudge that triggered it
            if e.type == .mouseMoved {
                let p = NSEvent.mouseLocation
                if hypot(p.x - self.mouseStart.x, p.y - self.mouseStart.y) < 6 { return nil }
            }
            self.hide(byPerson: true)
            return nil
        }
    }

    func update(_ status: CombinedStatus) {
        let json = status.json
        guard json != lastJSON else { return }
        lastJSON = json
        ring?.apply(status)
    }

    func hide(byPerson: Bool = false) {
        guard !windows.isEmpty else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        ring = nil
        NSCursor.unhide()
        DistributedNotificationCenter.default().postNotificationName(.init("dev.agentring.didHide"), object: nil, userInfo: nil, deliverImmediately: true)
        onHide?(Date().timeIntervalSince(shownAt), byPerson)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let overlay = RingOverlay()
    let systemAwake = PowerAssertion(kIOPMAssertionTypePreventUserIdleSystemSleep, reason: "Agent Ring: an AI agent is working")
    let displayAwake = PowerAssertion(kIOPMAssertionTypePreventUserIdleDisplaySleep, reason: "Agent Ring: ring is showing")
    var status = Combiner.current()
    /// After the ring is dismissed, or the Mac wakes or unlocks, don't auto-show again until
    /// the person has actually used the Mac. (Time asleep isn't time away at the desk.)
    var waitForActivity = false
    /// Asleep, screen off, locked, or another user is logged in: never show the ring then.
    var sleeping = false, locked = false, sessionInactive = false
    /// Sleep When Agents Finish. One-shot, so it isn't saved: it's for tonight only.
    var sleepWhenDone = SleepWhenDone()
    /// Keep Working With Lid Closed: the decisions, and why the Mac last slept because of it.
    var lidMode = LidMode()
    var lastLidStop: (reason: LidMode.Stop, at: Date)?
    /// A lid-closed stop asked for sleep and the Mac hasn't slept yet: keep asking.
    var pendingLidSleep = false
    var lastSleepTry = Date.distantPast
    /// Something about the switch went wrong that you should know about (shown in the menu).
    var lidProblem: String?
    /// Stops macOS from napping this app, so the 2-second checks keep running while the lid is closed.
    var lidActivity: NSObjectProtocol?
    var lastLidClosed = false
    /// The lid is closed with no other display: nobody can see the screen.
    var lidAway = false
    var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        Prefs.register()
        // A crash or force-quit could have left the Mac unable to sleep with the lid closed. Undo that.
        if LidSwitch.owned { setLidSwitch(false) }
        // Quitting from Terminal (kill, pkill) skips the normal quit path: turn the switch off first.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { LidSwitch.release(); exit(0) }   // no alerts on the way out
            src.resume()
            signalSources.append(src)
        }
        overlay.onHide = { [weak self] shown, byPerson in
            self?.displayAwake.active = false
            self?.waitForActivity = true
            guard byPerson else { return }   // the Mac slept or locked: macOS handles the rest
            // You were away long enough: whoever is at the Mac now has to unlock it.
            if Prefs.lockMinutes >= 0, shown >= Double(Prefs.lockMinutes * 60) { ScreenLock.lockNow() }
            self?.markSeen()   // you've looked, so a finished session can stop asking
        }
        watchSleepAndLock()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        refreshIcon()

        // A light check every 2 seconds. The tolerance lets macOS batch it with other work, which saves battery.
        // Common modes: the checks keep running while a menu is open or an alert is up.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("dev.agentring.show"), object: nil, queue: .main) { [weak self] _ in
            guard let self, self.canShow else { return }
            self.showRing()
        }
        dnc.addObserver(forName: .init("dev.agentring.hide"), object: nil, queue: .main) { [weak self] _ in self?.overlay.hide() }
        dnc.addObserver(forName: .init("dev.agentring.sleepWhenDone.on"), object: nil, queue: .main) { [weak self] _ in
            self?.sleepWhenDone.set(true); self?.tick()
        }
        dnc.addObserver(forName: .init("dev.agentring.sleepWhenDone.off"), object: nil, queue: .main) { [weak self] _ in
            self?.sleepWhenDone.set(false)
        }
        tick()
    }

    func applicationWillTerminate(_ n: Notification) { LidSwitch.release() }

    /// Turns macOS's "don't sleep" switch on or off. Only ever turns off a switch Agent Ring turned on.
    func setLidSwitch(_ on: Bool) {
        if on {
            if LidSwitch.held { return }
            if LidSwitch.owned { LidSwitch.forget() }   // someone turned ours off by hand: take it again
            if LidSwitch.isOn { return }   // you set it yourself: leave it, it already keeps the Mac awake
            if LidSwitch.takeOn() { lidLog("kept awake: an agent is working") } else {
                Prefs.lidMode = false
                lidProblem = "Lid-closed mode turned off: Agent Ring lost permission. Turn it on again to fix."
            }
        } else if LidSwitch.owned && LidSwitch.isOn && LidSwitch.release() {
            lidLog("normal sleep allowed again")
        } else if LidSwitch.owned && !LidSwitch.isOn {
            LidSwitch.forget()   // already off
        } else if !LidSwitch.release() && lidProblem == nil {
            // Can't turn it off (the permission was removed while it was on). Say so once, plainly.
            LidSwitch.forget()   // stop retrying every 2 seconds
            lidProblem = "Your Mac may not sleep when you close the lid. To fix it, run: sudo pmset -a disablesleep 0"
            // A pop-up behind a closed lid would only hold things up; the menu says it instead.
            if !lidAway {
                alert("Your Mac may not sleep with the lid closed", "Agent Ring couldn't turn off the setting that keeps your Mac awake with the lid closed. In Terminal, run:\n\nsudo pmset -a disablesleep 0")
            }
        }
    }

    /// Puts the Mac to sleep. The "don't sleep" switch blocks even Apple menu → Sleep, so it goes off first.
    func sleepMac() {
        setLidSwitch(false)
        overlay.hide(byPerson: false)
        lastSleepTry = Date()
        MacSleep.now()
    }

    func tick() {
        clearFinishedInFrontApp()
        let s = Combiner.current()
        if s != status { status = s; refreshIcon() }
        overlay.update(s)
        systemAwake.active = Prefs.keepAwake && s.anyBusy

        let hasLid = Lid.hasLid
        let closed = hasLid && Lid.isClosed
        let external = closed && externalDisplayInUse()
        if Prefs.lidMode && closed != lastLidClosed {
            lidLog(closed ? "lid closed; agent working: \(s.anyBusy); displays: \(activeDisplayNames())" : "lid opened")
        }
        lastLidClosed = closed
        lidAway = closed && !external
        if lidAway { overlay.hide(byPerson: false) }   // nobody can see it; the built-in screen is off
        let lid = lidMode.check(now: Date().timeIntervalSince1970, enabled: hasLid && Prefs.lidMode,
                                lidClosed: closed, externalDisplay: external, anyBusy: s.anyBusy,
                                hot: macIsHot, batteryLow: batteryBelow(LidMode.lowBattery))
        if Prefs.lidMode && hasLid {
            if lidActivity == nil {
                lidActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                    reason: "Agent Ring: watching the lid, heat and battery")
            }
        } else if let a = lidActivity { ProcessInfo.processInfo.endActivity(a); lidActivity = nil }
        if lid.lock {
            lidLog("locking (system lock available: \(ScreenLock.available))")
            ScreenLock.lockNow()
        }
        if let reason = lid.sleep {
            lidLog("sleeping: \(reason.rawValue)")
            lastLidStop = (reason, Date())
            pendingLidSleep = true
            sleepMac()
            return
        }
        // The Mac should be asleep by now. If it isn't (the sleep request failed), try again.
        if pendingLidSleep {
            if !lidAway { pendingLidSleep = false }
            else if Date().timeIntervalSince(lastSleepTry) > 10 { sleepMac(); return }
        }
        if lid.switchOn != LidSwitch.held { setLidSwitch(lid.switchOn) }
        LidSwitch.heartbeat()
        // While the ring shows, keep the display on only if agents are working or waiting on you.
        // With nothing going on it's a plain screensaver, and the display sleeps on its normal schedule.
        displayAwake.active = overlay.isVisible && s.agentsActive

        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if sleepWhenDone.check(now: Date().timeIntervalSince1970, anyBusy: s.anyBusy, userIdle: idle) {
            sleepMac()
            return
        }

        // show automatically after the chosen idle time, only while the Mac is awake and unlocked
        guard Prefs.idleMinutes > 0, !overlay.isVisible, canShow else { return }
        let threshold = Double(Prefs.idleMinutes * 60)
        if idle < threshold { waitForActivity = false; return }
        if !waitForActivity && !somethingWantsTheScreen() { showRing() }
    }

    var canShow: Bool { !sleeping && !locked && !sessionInactive && !lidAway }

    /// The ring is a screensaver for an awake, unlocked Mac. When the Mac sleeps, the lid closes,
    /// the screen turns off or locks, it goes away and macOS takes over. After waking it waits
    /// until you've used the Mac again before it can show itself.
    func watchSleepAndLock() {
        let ws = NSWorkspace.shared.notificationCenter
        let off: (Notification) -> Void = { [weak self] n in
            guard let self else { return }
            switch n.name {
            case NSWorkspace.sessionDidResignActiveNotification: self.sessionInactive = true
            case NSWorkspace.willSleepNotification:
                self.sleeping = true; self.pendingLidSleep = false
                // The Mac is sleeping anyway (macOS can force it): let go, so a brief wake later can't
                // hold a closed Mac awake.
                self.lidMode.systemWillSleep(lidClosed: Lid.isClosed && !externalDisplayInUse())
                self.setLidSwitch(false)
            default: self.sleeping = true
            }
            self.waitForActivity = true
            self.overlay.hide(byPerson: false)
        }
        let on: (Notification) -> Void = { [weak self] n in
            guard let self else { return }
            switch n.name {
            case NSWorkspace.sessionDidBecomeActiveNotification: self.sessionInactive = false
            case NSWorkspace.didWakeNotification:
                self.sleeping = false
                self.sleepWhenDone.set(false)   // the night is over: Sleep When Agents Finish was one-shot
            default: self.sleeping = false
            }
            self.waitForActivity = true
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main, using: off)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main, using: on)
        }
        // A display was plugged in or unplugged: the ring's windows no longer fit, so step aside.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.overlay.hide(byPerson: false)
        }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            if Prefs.lidMode { lidLog("screen locked") }
            self?.locked = true; self?.waitForActivity = true; self?.overlay.hide(byPerson: false)
        }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.locked = false; self?.waitForActivity = true
        }
    }

    /// If an agent finished in the app you're using right now, you've already seen it: don't ask
    /// for attention. Switching to that app later clears it too. Questions stay amber until answered.
    func clearFinishedInFrontApp() {
        guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, !overlay.isVisible else { return }
        let seen = Seen.load()
        let unseen = SessionStore.all().contains {
            $0.app == front && $0.ringState.isFinished && $0.updated > seen.at(front)
        }
        if unseen { Seen.mark(app: front) }
    }

    func showRing() {
        overlay.show(status: status)
        displayAwake.active = status.agentsActive
    }

    // MARK: icon

    private var iconAmber: Bool?
    func refreshIcon() {
        let attention = status.amber
        // Only touch the button when something changed. Re-setting it every tick (and giving it a
        // tooltip) made macOS leave a stuck "Agent Ring — …" tooltip floating over the desktop.
        // The status is in the menu, and VoiceOver reads the accessibility label instead.
        item.button?.setAccessibilityLabel("Agent Ring: \(status.title)")
        guard attention != iconAmber else { return }
        iconAmber = attention
        let img = ringIcon(size: 18, color: attention ? amberColor : .black, dim: false, centerDot: attention)
        img.isTemplate = !attention
        item.button?.image = img
        item.button?.toolTip = nil
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // What your agents are doing. Plain text, not clickable.
        let summary = status.title + (status.detail.isEmpty ? "" : " — \(status.detail)")
        menu.addItem(label(summary))
        menu.addItem(.separator())

        // Mac settings that would stop the ring from showing. Click to fix them in System Settings.
        let problems = MacScreenSettings.problems(ringMinutes: Prefs.idleMinutes)
        for p in problems {
            let i = NSMenuItem(title: "⚠︎ \(p)…", action: #selector(openLockScreenSettings), keyEquivalent: "")
            i.target = self
            i.toolTip = "Opens System Settings → Lock Screen. Set Start Screen Saver to Never, and make Turn display off longer than the ring's idle delay."
            menu.addItem(i)
        }
        if !problems.isEmpty { menu.addItem(.separator()) }

        let now = menu.addItem(withTitle: "Show Ring Now", action: #selector(showNow), keyEquivalent: "")
        now.target = self
        now.toolTip = "Show the ring right away, for example when you walk away. Move the mouse or press a key to hide it."
        let mins = Int(SleepWhenDone.wait / 60)
        let bed = toggle("Sleep When Agents Finish", sleepWhenDone.armed, #selector(toggleSleepWhenDone))
        bed.toolTip = "For tonight: once no agent has worked for \(mins) minutes and nobody has touched the Mac, it goes to sleep. An agent waiting on a question counts as finished. Turns itself off when the Mac wakes."
        menu.addItem(bed)
        if Lid.hasLid {
            let lid = toggle("Keep Working With Lid Closed", Prefs.lidMode, #selector(toggleLidMode))
            lid.toolTip = "Close the lid and agents keep working. The Mac locks when you close it and sleeps once no agent is working, if it gets too hot, or if the battery drops below \(LidMode.lowBattery)%. While an agent works, Apple menu → Sleep won't sleep the Mac."
            menu.addItem(lid)
            if let stop = lastLidStop, Date().timeIntervalSince(stop.at) < 12 * 3600 {
                let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
                menu.addItem(label("Slept at \(f.string(from: stop.at)): \(stop.reason.rawValue)"))
            }
            if let p = lidProblem { menu.addItem(label("⚠︎ \(p)")) }
        }

        // Settings: everything you set once and forget.
        let settings = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let ss = NSMenu()
        ss.addItem(header("Show Ring When Mac Is Idle"))
        for m in [0, 1, 2, 5, 10, 15, 30] {
            let i = NSMenuItem(title: m == 0 ? "Off" : "After \(m) Minute\(m == 1 ? "" : "s")", action: #selector(setIdle(_:)), keyEquivalent: "")
            i.tag = m; i.target = self; i.state = Prefs.idleMinutes == m ? .on : .off
            i.toolTip = "When you stop using your Mac for this long, the screen goes black and shows the ring."
            ss.addItem(i)
        }
        ss.addItem(.separator())
        ss.addItem(header("Lock Mac When Ring Is Dismissed"))
        for m in [-1, 0, 1, 5, 15, 30] {
            let t = m < 0 ? "Never" : m == 0 ? "Always" : "If Shown \(m)+ Minute\(m == 1 ? "" : "s")"
            let i = NSMenuItem(title: t, action: #selector(setLock(_:)), keyEquivalent: "")
            i.tag = m; i.target = self; i.state = Prefs.lockMinutes == m ? .on : .off
            i.toolTip = "If the ring has been showing this long, moving the mouse locks your Mac, so whoever is there needs your password."
            ss.addItem(i)
        }
        ss.addItem(.separator())
        let awake = toggle("Keep Mac Awake While Agents Work", Prefs.keepAwake, #selector(toggleAwake))
        awake.toolTip = "Stops your Mac from going to sleep while an agent is working, so the work doesn't stop. Normal sleep returns when they finish."
        ss.addItem(awake)
        let login = toggle("Start at Login", SMAppService.mainApp.status == .enabled, #selector(toggleLogin))
        login.toolTip = "Open Agent Ring automatically when you log in, so it's always in the menu bar."
        ss.addItem(login)
        settings.submenu = ss
        menu.addItem(settings)

        // AI tools: say plainly which are connected.
        let connected = Integrations.all.filter { $0.isInstalled() }.count
        let tools = NSMenuItem(title: "AI Tools", action: nil, keyEquivalent: "")
        let ts = NSMenu()
        ts.addItem(header(connected == 0 ? "None connected" : "\(connected) connected"))
        for integ in Integrations.all {
            let on = integ.isInstalled()
            let found = on || integ.isDetected
            let state = on ? "Connected" : (found ? "Not connected" : "Not installed")
            let i = NSMenuItem(title: "\(integ.name): \(state)", action: found ? #selector(toggleIntegration(_:)) : nil, keyEquivalent: "")
            i.representedObject = integ.id; i.target = self; i.state = on ? .on : .off
            i.isEnabled = found
            i.toolTip = on ? "Agent Ring shows what \(integ.name) is doing. Click to disconnect."
                      : found ? "Click to connect, so Agent Ring shows what \(integ.name) is doing."
                              : "\(integ.name) isn't installed on this Mac."
            ts.addItem(i)
        }
        ts.addItem(.separator())
        let other = ts.addItem(withTitle: "Using Another Tool?…", action: #selector(openOtherToolsHelp), keyEquivalent: "")
        other.target = self
        other.toolTip = "How to show any other tool or script on the ring."
        tools.submenu = ts
        menu.addItem(tools)
        menu.addItem(.separator())

        menu.addItem(withTitle: "About Agent Ring", action: #selector(openRepo), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit Agent Ring", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    /// A line of plain text in the menu: normal color, not dimmed, not clickable.
    func label(_ text: String) -> NSMenuItem {
        let f = NSTextField(labelWithString: text)
        f.font = .menuFont(ofSize: 0)
        f.textColor = .labelColor
        f.lineBreakMode = .byTruncatingTail
        f.sizeToFit()
        let w = min(max(f.frame.width + 28, 240), 420)
        let v = NSView(frame: NSRect(x: 0, y: 0, width: w, height: 24))
        f.frame = NSRect(x: 14, y: (24 - f.frame.height) / 2, width: w - 28, height: f.frame.height)
        v.addSubview(f)
        let i = NSMenuItem()
        i.view = v
        return i
    }

    func header(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return NSMenuItem.sectionHeader(title: title) }
        let i = NSMenuItem(title: title.uppercased(), action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    func toggle(_ title: String, _ on: Bool, _ sel: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self; i.state = on ? .on : .off
        return i
    }

    @objc func showNow() { if canShow { showRing() } }

    /// Opening the menu or dismissing the ring counts as seeing it: Done and error turn gray.
    /// Questions and permission requests stay amber until they're answered.
    func markSeen() {
        Seen.mark()
        tick()
    }

    func menuDidClose(_ menu: NSMenu) { markSeen() }
    @objc func setIdle(_ s: NSMenuItem) { Prefs.idleMinutes = s.tag }
    @objc func openLockScreenSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension")!)
    }
    @objc func setLock(_ s: NSMenuItem) { Prefs.lockMinutes = s.tag }
    @objc func toggleSleepWhenDone() { sleepWhenDone.set(!sleepWhenDone.armed); tick() }
    @objc func toggleAwake() { Prefs.keepAwake.toggle(); tick() }
    @objc func toggleLidMode() {
        if Prefs.lidMode { Prefs.lidMode = false; tick(); return }
        lidProblem = nil
        if !LidSwitch.permitted {   // no permission yet (or it was removed): ask once
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Keep working with the lid closed?"
            a.informativeText = "Closing the lid normally puts your Mac to sleep, which stops agents running on it. With this on, Agent Ring keeps the Mac awake while an agent works, even with the lid closed.\n\nWhen you close the lid the Mac locks, so opening it asks for your password. It sleeps as soon as no agent is working, if it gets too hot, or if the battery drops below \(LidMode.lowBattery)%.\n\nmacOS will ask for your password once, so Agent Ring can turn this on and off by itself. That permission covers only this one setting."
            a.addButton(withTitle: "Continue")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
            guard LidSwitch.installRule() else {
                alert("Lid-closed mode is off", "Agent Ring didn't get permission, so closing the lid still puts your Mac to sleep.")
                return
            }
        }
        Prefs.lidMode = true
        tick()
    }
    @objc func openRepo() { NSWorkspace.shared.open(repoURL) }
    @objc func openOtherToolsHelp() { NSWorkspace.shared.open(repoURL.appendingPathComponent("blob/main/docs/INTEGRATIONS.md")) }

    var ringCLIPath: String { Bundle.main.bundlePath + "/Contents/MacOS/ring" }

    @objc func toggleIntegration(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let integ = Integrations.find(id) else { return }
        if integ.isInstalled() && !confirm("Disconnect \(integ.name)?", "Agent Ring will stop showing what \(integ.name) is doing. Your own \(integ.name) settings aren't touched.") { return }
        do {
            let msg = integ.isInstalled() ? try integ.uninstall() : try integ.install(ringCLIPath)
            alert("\(integ.name)", msg + "\n\nRestart any running \(integ.name) sessions so they pick up the change. A backup of the file is in ~/.agent-ring/backups.")
        } catch {
            alert("Couldn't change \(integ.name)", "\(error)")
        }
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            alert("Couldn't change Start at Login", "\(error)\n\nYou can add Agent Ring in System Settings → General → Login Items instead.")
        }
    }

    func confirm(_ title: String, _ text: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "Disconnect")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}

/// The menu-bar glyph: 12 even dots in a ring. When something needs you it turns amber
/// AND gains a center dot, so the change doesn't rely on color alone.
func ringIcon(size: CGFloat, color: NSColor, dim: Bool, centerDot: Bool) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        let c = NSPoint(x: rect.midX, y: rect.midY)
        let r = size * 0.355
        let d = size * 0.11
        color.withAlphaComponent(dim ? 0.35 : 1).setFill()
        for i in 0..<12 {
            let a = CGFloat(i) / 12 * .pi * 2 + .pi / 2
            NSBezierPath(ovalIn: NSRect(x: c.x + cos(a) * r - d / 2, y: c.y + sin(a) * r - d / 2, width: d, height: d)).fill()
        }
        if centerDot {
            let cd = size * 0.16
            NSBezierPath(ovalIn: NSRect(x: c.x - cd / 2, y: c.y - cd / 2, width: cd, height: cd)).fill()
        }
        return true
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
