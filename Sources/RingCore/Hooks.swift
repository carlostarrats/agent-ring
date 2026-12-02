import Foundation

/// Every AI tool reports lifecycle events differently. Each translator below turns one
/// tool's event into one of these, and a single engine turns that into a status.
enum AgentEvent {
    case start
    case prompt
    case toolStart(name: String, input: [String: Any])
    case toolEnd(name: String, input: [String: Any])
    case todos([[String: Any]])
    case permission(what: String?)
    case question
    case idleReminder
    case compacting
    case stop
    case failure
    case end
    case ignore
}

struct RawEvent {
    let session: String
    let cwd: String?
    let event: AgentEvent
}

public enum Hooks {
    /// Tools whose hooks must print a JSON object on stdout.
    public static func wantsJSONReply(_ tool: String) -> Bool {
        ["gemini", "antigravity", "cursor"].contains(tool.lowercased())
    }

    /// Entry point for `ring hook <tool>`. Never throws: a status display must not break the agent.
    public static func handle(tool: String, stdin: Data, args: [String]) {
        var payload: [String: Any] = [:]
        if let obj = try? JSONSerialization.jsonObject(with: stdin) as? [String: Any] { payload = obj }
        // Codex's `notify` passes JSON as the last argument instead of stdin.
        if payload.isEmpty, let last = args.last, let obj = try? JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any] {
            payload = obj
        }
        guard !payload.isEmpty else { return }

        let key = tool.lowercased()
        let raw: RawEvent?
        let toolName: String
        switch key {
        case "claude":      raw = translateClaude(payload);      toolName = "Claude Code"
        case "codex":       raw = translateCodex(payload);       toolName = "Codex"
        case "copilot":     raw = translateCopilot(payload);     toolName = "Copilot"
        case "gemini":      raw = translateGemini(payload);      toolName = "Gemini"
        case "antigravity": raw = translateAntigravity(payload); toolName = "Antigravity"
        case "cursor":      raw = translateCursor(payload);      toolName = "Cursor"
        default: return
        }
        if let raw { apply(raw, tool: toolName, prefix: key) }
    }

    // MARK: engine

    static func apply(_ e: RawEvent, tool: String, prefix: String) {
        let sid = "\(prefix)-\(e.session)"
        if case .end = e.event { SessionStore.remove(sid); return }
        if case .ignore = e.event { return }

        var u = SessionUpdate(previous: SessionStore.read(sid), tool: tool, project: Adapt.project(fromCwd: e.cwd))
        switch e.event {
        case .start:
            u.set(.ready, clearStep: true)
        case .prompt:
            u.status.step = nil
            u.working()
        case .toolStart(let name, let input):
            u.working(detail: Adapt.toolLabel(name, input).map { shorten($0) })
        case .toolEnd:
            u.working()
        case .todos(let todos):
            u.status.step = Adapt.step(fromTodos: todos)
            u.working()
        case .permission(let what):
            let w = (what ?? "").trimmingCharacters(in: .whitespaces)
            u.set(.permission, detail: w.isEmpty ? nil : "\(shorten(w, 24)) · \(u.project)")
        case .question:
            u.set(.question)
        case .idleReminder:
            if u.status.state != RingState.done.rawValue { u.set(.question) }
        case .compacting:
            u.set(.compacting)
        case .stop:
            u.set(.done, detail: "Waiting for you · \(u.project)", clearStep: true)
        case .failure:
            u.set(.error, clearStep: true)
        case .end, .ignore:
            return
        }
        u.status.updated = Date().timeIntervalSince1970
        try? SessionStore.write(sid, u.status)
    }

    // MARK: translators (see docs/INTEGRATIONS.md for each tool's event list)

    static func s(_ p: [String: Any], _ keys: String...) -> String? {
        for k in keys { if let v = p[k] as? String, !v.isEmpty { return v } }
        return nil
    }

    static func permissionTarget(fromMessage m: String?) -> String? {
        guard let m, let r = m.range(of: " to use ") else { return nil }
        return String(m[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    }

    static func notification(kind: String, message: String?) -> AgentEvent {
        let k = kind.lowercased(), m = (message ?? "").lowercased()
        if k.contains("permission") || m.contains("permission") { return .permission(what: permissionTarget(fromMessage: message)) }
        if k.contains("idle") { return .idleReminder }
        if k.contains("completed") || k.contains("auth") || k.contains("quota") || k.contains("plugin") || k.contains("elicitation_complete") || k.contains("elicitation_response") {
            return .ignore
        }
        return .question
    }

    /// Claude Code: ~/.claude/settings.json hooks, snake_case JSON on stdin.
    static func translateClaude(_ p: [String: Any]) -> RawEvent {
        let name = s(p, "hook_event_name") ?? ""
        let tool = s(p, "tool_name") ?? ""
        let input = Adapt.dict(p["tool_input"])
        let ev: AgentEvent
        switch name {
        case "SessionStart": ev = .start
        case "UserPromptSubmit": ev = .prompt
        case "PreToolUse", "PostToolUse":
            if tool == "TodoWrite", let todos = input["todos"] as? [[String: Any]] { ev = .todos(todos) }
            else { ev = name == "PreToolUse" ? .toolStart(name: tool, input: input) : .toolEnd(name: tool, input: input) }
        case "PermissionRequest": ev = .permission(what: tool)
        case "Notification": ev = notification(kind: s(p, "notification_type") ?? "", message: s(p, "message"))
        case "PreCompact": ev = .compacting
        case "Stop": ev = .stop
        case "StopFailure": ev = .failure
        case "SessionEnd": ev = .end
        default: ev = .ignore
        }
        return RawEvent(session: s(p, "session_id") ?? "default", cwd: s(p, "cwd"), event: ev)
    }

    /// OpenAI Codex: ~/.codex/hooks.json (same shape as Claude), snake_case on stdin.
    /// Also accepts the older `notify` payload (kebab-case JSON as the last argument).
    static func translateCodex(_ p: [String: Any]) -> RawEvent {
        if let type = s(p, "type") {   // legacy notify
            return RawEvent(session: s(p, "thread-id") ?? "default", cwd: s(p, "cwd"),
                            event: type == "agent-turn-complete" ? .stop : .ignore)
        }
        let name = s(p, "hook_event_name") ?? ""
        let tool = s(p, "tool_name") ?? ""
        let input = Adapt.dict(p["tool_input"])
        let ev: AgentEvent
        switch name {
        case "SessionStart": ev = .start
        case "UserPromptSubmit": ev = .prompt
        case "PreToolUse": ev = .toolStart(name: tool, input: input)
        case "PostToolUse": ev = .toolEnd(name: tool, input: input)
        case "PermissionRequest": ev = .permission(what: tool)
        case "PreCompact": ev = .compacting
        case "PostCompact": ev = .toolEnd(name: "", input: [:])
        case "Stop": ev = .stop
        case "Interrupt": ev = .stop
        case "SessionEnd": ev = .end
        default: ev = .ignore
        }
        return RawEvent(session: s(p, "session_id") ?? "default", cwd: s(p, "cwd"), event: ev)
    }

    /// GitHub Copilot CLI: ~/.copilot/hooks/*.json, camelCase on stdin.
    static func translateCopilot(_ p: [String: Any]) -> RawEvent {
        let name = (s(p, "hook_event_name", "hookEventName", "event") ?? "").lowercased()
        let tool = s(p, "toolName", "tool_name") ?? ""
        let input = Adapt.dict(p["toolArgs"] ?? p["tool_input"])
        let ev: AgentEvent
        switch name {
        case "sessionstart": ev = .start
        case "userpromptsubmitted": ev = .prompt
        case "pretooluse": ev = .toolStart(name: tool, input: input)
        case "posttooluse": ev = .toolEnd(name: tool, input: input)
        case "permissionrequest": ev = .permission(what: tool)
        case "notification": ev = notification(kind: s(p, "notification_type", "notificationType") ?? "", message: s(p, "message"))
        case "precompact": ev = .compacting
        case "agentstop": ev = .stop
        case "erroroccurred", "posttoolusefailure": ev = name == "erroroccurred" ? .failure : .toolEnd(name: tool, input: input)
        case "sessionend": ev = .end
        default: ev = .ignore
        }
        return RawEvent(session: s(p, "sessionId", "session_id") ?? "default", cwd: s(p, "cwd"), event: ev)
    }

    /// Gemini CLI (before Antigravity): ~/.gemini/settings.json hooks, snake_case on stdin.
    static func translateGemini(_ p: [String: Any]) -> RawEvent {
        let name = s(p, "hook_event_name") ?? ""
        let tool = s(p, "tool_name") ?? ""
        let input = Adapt.dict(p["tool_input"])
        let ev: AgentEvent
        switch name {
        case "SessionStart": ev = .start
        case "BeforeAgent": ev = .prompt
        case "BeforeTool": ev = .toolStart(name: tool, input: input)
        case "AfterTool": ev = .toolEnd(name: tool, input: input)
        case "Notification": ev = notification(kind: s(p, "notification_type") ?? "", message: s(p, "message"))
        case "PreCompress": ev = .compacting
        case "AfterAgent": ev = .stop
        case "SessionEnd": ev = .end
        default: ev = .ignore
        }
        return RawEvent(session: s(p, "session_id") ?? "default", cwd: s(p, "cwd"), event: ev)
    }

    /// Google Antigravity CLI: ~/.gemini/config/hooks.json, camelCase on stdin.
    static func translateAntigravity(_ p: [String: Any]) -> RawEvent {
        let name = s(p, "hookEventName", "hook_event_name") ?? ""
        let call = Adapt.dict(p["toolCall"])
        let tool = s(call, "name") ?? ""
        let input = Adapt.dict(call["args"])
        let ev: AgentEvent
        switch name {
        case "SessionStart": ev = .start
        case "PreInvocation": ev = .prompt
        case "PostToolUse": ev = .toolStart(name: tool, input: input)   // only post is safe to hook; show what just ran
        case "Stop":
            let err = p["error"]
            let failed = (err is String && !(err as! String).isEmpty) || (err is [String: Any])
            ev = failed ? .failure : .stop
        default: ev = .ignore
        }
        let cwd = s(p, "cwd") ?? (p["workspacePaths"] as? [String])?.first
        return RawEvent(session: s(p, "conversationId") ?? "default", cwd: cwd, event: ev)
    }

    /// Cursor / Grok Build agent: ~/.cursor/hooks.json, snake_case on stdin.
    static func translateCursor(_ p: [String: Any]) -> RawEvent {
        let name = s(p, "hook_event_name") ?? ""
        let tool = s(p, "tool_name") ?? ""
        let input = Adapt.dict(p["tool_input"])
        let ev: AgentEvent
        switch name {
        case "sessionStart": ev = .start
        case "postToolUse", "afterShellExecution", "afterFileEdit", "afterMCPExecution":
            ev = .toolStart(name: tool.isEmpty ? (name == "afterShellExecution" ? "Bash" : name == "afterFileEdit" ? "Edit" : "") : tool,
                            input: input.isEmpty ? p : input)
        case "afterAgentThought", "afterAgentResponse": ev = .toolEnd(name: "", input: [:])
        case "postToolUseFailure": ev = .toolEnd(name: tool, input: input)
        case "preCompact": ev = .compacting
        case "stop":
            let status = (s(p, "status") ?? "").lowercased()
            ev = status == "error" ? .failure : .stop
        case "sessionEnd": ev = .end
        default: ev = .ignore
        }
        let cwd = (p["workspace_roots"] as? [String])?.first ?? s(p, "cwd")
        return RawEvent(session: s(p, "conversation_id", "session_id") ?? "default", cwd: cwd, event: ev)
    }
}

/// Helpers shared by the translators.
enum Adapt {
    static func dict(_ v: Any?) -> [String: Any] { v as? [String: Any] ?? [:] }

    static func project(fromCwd cwd: String?) -> String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// Short, human label for a tool call, or nil to fall back to the project name.
    static func toolLabel(_ name: String, _ input: [String: Any]) -> String? {
        let n = name.lowercased()
        let command = (input["command"] as? String) ?? (input["command"] as? [String])?.joined(separator: " ")
        if n == "bash" || n == "shell" || n.contains("shell") || n == "exec" || n.contains("terminal") || n.contains("command") {
            return (input["description"] as? String) ?? (command.map { shorten($0, 40) })
        }
        let path = (input["file_path"] ?? input["path"] ?? input["notebook_path"] ?? input["absolute_path"] ?? input["filePath"]) as? String
        if n == "read" || n.contains("read_file") || n.contains("view") { return path.map { "Reading " + ($0 as NSString).lastPathComponent } }
        if ["edit", "write", "multiedit", "notebookedit", "create"].contains(n) || n.contains("write") || n.contains("replace") || n.contains("edit") || n.contains("patch") {
            return path.map { "Editing " + ($0 as NSString).lastPathComponent } ?? "Editing files"
        }
        if n == "grep" || n == "glob" || n.contains("search") || n.contains("find") { return "Searching" }
        if n.contains("web") || n.contains("fetch") { return "Researching" }
        if n == "agent" || n == "task" || n.contains("subagent") { return "Running a subagent" }
        return nil
    }

    /// Ongoing step info from a todo list, or nil when finished/empty.
    static func step(fromTodos todos: [[String: Any]]) -> StepInfo? {
        let total = todos.count
        let done = todos.filter { ($0["status"] as? String) == "completed" }.count
        guard total > 0, done < total else { return nil }
        let active = todos.first { ($0["status"] as? String) == "in_progress" }
        let label = (active?["activeForm"] as? String) ?? (active?["content"] as? String) ?? ""
        return StepInfo(title: "Step \(min(done + 1, total)) of \(total)", detail: shorten(label))
    }
}

/// Mutable view of a session while the engine applies an event.
struct SessionUpdate {
    var status: SessionStatus
    let project: String

    init(previous: SessionStatus?, tool: String, project: String?) {
        self.project = project ?? previous?.project ?? tool
        status = previous ?? SessionStatus(state: RingState.working.rawValue, title: RingState.working.defaultTitle, detail: self.project)
        status.tool = tool
        status.project = self.project
        if let app = HostApp.current() { status.app = app }
    }

    mutating func set(_ s: RingState, _ title: String? = nil, detail: String? = nil, clearStep: Bool = false) {
        if clearStep { status.step = nil }
        status.state = s.rawValue
        status.title = title ?? s.defaultTitle
        status.detail = detail ?? project
    }

    /// Back to work; keeps showing "Step x of y" while a task list is active.
    mutating func working(detail: String? = nil) {
        if let step = status.step { set(.step, step.title, detail: detail ?? step.detail) }
        else { set(.working, detail: detail) }
    }
}
