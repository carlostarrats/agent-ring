import AppKit
import IOKit.pwr_mgt
import RingCore
import ServiceManagement
import WebKit

// MARK: - Settings

enum Prefs {
    static let d = UserDefaults.standard
    static func register() {
        d.register(defaults: ["enabled": true, "idleMinutes": 5, "keepAwake": true])
    }
    static var enabled: Bool { get { d.bool(forKey: "enabled") } set { d.set(newValue, forKey: "enabled") } }
    /// 0 = never show automatically
    static var idleMinutes: Int { get { d.integer(forKey: "idleMinutes") } set { d.set(newValue, forKey: "idleMinutes") } }
    static var keepAwake: Bool { get { d.bool(forKey: "keepAwake") } set { d.set(newValue, forKey: "keepAwake") } }
}

let amberColor = NSColor(calibratedRed: 1.0, green: 0.65, blue: 0.24, alpha: 1)
let repoURL = URL(string: "https://github.com/carlostarrats/agent-ring")!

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
final class RingOverlay: NSObject, WKNavigationDelegate {
    private var windows: [NSWindow] = []
    private var web: WKWebView?
    private var loaded = false
    private var monitor: Any?
    private var shownAt = Date.distantPast
    private var mouseStart = NSPoint.zero
    private var lastJSON = ""
    var onHide: (() -> Void)?

    var isVisible: Bool { !windows.isEmpty }

    func show(status: CombinedStatus) {
        guard windows.isEmpty else { return }
        loaded = false
        for screen in NSScreen.screens {
            let w = OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
            w.level = .screenSaver
            w.backgroundColor = .black
            w.isOpaque = true
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.acceptsMouseMovedEvents = true
            w.setFrame(screen.frame, display: false)
            if screen == NSScreen.main || (NSScreen.main == nil && windows.isEmpty) {
                let cfg = WKWebViewConfiguration()
                let v = WKWebView(frame: NSRect(origin: .zero, size: screen.frame.size), configuration: cfg)
                v.setValue(false, forKey: "drawsBackground")
                v.navigationDelegate = self
                v.autoresizingMask = [.width, .height]
                if let url = Bundle.main.url(forResource: "ring", withExtension: "html") {
                    var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
                    comps.queryItems = [URLQueryItem(name: "app", value: "1")]
                    v.loadFileURL(comps.url!, allowingReadAccessTo: url.deletingLastPathComponent())
                }
                w.contentView = v
                web = v
            }
            w.orderFrontRegardless()
            windows.append(w)
        }
        windows.first { $0.contentView is WKWebView }?.makeKeyAndOrderFront(nil)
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
            self.hide()
            return nil
        }
    }

    func update(_ status: CombinedStatus) {
        let json = status.json
        guard json != lastJSON else { return }
        lastJSON = json
        if loaded { web?.evaluateJavaScript("window.ringStatus && window.ringStatus(\(json))") }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        if !lastJSON.isEmpty { webView.evaluateJavaScript("window.ringStatus && window.ringStatus(\(lastJSON))") }
    }

    func hide() {
        guard !windows.isEmpty else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        web = nil
        NSCursor.unhide()
        onHide?()
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let overlay = RingOverlay()
    let systemAwake = PowerAssertion(kIOPMAssertionTypePreventUserIdleSystemSleep, reason: "Agent Ring: an AI agent is working")
    let displayAwake = PowerAssertion(kIOPMAssertionTypePreventUserIdleDisplaySleep, reason: "Agent Ring: ring is showing")
    var status = Combiner.current()
    /// After the ring is dismissed, don't auto-show again until the person has actually been active.
    var waitForActivity = false

    func applicationDidFinishLaunching(_ n: Notification) {
        Prefs.register()
        overlay.onHide = { [weak self] in
            self?.displayAwake.active = false
            self?.waitForActivity = true
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        refreshIcon()

        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("dev.agentring.show"), object: nil, queue: .main) { [weak self] _ in self?.showRing() }
        dnc.addObserver(forName: .init("dev.agentring.hide"), object: nil, queue: .main) { [weak self] _ in self?.overlay.hide() }
        tick()
    }

    func tick() {
        let s = Combiner.current()
        if s != status { status = s; refreshIcon() }
        overlay.update(s)
        systemAwake.active = Prefs.enabled && Prefs.keepAwake && s.anyBusy

        // show automatically after the chosen idle time
        guard Prefs.enabled, Prefs.idleMinutes > 0, !overlay.isVisible else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let threshold = Double(Prefs.idleMinutes * 60)
        if idle < threshold { waitForActivity = false; return }
        if !waitForActivity { showRing() }
    }

    func showRing() {
        displayAwake.active = true
        overlay.show(status: status)
    }

    // MARK: icon

    func refreshIcon() {
        let attention = status.state.isAmber && Prefs.enabled
        let img = ringIcon(size: 18, color: attention ? amberColor : .black, dim: !Prefs.enabled, centerDot: attention)
        img.isTemplate = !attention
        item.button?.image = img
        item.button?.toolTip = "Agent Ring — \(status.title)"
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let line = NSMenuItem(title: "\(status.title)\(status.detail.isEmpty ? "" : " — \(status.detail)")", action: nil, keyEquivalent: "")
        line.isEnabled = false
        if status.state.isAmber {
            line.attributedTitle = NSAttributedString(string: line.title, attributes: [.foregroundColor: amberColor, .font: NSFont.menuFont(ofSize: 0)])
        }
        menu.addItem(line)
        menu.addItem(.separator())

        menu.addItem(toggle("Agent Ring On", Prefs.enabled, #selector(toggleEnabled)))
        menu.addItem(withTitle: "Show Ring Now", action: #selector(showNow), keyEquivalent: "").target = self

        let idle = NSMenuItem(title: "Show When Idle", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for m in [0, 1, 2, 5, 10, 15, 30] {
            let i = NSMenuItem(title: m == 0 ? "Never" : "After \(m) minute\(m == 1 ? "" : "s")", action: #selector(setIdle(_:)), keyEquivalent: "")
            i.tag = m; i.target = self; i.state = Prefs.idleMinutes == m ? .on : .off
            sub.addItem(i)
        }
        idle.submenu = sub
        menu.addItem(idle)
        menu.addItem(toggle("Keep Mac Awake While Agents Work", Prefs.keepAwake, #selector(toggleAwake)))
        menu.addItem(.separator())

        let tools = NSMenuItem(title: "Connect AI Tools", action: nil, keyEquivalent: "")
        let tsub = NSMenu()
        for integ in Integrations.all {
            let on = integ.isInstalled()
            let title = integ.name + (integ.isDetected || on ? "" : "  (not found)")
            let i = NSMenuItem(title: title, action: #selector(toggleIntegration(_:)), keyEquivalent: "")
            i.representedObject = integ.id; i.target = self; i.state = on ? .on : .off
            tsub.addItem(i)
        }
        tsub.addItem(.separator())
        tsub.addItem(withTitle: "Other Tools: Use the ring Command…", action: #selector(openOtherToolsHelp), keyEquivalent: "").target = self
        tools.submenu = tsub
        menu.addItem(tools)
        menu.addItem(withTitle: "Install Command Line Tool…", action: #selector(installCLI), keyEquivalent: "").target = self
        menu.addItem(toggle("Open at Login", SMAppService.mainApp.status == .enabled, #selector(toggleLogin)))
        menu.addItem(.separator())
        menu.addItem(withTitle: "About Agent Ring", action: #selector(openRepo), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit Agent Ring", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    func toggle(_ title: String, _ on: Bool, _ sel: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self; i.state = on ? .on : .off
        return i
    }

    @objc func toggleEnabled() { Prefs.enabled.toggle(); refreshIcon(); tick() }
    @objc func showNow() { showRing() }
    @objc func setIdle(_ s: NSMenuItem) { Prefs.idleMinutes = s.tag }
    @objc func toggleAwake() { Prefs.keepAwake.toggle(); tick() }
    @objc func openRepo() { NSWorkspace.shared.open(repoURL) }
    @objc func openOtherToolsHelp() { NSWorkspace.shared.open(repoURL.appendingPathComponent("blob/main/docs/INTEGRATIONS.md")) }

    var ringCLIPath: String { Bundle.main.bundlePath + "/Contents/MacOS/ring" }

    @objc func toggleIntegration(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let integ = Integrations.find(id) else { return }
        do {
            let msg = integ.isInstalled() ? try integ.uninstall() : try integ.install(ringCLIPath)
            alert("\(integ.name)", msg + "\n\nRestart any running \(integ.name) sessions so they pick up the change. A backup of the file is in ~/.agent-ring/backups.")
        } catch {
            alert("Couldn't change \(integ.name)", "\(error)")
        }
    }

    @objc func installCLI() {
        let dir = homeDirectory() + "/.local/bin"
        let link = dir + "/ring"
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(atPath: link)
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: ringCLIPath)
            let onPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains { $0 == dir }
            alert("Command line tool installed", "`ring` is now at ~/.local/bin/ring." +
                  (onPath ? "" : "\n\nIf your terminal can't find it, add this line to ~/.zshrc:\nexport PATH=\"$HOME/.local/bin:$PATH\""))
        } catch {
            alert("Couldn't install the command line tool", "\(error)")
        }
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            alert("Couldn't change Open at Login", "\(error)\n\nYou can add Agent Ring in System Settings → General → Login Items instead.")
        }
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
