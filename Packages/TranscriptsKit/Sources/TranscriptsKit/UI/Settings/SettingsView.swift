import SwiftUI

// The settings: four pages, each with short groups and at most one sentence under a group. What a switch does in detail
// is said on the Mac when the pointer rests on it.

#if os(macOS)
public struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: AppModel.SettingsTab = .general

    public init() {}

    public var body: some View {
        TabView(selection: $tab) {
            ForEach(AppModel.SettingsTab.allCases) { tab in
                SettingsPage(tab: tab)
                    .tabItem { Label(tab.title, systemImage: tab.systemImage) }
                    .tag(tab)
            }
        }
        .frame(width: 560)
        .tint(Theme.accent)
        .onAppear(perform: followRequest)
        .onChange(of: model.windowRequestCount) { followRequest() }
    }

    private func followRequest() {
        if case .settings(let requested) = model.windowRequest { tab = requested }
    }
}
#endif

/// One page of the settings, on every device.
struct SettingsPage: View {
    var tab: AppModel.SettingsTab

    var body: some View {
        switch tab {
        case .general: GeneralSettings()
        case .meetings: MeetingSettings()
        case .recognition: RecognitionSettings()
        case .summary: SummarySettings()
        }
    }
}

extension View {
    /// A settings page: on the Mac a form as tall as its content in the settings window, on iPhone and iPad a
    /// grouped list that scrolls.
    func settingsForm() -> some View {
        #if os(macOS)
        formStyle(.grouped)
            .toggleStyle(InkSwitch())
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
        #else
        // Each button in a row is a button of its own, not the whole row.
        formStyle(.grouped)
            .toggleStyle(InkSwitch())
            .buttonStyle(.borderless)
        #endif
    }
}

/// The system's switch in ink; at night in grey, where its white knob would vanish on ink's light tone.
struct InkSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) { configuration.label }
            .toggleStyle(.switch)
            .tint(Theme.switchOn)
    }
}

// MARK: - General

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var name = ""
    @State private var language = AppLanguage.chosen()
    @State private var showsIcon = false

    /// The choice the app started with and the language it shows since; another choice shows from the next start on.
    private static let start = (choice: AppLanguage.chosen(), shown: AppLanguage.current)

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                LabeledContent("Dein Name") {
                    TextField("", text: $name, prompt: Text("Name"))
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 220)
                        .onSubmit(saveName)
                }
                Picker("Sprache", selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.nativeName).tag($0) }
                }
                .onChange(of: language) { AppLanguage.choose(language) }
                if needsRestart {
                    #if os(macOS)
                    LabeledContent(busy ? "Nach der Aufnahme möglich." : "Gilt nach einem Neustart.") {
                        Button("Jetzt neu starten", action: relaunch).disabled(busy)
                    }
                    #else
                    Text("Gilt nach einem Neustart.").foregroundStyle(.secondary)
                    #endif
                }
                Picker("Erscheinungsbild", selection: $settings.appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                #if os(macOS)
                LabeledContent("App-Icon") {
                    HStack(spacing: 10) {
                        icon
                        Button("Ändern …") { showsIcon = true }
                    }
                }
                #else
                NavigationLink {
                    AppIconSettings()
                        .navigationTitle("App-Icon")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    LabeledContent("App-Icon") { icon }
                }
                .accessibilityIdentifier("settings.icon")
                #endif
            }
            #if os(macOS)
            Section {
                Toggle("Beim Anmelden starten", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                Toggle("Ohne offenes Fenster nur in der Menüleiste", isOn: $settings.hideDockIcon)
            }
            #endif
            ICloudSection()
        }
        .settingsForm()
        #if os(macOS)
        .sheet(isPresented: $showsIcon) {
            VStack(spacing: 0) {
                AppIconSettings()
                Button("Fertig") { showsIcon = false }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .padding(.bottom, 18)
            }
            .frame(width: 540)
            .tint(Theme.accent)
        }
        #endif
        .onAppear {
            name = model.me?.name ?? AppModel.defaultMyName
            model.refreshPermissions()
        }
        .onDisappear(perform: saveName)
    }

    @ViewBuilder
    private var icon: some View {
        if let image = AppIconRenderer.shared.picture(model.settings.appIcon, dark: colorScheme == .dark) {
            Image(platformImage: image).resizable().interpolation(.high)
                .frame(width: 30, height: 30)
                .padding(-2)
                .accessibilityHidden(true)
        }
    }

    private func saveName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var me = try? model.database.mePerson(defaultName: trimmed), me.name != trimmed else { return }
        me.name = trimmed
        try? model.database.save(me)
    }

    private var needsRestart: Bool {
        language != Self.start.choice && Self.effective(language) != Self.start.shown
    }

    /// A restart would end the recording or the processing of a meeting.
    private var busy: Bool {
        model.recording != nil || model.processingMeetingId != nil
    }

    /// The language the interface shows with `choice` after a start, like `AppLanguage.current`.
    private static func effective(_ choice: AppLanguage) -> AppLanguage {
        let available = Bundle.main.localizations.filter { $0 != "Base" }
        guard available.count > 1 else { return .german }
        guard choice == .system else { return choice }
        let system = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String] ?? Locale.preferredLanguages
        return Bundle.preferredLocalizations(from: available, forPreferences: system).first.flatMap { AppLanguage(code: $0) } ?? .english
    }

    #if os(macOS)
    /// Opens the app again as a new instance, then quits this one.
    private func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            guard error == nil else { return }
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
    #endif
}

// MARK: - Meetings

/// How meetings are recorded, which ones the calendar brings, and how long the recordings stay.
struct MeetingSettings: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @State private var devices: [AudioInputDevice] = []
    #endif
    @State private var storage: Int64 = 0

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                PermissionRow(title: "Mikrofonzugriff", allowed: model.microphoneAllowed, request: { Task { await model.requestMicrophone() } }, pane: "Privacy_Microphone")
                #if os(macOS)
                Picker("Mikrofon", selection: $settings.microphoneUID) {
                    Text(AudioSystem.defaultInputName.map { String(localized: "Systemstandard (\($0))", comment: "microphone: the system's default input, with its name") } ?? String(localized: "Systemstandard")).tag(String?.none)
                    ForEach(devices) { device in
                        Text(device.name).tag(Optional(device.uid))
                    }
                }
                Toggle("Ton des Calls aufnehmen", isOn: $settings.captureSystemAudio)
                    .help("Nimmt alles auf, was der Mac abspielt, getrennt von deinem Mikrofon. So weiß die App sicher, was du gesagt hast und was die anderen. Läuft der Call über die Lautsprecher, landet er auch im Mikrofon; diese doppelten Zeilen lässt die App weg.")
                Toggle("Live-Transkript zeigen", isOn: $settings.openLiveWindow)
                #endif
                Toggle("Aufnahme beenden, wenn das Meeting vorbei ist", isOn: $settings.autoStopRecordings)
                    #if os(macOS)
                    .help("Sobald die Call-App weder Mikrofon noch Lautsprecher benutzt, ist der Call vorbei, auch wenn er länger ging als im Kalender. Ohne Call endet die Aufnahme, wenn 10 Minuten niemand etwas sagt. Sie endet dort, wo das Meeting aufgehört hat: Was du danach sagst, kommt nicht hinein.")
                    #endif
            } header: {
                Text("Aufnahme")
            } footer: {
                #if os(macOS)
                Text("Vorbei ist es, wenn der Call aufgelegt ist oder 10 Minuten niemand spricht.", comment: "settings, under the switch that ends a recording when the meeting is over")
                #else
                Text("Vorbei ist es, wenn 10 Minuten niemand spricht.", comment: "settings, under the switch that ends a recording when the meeting is over")
                #endif
            }

            Section {
                PermissionRow(title: "Kalenderzugriff", allowed: model.calendarAllowed, request: { Task { await model.requestCalendar() } }, pane: "Privacy_Calendars")
                PermissionRow(title: "Mitteilungen", allowed: model.notificationsAllowed, request: { Task { await model.requestNotifications() } }, pane: nil)
                Picker("Erinnerung", selection: reminder) {
                    Text(String(localized: "Aus", comment: "reminder before a meeting: off")).tag(Double?.none)
                    Text("Zum Beginn").tag(Optional(0.0))
                    Text("1 Minute vorher").tag(Optional(60.0))
                    Text("2 Minuten vorher").tag(Optional(120.0))
                    Text("5 Minuten vorher").tag(Optional(300.0))
                }
                if model.notificationsAllowed == true, !model.persistentAlerts, settings.calendarReminders {
                    LabeledContent("Erinnerung stehen lassen, bis du klickst") {
                        Button("Öffnen") { model.openNotificationSettings() }
                    }
                    .help("Stell den Stil auf „Dauerhaft“, damit eine Erinnerung stehen bleibt, bis du „Aufnehmen“ klickst.")
                }
                #if os(macOS)
                Toggle("Calls ohne Kalendereintrag erkennen", isOn: $settings.detectCalls)
                    .onChange(of: settings.detectCalls) { model.configureCallDetection() }
                    .help("Meldet sich, wenn Zoom, Teams, Webex, Meet im Browser & Co. das Mikrofon benutzen.")
                #endif
                Toggle("Nur Meetings, bei denen du dabei bist", isOn: $settings.onlyMyMeetings)
                    .onChange(of: settings.onlyMyMeetings) { model.refreshCalendar() }
                    .help("Termine mit Gästen, zu denen du weder eingeladen bist noch selbst eingeladen hast, erscheinen nicht, etwa aus dem geteilten Kalender eines Teams.")
            } header: {
                Text("Kalender")
            } footer: {
                Text("Andere Termine blendest du in ihrem Menü „…“ aus.", comment: "settings: how to hide calendar meetings one doesn't take part in")
            }

            if !settings.hiddenMeetings.isEmpty {
                Section("Ausgeblendet") {
                    ForEach(settings.hiddenMeetings.reversed()) { item in
                        HiddenMeetingRow(item: item)
                    }
                }
            }

            Section {
                Picker("Aufnahmen", selection: $settings.audioRetention) {
                    ForEach(AudioRetention.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("Belegt") {
                    HStack {
                        Text(TimeFormat.fileSize(storage)).foregroundStyle(.secondary)
                        #if os(macOS)
                        Button("Im Finder zeigen") {
                            try? FileManager.default.createDirectory(at: AppPaths.recordings, withIntermediateDirectories: true)
                            NSWorkspace.shared.activateFileViewerSelecting([AppPaths.recordings])
                        }
                        #endif
                    }
                }
            } header: {
                Text("Speicher")
            } footer: {
                Text("Transkripte und Zusammenfassungen bleiben immer erhalten.")
            }
        }
        .settingsForm()
        .onAppear {
            #if os(macOS)
            devices = AudioSystem.inputDevices()
            #endif
            model.refreshPermissions()
            Task.detached {
                let size = AppPaths.sizeOfRecordings()
                await MainActor.run { storage = size }
            }
        }
    }

    /// When to remind before a meeting; nil for never.
    private var reminder: Binding<Double?> {
        Binding {
            model.settings.calendarReminders ? model.settings.reminderLead : nil
        } set: { lead in
            model.settings.calendarReminders = lead != nil
            if let lead { model.settings.reminderLead = lead }
            model.refreshCalendar()
        }
    }
}

/// A meeting series or calendar the user hid, with the way back.
private struct HiddenMeetingRow: View {
    @Environment(AppModel.self) private var model
    let item: HiddenCalendarItem

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.kind == .calendar ? "calendar" : (item.isRecurring ? "repeat" : "calendar.badge.minus"))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1)
                Text(kind).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Einblenden") { model.unhide(item) }
        }
    }

    private var kind: String {
        switch item.kind {
        case .calendar:
            String(localized: "Ganzer Kalender", comment: "a hidden calendar: all of its meetings")
        case .event:
            [item.isRecurring ? String(localized: "Serie", comment: "a hidden recurring calendar meeting") : String(localized: "Einzelner Termin", comment: "a hidden calendar meeting that doesn't repeat"),
             item.calendarTitle].compactMap { $0 }.joined(separator: " · ")
        }
    }
}

/// A permission the app still needs; once given it isn't mentioned again.
struct PermissionRow: View {
    @Environment(AppModel.self) private var model
    var title: LocalizedStringKey
    var allowed: Bool?
    var request: () -> Void
    var pane: String?

    var body: some View {
        if allowed != true {
            LabeledContent(title) {
                if allowed == false {
                    Button("In den Systemeinstellungen erlauben") {
                        if let pane { model.openPrivacySettings(pane) } else { model.openNotificationSettings() }
                    }
                } else {
                    Button("Erlauben", action: request)
                }
            }
        }
    }
}

// MARK: - Recognition

/// What turns speech into text, and how the app recognizes voices.
struct RecognitionSettings: View {
    @Environment(AppModel.self) private var model
    @State private var confirmReset = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                ForEach(TranscriptionModel.allCases) { option in
                    let chosen = option == settings.transcriptionModel
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.title)
                            Text(option.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if option.isDownloaded, !chosen {
                            Button("Löschen") { try? option.deleteFiles() }
                        }
                        Image(systemName: "checkmark")
                            .fontWeight(.semibold)
                            .foregroundStyle(Theme.accent)
                            .opacity(chosen ? 1 : 0)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.changeTranscriptionModel(option) }
                    .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
                }
                if model.engineState != .ready {
                    LabeledContent("Modelle") { modelState }
                }
            } header: {
                Text("Spracherkennung")
            } footer: {
                Text("Läuft ganz auf diesem \(Platform.deviceName), ohne Internet.", comment: "settings, under the speech models: Mac, iPhone or iPad")
            }
            Section {
                Picker(selection: $settings.voiceStrictness) {
                    ForEach(VoiceStrictness.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text("Automatisch zuordnen")
                    Text(settings.voiceStrictness.detail)
                }
                Toggle("Sicher erkannte Stimmen dazulernen", isOn: $settings.learnVoices)
                    .help("Eindeutig erkannte Stimmen verfeinern, was die App über eine Person weiß, damit sie sich mit der Zeit verändern darf. Sie zählen nur, wo sie zu einer bestätigten Stimme passen. Bestätigte Zuordnungen lernt die App immer.")
                Button("Alle Stimmen vergessen …", role: .destructive) { confirmReset = true }
                    .disabled(model.peopleStats.allSatisfy { $0.voiceSamples == 0 })
            } header: {
                Text("Stimmen")
            }
        }
        .settingsForm()
        .confirmationDialog("Alle Stimmen vergessen?", isPresented: $confirmReset) {
            Button("Vergessen", role: .destructive) {
                for stats in model.peopleStats { model.forgetVoice(of: stats.person) }
            }
        } message: {
            Text("Die Personen und ihre Zuordnungen bleiben, aber die App erkennt niemanden mehr an der Stimme, bis sie neu gelernt hat.")
        }
    }

    @ViewBuilder
    private var modelState: some View {
        switch model.engineState {
        case .ready:
            EmptyView()
        case .preparing(let step, let fraction):
            HStack {
                ProgressView(value: fraction).frame(width: 120)
                Text("\(step) · \(fraction.formatted(.percent.precision(.fractionLength(0)).locale(AppLocale.current)))").font(.caption).foregroundStyle(.secondary)
            }
        case .failed(let message):
            HStack {
                Text(message).font(.caption).foregroundStyle(Theme.warning).lineLimit(2)
                Button("Erneut laden") { model.prepareEngine() }
            }
        case .idle:
            Button(model.modelsDownloaded ? String(localized: "Laden", comment: "button: load the downloaded speech models") : String(localized: "Herunterladen")) { model.prepareEngine() }
        }
    }
}

// MARK: - Summary

/// Who writes the summaries, in which language, and the keys.
struct SummarySettings: View {
    @Environment(AppModel.self) private var model
    @State private var editing: ProviderKind?
    @State private var draftKey = ""
    @State private var ollamaURL = ""
    @State private var saving = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Automatisch zusammenfassen", isOn: $settings.autoSummarize)
                Picker("Anbieter", selection: $settings.summaryProvider) {
                    Text(String(localized: "Keiner", comment: "summary provider: none")).tag(ProviderKind?.none)
                    ForEach(ProviderKind.allCases.filter { model.isConfigured($0) || settings.summaryProvider == $0 }) { kind in
                        Text(kind.title).tag(Optional(kind))
                    }
                }
                if let kind = settings.summaryProvider {
                    Picker("Modell", selection: Binding(get: { model.model(for: kind) ?? "" }, set: { model.choose(model: $0, for: kind) })) {
                        ForEach(model.providerModels[kind] ?? []) { option in
                            Text(option.name).tag(option.id)
                        }
                        if model.providerModels[kind] == nil, let current = model.model(for: kind) {
                            Text(current).tag(current)
                        }
                    }
                }
                Picker("Sprache", selection: $settings.summaryLanguage) {
                    ForEach(SummaryLanguage.allCases) { Text($0.title).tag($0) }
                }
            }

            Section {
                ForEach([ProviderKind.anthropic, .openAI, .google]) { kind in
                    providerRow(kind)
                }
                #if os(macOS)
                ollamaRow
                #endif
            } header: {
                Text("Anbieter")
            } footer: {
                #if os(macOS)
                Text("An den Anbieter geht nur der Text des Transkripts, mit Ollama verlässt nichts deinen Mac.")
                #else
                Text("An den Anbieter geht nur der Text des Transkripts.")
                #endif
            }
        }
        .settingsForm()
        .onAppear { ollamaURL = model.settings.ollamaURL }
    }

    @ViewBuilder
    private func providerRow(_ kind: ProviderKind) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title)
                    status(kind)
                }
                Spacer()
                if editing != kind {
                    if model.isConfigured(kind) {
                        Button("Ändern") { startEditing(kind) }
                        Button("Entfernen", role: .destructive) { model.removeKey(for: kind) }
                    } else {
                        Button("Key hinzufügen") { startEditing(kind) }
                    }
                }
            }
            if editing == kind {
                HStack {
                    SecureField(kind.keyPlaceholder, text: $draftKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .onSubmit { save(kind) }
                    Button("Abbrechen") { editing = nil }
                    Button(saving ? "Prüfe …" : "Prüfen und speichern") { save(kind) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(draftKey.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                }
                if let url = kind.keyHelpURL {
                    Link("Wo bekomme ich einen Key?", destination: url).font(.caption)
                }
            }
        }
    }

    @ViewBuilder
    private func status(_ kind: ProviderKind) -> some View {
        switch model.providerStatus[kind] ?? (model.isConfigured(kind) ? .checking : .notConfigured) {
        case .notConfigured:
            Text("Nicht verbunden").font(.caption).foregroundStyle(.secondary)
        case .checking:
            Text("Wird geprüft …").font(.caption).foregroundStyle(.secondary)
        case .connected:
            Text(kind == .ollama ? "Verbunden · \(Self.models(model.providerModels[kind]?.count ?? 0))" : "Verbunden · \(masked(kind))")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(Theme.warning).lineLimit(2)
        }
    }

    private var ollamaRow: some View {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ollama")
                    status(.ollama)
                }
                Spacer()
                TextField("", text: $ollamaURL, prompt: Text("http://localhost:11434"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 190)
                    .onSubmit { Task { await model.connectOllama(url: ollamaURL) } }
                Button("Verbinden") { Task { await model.connectOllama(url: ollamaURL) } }
            }
            .help("Lokale Modelle, ganz ohne Internet. Lange Meetings werden in Teilen zusammengefasst.")
    }

    static func models(_ count: Int) -> String {
        String(localized: "\(count) Modelle", comment: "plural: language models found in Ollama")
    }

    private func masked(_ kind: ProviderKind) -> String {
        guard let key = model.apiKey(for: kind), key.count > 8 else { return "" }
        return "\(key.prefix(6))…\(key.suffix(4))"
    }

    private func startEditing(_ kind: ProviderKind) {
        draftKey = ""
        editing = kind
    }

    private func save(_ kind: ProviderKind) {
        saving = true
        Task {
            if await model.saveKey(draftKey, for: kind) { editing = nil }
            saving = false
        }
    }
}
