#if os(macOS)
import SwiftUI

/// The menu bar icon: a waveform; while recording a small red dot and the running time, as at the left of the
/// recording's bar, or a warning sign while no sound comes in. It is the only thing on screen that says a recording
/// runs, so a problem shows here too.
public struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model

    public init() {}

    public var body: some View {
        if let session = model.recording {
            HStack(spacing: 4) {
                if session.soundProblem != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, Theme.warning)
                } else if session.state == .paused {
                    Image(systemName: "pause.fill").imageScale(.small)
                } else {
                    Image(nsImage: Self.dot).accessibilityLabel("Aufnahme läuft")
                }
                RecordingTime(session: session).monospacedDigit()
            }
        } else {
            Image(systemName: "waveform")
        }
    }

    /// The menu bar shows only images and text, no shapes, so the dot is an image, with a little room before the time.
    private static let dot = NSImage(size: NSSize(width: 10, height: 8), flipped: false) { _ in
        NSColor(Theme.recording).setFill()
        NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 8, height: 8)).fill()
        return true
    }
}

extension RecordingSession {
    /// What is wrong with the sound, if anything, and the pane of the privacy settings that fixes it.
    var soundProblem: (text: String, pane: String)? {
        if let problem = microphoneProblem { return (problem.shortMessage, "Privacy_Microphone") }
        if systemAudioSeemsBlocked { return (String(localized: "Vom Call kommt nichts an"), "Privacy_ScreenCapture") }
        return nil
    }
}

/// What opens from the menu bar: the running recording and nothing else, or without one a button that starts it, over
/// the last meetings and the way into the app, as rows like the system's menus have.
public struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        Group {
            if let session = model.recording {
                MenuBarRecorder(session: session) { dismiss() }
            } else {
                menu
            }
        }
        .padding(5)
        .frame(width: 300)
        .font(.ui)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            start
            separator
            recent
            separator
            MenuRow(title: String(localized: "Alle Meetings öffnen"), shortcut: "⌘O") {
                model.openMainWindow()
                dismiss()
            }
            MenuRow(title: String(localized: "Einstellungen …"), shortcut: "⌘,") {
                NSApp.activate()
                openSettings()
                dismiss()
            }
            MenuRow(title: String(localized: "Transcripts beenden"), shortcut: "⌘Q") { NSApp.terminate(nil) }
        }
    }

    private var separator: some View {
        Rectangle().fill(Theme.text.opacity(0.1)).frame(height: 1).padding(.horizontal, 10).padding(.vertical, 5)
    }

    /// The meeting coming up, or the call that has the microphone, over one big button that starts the recording.
    @ViewBuilder
    private var start: some View {
        let meeting = model.imminentMeeting
        VStack(alignment: .leading, spacing: 10) {
            if let meeting {
                heading(meeting.title, when(meeting))
            } else if let call = model.detector.activeCall {
                heading(String(localized: "\(call.appName) nutzt gerade das Mikrofon"), String(localized: "Kein Termin im Kalender", comment: "menu bar: a call without a calendar meeting"))
            }
            Button {
                Task { await model.startRecording(event: meeting) }
                dismiss()
            } label: {
                HStack(spacing: 7) {
                    Circle().fill(.white).frame(width: 9, height: 9)
                    Text("Aufnahme starten").lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(MenuBarButtonStyle())
            .help("Aufnahme starten (⌘R)")
        }
        .padding(.horizontal, 9)
        .padding(.top, 8)
        .padding(.bottom, model.recentlyStoppedMeeting == nil ? 8 : 4)
        if let meeting = model.recentlyStoppedMeeting {
            MenuRow(title: String(localized: "\(Strings.quote(meeting.title)) weiter aufnehmen", comment: "menu bar: record the meeting that just ended further; the argument is its title in quotes"), symbol: "arrow.clockwise") {
                Task { await model.resumeRecording(meeting.id) }
                dismiss()
            }
        }
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
            Text(subtitle).font(.small).foregroundStyle(Theme.textSecondary).monospacedDigit().lineLimit(1)
        }
    }

    /// "Beginnt in 5 Min. · Zoom".
    private func when(_ meeting: UpcomingMeeting) -> String {
        let relative = TimeFormat.relative(to: meeting.start)
        let when = meeting.start > Date()
            ? String(localized: "Beginnt \(relative)", comment: "a meeting starts; the argument is like “in 5 min.” or “now”")
            : String(localized: "Läuft \(relative)", comment: "a meeting is running; the argument is like “for 3 min.” or “now”")
        return ([when] + [meeting.app].compactMap { $0 }).joined(separator: " · ")
    }

    @ViewBuilder
    private var recent: some View {
        Text("Letzte Meetings")
            .font(.tinySemibold)
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
        let rows = Array(model.rows.filter { $0.meeting.status != .recording }.prefix(3))
        if rows.isEmpty {
            Text("Noch keine Meetings").foregroundStyle(Theme.textSecondary).padding(.horizontal, 9).frame(height: 26)
        }
        ForEach(rows) { row in
            MenuRow(title: row.meeting.title, glyph: row.glyph, detail: TimeFormat.shortDay(row.meeting.startedAt)) {
                model.select(row.id)
                model.openMainWindow()
                dismiss()
            }
        }
    }
}

/// The running recording: its title, which leads to the live transcript, over the same controls as in the app's bar.
/// A problem with the sound takes the title's place, so the menu keeps its size while it is open.
private struct MenuBarRecorder: View {
    @Environment(AppModel.self) private var model
    let session: RecordingSession
    var close: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            Group {
                if let problem = session.soundProblem {
                    warning(problem.text, pane: problem.pane)
                } else {
                    title
                }
            }
            .frame(height: 32)
            RecordingControls(session: session, isOpen: true, open: {}, stopped: close)
                // Three round buttons: the menu is too narrow for the word beside the stop button.
                .environment(\.compactLayout, true)
                .padding(.leading, 1)
                .padding(.trailing, 4)
                .frame(height: 44)
        }
    }

    private var title: some View {
        Button {
            model.request(.live)
            close()
        } label: {
            HStack(spacing: 8) {
                Text(session.title).font(.uiSemibold).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 9)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPressStyle())
        .hoverFill(radius: 8, fill: Theme.text.opacity(0.08))
        .help("Live-Transkript")
        .accessibilityHint(Text("Zeigt das Live-Transkript"))
    }

    private func warning(_ text: String, pane: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Text(text).font(.small).lineLimit(2).minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            Button(String(localized: "Beheben …", comment: "menu bar: opens the system settings that fix the sound (privacy, or the sound input)")) {
                model.openPrivacySettings(pane)
                close()
            }
            .buttonStyle(SecondaryButtonStyle())
            .fixedSize()
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
    }
}

/// The menu's big button, a red capsule, a little darker under the pointer.
private struct MenuBarButtonStyle: ButtonStyle {

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration)
    }

    private struct Styled: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(Capsule().fill(Theme.recordingFill))
                .overlay(Capsule().fill(Theme.text.opacity(hovering ? 0.06 : 0)))
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
        }
    }
}

/// A line of the menu, lit up softly under the pointer.
private struct MenuRow: View {
    var title: String
    var symbol: String? = nil
    var glyph: MeetingGlyph.State? = nil
    var detail: String? = nil
    var shortcut: String? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 16)
                } else if let glyph {
                    MeetingGlyph(state: glyph, size: 12).frame(width: 16)
                }
                Text(title).lineLimit(1)
                Spacer(minLength: 10)
                if let detail {
                    Text(detail).foregroundStyle(Theme.textSecondary)
                }
                if let shortcut {
                    Text(shortcut).foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPressStyle())
        .hoverFill(fill: Theme.text.opacity(0.08))
    }
}
#endif
