import SwiftUI

/// What the live page shows: the words as they are spoken, or what was said so far.
enum LiveTab: Hashable {
    case words
    case soFar
}

struct LiveTabPicker: View {
    @Binding var tab: LiveTab

    var body: some View {
        Picker("Ansicht", selection: $tab) {
            Text("Mitlesen", comment: "live page: the words as they are spoken").tag(LiveTab.words)
            Text("Bisher", comment: "live page: the summary of what was said so far").tag(LiveTab.soFar)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier("live.tab")
        .debugFrame("live.tab")
    }
}

/// The running recording over everything else, as Music shows the lyrics of the song that plays: the words, large, the
/// newest at the bottom, or the summary so far. The Mac slides it over the window, iPhone and iPad show it as a sheet;
/// the buttons to close it and to switch are in the toolbar, those for the recording in the bar at the bottom.
struct LivePage: View {
    @Environment(AppModel.self) private var model
    let session: RecordingSession
    @Binding var tab: LiveTab
    /// Room at the bottom for the recording's bar, which floats over the page.
    var bottomRoom: CGFloat = 96

    var body: some View {
        ZStack {
            switch tab {
            case .words:
                LyricsView(session: session, bottomRoom: bottomRoom)
                    .transition(.opacity)
            case .soFar:
                LiveSoFarView(session: session, bottomRoom: bottomRoom)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: tab)
        .overlay(alignment: .top) { warning }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.text)
    }

    /// No sound from the microphone or the call, and the way to the setting that fixes it.
    @ViewBuilder
    private var warning: some View {
        if let problem = session.microphoneProblem {
            warning(problem.message, settings: "Privacy_Microphone")
        } else if session.systemAudioSeemsBlocked {
            warning(String(localized: "Vom Call kommt nichts an. Erlaube Transcripts unter Datenschutz & Sicherheit → Aufnahme von Bildschirm & Systemaudio."), settings: "Privacy_ScreenCapture")
        }
    }

    private func warning(_ text: String, settings pane: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Text(text).font(.small).foregroundStyle(Theme.textBody).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Einstellungen öffnen") { model.openPrivacySettings(pane) }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 620)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

// MARK: - Lyrics

/// The words as they are spoken, like a song's lyrics: the line being said in ink, the ones before it fading. New words
/// fade in one after another at the pace they were spoken, and the lines glide up to make room. Nobody's name: who is
/// talking is settled after the meeting. Only your own lines say so, where the call comes in on its own.
struct LyricsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    let session: RecordingSession
    var bottomRoom: CGFloat
    /// Whether the newest words stay in view. Scrolling up to read stops it; scrolling back to the end, or the
    /// button that shows meanwhile, starts it again.
    @State private var following = true
    @State private var position = ScrollPosition(edge: .bottom)
    /// How much of each line has been shown, kept apart from the rows, which come and go as they scroll.
    @State private var shown = ShownWords()

    private enum Entry: Identifiable {
        case line(LiveLine, saysYou: Bool)
        case marker(LiveMarker)

        var id: String {
            switch self {
            case .line(let line, _): line.flow
            case .marker(let marker): "marker-\(marker.id)"
            }
        }

        var time: Double {
            switch self {
            case .line(let line, _): line.start
            case .marker(let marker): marker.time
            }
        }
    }

    /// Lines and markers in the order they happened; what is being said stays last.
    private var entries: [Entry] {
        let finals = (session.lines.map { Entry.line($0, saysYou: false) } + session.markers.map(Entry.marker)).sorted { $0.time < $1.time }
        var result = finals + session.partials.values.sorted { $0.start < $1.start }.map { Entry.line($0, saysYou: false) }
        // "Du" over the first of your lines in a row.
        var wasYou = false
        for index in result.indices {
            guard case .line(let line, _) = result[index] else { continue }
            let isYou = session.capturesSystemAudio && line.speakerKey == MeetingSpeaker.meKey
            if isYou, !wasYou { result[index] = .line(line, saysYou: true) }
            wasYou = isYou
        }
        return result
    }

    var body: some View {
        let entries = entries
        // The lines in ink: what is being said, or the last thing said.
        let spoken = max(1, session.partials.count)
        GeometryReader { geometry in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: compact ? 18 : 24) {
                    if session.lines.isEmpty && session.partials.isEmpty { waiting }
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        let age = max(0, entries.count - spoken - index)
                        switch entry {
                        case .line(let line, let saysYou):
                            LyricsLine(line: line, saysYou: saysYou, font: font, shown: shown)
                                .opacity(opacity(age: age))
                                .animation(.easeInOut(duration: 0.7), value: age)
                        case .marker(let marker):
                            Label(marker.text.isEmpty ? String(localized: "Markiert", comment: "heading: the markers set during the recording") : marker.text, systemImage: "bookmark.fill")
                                .font(Platform.isMobile ? .subheadline.weight(.semibold) : .system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.textSecondary)
                                .opacity(min(1, opacity(age: age) + 0.35))
                        }
                    }
                }
                .padding(.horizontal, compact ? 22 : 40)
                // The first words start in the middle of the page and grow down; from then on the lines glide up.
                .padding(.top, geometry.size.height * 0.3)
                .padding(.bottom, bottomRoom + geometry.size.height * (compact ? 0.04 : 0.08))
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition($position)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollIndicators(following ? .hidden : .automatic)
            .onScrollPhaseChange { _, phase, context in
                // Only the user's own scrolling decides; new words making the transcript longer don't.
                if phase == .interacting {
                    following = false
                } else if phase == .idle {
                    following = context.geometry.visibleRect.maxY >= context.geometry.contentSize.height - 60
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { old, new in
                guard following, new != old else { return }
                withAnimation(.smooth(duration: 0.75)) { position.scrollTo(edge: .bottom) }
            }
            .mask {
                VStack(spacing: 0) {
                    // Gone before they reach the buttons in the toolbar.
                    Color.clear.frame(height: 44)
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: compact ? 70 : 100)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: bottomRoom * 0.8)
                }
                .ignoresSafeArea()
            }
            .overlay(alignment: .bottomTrailing) { latest }
            .animation(.easeOut(duration: 0.2), value: following)
        }
    }

    private var font: Font {
        if Platform.isMobile { return compact ? .title.bold() : .largeTitle.bold() }
        return .system(size: compact ? 25 : 34, weight: .bold)
    }

    /// Lines fade the longer ago they were said; someone scrolling back wants to read, so then none does.
    private func opacity(age: Int) -> Double {
        guard following else { return age == 0 ? 1 : 0.72 }
        switch age {
        case 0: return 1
        case 1: return 0.5
        case 2: return 0.4
        default: return 0.3
        }
    }

    @ViewBuilder
    private var latest: some View {
        if !following {
            Button {
                following = true
                withAnimation(.smooth(duration: 0.6)) { position.scrollTo(edge: .bottom) }
            } label: {
                Image(systemName: "arrow.down").fontWeight(.semibold)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.extraLarge)
            .accessibilityLabel(Text("Zum Neuesten", comment: "button: scroll the live transcript to the newest words"))
            .help(Text("Zum Neuesten", comment: "button: scroll the live transcript to the newest words"))
            .accessibilityIdentifier("live.latest")
            .padding(.trailing, compact ? 18 : 28)
            .padding(.bottom, bottomRoom + 6)
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.engineState == .ready ? "Warte auf Sprache …" : "Die Spracherkennung wird geladen …")
                .font(font)
                .foregroundStyle(Theme.textTertiary.opacity(0.7))
            if case .preparing(let step, let fraction) = model.engineState {
                Text("\(step) · \(fraction.formatted(.percent.precision(.fractionLength(0)).locale(AppLocale.current)))").font(.small).foregroundStyle(Theme.textTertiary)
            }
            Text("Das Live-Transkript ist ein Entwurf. Nach dem Meeting wird alles noch einmal genauer transkribiert.")
                .font(Platform.isMobile ? .subheadline : .system(size: 13.5))
                .foregroundStyle(Theme.textTertiary)
        }
    }
}

/// How many characters of each line are on screen. A class the view doesn't watch: it only answers what a row starts
/// from when it appears (again).
@MainActor
final class ShownWords {
    private var counts: [String: Int] = [:]
    /// The lines that were there before the page opened are simply there.
    private let opened = Date()

    func start(of line: LiveLine) -> Int {
        if let count = counts[line.flow] { return count }
        return line.wasShown || Date().timeIntervalSince(opened) < 0.5 ? line.text.count : 0
    }

    func record(_ line: LiveLine) { counts[line.flow] = line.text.count }
}

/// One line of the lyrics. Its text is laid out whole at once, so nothing moves while its words fade in.
private struct LyricsLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let line: LiveLine
    let saysYou: Bool
    let font: Font
    let shown: ShownWords
    /// Up to which character the words are visible.
    @State private var visible: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if saysYou {
                Text(Strings.me)
                    .font(Platform.isMobile ? .subheadline.weight(.semibold) : .system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(line.text)
                .font(font)
                .tracking(Platform.isMobile ? 0 : -0.3)
                .lineSpacing(2)
                .foregroundStyle(Theme.text)
                .textRenderer(FadingWords(visible: visible))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            // Words that were there before are there at once; the fade is only for the new ones.
            let start = shown.start(of: line)
            visible = start > 0 ? Double(start) + FadingWords.edge : 0
            reveal()
        }
        .onChange(of: line.text) { reveal() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(saysYou ? "\(Strings.me): \(line.text)" : line.text)
    }

    /// Lets the new words fade in, one after another. They arrive a handful at a time (the speech recognition hands
    /// over a second and a half at once); spread over about that time they flow as they were spoken.
    private func reveal() {
        shown.record(line)
        let end = Double(line.text.count) + FadingWords.edge
        guard !reduceMotion, end > visible else {
            visible = end
            return
        }
        let new = end - visible
        let duration = line.isPartial ? min(max(new * 0.045, 0.45), 1.7) : min(max(new * 0.03, 0.35), 1)
        withAnimation(.linear(duration: duration)) { visible = end }
    }
}

/// Draws a text up to a character, the last few fading, rising and sharpening into place.
struct FadingWords: TextRenderer, Animatable {
    /// How many characters the fade is long.
    static let edge: Double = 14
    var visible: Double

    var animatableData: Double {
        get { visible }
        set { visible = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var index = 0.0
        for line in layout {
            for run in line {
                let length = Double(run.count)
                // Whole runs in one go: a long transcript is mostly lines that are done.
                if index + length + Self.edge <= visible {
                    context.draw(run)
                    index += length
                    continue
                }
                for glyph in run {
                    let progress = min(max((visible - index) / Self.edge, 0), 1)
                    index += 1
                    guard progress > 0 else { continue }
                    if progress >= 1 {
                        context.draw(glyph)
                    } else {
                        var copy = context
                        copy.opacity = progress
                        copy.translateBy(x: 0, y: (1 - progress) * 5)
                        copy.addFilter(.blur(radius: (1 - progress) * 3))
                        copy.draw(glyph)
                    }
                }
            }
        }
    }
}

// MARK: - So far

/// What was said so far: the live summary's points, the tasks and what is open, and your own notes.
struct LiveSoFarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    let session: RecordingSession
    var bottomRoom: CGFloat
    @State private var note = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                EditableText(text: session.title, font: .pageTitle) { session.rename($0) }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, -8)
                summary
                notes
            }
            .padding(.horizontal, compact ? 22 : 40)
            .padding(.top, compact ? 20 : 34)
            .padding(.bottom, bottomRoom + 24)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
            .animation(.smooth(duration: 0.4), value: model.liveSummary)
        }
    }

    @ViewBuilder
    private var summary: some View {
        if !model.summaryProviderReady {
            hint(String(localized: "Für eine laufende Zusammenfassung brauchst du ein KI-Modell. Richte es in den Einstellungen unter KI ein.")) {
                Button("Einrichten …") { model.request(.settings(.ai)) }
            }
        } else if !model.settings.liveSummary {
            hint(String(localized: "Das Modell kann das Gespräch alle anderthalb Minuten zusammenfassen.", comment: "live page: what the live summary does, over the button that turns it on")) {
                Button("Mitlaufen lassen", systemImage: "sparkle") { model.setLiveSummary(true) }
            }
        } else if let summary = model.liveSummary {
            VStack(alignment: .leading, spacing: 30) {
                part(nil, summary.points)
                part(String(localized: "Aufgaben bis jetzt", comment: "live page: heading over the tasks heard so far"), summary.actionItems)
                part(String(localized: "Noch offen", comment: "live page: heading over the questions still open"), summary.openQuestions)
                HStack(spacing: 14) {
                    Text("Stand: \(TimeFormat.time(summary.updatedAt))", comment: "live page: when the live summary was written; the argument is a time")
                    Button("Ausschalten") { model.setLiveSummary(false) }
                        .buttonStyle(.plain)
                        .underline()
                }
                .font(.small)
                .foregroundStyle(Theme.textTertiary)
            }
            .transition(.opacity)
        } else if let error = model.liveSummaryError {
            Text(error).font(.ui).foregroundStyle(Theme.warning)
        } else {
            hint(String(localized: "Erscheint, sobald genug gesagt wurde.")) { EmptyView() }
        }
    }

    private func hint<Actions: View>(_ text: String, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text).font(.reading).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            actions()
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
        }
    }

    @ViewBuilder
    private func part(_ title: String?, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if let title { Text(title).font(.pageHeading).accessibilityAddTraits(.isHeader) }
                BulletList(items: items)
            }
        }
    }

    /// What you wrote down and marked, and the field for more: a note keeps the moment it was written at.
    private var notes: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Deine Notizen", comment: "live page: heading over the user's own notes and markers").font(.pageHeading).accessibilityAddTraits(.isHeader)
            ForEach(session.markers) { marker in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(TimeFormat.clock(marker.time)).font(.small).monospacedDigit().foregroundStyle(Theme.textTertiary)
                    Text(marker.text.isEmpty ? String(localized: "Markierung", comment: "a marker set at a moment of the recording, without a note") : marker.text)
                        .font(.reading)
                        .foregroundStyle(Theme.textBody)
                    Spacer(minLength: 0)
                    IconButton(systemName: "xmark", label: "Markierung entfernen", size: 20) { session.removeMarker(marker.id) }
                }
            }
            TextField("Notiz oder Markierung …", text: $note)
                .textFieldStyle(.plain)
                .font(.reading)
                .submitLabel(.done)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.suggestion))
                .onSubmit {
                    session.addMarker(note)
                    note = ""
                }
                .accessibilityIdentifier("live.note")
        }
    }
}

// MARK: - The bar

/// The recording in the bar at the bottom, where Music has the song that plays: its time, title and sound, pause and
/// stop. Open, over the live page, it makes room for a marker and for the word "Beenden". The glass around it is the
/// container's: the Mac's bar, the iPhone's bar above the tabs.
struct RecordingControls: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactLayout) private var compact
    let session: RecordingSession
    /// Over the live page.
    var isOpen = false
    /// A bar that leaves no room but for the time and the stop button.
    var isTight = false
    /// What a click beside the buttons does.
    var open: () -> Void
    @State private var marked = 0

    var body: some View {
        HStack(spacing: 8) {
            status
                .contentShape(Rectangle())
                .onTapGesture { if !isOpen { open() } }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(session.state == .paused ? Text("Pausiert", comment: "the recording is paused") : Text("Aufnahme läuft"))
                .accessibilityValue("\(TimeFormat.clock(session.elapsed)), \(session.title)")
                .accessibilityHint(isOpen ? Text(verbatim: "") : Text("Zeigt das Live-Transkript"))
                .accessibilityAddTraits(isOpen ? [] : .isButton)
                .accessibilityAction { if !isOpen { open() } }
                .accessibilityIdentifier(isOpen ? "live.time" : "live.open")
                .debugFrame("live.open")
            if !isTight {
                button(session.state == .paused ? "play.fill" : "pause.fill", label: session.state == .paused ? Text("Fortsetzen") : Text("Pausieren")) { model.togglePause() }
                    .help(session.state == .paused ? "Fortsetzen (⇧⌘P)" : "Pausieren (⇧⌘P)")
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityIdentifier("live.pause")
            }
            if isOpen {
                button("bookmark", label: Text("Markieren", comment: "button: mark this moment of the recording")) {
                    if session.addMarker("") != nil { marked += 1 }
                }
                .symbolEffect(.bounce, value: marked)
                .help("Markierung setzen (⇧⌘M)")
                .accessibilityIdentifier("live.mark")
                .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
            stop
        }
        .sensoryFeedback(.success, trigger: marked)
    }

    private var status: some View {
        HStack(spacing: 10) {
            Group {
                if session.state == .paused {
                    Image(systemName: "pause.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.textSecondary)
                } else {
                    RecordingDot(size: 9)
                }
            }
            .frame(width: 14)
            RecordingTime(session: session)
                .font(Platform.isMobile ? .body.weight(.semibold) : .system(size: 14, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(session.state == .paused ? Theme.textSecondary : Theme.text)
                .fixedSize()
            if !isOpen, !isTight {
                Text(session.title)
                    .font(Platform.isMobile ? .subheadline : .system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .layoutPriority(-1)
                    .transition(.opacity)
            }
            if !isTight {
                Spacer(minLength: 4)
                LevelWaveform(level: { session.waveformLevel() }, height: 24, barWidth: 2.5, running: session.state != .paused)
                    .frame(maxWidth: isOpen ? .infinity : (compact ? 60 : 100))
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func button(_ symbol: String, label: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Platform.isMobile ? 16 : 14, weight: .semibold))
                .foregroundStyle(Theme.text)
                .frame(width: Platform.isMobile ? 26 : 20, height: Platform.isMobile ? 26 : 20)
        }
        .buttonStyle(.borderless)
        .frame(width: 36, height: 36)
        .contentShape(Circle())
        .accessibilityLabel(label)
    }

    private var stop: some View {
        Button {
            Task { await model.stopRecording() }
        } label: {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(.white).frame(width: 11, height: 11)
                if isOpen, !compact {
                    Text("Beenden", comment: "button: end the recording").fixedSize()
                }
            }
        }
        .buttonStyle(RecordingButtonStyle(height: 36, isRound: !isOpen || compact))
        .help("Aufnahme beenden (⌘R)")
        .accessibilityLabel("Aufnahme beenden")
        .accessibilityIdentifier(isOpen ? "live.stop" : "record.stop")
        .debugFrame("record.stop")
    }
}

/// The same bar while nothing is recorded, where meetings come from: one big button that starts a recording, with the
/// meeting it would record, and a small one that takes a recording made elsewhere.
struct StartRecordingControl: View {
    @Environment(AppModel.self) private var model
    var isTight = false
    /// Says which meeting it would record. Off where the page says so.
    var namesMeeting = true
    var importFiles: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            record
            if !isTight {
                Button(action: importFiles) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: Platform.isMobile ? 17 : 14, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: Platform.isMobile ? 48 : 44)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainPressStyle())
                .help("Audiodatei importieren …")
                .accessibilityLabel("Audiodatei importieren …")
                .accessibilityIdentifier("import")
                .debugFrame("import")
                .padding(.trailing, 4)
            }
        }
    }

    private var record: some View {
        Button {
            Task { await model.startRecording() }
        } label: {
            HStack(spacing: 12) {
                Circle()
                    .fill(Theme.recordingFill)
                    .frame(width: 22, height: 22)
                    .padding(3)
                    .overlay(Circle().strokeBorder(Theme.textTertiary.opacity(0.5), lineWidth: 1.5))
                VStack(alignment: .leading, spacing: 0) {
                    Text("Aufnehmen").font(Platform.isMobile ? .callout.weight(.semibold) : .system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
                    if !isTight, namesMeeting, let next = model.imminentMeeting {
                        Text(next.title).font(Platform.isMobile ? .footnote : .system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPressStyle())
        .help("Aufnahme starten (⌘R)")
        .accessibilityLabel(Text("Aufnahme starten"))
        .accessibilityValue(model.imminentMeeting?.title ?? "")
        .accessibilityIdentifier("record")
        .debugFrame("record")
    }
}
