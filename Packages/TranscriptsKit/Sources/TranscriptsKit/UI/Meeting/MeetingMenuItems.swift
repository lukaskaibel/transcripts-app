import SwiftUI

/// The actions on a meeting, shared by the list's context menu and the page's "…" menu. What the page itself does
/// (naming voices, copying the summary or the transcript) isn't said again here.
struct MeetingMenuItems: View {
    @Environment(AppModel.self) private var model
    var meetingId: String
    /// On the Mac's page the share button beside the menu copies the meeting.
    var offersCopy = true
    var onDelete: () -> Void

    var body: some View {
        let row = model.row(for: meetingId)
        let ready = row?.meeting.status == .ready
        if let row, row.meeting.origin == .recording, row.meeting.status != .recording {
            Button("Weiter aufnehmen", systemImage: "record.circle") {
                Task { await model.resumeRecording(meetingId) }
            }
            .disabled(!model.canResume(row.meeting))
            Button("Zusammenführen …", systemImage: "arrow.triangle.merge") {
                model.overlay = .joining(meetingId: meetingId)
            }
            .disabled(model.joinCandidates(for: meetingId).isEmpty)
        }
        Button("Neu transkribieren", systemImage: "arrow.clockwise") { model.reprocess(meetingId) }
            .disabled(row?.meeting.status == .recording || model.processingMeetingId == meetingId)
        Divider()
        if offersCopy {
            Button(String(localized: "Meeting kopieren", comment: "menu: copy the whole meeting as text"), systemImage: "doc.on.doc") {
                if let detail = try? model.database.detail(of: meetingId) { model.copyMeeting(detail) }
            }
            .disabled(!ready)
        }
        #if os(macOS)
        Button("Aufnahme im Finder zeigen", systemImage: "folder") { model.revealAudio(meetingId) }
        #else
        if ready, let row {
            ShareLink(item: MeetingExport(meetingId: meetingId, title: row.meeting.title, model: model),
                      preview: SharePreview(row.meeting.title)) {
                Label(String(localized: "Teilen …", comment: "menu: share the meeting as a file"), systemImage: "square.and.arrow.up")
            }
        }
        #endif
        Divider()
        Button("Löschen …", systemImage: "trash", role: .destructive, action: onDelete)
            .disabled(row?.meeting.status == .recording)
    }
}

extension AppModel {
    /// The whole meeting as text, summary and transcript.
    func copyMeeting(_ detail: MeetingDetail) {
        copyToClipboard(markdown(for: detail), toast: String(localized: "Meeting kopiert", comment: "toast: the whole meeting was copied as Markdown"))
    }
}

#if os(iOS)
import UniformTypeIdentifiers

/// A meeting as Markdown for the share sheet, written when it is shared rather than when a menu is built.
struct MeetingExport: Transferable {
    let meetingId: String
    let title: String
    let model: AppModel

    @MainActor
    private func markdown() -> String? {
        (try? model.database.detail(of: meetingId)).map { model.markdown(for: $0) }
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: UTType(filenameExtension: "md") ?? .plainText) { export in
            guard let text = await export.markdown() else { throw CocoaError(.fileReadNoSuchFile) }
            let name = export.title.replacingOccurrences(of: "/", with: "-")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name.isEmpty ? "Meeting" : name).appendingPathExtension("md")
            try text.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
        DataRepresentation(exportedContentType: .utf8PlainText) { export in
            Data((await export.markdown() ?? "").utf8)
        }
    }
}
#endif
