import Foundation
import RingCore

let version = "0.4.0"
let args = Array(CommandLine.arguments.dropFirst())

func out(_ s: String) { print(s) }
func err(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

let help = """
ring \(version) — status for AI coding agents, shown by the Agent Ring menu-bar app.

Usage:
  ring setup [tool ...]        Connect AI tools (claude, codex, gemini, cursor). No tool = ask for each one found.
  ring uninstall [tool ...]    Disconnect AI tools (no tool = all of them).
  ring doctor                  Show what's installed and connected, and the current status.

  ring run [--name NAME] -- <command ...>
                               Run any command-line tool; shows Working while it runs,
                               Done (or Stopped with error) when it exits.
  ring status <state> [title] [detail] [--session ID] [--tool NAME]
                               Set a status by hand, from any script or tool.
                               States: \(RingState.allCases.map(\.rawValue).joined(separator: ", "))
  ring clear [--session ID | --all]
                               Remove a status (default session: "manual").
  ring now                     Print what the ring is showing.
  ring show | ring hide        Show or hide the ring right away.
  ring sleep-when-done [off]   Put the Mac to sleep once no agent has worked for 20 minutes
                               and nobody has touched it. One-shot: off again when the Mac wakes.

  ring hook <tool>             Used by AI tools' hooks (reads the event from stdin or arguments).

Gray states (ready, working, step, thinking, compacting, idle) mean all is well.
Amber states (question, permission, done, error, attention) mean "come look".
Files live in ~/.agent-ring. See https://github.com/carlostarrats/agent-ring
"""

/// Pulls `--flag value` out of an argument list.
func takeOption(_ name: String, from list: inout [String]) -> String? {
    guard let i = list.firstIndex(of: name), i + 1 < list.count else { return nil }
    let v = list[i + 1]; list.removeSubrange(i...(i + 1)); return v
}

/// Absolute path of this binary, with symlinks resolved, for writing into hook configs.
func ringPath() -> String {
    let raw = CommandLine.arguments[0]
    var url: URL
    if raw.contains("/") {
        url = URL(fileURLWithPath: raw, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
    } else {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let hit = path.split(separator: ":").map { URL(fileURLWithPath: String($0)).appendingPathComponent(raw) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        url = hit ?? URL(fileURLWithPath: raw)
    }
    return url.standardizedFileURL.resolvingSymlinksInPath().path
}

func readStdin() -> Data {
    if isatty(STDIN_FILENO) != 0 { return Data() }
    return FileHandle.standardInput.readDataToEndOfFile()
}

func ask(_ q: String) -> Bool {
    print(q + " [Y/n] ", terminator: "")
    let a = (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
    return a.isEmpty || a.hasPrefix("y")
}

func postToApp(_ name: String) {
    DistributedNotificationCenter.default().postNotificationName(.init("dev.agentring.\(name)"), object: nil,
                                                                  userInfo: nil, deliverImmediately: true)
}

var rest = args
guard let cmd = rest.first else { out(help); exit(0) }
rest.removeFirst()

switch cmd {
case "help", "-h", "--help":
    out(help)

case "version", "--version", "-v":
    out("ring \(version)")

case "hook":
    // Must never break the AI tool that calls it: swallow everything, always exit 0.
    guard let tool = rest.first else { exit(0) }
    let extra = Array(rest.dropFirst())
    Hooks.handle(tool: tool, stdin: readStdin(), args: extra)
    // Some tools want something on stdout from a hook; empty JSON means "no opinion".
    if Hooks.wantsJSONReply(tool) { print("{}") }
    exit(0)

case "status":
    let session = takeOption("--session", from: &rest) ?? "manual"
    let tool = takeOption("--tool", from: &rest)
    guard let s = rest.first, let state = RingState(rawValue: s.lowercased()) else {
        err("Usage: ring status <state> [title] [detail]\nStates: \(RingState.allCases.map(\.rawValue).joined(separator: ", "))")
        exit(2)
    }
    let title = rest.count > 1 ? rest[1] : state.defaultTitle
    let detail = rest.count > 2 ? rest[2] : nil
    do {
        try SessionStore.write(session, SessionStatus(state: state.rawValue, title: title, detail: detail, tool: tool))
    } catch { err("Couldn't write status: \(error)"); exit(1) }

case "clear":
    if rest.contains("--all") { SessionStore.removeAll() }
    else { SessionStore.remove(takeOption("--session", from: &rest) ?? "manual") }

case "now":
    let c = Combiner.current()
    out("\(c.amber ? "●" : "○") \(c.title)\(c.detail.isEmpty ? "" : " — \(c.detail)")  [\(c.state.rawValue), \(c.sessionCount) session(s)]")

case "show": postToApp("show")
case "sleep-when-done":
    let off = rest.first.map { ["off", "no", "cancel", "stop"].contains($0.lowercased()) } ?? false
    postToApp(off ? "sleepWhenDone.off" : "sleepWhenDone.on")
    out(off ? "Sleep When Agents Finish is off."
            : "Your Mac will sleep once no agent has worked for 20 minutes and nobody has touched it.\nNeeds the Agent Ring app running. Turn it off with: ring sleep-when-done off")
case "hide": postToApp("hide")

case "run":
    let name = takeOption("--name", from: &rest)
    if rest.first == "--" { rest.removeFirst() }
    guard !rest.isEmpty else { err("Usage: ring run [--name NAME] -- <command ...>"); exit(2) }
    let label = name ?? (rest[0] as NSString).lastPathComponent
    let sid = "run-\(getpid())"
    let project = (FileManager.default.currentDirectoryPath as NSString).lastPathComponent
    try? SessionStore.write(sid, SessionStatus(state: "working", title: "Working", detail: "\(label) · \(project)", tool: label, project: project))
    signal(SIGINT, SIG_IGN)   // let Ctrl-C reach the child; we just report how it ended
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = rest
    do { try p.run() } catch {
        SessionStore.remove(sid); err("Couldn't start \(rest[0]): \(error)"); exit(127)
    }
    p.waitUntilExit()
    let code = p.terminationStatus
    let ok = code == 0 && p.terminationReason == .exit
    try? SessionStore.write(sid, SessionStatus(state: ok ? "done" : "error",
                                               title: ok ? "Done" : "Stopped with error",
                                               detail: ok ? "\(label) · \(project)" : "\(label) exited with \(code)",
                                               tool: label, project: project))
    exit(code)

case "setup":
    let path = ringPath()
    if path.contains("/.build/") {
        err("Note: running from a build folder (\(path)). Hooks will point here; install the app and run setup from it for a stable path.")
    }
    var targets: [Integration] = []
    if rest.isEmpty || rest == ["--all"] {
        let found = Integrations.all.filter(\.isDetected)
        if found.isEmpty { out("No supported AI tools found. Supported: \(Integrations.all.map(\.name).joined(separator: ", ")).\nYou can still use `ring run -- <command>` or `ring status`."); exit(0) }
        if rest.contains("--all") {
            targets = found
        } else if isatty(STDIN_FILENO) != 0 {
            targets = found.filter { ask("Connect \($0.name)? (edits \($0.configPath), with a backup)") }
        } else {
            // Not a terminal (e.g. an AI assistant running this): never connect tools nobody chose.
            out("Found: \(found.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")).")
            out("Choose which to connect, e.g.  ring setup \(found.first!.id)   or connect all with  ring setup --all")
            exit(0)
        }
    } else {
        for id in rest {
            guard let i = Integrations.find(id) else { err("Unknown tool '\(id)'. Known: \(Integrations.all.map(\.id).joined(separator: ", "))"); exit(2) }
            targets.append(i)
        }
    }
    var failed = false
    for i in targets {
        do { out("✓ \(i.name): \(try i.install(path))") }
        catch { failed = true; err("✗ \(i.name): \(error)") }
    }
    if !targets.isEmpty { out("Backups of anything changed are in ~/.agent-ring/backups. Restart running AI sessions to pick up the hooks.") }
    exit(failed ? 1 : 0)

case "uninstall":
    let targets = rest.isEmpty ? Integrations.all : rest.compactMap { Integrations.find($0) }
    for i in targets {
        do { out("\(i.name): \(try i.uninstall())") } catch { err("✗ \(i.name): \(error)") }
    }
    // Keep Working With Lid Closed: make sure the Mac can sleep with the lid closed again,
    // and say how to remove the permission (that needs your password, so it's left to you).
    let lidRule = "/etc/sudoers.d/agent-ring"
    // Only turns the setting off if Agent Ring turned it on (it leaves a marker file while it does).
    let lidMarker = RingPaths.root.appendingPathComponent("lid-switch-on")
    if rest.isEmpty && FileManager.default.fileExists(atPath: lidRule) {
        if FileManager.default.fileExists(atPath: lidMarker.path) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            p.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", "0"]
            try? p.run(); p.waitUntilExit()
            if p.terminationStatus == 0 { try? FileManager.default.removeItem(at: lidMarker) }
        }
        out("Lid-closed mode: to remove its permission, quit Agent Ring, then run:  sudo rm \(lidRule)")
    }

case "doctor":
    out("ring \(version) at \(ringPath())")
    out("Status folder: \(RingPaths.root.path)")
    for i in Integrations.all {
        let mark = i.isInstalled() ? "connected" : (i.isDetected ? "found, not connected" : "not found")
        out("  \(i.name.padding(toLength: 12, withPad: " ", startingAt: 0)) \(mark)")
    }
    let c = Combiner.current()
    out("Now showing: \(c.title)\(c.detail.isEmpty ? "" : " — \(c.detail)") [\(c.state.rawValue)]")

default:
    err("Unknown command '\(cmd)'.\n"); out(help); exit(2)
}
