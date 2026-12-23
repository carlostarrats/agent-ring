import Foundation

/// "Keep Working With Lid Closed": closing a MacBook's lid normally puts it to sleep, which stops
/// local agents. With this on, Agent Ring turns on macOS's "don't sleep" switch (`pmset disablesleep`)
/// while an agent is working, so you can close the lid and walk away.
///
/// The rule is simple: with the lid closed, nobody is there, so the Mac stays awake only while an
/// agent is actually working. Finished, stuck on a question, too hot, or battery low all mean sleep.
/// Sleep pauses everything where it is; nothing is closed or lost.
///
/// This type only decides. The app reads the lid, heat and battery, applies the decision, and owns
/// the switch. Call `check` regularly (every couple of seconds).
public struct LidMode {
    public enum Stop: String {
        case finished = "agents stopped working"
        case hot = "Mac was too hot"
        case battery = "battery was low"
    }

    public struct Decision: Equatable {
        /// Hold macOS's "don't sleep" switch on.
        public var switchOn: Bool
        /// Turn the switch off, then put the Mac to sleep now, for this reason.
        public var sleep: Stop?
        /// The lid just closed: lock the Mac, so opening it asks for the password.
        public var lock: Bool
    }

    /// An agent can go quiet for a moment between steps. Wait this long before calling it finished.
    public static var grace: Double = 60
    /// On battery, below this percentage the Mac sleeps rather than run in a closed bag.
    public static var lowBattery = 15

    /// After a stop, stay off until the lid opens, so a brief wake in the bag can't start it again.
    public private(set) var pausedUntilOpen = false
    private var lastBusy: Double?
    private var wasAway = false
    private var wasOn = false

    public init() {}

    /// The Mac is going to sleep anyway (macOS can force it, for example when the battery is nearly
    /// empty). Stand down, and with the lid closed stay off until it opens.
    public mutating func systemWillSleep(lidClosed: Bool) {
        wasOn = false
        if lidClosed { pausedUntilOpen = true }
    }

    /// - Parameters:
    ///   - lidClosed: the built-in lid is shut.
    ///   - externalDisplay: another display is in use, so a closed lid means you're working docked.
    ///   - hot: macOS reports serious or critical heat.
    ///   - batteryLow: running on battery and below `lowBattery`.
    public mutating func check(now: Double, enabled: Bool, lidClosed: Bool, externalDisplay: Bool,
                               anyBusy: Bool, hot: Bool, batteryLow: Bool) -> Decision {
        let away = lidClosed && !externalDisplay
        let justClosed = away && !wasAway
        wasAway = away
        if !lidClosed { pausedUntilOpen = false }

        if anyBusy { lastBusy = now }
        let working = anyBusy || (lastBusy.map { now - $0 < Self.grace } ?? false)
        let unsafe: Stop? = hot ? .hot : batteryLow ? .battery : nil

        // Only start while the lid is open. If the Mac slept normally and wakes for a moment in a bag
        // (Power Nap), a busy status must not keep it up.
        let on = enabled && !pausedUntilOpen && unsafe == nil && working && (wasOn || !away)
        var sleep: Stop?
        // We were keeping a closed Mac awake and that should end: sleep now rather than sit awake in a bag.
        if wasOn && !on && away && enabled {
            sleep = unsafe ?? .finished
            pausedUntilOpen = true
        }
        wasOn = on
        return Decision(switchOn: on, sleep: sleep, lock: justClosed && enabled)
    }
}
