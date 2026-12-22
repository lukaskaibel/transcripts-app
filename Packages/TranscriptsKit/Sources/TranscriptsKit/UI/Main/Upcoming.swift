import SwiftUI

/// A calendar meeting that hasn't been recorded: when it is, who is invited, and the buttons to join and record it.
/// The Mac shows it in a popover from the start page, iPhone and iPad in a sheet.
struct UpcomingPopover: View {
    @Environment(AppModel.self) private var model
    var meeting: UpcomingMeeting
    var close: () -> Void

    var body: some View {
        let isOver = meeting.end <= Date()
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Text("\(Text(soon(isOver: isOver)).fontWeight(.semibold).foregroundStyle(Theme.text))  \(times)")
                    .foregroundStyle(Theme.textSecondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                Menu {
                    NotMineItems(meeting: meeting, done: close)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: Platform.isMobile ? 15 : 12, weight: .bold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: Platform.isMobile ? 34 : 26, height: Platform.isMobile ? 34 : 26)
                        .background(Circle().fill(Theme.text.opacity(0.07)))
                        .contentShape(Circle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Nicht mein Meeting")
                .accessibilityLabel(Text("Nicht mein Meeting"))
                .accessibilityIdentifier("upcoming.notMine")
            }
            .font(Platform.isMobile ? .subheadline : .system(size: 13))
            Text(meeting.title)
                .font(Platform.isMobile ? .title2.bold() : .system(size: 20, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 6)
            if !meeting.attendees.isEmpty {
                HStack(spacing: 10) {
                    AvatarStack(kinds: meeting.attendees.map { .person(name: $0.name) }, size: Platform.isMobile ? 32 : 28)
                    Text(Strings.list(meeting.shortNames(3)))
                        .font(Platform.isMobile ? .subheadline : .system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                        .help(meeting.attendees.map(\.name).joined(separator: ", "))
                }
                .padding(.top, 14)
            }
            if !isOver {
                HStack(spacing: 10) {
                    if let url = meeting.joinURL {
                        AnswerButton(title: String(localized: "Beitreten"), id: "upcoming.join") {
                            close()
                            Platform.open(url)
                        }
                    }
                    Button {
                        close()
                        Task { await model.startRecording(event: meeting) }
                    } label: {
                        Text("Aufnehmen").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(RecordingButtonStyle(height: Platform.isMobile ? 50 : 34))
                    .opacity(model.isRecording ? 0.4 : 1)
                    .disabled(model.isRecording)
                }
                .padding(.top, 20)
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 320, alignment: .leading)
        #endif
        .font(.ui)
        .foregroundStyle(Theme.text)
    }

    /// "In 2 Std.", the day of a later meeting, or that it is over.
    private func soon(isOver: Bool) -> String {
        if isOver { return String(localized: "Nicht aufgenommen", comment: "a calendar meeting that is over and was not recorded") }
        let text = Calendar.current.isDateInToday(meeting.start) ? TimeFormat.relative(to: meeting.start) : TimeFormat.dayTitle(meeting.start)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private var times: String {
        ["\(TimeFormat.time(meeting.start))–\(TimeFormat.time(meeting.end))", meeting.app].compactMap { $0 }.joined(separator: ", ")
    }
}

/// "Nicht mein Meeting": hide the series, or everything from its calendar.
struct NotMineItems: View {
    @Environment(AppModel.self) private var model
    var meeting: UpcomingMeeting
    var done: () -> Void = {}

    var body: some View {
        Button(meeting.isRecurring ? String(localized: "Diese Serie ausblenden") : String(localized: "Diesen Termin ausblenden"), systemImage: "eye.slash") {
            done()
            model.hide(.meeting(meeting))
        }
        if let calendar = HiddenCalendarItem.calendar(of: meeting) {
            Button(String(localized: "Alles aus „\(calendar.title)“ ausblenden", comment: "hide every meeting of this calendar"), systemImage: "calendar") {
                done()
                model.hide(calendar)
            }
        }
    }
}
