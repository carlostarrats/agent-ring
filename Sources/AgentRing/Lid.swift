import AppKit
import IOKit
import IOKit.ps
import RingCore

/// Reads the MacBook's lid. Macs without a lid (iMac, Mac mini, Mac Studio) report `hasLid == false`.
enum Lid {
    static let root: io_registry_entry_t = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))

    /// A yes/no value from macOS's power manager, readable without admin rights. nil if missing.
    static func flag(_ key: String) -> Bool? {
        guard root != 0,
              let v = IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() else { return nil }
        return (v as? Bool) ?? (v as? NSNumber)?.boolValue
    }
    static var hasLid: Bool { flag("AppleClamshellState") != nil }
    static var isClosed: Bool { flag("AppleClamshellState") ?? false }
}

/// A short diary of lid-closed mode (~/.agent-ring/lid.log): lid closed or opened, locked, slept and
/// why, switch on or off. Answers "why did my Mac sleep?" (or not). Kept small.
func lidLog(_ text: String) {
    let url = RingPaths.root.appendingPathComponent("lid.log")
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let line = Data("\(f.string(from: Date())) \(text)\n".utf8)
    if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 200_000 {
        try? FileManager.default.removeItem(at: url)
    }
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile(); h.write(line); try? h.close()
    } else {
        try? line.write(to: url)
    }
}

/// The displays that are on, as plain names for the diary ("built-in", "external 1234").
func activeDisplayNames() -> String {
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return "none" }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return "?" }
    return ids.prefix(Int(count)).map { id in
        CGDisplayIsBuiltin(id) != 0 ? "built-in" :
            "external \(CGDisplayVendorNumber(id))/\(CGDisplayModelNumber(id))\(CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay ? " (mirror)" : "")"
    }.joined(separator: ", ")
}

/// True when a display other than the built-in one is on: a closed lid then means you're working docked.
func externalDisplayInUse() -> Bool {
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return false }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return false }
    // Mirrored copies don't count: they only show what's already on another display.
    return ids.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
}

/// macOS's own heat report. "Serious" means it is already slowing down to cool off.
var macIsHot: Bool {
    let t = ProcessInfo.processInfo.thermalState
    return t == .serious || t == .critical
}

/// Running on battery and below `percent`. False when plugged in or when there's no battery.
func batteryBelow(_ percent: Int) -> Bool {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
    for ps in list {
        guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
              d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
        guard d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue else { return false }
        let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 100
        let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
        return max > 0 && cur * 100 / max < percent
    }
    return false
}

/// macOS's "don't sleep, even with the lid closed" switch (`pmset -a disablesleep`). Only an admin can
/// flip it, so the first time you turn the feature on, macOS asks for your password once and Agent Ring
/// adds a rule that lets it flip this one switch (and nothing else) without asking again.
///
/// The switch survives crashes and restarts. Agent Ring only ever turns it off if it turned it on
/// itself (recorded in `marker`, written before the switch goes on), so a setting you made yourself
/// is left alone. It turns its own switch off at launch, at quit, before any sleep, and a small
/// watchdog does it if the app dies or stops responding.
enum LidSwitch {
    static let rulePath = "/etc/sudoers.d/agent-ring"
    static var ruleInstalled: Bool { FileManager.default.fileExists(atPath: rulePath) }
    /// Present while Agent Ring holds the switch on. Holds the app's process id, so a watchdog
    /// from an earlier run never acts on a later run's switch. Touched every tick as a heartbeat.
    static let marker = RingPaths.root.appendingPathComponent("lid-switch-on")
    static var owned: Bool { FileManager.default.fileExists(atPath: marker.path) }
    /// The switch's real state, whoever set it.
    static var isOn: Bool { Lid.flag("SleepDisabled") ?? false }
    /// Agent Ring turned the switch on and it's still on. (Someone could have turned it off by hand.)
    static var held: Bool { owned && isOn }

    /// Can Agent Ring flip the switch without a password? Checked without changing anything you set.
    /// The rule file must exist: a recently typed sudo password would otherwise pass this check for a
    /// few minutes and fail later.
    static var permitted: Bool {
        guard ruleInstalled else { return false }
        if !isOn { return set(false) }   // already off: setting it off again changes nothing
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", "-l", "/usr/bin/pmset", "-a", "disablesleep", "0"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Turns the switch on and records that Agent Ring owns it. False (and nothing recorded) if it
    /// couldn't, or if it was already on because someone else set it.
    static func takeOn() -> Bool {
        if isOn { return false }
        try? FileManager.default.createDirectory(at: RingPaths.root, withIntermediateDirectories: true)
        // Written before the switch goes on, so a crash mid-way is still cleaned up.
        FileManager.default.createFile(atPath: marker.path, contents: Data(String(getpid()).utf8))
        if set(true) { startWatchdog(); return true }
        try? FileManager.default.removeItem(at: marker)
        return false
    }

    /// "Still alive and checking": the watchdog turns the switch off if this stops for 30 seconds.
    static func heartbeat() {
        guard owned else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: marker.path)
    }

    /// Forget a switch that someone else already turned off.
    static func forget() { try? FileManager.default.removeItem(at: marker) }

    /// Turns Agent Ring's own switch off. True when it's off (or was never ours).
    @discardableResult
    static func release() -> Bool {
        guard owned else { return true }
        guard set(false) else { return false }
        try? FileManager.default.removeItem(at: marker)
        return true
    }

    /// If Agent Ring crashes, is force-quit or stops responding, nobody would turn the switch off and a
    /// closed Mac would stay awake with no heat or battery checks. This tiny background shell watches
    /// the app. If the app is gone, or its heartbeat is 30 seconds old, it turns the switch off and, if
    /// the lid is closed, puts the Mac to sleep. It quits as soon as the switch is released or belongs
    /// to a different run of the app. Started each time the switch goes on.
    private static func startWatchdog() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", """
            while :; do
              /bin/sleep 5
              [ "$(/bin/cat "$AR_MARKER" 2>/dev/null)" = "$AR_PID" ] || exit 0
              if /bin/kill -0 "$AR_PID" 2>/dev/null; then
                age=$(( $(/bin/date +%s) - $(/usr/bin/stat -f %m "$AR_MARKER" 2>/dev/null || echo 0) ))
                [ "$age" -gt 30 ] || continue
              fi
              /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0 && /bin/rm -f "$AR_MARKER"
              if /usr/sbin/ioreg -r -k AppleClamshellState -d 1 | /usr/bin/grep -q '"AppleClamshellState" = Yes'; then
                /usr/bin/pmset sleepnow
              fi
              exit 0
            done
            """]
        p.environment = ["AR_PID": String(getpid()), "AR_MARKER": marker.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    /// Flips the switch. False if it couldn't (the permission rule is missing or broken).
    @discardableResult
    static func set(_ on: Bool) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Asks for an admin password (macOS's own dialog) and installs the one-line rule.
    /// False if the person cancelled or it failed.
    static func installRule() -> Bool {
        let user = NSUserName()
        // Usernames are plain on macOS; refuse anything that could change the meaning of the rule.
        guard !user.isEmpty, user.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) }) else { return false }
        let rule = "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
        // Check the rule with visudo before it goes live: a broken sudoers file would break sudo.
        let shell = """
        f=$(/usr/bin/mktemp) && printf '%s\\n' '\(rule)' > "$f" && /usr/sbin/visudo -cf "$f" >/dev/null \
        && /usr/bin/install -m 0440 -o root -g wheel "$f" \(rulePath); r=$?; /bin/rm -f "$f"; exit $r
        """
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let src = "do shell script \"\(escaped)\" with prompt \"Agent Ring needs your password once, so it can keep your Mac awake with the lid closed while an agent works.\" with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil && permitted
    }
}
