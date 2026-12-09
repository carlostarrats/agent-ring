import Foundation

/// Where Agent Ring keeps its state. Everything lives under ~/.agent-ring so any tool,
/// script or AI assistant can find it without knowing where the app is installed.
public enum RingPaths {
    public static var root: URL {
        if let custom = ProcessInfo.processInfo.environment["AGENT_RING_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: homeDirectory()).appendingPathComponent(".agent-ring")
    }
    public static var sessions: URL { root.appendingPathComponent("sessions") }
    public static var backups: URL { root.appendingPathComponent("backups") }
    /// When you last saw the ring or the menu. "Done" and "error" from before then are shown gray.
    public static var seen: URL { root.appendingPathComponent("seen") }
}

/// Remembers when you last looked, so a finished session stops asking for attention once you've seen it.
/// Questions and permission requests stay amber until they're answered.
public enum Seen {
    public struct Marks: Codable, Equatable {
        public var all: Double = 0
        public var apps: [String: Double] = [:]
        public init() {}
        /// When the person last saw a session that runs in `app`.
        public func at(_ app: String?) -> Double { max(all, app.flatMap { apps[$0] } ?? 0) }
    }
    public static func load() -> Marks {
        guard let d = try? Data(contentsOf: RingPaths.seen) else { return Marks() }
        if let m = try? JSONDecoder().decode(Marks.self, from: d) { return m }
        var m = Marks()   // older versions stored a bare timestamp
        m.all = Double(String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return m
    }
    static func save(_ m: Marks) {
        try? FileManager.default.createDirectory(at: RingPaths.root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(m).write(to: RingPaths.seen, options: .atomic)
    }
    /// You looked at everything (opened the menu, dismissed the ring).
    public static func mark(_ t: Double = Date().timeIntervalSince1970) {
        var m = load(); m.all = t; save(m)
    }
    /// You switched to this app, so you've seen what finished in it.
    public static func mark(app: String, _ t: Double = Date().timeIntervalSince1970) {
        var m = load(); m.apps[app] = t; save(m)
    }
}

/// Works out which app an agent is running in, from the environment the hook inherits.
public enum HostApp {
    public static func current(_ env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let id = env["__CFBundleIdentifier"], !id.isEmpty { return id }
        switch env["TERM_PROGRAM"] ?? "" {
        case "Apple_Terminal": return "com.apple.Terminal"
        case "iTerm.app": return "com.googlecode.iterm2"
        case "vscode": return "com.microsoft.VSCode"
        case "WarpTerminal": return "dev.warp.Warp-Stable"
        case "ghostty": return "com.mitchellh.ghostty"
        default: return nil
        }
    }
}


/// The states Agent Ring understands. Gray states mean "fine, carry on";
/// amber states mean "come look".
public enum RingState: String, CaseIterable {
    // gray
    case ready, working, step, thinking, compacting, idle
    // amber
    case question, permission, done, error, attention

    public var isAmber: Bool {
        switch self {
        case .question, .permission, .done, .error, .attention: return true
        default: return false
        }
    }
    /// Gray states that mean an agent is actively busy (used for "keep Mac awake").
    /// Finished states: amber until you've seen them, then gray.
    public var isFinished: Bool { self == .done || self == .error }
    public var isBusy: Bool { self == .working || self == .step || self == .thinking || self == .compacting }

    public var defaultTitle: String {
        switch self {
        case .ready: return "Ready"
        case .working: return "Working"
        case .step: return "Working"
        case .thinking: return "Thinking"
        case .compacting: return "Compacting context"
        case .idle: return "No agents working"
        case .question: return "Needs your input"
        case .permission: return "Needs permission"
        case .done: return "Done"
        case .error: return "Stopped with error"
        case .attention: return "Needs attention"
        }
    }
}

public struct StepInfo: Codable, Equatable {
    public var title: String
    public var detail: String
    public init(title: String, detail: String) { self.title = title; self.detail = detail }
}

/// One session's status. This is the file format in ~/.agent-ring/sessions/<id>.json,
/// documented in docs/STATUS-FORMAT.md so anything can write it.
public struct SessionStatus: Codable, Equatable {
    public var state: String
    public var title: String
    public var detail: String?
    public var tool: String?
    public var project: String?
    public var updated: Double
    public var step: StepInfo?
    /// Bundle id of the app the agent runs in (Terminal, the Claude app, VS Code…). When that app
    /// is in front, a finished session doesn't ask for attention: you're already looking at it.
    public var app: String?

    public init(state: String, title: String, detail: String? = nil, tool: String? = nil,
                project: String? = nil, updated: Double = Date().timeIntervalSince1970, step: StepInfo? = nil,
                app: String? = HostApp.current()) {
        self.state = state; self.title = title; self.detail = detail; self.tool = tool
        self.project = project; self.updated = updated; self.step = step; self.app = app
    }

    public var ringState: RingState { RingState(rawValue: state) ?? .working }
}

public enum SessionStore {
    static func url(for id: String) -> URL {
        let safe = id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." ? $0 : "_" }
        return RingPaths.sessions.appendingPathComponent(String(safe) + ".json")
    }

    public static func read(_ id: String) -> SessionStatus? {
        guard let data = try? Data(contentsOf: url(for: id)) else { return nil }
        return try? JSONDecoder().decode(SessionStatus.self, from: data)
    }

    /// Atomic write, so a reader never sees half a file.
    public static func write(_ id: String, _ status: SessionStatus) throws {
        try FileManager.default.createDirectory(at: RingPaths.sessions, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(status).write(to: url(for: id), options: .atomic)
    }

    public static func remove(_ id: String) {
        try? FileManager.default.removeItem(at: url(for: id))
    }

    public static func removeAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: RingPaths.sessions, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "json" { try? FileManager.default.removeItem(at: f) }
    }

    public static func all() -> [SessionStatus] {
        let files = (try? FileManager.default.contentsOfDirectory(at: RingPaths.sessions, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap {
            guard let d = try? Data(contentsOf: $0) else { return nil }
            return try? JSONDecoder().decode(SessionStatus.self, from: d)
        }
    }
}

/// What the ring should show right now, combining every live session.
public struct CombinedStatus: Equatable {
    public var state: RingState
    /// Amber = come look. False for a Done or error you've already seen.
    public var amber: Bool
    public var title: String
    public var detail: String
    public var sessionCount: Int
    public var anyBusy: Bool
    /// An agent asked you something recently (question, permission, attention) and is stuck until
    /// you answer. After `Combiner.waitingKeepsScreenOn` it stops counting, so a question asked at
    /// 2am doesn't keep the screen on all night. The ring stays amber either way.
    public var anyWaiting: Bool = false

    /// Something worth putting text on screen for: an agent is working, or something needs you.
    /// Otherwise the ring is a plain screensaver: just particles, no pill.
    public var hasNews: Bool { anyBusy || amber }
    /// Keep the display on: an agent is working or waiting on you. Otherwise let it sleep normally.
    public var agentsActive: Bool { anyBusy || anyWaiting }

    public var json: String {
        let obj: [String: Any] = ["state": state.rawValue, "main": title, "sub": detail,
                                  "amber": amber, "count": sessionCount, "quiet": !hasNews]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

public enum Combiner {
    /// A busy session that has been silent this long probably crashed.
    public static var staleBusy: Double = 30 * 60
    /// Forget anything older than this.
    public static var staleAny: Double = 12 * 60 * 60
    /// How long a question or permission request keeps the display on before it can sleep.
    public static var waitingKeepsScreenOn: Double = 20 * 60

    public static func current(now: Double = Date().timeIntervalSince1970, seen: Seen.Marks = Seen.load()) -> CombinedStatus {
        var live = SessionStore.all().filter { s in
            let age = now - s.updated
            if age > staleAny { return false }
            if s.ringState.isBusy && age > staleBusy { return false }
            return true
        }
        guard !live.isEmpty else {
            return CombinedStatus(state: .idle, amber: false, title: RingState.idle.defaultTitle, detail: "Agent Ring",
                                  sessionCount: 0, anyBusy: false)
        }
        // amber (needs you) wins; otherwise the most recently updated session
        func amber(_ s: SessionStatus) -> Bool {
            s.ringState.isAmber && !(s.ringState.isFinished && s.updated <= seen.at(s.app))
        }
        live.sort { a, b in
            if amber(a) != amber(b) { return amber(a) }
            return a.updated > b.updated
        }
        let top = live[0]
        let topAmber = amber(top)
        // Sessions that are doing something or need you. Open-but-idle chats don't count.
        let active = live.filter { $0.ringState.isBusy || amber($0) }
        if active.isEmpty {
            return CombinedStatus(state: .idle, amber: false, title: RingState.idle.defaultTitle, detail: "",
                                  sessionCount: live.count, anyBusy: false)
        }
        var detail = top.detail ?? top.project ?? top.tool ?? ""
        if active.count > 1 { detail = [detail, "\(active.count) active"].filter { !$0.isEmpty }.joined(separator: " · ") }
        return CombinedStatus(state: top.ringState, amber: topAmber, title: top.title, detail: detail,
                              sessionCount: live.count, anyBusy: live.contains { $0.ringState.isBusy },
                              anyWaiting: live.contains {
                                  $0.ringState.isAmber && !$0.ringState.isFinished && now - $0.updated < waitingKeepsScreenOn
                              })
    }
}

/// "Sleep When Agents Finish": you turn it on before you walk away (say, at bedtime). Once no agent
/// has been working for `wait` and nobody has touched the Mac for as long, it's time to sleep.
/// An agent stuck on a question counts as finished: nobody will answer it until morning.
/// Waiting the full `wait` covers agents that stop, then wake again for a background task.
/// It's one-shot: it turns itself off when it fires (and the app turns it off when the Mac wakes).
public struct SleepWhenDone {
    public static var wait: Double = 20 * 60
    public private(set) var armed = false
    /// When agents were last seen working (or when it was turned on, if nothing was).
    public private(set) var quietSince: Double?
    public init() {}

    public mutating func set(_ on: Bool) { armed = on; quietSince = nil }

    /// Call regularly. True means "put the Mac to sleep now"; it has turned itself off.
    public mutating func check(now: Double, anyBusy: Bool, userIdle: Double) -> Bool {
        guard armed else { return false }
        if anyBusy { quietSince = nil; return false }
        let since = quietSince ?? now
        quietSince = since
        guard now - since >= Self.wait, userIdle >= Self.wait else { return false }
        set(false)
        return true
    }
}

public func shorten(_ s: String?, _ n: Int = 48) -> String {
    let flat = (s ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return flat.count <= n ? flat : String(flat.prefix(n - 1)) + "…"
}
