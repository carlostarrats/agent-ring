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
    public var isBusy: Bool { self == .working || self == .step || self == .thinking || self == .compacting }

    public var defaultTitle: String {
        switch self {
        case .ready: return "Ready"
        case .working: return "Working"
        case .step: return "Working"
        case .thinking: return "Thinking"
        case .compacting: return "Compacting context"
        case .idle: return "No active session"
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

    public init(state: String, title: String, detail: String? = nil, tool: String? = nil,
                project: String? = nil, updated: Double = Date().timeIntervalSince1970, step: StepInfo? = nil) {
        self.state = state; self.title = title; self.detail = detail; self.tool = tool
        self.project = project; self.updated = updated; self.step = step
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
    public var title: String
    public var detail: String
    public var sessionCount: Int
    public var anyBusy: Bool

    public var json: String {
        let obj: [String: Any] = ["state": state.rawValue, "main": title, "sub": detail,
                                  "amber": state.isAmber, "count": sessionCount]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

public enum Combiner {
    /// A busy session that has been silent this long probably crashed.
    public static var staleBusy: Double = 30 * 60
    /// Forget anything older than this.
    public static var staleAny: Double = 12 * 60 * 60

    public static func current(now: Double = Date().timeIntervalSince1970) -> CombinedStatus {
        var live = SessionStore.all().filter { s in
            let age = now - s.updated
            if age > staleAny { return false }
            if s.ringState.isBusy && age > staleBusy { return false }
            return true
        }
        guard !live.isEmpty else {
            return CombinedStatus(state: .idle, title: RingState.idle.defaultTitle, detail: "Agent Ring",
                                  sessionCount: 0, anyBusy: false)
        }
        // amber (needs you) wins; otherwise the most recently updated session
        live.sort { a, b in
            if a.ringState.isAmber != b.ringState.isAmber { return a.ringState.isAmber }
            return a.updated > b.updated
        }
        let top = live[0]
        var detail = top.detail ?? top.project ?? top.tool ?? ""
        if live.count > 1 { detail = [detail, "\(live.count) sessions"].filter { !$0.isEmpty }.joined(separator: " · ") }
        return CombinedStatus(state: top.ringState, title: top.title, detail: detail,
                              sessionCount: live.count, anyBusy: live.contains { $0.ringState.isBusy })
    }
}

public func shorten(_ s: String?, _ n: Int = 48) -> String {
    let flat = (s ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return flat.count <= n ? flat : String(flat.prefix(n - 1)) + "…"
}
