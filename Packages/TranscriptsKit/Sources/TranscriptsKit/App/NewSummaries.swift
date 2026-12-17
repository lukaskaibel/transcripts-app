import Foundation

extension AppModel {
    /// Whether the meeting has a summary the user hasn't opened yet. Those written before the app kept track
    /// (`inboxSince`) are known already.
    public func hasNewSummary(_ row: MeetingRow) -> Bool {
        guard row.meeting.status == .ready, let written = row.summaryCreatedAt, written >= settings.inboxSince else { return false }
        return written > (settings.openedSummaries[row.id] ?? .distantPast)
    }

    /// The user has seen the meeting's summary that was written at `written`.
    public func markSummaryRead(_ meetingId: String, written: Date) {
        guard (settings.openedSummaries[meetingId] ?? .distantPast) < written else { return }
        settings.openedSummaries[meetingId] = written
    }
}
