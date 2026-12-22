import Foundation
import Testing
@testable import TranscriptsKit

/// The start page: the day plan, the meetings before, what is new, and the way back from a meeting.
@MainActor
struct HomeTests {
    let calendar = Calendar.current
    var today: Date { calendar.startOfDay(for: Date()) }

    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(byAdding: DateComponents(day: day, hour: hour, minute: minute), to: today)!
    }

    func event(_ id: String, _ day: Int, _ hour: Int, _ minute: Int = 0, minutes: Double = 30) -> UpcomingMeeting {
        UpcomingMeeting(eventId: id, title: id, start: at(day, hour, minute), end: at(day, hour, minute).addingTimeInterval(minutes * 60),
                        attendees: [Attendee(name: "Anna")], joinURL: nil, app: nil)
    }

    func row(_ id: String, _ start: Date, event: String? = nil, summary: Date? = nil, items: [ActionItem] = []) -> MeetingRow {
        MeetingRow(meeting: Meeting(id: id, title: id, startedAt: start, duration: 1800, status: .ready, calendarEventId: event),
                   hasSummary: summary != nil, summaryCreatedAt: summary, actionItems: items)
    }

    // MARK: Day plan

    @Test func todayMixesRecordingsAndTheCalendarInOrder() {
        let rows = [row("sync", at(0, 10, 2), event: "e-sync"), row("yesterday", at(-1, 15))]
        let events = [event("e-daily", 0, 9, 15), event("e-sync", 0, 10), event("e-plan", 0, 14), event("e-hoffmann", 1, 9, 30)]
        let agenda = Agenda(rows: rows, events: events, now: at(0, 13, 12))

        #expect(agenda.today.map(\.id) == ["e:e-daily@\(Int(at(0, 9, 15).timeIntervalSince1970))", "m:sync", "e:e-plan@\(Int(at(0, 14).timeIntervalSince1970))"])
        #expect(agenda.tomorrow.map(\.eventId) == ["e-hoffmann"])
        #expect(agenda.earlier.flatMap(\.rows).map(\.id) == ["yesterday"])
        #expect(agenda.recordedToday.map(\.id) == ["sync"])
        // Nothing to record right now; the daily is over, the planning still to come.
        #expect(agenda.spotlight(now: at(0, 13, 12)).isEmpty)
        #expect(agenda.later(now: at(0, 13, 12)).map(\.eventId) == ["e-plan"])
    }

    @Test func todaysRecordingOfASeriesLeavesTomorrowsMeetingAlone() {
        let agenda = Agenda(rows: [row("daily", at(0, 9, 16), event: "e-daily")],
                            events: [event("e-daily", 0, 9, 15), event("e-daily", 1, 9, 15)], now: at(0, 12))
        #expect(agenda.today.map(\.id) == ["m:daily"])
        #expect(agenda.tomorrow.count == 1)
    }

    @Test func aRecordingStartedByHandStandsForTheMeetingItFallsInto() {
        let agenda = Agenda(rows: [row("by-hand", at(0, 14, 3))], events: [event("e-plan", 0, 14, minutes: 60), event("e-later", 0, 16)], now: at(0, 15))
        #expect(agenda.today.map(\.id) == ["m:by-hand", "e:e-later@\(Int(at(0, 16).timeIntervalSince1970))"])
    }

    @Test func theMeetingThatRunsOrStartsWithinMinutesStandsOut() {
        let agenda = Agenda(rows: [], events: [event("e-now", 0, 13, minutes: 60), event("e-soon", 0, 13, 30), event("e-later", 0, 16)], now: at(0, 13, 20))
        #expect(agenda.spotlight(now: at(0, 13, 20)).map(\.eventId) == ["e-now", "e-soon"])
        #expect(agenda.later(now: at(0, 13, 20)).map(\.eventId) == ["e-later"])
        // Eleven minutes before, it is still one of the meetings to come.
        #expect(agenda.spotlight(now: at(0, 15, 49)).isEmpty)
        #expect(agenda.spotlight(now: at(0, 15, 50)).map(\.eventId) == ["e-later"])
    }

    @Test func aRecordedMeetingNoLongerStandsOut() {
        let agenda = Agenda(rows: [row("plan", at(0, 14, 1), event: "e-plan")], events: [event("e-plan", 0, 14, minutes: 60)], now: at(0, 14, 20))
        #expect(agenda.spotlight(now: at(0, 14, 20)).isEmpty)
    }

    @Test func earlierMeetingsAreGroupedByWeekAndMonth() {
        // A Thursday, so this week has days before yesterday.
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        func day(_ month: Int, _ day: Int, _ hour: Int = 10) -> Date { calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))! }
        let rows = [row("wed", day(10, 14)), row("tue", day(10, 13)), row("mon", day(10, 12)), row("fri", day(10, 9)), row("oct", day(10, 2)), row("sep", day(9, 28)), row("sep2", day(9, 1))]
        let groups = Agenda(rows: rows, events: [], now: day(10, 15, 12), calendar: calendar).earlier
        #expect(groups.map { $0.rows.map(\.id) } == [["wed"], ["tue", "mon"], ["fri"], ["oct"], ["sep", "sep2"]])
        #expect(groups.prefix(3).map(\.period) == [.yesterday, .thisWeek, .lastWeek])
    }

    // MARK: New summaries

    @Test func newSummariesAreThoseWrittenSinceTheyWereLastSeen() throws {
        let model = try makeModel()
        model.settings.inboxSince = at(-2, 0)
        let rows = [
            row("old", at(-5, 10), summary: at(-5, 11)),
            row("unread", at(0, 10), summary: at(0, 11)),
            row("read", at(-1, 10), summary: at(-1, 11)),
            row("rewritten", at(-1, 14), summary: at(0, 9)),
            row("none", at(0, 8)),
        ]
        model.settings.openedSummaries = ["read": at(-1, 11), "rewritten": at(-1, 15)]
        #expect(rows.filter(model.hasNewSummary).map(\.id) == ["unread", "rewritten"])
    }

    @Test func readingASummaryMarksItAsSeen() throws {
        let model = try makeModel()
        let written = at(0, 11)
        model.markSummaryRead("m1", written: written)
        #expect(model.settings.openedSummaries["m1"] == written)
        // An older version doesn't count as the newest being read.
        model.markSummaryRead("m1", written: at(0, 9))
        #expect(model.settings.openedSummaries["m1"] == written)
    }

    @Test func onlySummariesWrittenSinceTheAppKeepsTrackAreNew() {
        let defaults = UserDefaults(suiteName: "TranscriptsTests-\(UUID().uuidString)")!
        let first = AppSettings(defaults: defaults).inboxSince
        #expect(abs(first.timeIntervalSinceNow) < 5)
        #expect(AppSettings(defaults: defaults).inboxSince == first)
    }

    @Test func meetingRowsCarryTheSummaryAndTheTasks() throws {
        let database = try AppDatabase.inMemory()
        try database.save(Meeting(id: "m1", title: "Weekly", status: .ready))
        let written = Date(timeIntervalSince1970: 1_800_000_000)
        try database.save(summary: MeetingSummary(meetingId: "m1", overview: "Release moves.", decisions: [], openQuestions: [], model: "m", provider: "p", createdAt: written),
                          actionItems: [ActionItem(meetingId: "m1", text: "One"), ActionItem(meetingId: "m1", text: "Two", position: 1)])
        let row = try #require(try database.meetingRows().first)
        #expect(row.summaryCreatedAt == written)
        #expect(row.summaryOverview == "Release moves.")
        #expect(row.actionItems.map(\.text) == ["One", "Two"])
    }

    // MARK: Navigation

    @Test func aMeetingOpenedFromThePeopleLeadsBackThere() throws {
        let model = try makeModel()
        model.show(.people)
        model.select("m1")
        #expect(model.section == .meetings && model.backSection == .people)
        model.goBack()
        #expect(model.section == .people && model.selectedMeetingId == nil && model.backSection == nil)

        // From the list, back is the list.
        model.select(nil)
        model.select("m1")
        #expect(model.backSection == nil)
        model.goBack()
        #expect(model.section == .meetings && model.selectedMeetingId == nil)
    }

    @Test func aMeetingOpenedFromAPersonLeadsBackToThem() throws {
        let model = try makeModel()
        model.open(person: "p1")
        #expect(model.section == .people && model.openPersonId == "p1")
        model.select("m1")
        model.goBack()
        #expect(model.section == .people && model.openPersonId == "p1")
        model.goBack()
        #expect(model.section == .people && model.openPersonId == nil)
        model.goBack()
        #expect(model.section == .meetings)

        // Going somewhere else leaves the person.
        model.open(person: "p1")
        model.show(.people)
        #expect(model.openPersonId == nil)
        model.open(person: "p1")
        model.select(nil)
        #expect(model.openPersonId == nil)
    }

    func makeModel() throws -> AppModel {
        AppModel(database: try AppDatabase.inMemory(), settings: AppSettings(defaults: UserDefaults(suiteName: "TranscriptsTests-\(UUID().uuidString)")!),
                 secrets: MemorySecretStore(), isDemo: true)
    }
}
