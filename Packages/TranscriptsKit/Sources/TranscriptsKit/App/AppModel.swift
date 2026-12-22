import AVFoundation
import Foundation
import GRDB
import Observation
#if os(macOS)
import AppKit
import ServiceManagement
#else
import UIKit
#endif

/// Lets background callbacks reach the model without keeping it alive.
struct WeakModel: @unchecked Sendable {
    weak var model: AppModel?

    init(_ model: AppModel) {
        self.model = model
    }
}

/// The app's state and everything the interface can do. One instance, shared by all windows.
@MainActor
@Observable
public final class AppModel {
    public enum Section: Hashable, Sendable {
        case meetings
        case people

        public var title: String {
            switch self {
            case .meetings: String(localized: "Meetings")
            case .people: String(localized: "Personen")
            }
        }
    }

    public enum Overlay: Equatable, Sendable {
        case palette
        /// Naming the voices still without a name, one after another; those of one meeting first.
        case naming(meetingId: String?)
        /// Joining a meeting with the others it was recorded in parts with.
        case joining(meetingId: String)
    }

    /// Something iPhone and iPad should show. They keep their screens in navigation stacks of their own and push it
    /// there; the Mac shows `section` and `selectedMeetingId` directly and leaves this alone.
    public enum NavigationRequest: Equatable, Sendable {
        case meeting(String)
        case section(Section)
    }

    public enum WindowRequest: Equatable, Sendable {
        case main
        case live
        case settings(SettingsTab)
    }

    public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
        case general, meetings, recognition, summary
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .general: String(localized: "Allgemein")
            case .meetings: String(localized: "Meetings")
            case .recognition: String(localized: "Erkennung", comment: "settings tab: how speech and voices are recognized")
            case .summary: String(localized: "Zusammenfassung")
            }
        }
        public var systemImage: String {
            switch self {
            case .general: "gearshape"
            case .meetings: "record.circle"
            case .recognition: "waveform"
            case .summary: "text.quote"
            }
        }
    }

    public enum ProviderStatus: Equatable, Sendable {
        case notConfigured
        case checking
        case connected
        case failed(String)
    }

    public struct Toast: Identifiable, Equatable, Sendable {
        public var id = UUID()
        public var title: String
        public var message: String
        public var isError: Bool
        public var action: ToastAction?
    }

    /// A button in a toast.
    public enum ToastAction: Equatable, Sendable {
        case nameVoices(meetingId: String)
        case unhide(HiddenCalendarItem)
        /// Records further a meeting whose recording ended by itself.
        case resumeRecording(meetingId: String)

        public var title: String {
            switch self {
            case .nameVoices: String(localized: "Stimmen benennen …", comment: "button: name the voices of a meeting one after another")
            case .unhide: String(localized: "Rückgängig")
            case .resumeRecording: String(localized: "Weiter aufnehmen", comment: "button: record a meeting further, on from where its recording ended")
            }
        }
    }

    // MARK: Infrastructure

    @ObservationIgnored public let database: AppDatabase
    @ObservationIgnored let secrets: SecretStore
    public let settings: AppSettings
    @ObservationIgnored let engine: SpeechEngine
    @ObservationIgnored let calendar = CalendarService()
    @ObservationIgnored let notifications = NotificationService.shared
    public let detector = CallDetector()
    public let player = AudioPlayback()
    /// Sample data, no microphone, no calendar: for screenshots and trying the app out.
    public let isDemo: Bool
    @ObservationIgnored private var observations: [AnyDatabaseCancellable] = []
    @ObservationIgnored private var detailObservation: AnyDatabaseCancellable?
    @ObservationIgnored private var processingQueue: [String] = []
    /// What was done ahead for recordings that wait for their pass. Only in memory: after a quit, the pass does it all.
    @ObservationIgnored var followers: [String: RecordingFollower] = [:]
    @ObservationIgnored private var processingTask: Task<Void, Never>?
    /// The pass over the meeting in `processingMeetingId`.
    @ObservationIgnored private var currentPass: Task<Void, Never>?
    /// Recording files being compressed after a pass, by meeting.
    @ObservationIgnored var finishingAudio: [String: Task<Void, Never>] = [:]
    /// A recording is being started (or resumed): not a second one meanwhile.
    @ObservationIgnored var startingRecording = false
    /// Meetings are being joined (see `joinMeetings`): not again meanwhile.
    public internal(set) var joiningMeetings = false
    /// Meetings that get a new summary after their next pass, even without automatic summaries: joined from
    /// meetings that had one.
    @ObservationIgnored var summarizeAfterPass: Set<String> = []
    @ObservationIgnored var liveSummaryTask: Task<Void, Never>?
    /// Watches the running recording for the meeting being over (see `MeetingEndWatch`).
    @ObservationIgnored var meetingEndTask: Task<Void, Never>?
    @ObservationIgnored var calendarTimerTask: Task<Void, Never>?
    @ObservationIgnored var cloudSync: CloudSync?
    @ObservationIgnored var syncObservation: AnyDatabaseCancellable?
    @ObservationIgnored var syncTasks: [Task<Void, Never>] = []
    @ObservationIgnored var syncEnqueue: Task<Void, Never>?
    /// The zone in iCloud: another one for trying sync out (`-demo.sync <name>`), so tests never meet real meetings.
    @ObservationIgnored var syncZone = "Transcripts"

    // MARK: Data

    public internal(set) var rows: [MeetingRow] = []
    public internal(set) var peopleStats: [PersonStats] = []
    public internal(set) var reviews: [VoiceReview] = []
    public internal(set) var detail: MeetingDetail?
    public internal(set) var upcoming: [UpcomingMeeting] = []
    /// Today's and tomorrow's calendar meetings, also those already over, for the start page.
    public internal(set) var agendaEvents: [UpcomingMeeting] = []
    /// Everyone's voice as the app knows it now, rebuilt after every change (see `refreshVoices`).
    public internal(set) var voiceLibrary = VoiceLibrary()
    @ObservationIgnored var voiceRefresh: Task<Void, Never>?
    @ObservationIgnored var voiceRefreshAgain = false

    // MARK: Navigation

    public var section: Section = .meetings
    public var selectedMeetingId: String? {
        didSet {
            guard selectedMeetingId != oldValue else { return }
            observeDetail()
            if player.meetingId != selectedMeetingId { player.stop() }
        }
    }
    /// The running recording's transcript is up, over everything else in the main window (the Mac; iPhone and iPad
    /// keep it in their navigation).
    public var showsLive = false
    /// Where "Zurück" leads from a meeting that was opened from the people.
    public internal(set) var backSection: Section?
    public var overlay: Overlay?
    /// The person whose page is open. On the Mac it lies over the people, and a meeting opened from it leads back to it;
    /// iPhone and iPad take it as a request and keep the page in their own navigation.
    public var openPersonId: String?
    /// A transcript line to scroll to and highlight, for search results.
    public var focusedSegmentId: Int64?
    public var windowRequest: WindowRequest?
    public var windowRequestCount = 0
    public internal(set) var navigationRequest: NavigationRequest?
    public internal(set) var navigationRequestCount = 0
    public internal(set) var toasts: [Toast] = []

    // MARK: Recording and processing

    public internal(set) var recording: RecordingSession? {
        didSet { if recording == nil { showsLive = false } }
    }
    public internal(set) var processingMeetingId: String?
    /// Meetings finished a moment ago, shown done for a little while (see `showFinished`).
    var justFinished: Set<String> = []
    public internal(set) var liveSummary: LiveSummary?
    public internal(set) var liveSummaryError: String?
    public internal(set) var engineState: SpeechEngineState = .idle

    // MARK: iCloud

    public internal(set) var syncState: SyncState = .off

    // MARK: AI

    public internal(set) var summarizing: Set<String> = []
    public internal(set) var providerModels: [ProviderKind: [LLMModel]] = [:]
    public internal(set) var providerStatus: [ProviderKind: ProviderStatus] = [:]

    // MARK: Permissions

    public internal(set) var microphoneAllowed: Bool?
    public internal(set) var calendarAllowed: Bool?
    public internal(set) var notificationsAllowed: Bool?
    public internal(set) var persistentAlerts = false
    public internal(set) var launchAtLogin = false

    public init(database: AppDatabase, settings: AppSettings, secrets: SecretStore = KeychainStore(), engine: SpeechEngine = .shared, isDemo: Bool = false) {
        self.database = database
        self.settings = settings
        self.secrets = secrets
        self.engine = engine
        self.isDemo = isDemo
        startObserving()
        observeRecordingForRemote()
        if !isDemo {
            notifications.onAction = { [weak self] action in self?.handle(action) }
            notifications.activate()
        }
    }

    /// Everything that may ask the system for something; called once the first window is up.
    public func launch() {
        settings.appIcon.apply()
        #if os(macOS)
        DebugRemote.startIfRequested(model: self)
        #endif
        refreshPermissions()
        refreshVoices()
        startSyncIfWanted()
        if demoRecordingFile != nil { prepareEngine() }
        guard !isDemo else { return }
        if settings.removeGitHubLeftovers() { try? secrets.setSecret(nil, for: "github") }
        recoverInterruptedMeetings()
        applyRetention()
        for provider in ProviderKind.allCases where isConfigured(provider) {
            Task { await checkProvider(provider) }
        }
        if settings.onboardingDone {
            prepareEngine()
            startCalendar()
            configureCallDetection()
            startVoiceMaintenance()
        }
        #if os(macOS)
        launchAtLogin = SMAppService.mainApp.status == .enabled
        #endif
    }

    // MARK: Observation

    private func startObserving() {
        observations.append(ValueObservation.tracking { db in try AppDatabase.fetchMeetingRows(db) }.start(
            in: database.reader, scheduling: .immediate,
            onError: { error in Log.app.error("Meeting list observation failed: \(error.localizedDescription)") },
            onChange: { [weak self] rows in
                MainActor.assumeIsolated {
                    self?.rows = rows
                }
            }
        ))
        observations.append(ValueObservation.tracking { db in
            (try AppDatabase.fetchPeopleStats(db), try AppDatabase.fetchVoiceReviews(db))
        }.start(
            in: database.reader, scheduling: .immediate,
            onError: { error in Log.app.error("People observation failed: \(error.localizedDescription)") },
            onChange: { [weak self] value in
                MainActor.assumeIsolated {
                    Theme.assignTints(to: value.0.map(\.person))
                    self?.peopleStats = value.0
                    self?.reviews = value.1
                }
            }
        ))
    }

    private func observeDetail() {
        detailObservation?.cancel()
        detailObservation = nil
        guard let meetingId = selectedMeetingId else {
            detail = nil
            return
        }
        detailObservation = ValueObservation.tracking { db in try AppDatabase.fetchDetail(db, meetingId: meetingId) }
            .removeDuplicates()
            .start(
                in: database.reader, scheduling: .immediate,
                onError: { error in Log.app.error("Detail observation failed: \(error.localizedDescription)") },
                onChange: { [weak self] detail in
                    MainActor.assumeIsolated {
                        guard let self, self.selectedMeetingId == meetingId else { return }
                        self.detail = detail
                        if detail == nil { self.selectedMeetingId = nil }
                    }
                }
            )
    }

    // MARK: Lookups

    public var people: [Person] { peopleStats.map(\.person) }
    public var me: Person? { people.first(where: \.isMe) }
    public var myName: String { me?.name ?? Self.defaultMyName }

    public static var defaultMyName: String {
        #if os(macOS)
        let full = NSFullUserName().trimmingCharacters(in: .whitespaces)
        #else
        // iOS doesn't tell apps the owner's name; onboarding and Settings ask for it.
        let full = ""
        #endif
        return full.isEmpty ? String(localized: "Ich", comment: "the user's own name when macOS knows none") : full
    }

    public func person(_ id: String?) -> Person? {
        guard let id else { return nil }
        return people.first { $0.id == id }
    }

    public func row(for meetingId: String) -> MeetingRow? {
        rows.first { $0.id == meetingId }
    }

    // MARK: Window and toasts

    public func request(_ window: WindowRequest) {
        windowRequest = window
        windowRequestCount += 1
    }

    /// Shows a message in the app's window for a few seconds, or, with `stays`, until it is closed.
    public func showToast(_ title: String, _ message: String = "", isError: Bool = false, action: ToastAction? = nil, stays: Bool = false) {
        let toast = Toast(title: title, message: message, isError: isError, action: action)
        toasts.append(toast)
        guard !stays else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(isError || action != nil ? 10 : 4))
            self?.dismissToast(toast.id)
        }
    }

    public func perform(_ action: ToastAction) {
        switch action {
        case .nameVoices(let meetingId):
            openMainWindow()
            select(meetingId)
            overlay = .naming(meetingId: meetingId)
        case .unhide(let item):
            unhide(item)
        case .resumeRecording(let meetingId):
            Task { await resumeRecording(meetingId) }
        }
    }

    public func dismissToast(_ id: UUID) {
        toasts.removeAll { $0.id == id }
    }

    public func select(_ meetingId: String?) {
        if meetingId == nil {
            backSection = nil
            openPersonId = nil
        } else if section != .meetings {
            backSection = section
        }
        section = .meetings
        showsLive = false
        selectedMeetingId = meetingId
        requestNavigation(meetingId.map(NavigationRequest.meeting) ?? .section(.meetings))
    }

    /// Shows the people, or the start page.
    public func show(_ section: Section) {
        guard section != .meetings else { return select(nil) }
        backSection = nil
        openPersonId = nil
        showsLive = false
        self.section = section
        requestNavigation(.section(section))
    }

    /// Opens a person's page, from wherever the user is.
    public func open(person personId: String) {
        if !Platform.isMobile, section != .people || showsLive { show(.people) }
        openPersonId = personId
    }

    private func requestNavigation(_ request: NavigationRequest) {
        guard Platform.isMobile else { return }
        navigationRequest = request
        navigationRequestCount += 1
    }

    /// From a meeting back to where it was opened, from a person to the people, and from the people to the start page.
    public func goBack() {
        guard section == .meetings else {
            if openPersonId != nil { openPersonId = nil } else { select(nil) }
            return
        }
        let target = backSection
        backSection = nil
        selectedMeetingId = nil
        if let target { section = target }
    }

    /// Opens the main window and brings the app to the front.
    public func openMainWindow() {
        #if os(macOS)
        showInDock()
        NSApp.activate()
        #endif
        request(.main)
    }

    #if os(macOS)
    /// Puts the app in the Dock, wearing the chosen icon (the Dock forgets it while the app is hidden from it).
    public func showInDock() {
        NSApp.setActivationPolicy(.regular)
        settings.appIcon.apply()
    }
    #endif

    public func setAppIcon(_ look: AppIconLook) {
        settings.appIcon = look
        look.apply()
    }

    // MARK: Speech models

    public var modelsDownloaded: Bool { isDemo || settings.transcriptionModel.isDownloaded }

    public func prepareEngine() {
        guard !isDemo || demoRecordingFile != nil else {
            engineState = .ready
            return
        }
        let model = settings.transcriptionModel
        let engine = engine
        let relay = WeakModel(self)
        Task {
            do {
                try await engine.prepare(model: model) { state in
                    Task { @MainActor in relay.model?.engineState = state }
                }
                relay.model?.engineState = .ready
            } catch {
                relay.model?.engineState = .failed(error.localizedDescription)
            }
        }
    }

    /// Switches the speech model and loads the new one.
    public func changeTranscriptionModel(_ model: TranscriptionModel) {
        guard model != settings.transcriptionModel else { return }
        settings.transcriptionModel = model
        Task {
            await engine.unload()
            prepareEngine()
        }
    }

    // MARK: Permissions

    public func refreshPermissions() {
        guard !isDemo else {
            microphoneAllowed = true
            calendarAllowed = true
            notificationsAllowed = true
            return
        }
        switch MicrophoneCapture.permission {
        case .authorized: microphoneAllowed = true
        case .notDetermined: microphoneAllowed = nil
        default: microphoneAllowed = false
        }
        calendarAllowed = CalendarService.wasAsked ? CalendarService.hasAccess : nil
        Task {
            let status = await notifications.authorizationStatus()
            switch status {
            case .authorized, .provisional, .ephemeral: notificationsAllowed = true
            case .notDetermined: notificationsAllowed = nil
            default: notificationsAllowed = false
            }
            persistentAlerts = await notifications.usesPersistentAlerts()
        }
    }

    public func requestMicrophone() async {
        _ = await MicrophoneCapture.requestPermission()
        refreshPermissions()
    }

    public func requestCalendar() async {
        _ = await calendar.requestAccess()
        refreshPermissions()
        startCalendar()
    }

    public func requestNotifications() async {
        _ = await notifications.requestAuthorization()
        refreshPermissions()
        await rescheduleReminders()
    }

    /// Opens the right pane of System Settings › Privacy & Security (on iPhone and iPad: the app's page in Settings).
    public func openPrivacySettings(_ pane: String) {
        #if os(macOS)
        // A microphone that is allowed and still silent is muted or turned down: the privacy settings can't help with
        // that, the input in the sound settings can.
        if pane == "Privacy_Microphone", MicrophoneCapture.permission == .authorized,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.sound?input") {
            Platform.open(url)
            return
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            Platform.open(url)
        }
        #else
        if let url = URL(string: UIApplication.openSettingsURLString) { Platform.open(url) }
        #endif
    }

    public func openNotificationSettings() {
        #if os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            Platform.open(url)
        }
        #else
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { Platform.open(url) }
        #endif
    }

    #if os(macOS)
    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            showToast(String(localized: "Autostart ließ sich nicht ändern"), error.localizedDescription, isError: true)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
    #endif

    public func finishOnboarding() {
        settings.onboardingDone = true
        prepareEngine()
        startCalendar()
        configureCallDetection()
    }

    // MARK: Processing queue

    /// Meetings waiting for, or in, the full processing pass.
    var queuedMeetings: Set<String> {
        Set(processingQueue + [processingMeetingId].compactMap { $0 })
    }

    public func enqueueProcessing(_ meetingId: String) {
        // A cancelled pass may still be winding down: the meeting goes in line again.
        guard !processingQueue.contains(meetingId), processingMeetingId != meetingId || currentPass?.isCancelled == true else { return }
        processingQueue.append(meetingId)
        guard processingTask == nil else { return }
        processingTask = Task { [weak self] in
            while let self, !self.processingQueue.isEmpty {
                let next = self.processingQueue.removeFirst()
                // Known as the one in process at once, so `cancelProcessing` finds it.
                self.processingMeetingId = next
                let pass = Task { await self.process(next) }
                self.currentPass = pass
                await pass.value
                self.currentPass = nil
            }
            self?.processingTask = nil
        }
    }

    /// Stops processing a meeting, waiting or under way, because it is recorded further: the pass after that
    /// recording counts. A pass under way leaves the meeting as it is (see `MeetingProcessor`).
    func cancelProcessing(_ meetingId: String) {
        processingQueue.removeAll { $0 == meetingId }
        followers[meetingId] = nil
        if processingMeetingId == meetingId { currentPass?.cancel() }
    }

    private func process(_ meetingId: String) async {
        processingMeetingId = meetingId
        defer { processingMeetingId = nil }
        let follower = followers.removeValue(forKey: meetingId)
        guard !Task.isCancelled else { return }
        #if os(iOS)
        // On iPhone and iPad the processing may go on with the screen locked, its progress shown by the system.
        BackgroundProcessing.shared.begin(title: String(localized: "Meeting wird verarbeitet"), subtitle: row(for: meetingId)?.meeting.title ?? "")
        // Stopped for recording further is no failure.
        defer { BackgroundProcessing.shared.end(success: Task.isCancelled || row(for: meetingId)?.meeting.status == .ready) }
        #endif
        let options = MeetingProcessor.Options(
            model: settings.transcriptionModel,
            thresholds: settings.voiceStrictness.thresholds,
            learnVoices: settings.learnVoices,
            defaultMyName: Self.defaultMyName
        )
        let processor = MeetingProcessor(database: database, engine: engine)
        do {
            try await processor.process(meetingId: meetingId, options: options, prepared: await follower?.finish())
        } catch {
            // Recorded further meanwhile.
            if Task.isCancelled || error is CancellationError { return }
            showToast(String(localized: "Meeting konnte nicht verarbeitet werden"), error.localizedDescription, isError: true)
            return
        }
        guard !Task.isCancelled else { return }
        await finishAudio(of: meetingId)
        guard !Task.isCancelled else { return }
        try? database.syncAudioChanged(meetingId)
        refreshVoices()
        promptForVoices(in: meetingId)
        let summaryWanted = summarizeAfterPass.remove(meetingId) != nil
        if settings.autoSummarize || summaryWanted, summaryProviderReady {
            await generateSummary(meetingId)
        }
        guard !Task.isCancelled else { return }
        showFinished(meetingId)
    }

    /// Compresses or removes the recording, as the retention setting says.
    private func finishAudio(of meetingId: String) async {
        let retention = settings.audioRetention
        // Known to `resumeRecording`, which waits for it: the recording files are about to be replaced.
        let task = Task.detached(priority: .utility) { () -> Void in
            if retention == .never {
                AudioArchiver.deleteAudio(meetingId: meetingId)
            } else {
                try? AudioArchiver.compress(meetingId: meetingId)
            }
        }
        finishingAudio[meetingId] = task
        await task.value
        finishingAudio[meetingId] = nil
    }

    /// Meetings the app was in the middle of when it quit: finish them now.
    private func recoverInterruptedMeetings() {
        Task.detached(priority: .utility) { RecordingFollower.removeLeftovers() }
        guard let interrupted = try? database.interruptedMeetings() else { return }
        MeetingJoin.recover(interrupted: Set(interrupted.map(\.id)))
        for meeting in interrupted {
            EarlierAudio.recover(meetingId: meeting.id)
            if AudioArchiver.hasAudio(meetingId: meeting.id) {
                try? database.update(meetingId: meeting.id) { meeting in
                    if meeting.status == .recording {
                        meeting.duration = max(meeting.duration, Channel.allCases.compactMap { AppPaths.existingAudio(for: meeting.id, channel: $0) }.map(SpeechAudio.duration).max() ?? 0)
                    }
                    meeting.status = .processing
                }
                enqueueProcessing(meeting.id)
            } else {
                try? database.update(meetingId: meeting.id) { meeting in
                    meeting.status = .failed
                    meeting.errorMessage = String(localized: "Die Aufnahme wurde unterbrochen, bevor Audio gespeichert war.")
                }
            }
        }
    }

    private func applyRetention() {
        guard settings.audioRetention == .month else { return }
        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        for row in rows where row.meeting.startedAt < cutoff && row.meeting.status == .ready {
            let before = SyncAudio.files(of: row.meeting.id)
            AudioArchiver.deleteAudio(meetingId: row.meeting.id)
            // The copy in iCloud goes too: the setting says how long a recording is kept, wherever it is.
            if SyncAudio.files(of: row.meeting.id) != before { try? database.syncAudioChanged(row.meeting.id) }
        }
    }

    public func reprocess(_ meetingId: String) {
        guard AudioArchiver.hasAudio(meetingId: meetingId) else {
            showToast(String(localized: "Keine Aufnahme mehr vorhanden"), String(localized: "Das Audio dieses Meetings wurde gelöscht."), isError: true)
            return
        }
        try? database.update(meetingId: meetingId) { meeting in
            meeting.status = .processing
            meeting.progress = 0
            meeting.processingStep = String(localized: "Wartet", comment: "processing step: waiting in line to be transcribed")
        }
        enqueueProcessing(meetingId)
    }
}
