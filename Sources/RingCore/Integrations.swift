import Foundation

/// One AI tool Agent Ring can connect to.
public struct Integration {
    public let id: String            // used on the command line: `ring setup claude`
    public let name: String          // shown to people
    public let configPath: String    // the file we edit, with ~
    public let detectPaths: [String] // if any exists, the tool is probably installed
    public let install: (_ ringPath: String) throws -> String
    public let uninstall: () throws -> String
    public let isInstalled: () -> Bool

    public var isDetected: Bool {
        detectPaths.contains { FileManager.default.fileExists(atPath: expand($0)) }
    }
}

public enum IntegrationError: Error, CustomStringConvertible {
    case message(String)
    public var description: String { if case .message(let m) = self { return m }; return "error" }
}

/// Expands ~ using $HOME (so tests and sandboxes can point it elsewhere).
func expand(_ p: String) -> String {
    guard p.hasPrefix("~") else { return p }
    return homeDirectory() + p.dropFirst()
}

public func homeDirectory() -> String {
    if let h = ProcessInfo.processInfo.environment["HOME"], !h.isEmpty { return h }
    return NSHomeDirectory()
}

/// The hook command we write into a tool's config. The marker `hook <id>` is also how
/// uninstall recognizes our entries, so it must stay stable.
func hookCommand(_ ringPath: String, _ id: String) -> String {
    let quoted = ringPath.contains(" ") ? "\"\(ringPath)\"" : ringPath
    return "\(quoted) hook \(id)"
}

func isOurCommand(_ cmd: String?, _ id: String) -> Bool {
    guard let cmd else { return false }
    return cmd.contains("hook \(id)") && cmd.lowercased().contains("ring")
}

/// Copies a config file into ~/.agent-ring/backups before we touch it.
func backup(_ path: String) {
    let src = URL(fileURLWithPath: expand(path))
    guard FileManager.default.fileExists(atPath: src.path) else { return }
    try? FileManager.default.createDirectory(at: RingPaths.backups, withIntermediateDirectories: true)
    let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
    let folder = src.deletingLastPathComponent().lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    let name = folder + "-" + src.lastPathComponent + "." + stamp
    try? FileManager.default.copyItem(at: src, to: RingPaths.backups.appendingPathComponent(name))
}

func readJSON(_ path: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: expand(path))
    guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [:] }
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw IntegrationError.message("\(path) isn't a JSON object; not touching it.")
    }
    return obj
}

func writeJSON(_ path: String, _ obj: [String: Any]) throws {
    let url = URL(fileURLWithPath: expand(path))
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try data.write(to: url, options: .atomic)
}

/// Claude-Code-style hooks: settings["hooks"][Event] = [{matcher?, hooks:[{type, command, timeout}]}].
/// Gemini CLI uses the same shape, so both share this.
struct NestedHooks {
    let id: String
    let path: String
    let events: [String]
    let matcherEvents: Set<String>
    var timeout: Any = 10            // seconds for most tools; Gemini wants milliseconds

    func install(_ ring: String) throws -> String {
        var settings = try readJSON(path)
        backup(path)
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        let cmd = hookCommand(ring, id)
        for ev in events {
            var list = (hooks[ev] as? [[String: Any]]) ?? []
            list = list.compactMap { strip($0) }   // drop our old entries (e.g. app moved)
            let hook: [String: Any] = ["type": "command", "command": cmd, "timeout": timeout]
            var entry: [String: Any] = ["hooks": [hook]]
            if matcherEvents.contains(ev) { entry["matcher"] = "*" }
            list.append(entry)
            hooks[ev] = list
        }
        settings["hooks"] = hooks
        try writeJSON(path, settings)
        return "Added \(events.count) hooks to \(path)"
    }

    func uninstall() throws -> String {
        guard FileManager.default.fileExists(atPath: expand(path)) else { return "Nothing to remove" }
        var settings = try readJSON(path)
        guard var hooks = settings["hooks"] as? [String: Any] else { return "Nothing to remove" }
        backup(path)
        var removed = 0
        for (ev, value) in hooks {
            guard let list = value as? [[String: Any]] else { continue }
            let kept = list.compactMap { strip($0) }
            removed += list.count - kept.count
            if kept.isEmpty { hooks.removeValue(forKey: ev) } else { hooks[ev] = kept }
        }
        if hooks.isEmpty { settings.removeValue(forKey: "hooks") } else { settings["hooks"] = hooks }
        try writeJSON(path, settings)
        return "Removed \(removed) hook entries from \(path)"
    }

    func isInstalled() -> Bool {
        guard let settings = try? readJSON(path), let hooks = settings["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { v in
            ((v as? [[String: Any]]) ?? []).contains { entry in
                ((entry["hooks"] as? [[String: Any]]) ?? []).contains { isOurCommand($0["command"] as? String, id) }
            }
        }
    }

    /// Returns the entry without our hooks, or nil if nothing else is left in it.
    private func strip(_ entry: [String: Any]) -> [String: Any]? {
        guard let inner = entry["hooks"] as? [[String: Any]] else { return entry }
        let kept = inner.filter { !isOurCommand($0["command"] as? String, id) }
        if kept.isEmpty { return nil }
        var e = entry; e["hooks"] = kept; return e
    }
}

public enum Integrations {
    public static let claude: Integration = {
        let h = NestedHooks(id: "claude", path: "~/.claude/settings.json",
                            events: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
                                     "PermissionRequest", "Notification", "PreCompact", "Stop",
                                     "StopFailure", "SessionEnd"],
                            matcherEvents: ["PreToolUse", "PostToolUse"])
        return Integration(id: "claude", name: "Claude Code", configPath: h.path, detectPaths: ["~/.claude"],
                           install: h.install, uninstall: h.uninstall, isInstalled: h.isInstalled)
    }()

    public static var all: [Integration] { [claude] + OtherIntegrations.all }

    public static func find(_ id: String) -> Integration? {
        let key = id.lowercased()
        return all.first { $0.id == key || $0.name.lowercased() == key }
    }
}
