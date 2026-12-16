import Foundation

/// The day as the start page needs it: today's calendar meetings and recordings in one list, tomorrow's meetings, and
/// the recordings before today, by week and month.
public struct Agenda: Equatable, Sendable {
    public struct Item: Identifiable, Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// A recording, of a calendar meeting or not.
            case recorded(MeetingRow)
            /// A calendar meeting nobody recorded.
            case planned(UpcomingMeeting)
        }

        public var kind: Kind
        public var start: Date

        public var id: String {
            switch kind {
            case .recorded(let row): "m:\(row.id)"
            case .planned(let meeting): "e:\(meeting.id)"
            }
        }

        public var planned: UpcomingMeeting? {
            if case .planned(let meeting) = kind { return meeting }
            return nil
        }
    }

    /// Today, from the morning on.
    public var today: [Item]
    /// Tomorrow's calendar meetings.
    public var tomorrow: [UpcomingMeeting]
    /// Recordings before today, newest first: yesterday's, this week's, last week's, then month by month.
    public var earlier: [Group]

    /// A stretch of days and what was recorded in it.
    public struct Group: Identifiable, Equatable, Sendable {
        public enum Period: Hashable, Sendable {
            case yesterday
            case thisWeek
            case lastWeek
            /// A month, by its first day.
            case month(Date)
        }

        public var period: Period
        public var rows: [MeetingRow]
        public var id: Period { period }
    }

    /// How soon a meeting must start to stand out on the start page.
    public static let spotlightLead: TimeInterval = 10 * 60

    public init(rows: [MeetingRow], events: [UpcomingMeeting], now: Date = Date(), calendar: Calendar = .current) {
        let startOfToday = calendar.startOfDay(for: now)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let endOfTomorrow = calendar.date(byAdding: .day, value: 2, to: startOfToday) ?? now
        let todayRows = rows.filter { $0.meeting.startedAt >= startOfToday && $0.meeting.startedAt < startOfTomorrow }
        // A series has one event identifier for all its meetings: today's recording stands for today's meeting only.
        let recordedEvents = Set(todayRows.compactMap(\.meeting.calendarEventId))
        let unmatched = todayRows.filter { $0.meeting.calendarEventId == nil }.map(\.meeting.startedAt)
        let todayEvents = events.filter { event in
            event.start >= startOfToday && event.start < startOfTomorrow
                && !recordedEvents.contains(event.eventId)
                // A recording started by hand during the meeting, without the calendar knowing.
                && !unmatched.contains { $0 >= event.start.addingTimeInterval(-10 * 60) && $0 < event.end }
        }
        today = (todayRows.map { Item(kind: .recorded($0), start: $0.meeting.startedAt) }
            + todayEvents.map { Item(kind: .planned($0), start: $0.start) })
            .sorted { $0.start < $1.start }
        tomorrow = events.filter { $0.start >= startOfTomorrow && $0.start < endOfTomorrow }

        var groups: [Group] = []
        for row in rows where row.meeting.startedAt < startOfToday {
            let period = Self.period(of: row.meeting.startedAt, now: now, calendar: calendar)
            if groups.last?.period == period {
                groups[groups.count - 1].rows.append(row)
            } else {
                groups.append(Group(period: period, rows: [row]))
            }
        }
        earlier = groups
    }

    static func period(of date: Date, now: Date, calendar: Calendar) -> Group.Period {
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return .yesterday }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return .thisWeek }
        if let lastWeek = calendar.date(byAdding: .weekOfYear, value: -1, to: now), calendar.isDate(date, equalTo: lastWeek, toGranularity: .weekOfYear) { return .lastWeek }
        return .month(calendar.dateInterval(of: .month, for: date)?.start ?? date)
    }

    /// The calendar meetings to record right now: running without a recording, or about to start.
    public func spotlight(now: Date = Date()) -> [UpcomingMeeting] {
        today.compactMap(\.planned).filter { $0.end > now && $0.start <= now.addingTimeInterval(Self.spotlightLead) }
    }

    /// The calendar meetings later today, the next one first.
    public func later(now: Date = Date()) -> [UpcomingMeeting] {
        today.compactMap(\.planned).filter { $0.start > now.addingTimeInterval(Self.spotlightLead) }
    }

    /// Today's recordings, newest first.
    public var recordedToday: [MeetingRow] {
        today.reversed().compactMap { item in
            if case .recorded(let row) = item.kind { return row }
            return nil
        }
    }
}

extension AppModel {
    public func agenda(now: Date = Date()) -> Agenda {
        Agenda(rows: rows, events: agendaEvents, now: now)
    }
}

extension Agenda.Group {
    /// "Gestern", "Diese Woche", "Letzte Woche", "September", "September 2025".
    public func title(now: Date = Date(), calendar: Calendar = .current) -> String {
        switch period {
        case .yesterday: return String(localized: "Gestern")
        case .thisWeek: return String(localized: "Diese Woche", comment: "start page: heading over the meetings of this week")
        case .lastWeek: return String(localized: "Letzte Woche", comment: "start page: heading over the meetings of last week")
        case .month(let month):
            let style = Date.FormatStyle(locale: AppLocale.current)
            return calendar.isDate(month, equalTo: now, toGranularity: .year)
                ? month.formatted(style.month(.wide))
                : month.formatted(style.month(.wide).year())
        }
    }

    /// When a meeting of the group was: "15:30" yesterday, "Fr, 15:30" this week and last, else "12. Sept.".
    public func time(of row: MeetingRow) -> String {
        let start = row.meeting.startedAt
        switch period {
        case .yesterday: return TimeFormat.time(start)
        case .thisWeek, .lastWeek: return "\(start.formatted(Date.FormatStyle(locale: AppLocale.current).weekday(.abbreviated)).replacingOccurrences(of: ".", with: "")), \(TimeFormat.time(start))"
        case .month: return start.formatted(Date.FormatStyle(locale: AppLocale.current).day().month(.abbreviated))
        }
    }
}
