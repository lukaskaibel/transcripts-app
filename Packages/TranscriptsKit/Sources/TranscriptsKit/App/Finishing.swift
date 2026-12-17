import Foundation

/// What happens to a meeting between the end of its recording and its finished page, in the steps a reader cares
/// about. The live words are a quick preview, piece by piece; afterwards the app hears the whole recording again, which
/// is when the echo comes out of the sound itself and the voices are told apart across the whole meeting.
public struct Finishing: Equatable, Sendable {
    public enum Stage: Hashable, Sendable {
        /// Taking the call out of the microphone's track, where there is a call.
        case echo
        /// Writing down the whole recording in one go instead of piece by piece, and telling the voices apart.
        case words
        /// Finding out whose voices they are.
        case voices
        case summary
    }

    public var stages: [Stage]
    /// The stage it is in; nil while it waits for the meeting before it.
    public var current: Stage?
    /// How far along it is, or nil where that can't be told: while it waits and while the summary is written.
    public var progress: Double?
    /// All done: the ring full and every step ticked, for a moment before the meeting's page takes its place.
    public var isFinished = false

    /// Waiting for the meeting before it.
    public var isWaiting: Bool { current == nil && !isFinished }

    /// Nil for a meeting with nothing left to do.
    /// - Parameters:
    ///   - isCall: whether the call was recorded beside the microphone, so there is an echo to take out.
    ///   - isRunning: whether the app works on this meeting now, the summary after the pass included.
    ///   - endsWithSummary: whether a summary follows by itself.
    ///   - justFinished: whether all of it ended a moment ago, to be shown done.
    public init?(meeting: Meeting, isCall: Bool, isRunning: Bool, endsWithSummary: Bool, justFinished: Bool = false) {
        stages = (isCall ? [.echo] : []) + [.words, .voices] + (endsWithSummary ? [.summary] : [])
        switch meeting.status {
        case .processing:
            guard isRunning else { return }
            // Where the steps of `MeetingProcessor` begin.
            current = switch meeting.progress {
            case ..<0.12 where isCall: .echo
            case ..<0.8: .words
            default: .voices
            }
            progress = meeting.progress
        case .ready where isRunning && endsWithSummary:
            current = .summary
        case .ready where isRunning || justFinished:
            isFinished = true
            progress = 1
        case .ready, .recording, .failed:
            return nil
        }
    }

    public func isDone(_ stage: Stage) -> Bool {
        if isFinished { return true }
        guard let current, let now = stages.firstIndex(of: current), let index = stages.firstIndex(of: stage) else { return false }
        return index < now
    }
}

extension AppModel {
    /// What is still happening to a meeting whose recording is over.
    func finishing(_ meeting: Meeting) -> Finishing? {
        guard meeting.status == .processing || processingMeetingId == meeting.id || justFinished.contains(meeting.id) else { return nil }
        return Finishing(
            meeting: meeting,
            isCall: AppPaths.existingAudio(for: meeting.id, channel: .system) != nil,
            isRunning: processingMeetingId == meeting.id,
            endsWithSummary: settings.autoSummarize && summaryProviderReady,
            justFinished: justFinished.contains(meeting.id)
        )
    }

    /// How long a finished meeting shows its full ring before the page takes its place: long enough to see it fill.
    static let finishedShown: Duration = .seconds(3)

    /// Shows a meeting done for a moment.
    func showFinished(_ meetingId: String) {
        justFinished.insert(meetingId)
        Task { [weak self] in
            try? await Task.sleep(for: Self.finishedShown)
            self?.justFinished.remove(meetingId)
        }
    }
}
