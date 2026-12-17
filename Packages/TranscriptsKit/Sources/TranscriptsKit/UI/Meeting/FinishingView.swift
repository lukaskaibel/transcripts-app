import SwiftUI

/// In place of the summary and the transcript while a meeting is finished: one large ring, and below it what happens,
/// step by step.
struct FinishingView: View {
    @Environment(AppModel.self) private var model
    let detail: MeetingDetail
    let finishing: Finishing

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                FinishingRing(progress: finishing.progress, isWaiting: finishing.isWaiting, size: 76)
                    .padding(.bottom, 20)
                Text(title)
                    .font(Platform.isMobile ? .title3.weight(.semibold) : .system(size: 17, weight: .semibold))
                if let note {
                    Text(note)
                        .font(Platform.isMobile ? .subheadline : .ui)
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                        .padding(.top, 5)
                }
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(finishing.stages, id: \.self) { stage in row(stage) }
                }
                .padding(.top, 26)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue([finishing.current.map(Self.title), percent].compactMap { $0 }.joined(separator: ", "))
            .accessibilityIdentifier("meeting.processing")
            // Just stopped, by mistake or for a break: it goes on from here.
            if detail.meeting.status == .processing, model.canResume(detail.meeting) {
                Button("Weiter aufnehmen") { Task { await model.resumeRecording(detail.meeting.id) } }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityIdentifier("meeting.resume")
                    .padding(.top, 30)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 34)
        .padding(.bottom, 44)
        .animation(.smooth(duration: 0.4), value: finishing.current)
        .animation(.smooth(duration: 0.4), value: finishing.isFinished)
    }

    private var title: String {
        if finishing.isFinished { return String(localized: "Fertig", comment: "processing step: everything is done") }
        return finishing.isWaiting
            ? String(localized: "Gleich dran", comment: "a meeting waits until the one before it is finished")
            : String(localized: "Wird fertiggestellt", comment: "after a recording: the meeting is being transcribed and summarized")
    }

    private var note: String? {
        if finishing.isFinished { return nil }
        if finishing.isWaiting { return String(localized: "Davor wird noch ein anderes Meeting fertiggestellt.") }
        guard detail.meeting.origin == .recording else { return nil }
        return String(localized: "Die App hört die ganze Aufnahme noch einmal am Stück. Das wird genauer als live.")
    }

    private var percent: String? {
        finishing.progress.map { $0.formatted(.percent.precision(.fractionLength(0)).locale(AppLocale.current)) }
    }

    private func row(_ stage: Finishing.Stage) -> some View {
        let done = finishing.isDone(stage), current = finishing.current == stage
        return HStack(spacing: 11) {
            ZStack {
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: Platform.isMobile ? 13 : 11, weight: .bold))
                        .foregroundStyle(Theme.textSecondary)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                } else {
                    Circle().fill(current ? Theme.text : Theme.barOff).frame(width: current ? 8 : 6, height: current ? 8 : 6)
                }
            }
            .frame(width: 16)
            Text(Self.title(stage))
                .font(Platform.isMobile ? .callout.weight(current ? .medium : .regular) : .system(size: 14, weight: current ? .medium : .regular))
                .foregroundStyle(current ? Theme.text : (done ? Theme.textSecondary : Theme.textTertiary))
        }
    }

    private static func title(_ stage: Finishing.Stage) -> String {
        switch stage {
        case .echo: String(localized: "Echo aus dem Mikrofon entfernen", comment: "step after a recording")
        case .words: String(localized: "Alles genau abschreiben, Stimmen trennen", comment: "step after a recording: transcribe all of it and tell the voices apart")
        case .voices: String(localized: "Bekannte Stimmen wiedererkennen", comment: "step after a recording")
        case .summary: String(localized: "Zusammenfassung schreiben", comment: "step after a recording")
        }
    }
}

/// A ring that turns while something is being finished. The further it is, the more of the ring is drawn.
struct FinishingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Nil where there is no telling how far it is.
    var progress: Double?
    var isWaiting = false
    var size: CGFloat
    @State private var turning = false

    var body: some View {
        let width = max(2.5, size * 0.065)
        ZStack {
            Circle().stroke(Theme.text.opacity(0.09), lineWidth: width)
            if !isWaiting {
                Circle()
                    // Full only when it is done; until then a little gap shows there is more to come.
                    .trim(from: 0, to: progress.map { $0 >= 1 ? 1 : min(max($0, 0.06), 0.97) } ?? 0.28)
                    .stroke(Theme.text, style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .animation(.smooth(duration: 0.9), value: progress)
                    .rotationEffect(.degrees(turning ? 270 : -90))
                    .animation(turning ? .linear(duration: 2.4).repeatForever(autoreverses: false) : nil, value: turning)
            }
            if let progress, !isWaiting, size >= 60 {
                Text(progress.formatted(.percent.precision(.fractionLength(0)).locale(AppLocale.current)))
                    .font(.system(size: size * 0.2, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText(value: progress))
                    .animation(.smooth(duration: 0.4), value: progress)
            }
        }
        .padding(width / 2)
        .frame(width: size, height: size)
        .onAppear { turning = !reduceMotion }
        .accessibilityHidden(true)
    }
}
