import Foundation

enum OtherIntegrations {
    static var all: [Integration] { [codex, copilot, antigravity, gemini, cursor] }

    /// OpenAI Codex CLI hooks (same shape as Claude Code). Codex asks you to review new
    /// hooks once with `/hooks` before they run.
    static let codex: Integration = {
        let h = NestedHooks(id: "codex", path: "~/.codex/hooks.json",
                            events: ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
                                     "PermissionRequest", "PreCompact", "PostCompact", "Stop", "Interrupt", "SessionEnd"],
                            matcherEvents: ["PreToolUse", "PostToolUse", "PermissionRequest"])
        return Integration(id: "codex", name: "Codex", configPath: h.path, detectPaths: ["~/.codex"],
                           install: { try h.install($0) + ". In Codex, run /hooks once to approve them." },
                           uninstall: h.uninstall, isInstalled: h.isInstalled)
    }()

    /// Gemini CLI (the version before Antigravity): hooks in settings.json, timeout in ms.
    static let gemini: Integration = {
        let h = NestedHooks(id: "gemini", path: "~/.gemini/settings.json",
                            events: ["SessionStart", "BeforeAgent", "BeforeTool", "AfterTool",
                                     "Notification", "PreCompress", "AfterAgent", "SessionEnd"],
                            matcherEvents: ["BeforeTool", "AfterTool"], timeout: 5000)
        return Integration(id: "gemini", name: "Gemini CLI", configPath: h.path, detectPaths: ["~/.gemini/settings.json"],
                           install: h.install, uninstall: h.uninstall, isInstalled: h.isInstalled)
    }()

    /// Google Antigravity CLI: its own hooks.json with named hook groups. We own the
    /// "agent-ring" group, so install/uninstall only ever touch that key.
    static let antigravity: Integration = {
        let path = "~/.gemini/config/hooks.json"
        let group = "agent-ring"
        // PreToolUse is left out on purpose: it requires a decision reply and could block tools.
        let events = ["SessionStart", "PreInvocation", "PostToolUse", "Stop"]
        func install(_ ring: String) throws -> String {
            var obj = try readJSON(path)
            backup(path)
            var g: [String: Any] = [:]
            for ev in events {
                var entry: [String: Any] = ["hooks": [["type": "command", "command": hookCommand(ring, "antigravity"), "timeout": 10]]]
                if ev == "PostToolUse" { entry["matcher"] = "*" }
                g[ev] = [entry]
            }
            obj[group] = g
            try writeJSON(path, obj)
            return "Added \(events.count) hooks to \(path)"
        }
        func uninstall() throws -> String {
            guard FileManager.default.fileExists(atPath: expand(path)) else { return "Nothing to remove" }
            var obj = try readJSON(path)
            guard obj[group] != nil else { return "Nothing to remove" }
            backup(path)
            obj.removeValue(forKey: group)
            try writeJSON(path, obj)
            return "Removed the agent-ring hooks from \(path)"
        }
        return Integration(id: "antigravity", name: "Antigravity", configPath: path, detectPaths: ["~/.gemini/config", "~/.gemini/antigravity"],
                           install: install, uninstall: uninstall,
                           isInstalled: { ((try? readJSON(path))?[group]) != nil })
    }()

    /// Cursor / Grok Build agent: ~/.cursor/hooks.json, {"version":1,"hooks":{event:[{command}]}}.
    /// Only "after"-style events: "before" hooks can block actions if the reply isn't what they expect.
    static let cursor: Integration = {
        let path = "~/.cursor/hooks.json"
        let events = ["sessionStart", "postToolUse", "postToolUseFailure", "afterShellExecution", "afterFileEdit",
                      "afterAgentThought", "preCompact", "stop", "sessionEnd"]
        func install(_ ring: String) throws -> String {
            var obj = try readJSON(path)
            backup(path)
            if obj["version"] == nil { obj["version"] = 1 }
            var hooks = obj["hooks"] as? [String: Any] ?? [:]
            for ev in events {
                var list = ((hooks[ev] as? [[String: Any]]) ?? []).filter { !isOurCommand($0["command"] as? String, "cursor") }
                list.append(["command": hookCommand(ring, "cursor")])
                hooks[ev] = list
            }
            obj["hooks"] = hooks
            try writeJSON(path, obj)
            return "Added \(events.count) hooks to \(path)"
        }
        func uninstall() throws -> String {
            guard FileManager.default.fileExists(atPath: expand(path)) else { return "Nothing to remove" }
            var obj = try readJSON(path)
            guard var hooks = obj["hooks"] as? [String: Any] else { return "Nothing to remove" }
            backup(path)
            var removed = 0
            for (ev, v) in hooks {
                guard let list = v as? [[String: Any]] else { continue }
                let kept = list.filter { !isOurCommand($0["command"] as? String, "cursor") }
                removed += list.count - kept.count
                if kept.isEmpty { hooks.removeValue(forKey: ev) } else { hooks[ev] = kept }
            }
            obj["hooks"] = hooks
            try writeJSON(path, obj)
            return "Removed \(removed) hooks from \(path)"
        }
        func installed() -> Bool {
            guard let hooks = (try? readJSON(path))?["hooks"] as? [String: Any] else { return false }
            return hooks.values.contains { (($0 as? [[String: Any]]) ?? []).contains { isOurCommand($0["command"] as? String, "cursor") } }
        }
        return Integration(id: "cursor", name: "Cursor", configPath: path, detectPaths: ["~/.cursor"],
                           install: install, uninstall: uninstall, isInstalled: installed)
    }()

    /// GitHub Copilot CLI: reads every file in ~/.copilot/hooks/, so we own one file outright.
    static let copilot: Integration = {
        let path = "~/.copilot/hooks/agent-ring.json"
        let events = ["sessionStart", "userPromptSubmitted", "preToolUse", "postToolUse", "postToolUseFailure",
                      "permissionRequest", "notification", "preCompact", "agentStop", "errorOccurred", "sessionEnd"]
        func install(_ ring: String) throws -> String {
            var hooks: [String: Any] = [:]
            for ev in events { hooks[ev] = [["type": "command", "bash": hookCommand(ring, "copilot"), "timeoutSec": 10]] }
            try writeJSON(path, ["version": 1, "hooks": hooks])
            return "Wrote \(path)"
        }
        func uninstall() throws -> String {
            guard FileManager.default.fileExists(atPath: expand(path)) else { return "Nothing to remove" }
            try FileManager.default.removeItem(atPath: expand(path))
            return "Removed \(path)"
        }
        return Integration(id: "copilot", name: "Copilot CLI", configPath: path, detectPaths: ["~/.copilot"],
                           install: install, uninstall: uninstall,
                           isInstalled: { FileManager.default.fileExists(atPath: expand(path)) })
    }()
}
