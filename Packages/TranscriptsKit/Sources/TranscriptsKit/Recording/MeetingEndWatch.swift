import Foundation

/// Why a recording ended by itself.
public enum AutoStopReason: Equatable, Sendable {
    /// The call is over: its app neither uses the microphone nor plays sound any more.
    case callEnded(appName: String)
    /// Nobody said a word for a long time.
    case silence

    /// What the notification and the app's message say about it.
    public var message: String {
        switch self {
        case .callEnded(let app): String(localized: "Der Call in \(app) ist vorbei. Was danach gesagt wurde, ist nicht in der Aufnahme.", comment: "notification: the recording ended by itself; the call app")
        case .silence: String(localized: "Seit 10 Minuten hat niemand mehr etwas gesagt. Die Stille am Ende ist nicht in der Aufnahme.", comment: "notification: the recording ended by itself")
        }
    }

    /// The headline over `message`.
    public static func title(meeting: String) -> String {
        String(localized: "Aufnahme beendet: \(meeting)", comment: "notification title: the recording ended by itself; the meeting's title")
    }
}

/// Watches a running recording for the meeting being over, and says where in the recording it ended.
///
/// A call is on while its app uses the microphone or plays sound. Both count: a browser lets go of the microphone
/// while the user is muted in Meet, but goes on playing the others; after hanging up it does neither, and macOS knows
/// that to the second. So once the apps that held the microphone in this recording have done neither for
/// `callEndDelay`, the call is over, and the recording ends where they stopped: what is said in the room afterwards
/// stays out of it. A calendar can't tell this; meetings run over.
///
/// Only a call that has really begun can end: one whose app played sound for `callBegun`. Before joining, Meet's
/// waiting room turns the microphone on and off (for its level meter, for muting) without playing anything.
///
/// Without a call (a meeting in a room, or a call app the app doesn't know), the meeting counts as over after
/// `silenceLimit` without a word from anyone, and the recording ends where the last words were.
public struct MeetingEndWatch: Sendable {
    /// A process as Core Audio reports it, the way the watch needs it.
    public struct Process: Equatable, Sendable {
        public var pid: Int32
        public var bundleID: String
        public var isRunningInput: Bool
        public var isRunningOutput: Bool

        public init(pid: Int32, bundleID: String, isRunningInput: Bool, isRunningOutput: Bool) {
            self.pid = pid
            self.bundleID = bundleID
            self.isRunningInput = isRunningInput
            self.isRunningOutput = isRunningOutput
        }
    }

    /// Where the recording should end, in its own time (seconds from the meeting's start), and why.
    public struct Ending: Equatable, Sendable {
        public var time: TimeInterval
        public var reason: AutoStopReason
    }

    /// How long the call app may be quiet before the call counts as over: longer than a browser's short pauses when
    /// the microphone or the sound switches over, short enough that little else gets recorded meanwhile (and that is
    /// cut off again).
    static let callEndDelay: TimeInterval = 30
    static let callBegun: TimeInterval = 60
    static let silenceLimit: TimeInterval = 10 * 60
    /// Kept after the last sign of the meeting, so its last word isn't clipped.
    static let callMargin: TimeInterval = 1
    static let silenceMargin: TimeInterval = 3

    /// The call apps that held the microphone during this recording.
    private var callApps: Set<String> = []
    /// The one of them that was on last.
    private(set) var appName: String?
    /// When the call was last on, and the recording's time then.
    private var lastCall: (date: Date, time: TimeInterval)?
    /// How long the call apps played sound so far, and when that was last looked at.
    private var soundPlayed: TimeInterval = 0
    private var lastUpdate: Date?
    /// Where this recording began in the meeting: 0, or the length of the part before when it records further.
    private let startTime: TimeInterval

    public init(startTime: TimeInterval = 0) {
        self.startTime = startTime
    }

    /// Takes in what is going on now. `time` is the recording's time now, `lastSpeech` where the last words heard
    /// ended (the recording's time; nil before anyone spoke). Returns where the meeting ended, once it has.
    public mutating func update(processes: [Process], ownPid: Int32, now: Date, time: TimeInterval, lastSpeech: TimeInterval?) -> Ending? {
        let step = lastUpdate.map { min(max(now.timeIntervalSince($0), 0), 5) } ?? 0
        lastUpdate = now
        // An app's processes count together: a browser may play the call in another process than the one that
        // holds the microphone.
        let calls = processes.filter { $0.pid != ownPid }.compactMap { process in
            CallDetector.callApp(for: process.bundleID).map { (app: $0, process: process) }
        }
        for call in calls where call.process.isRunningInput { callApps.insert(call.app) }
        let active = calls.filter { callApps.contains($0.app) && ($0.process.isRunningInput || $0.process.isRunningOutput) }
        if let current = active.first {
            appName = current.app
            lastCall = (now, time)
            if active.contains(where: \.process.isRunningOutput) { soundPlayed += step }
        } else if let appName, let lastCall, soundPlayed >= Self.callBegun, now.timeIntervalSince(lastCall.date) >= Self.callEndDelay {
            return Ending(time: min(time, lastCall.time + Self.callMargin), reason: .callEnded(appName: appName))
        }
        // A call that hasn't ended yet still falls silent now and then; ten minutes without a word anywhere, though,
        // is no meeting any more, call or not.
        let spoken = max(lastSpeech ?? startTime, startTime)
        if time - spoken >= Self.silenceLimit {
            return Ending(time: spoken + Self.silenceMargin, reason: .silence)
        }
        return nil
    }
}
