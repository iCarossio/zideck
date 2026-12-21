import HanziKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    private struct Notice: Identifiable {
        let title: String
        let message: String
        var id: String { title }
    }

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme
    @State private var couldNotLoad = false
    @State private var retry = 0
    @State private var counts: (reviews: Int, flags: Int)?
    @State private var countsFailed = false
    @State private var countsRetry = 0
    @State private var busy = false
    @State private var showingImporter = false
    @State private var pendingImport: URL?
    @State private var showingConfirmation = false
    @State private var export: ProgressExport?
    @State private var notice: Notice?
    @State private var openExamples: Set<String> = []

    var body: some View {
        NavigationStack {
            Group {
                if let settings = environment.settings {
                    form(settings)
                } else if couldNotLoad {
                    ContentUnavailableView {
                        Label("Couldn’t load Settings", systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("Try Again") { retry += 1 }
                            .frame(minHeight: Theme.Size.touchTarget)
                    }
                } else {
                    ProgressView("Loading Settings…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
            .foregroundStyle(Theme.primaryText)
            .navigationTitle("Settings")
        }
        .task(id: retry) {
            do {
                try await environment.loadSettings()
            } catch {
                couldNotLoad = true
            }
        }
        .task(id: [environment.progressRevision, countsRetry]) {
            do {
                counts = try await environment.progress.backupCounts()
                countsFailed = false
            } catch {
                countsFailed = true
            }
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                pendingImport = url
                showingConfirmation = true
            case .failure:
                notice = Notice(title: "Couldn’t open the file", message: "Choose a Zideck progress backup in JSON format.")
            }
        }
        .alert("Replace progress?", isPresented: $showingConfirmation, presenting: pendingImport) { url in
            Button("Cancel", role: .cancel) { pendingImport = nil }
            Button("Replace progress", role: .destructive) {
                pendingImport = nil
                restore(url)
            }
        } message: { _ in
            Text("This backup will replace your study progress, reviews, flags and settings.")
        }
        .alert(item: $notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("OK")))
        }
        .sheet(item: $export) { export in
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.lg) {
                    Text("Export progress")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Save a JSON backup of your study progress and settings.")
                        .foregroundStyle(Theme.secondaryText)
                    ShareLink(item: export.file, preview: SharePreview(export.file.lastPathComponent)) {
                        Label("Share backup", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accentFill)
                    .foregroundStyle(Theme.onAccent)
                    Button("Done") { self.export = nil }
                        .frame(minHeight: Theme.Size.touchTarget)
                }
                .padding(Theme.Space.xl)
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func form(_ saved: UserSettings) -> some View {
        let settings = Binding(get: { environment.settings ?? saved }, set: save)
        return Form {
            Section {
                DailyLimitRow("Characters", spokenTitle: "New characters per day", value: settings.newCharactersPerDay,
                              maximum: 50, identifier: "settings-character-limit")
                    .settingsRow()
                DailyLimitRow("Words", spokenTitle: "New words per day", value: settings.newWordsPerDay,
                              maximum: 100, identifier: "settings-word-limit")
                    .settingsRow()
            } header: {
                SettingsHeader("Daily new cards")
            }
            Section {
                exampleRow("Type answers", identifier: "settings-type-answers",
                           example: Text("Off: flip the card and grade yourself.")) {
                    toggle("Type answers", isOn: settings.typeAnswers, identifier: "settings-type-answers")
                }
            } header: {
                SettingsHeader("Study")
            }
            Section {
                Toggle("Show pinyin", isOn: settings.showPinyin)
                    .frame(minHeight: Theme.Size.touchTarget)
                    .accessibilityIdentifier("settings-show-pinyin")
                    .settingsRow()
                exampleRow("Group words", identifier: "settings-group-words",
                           example: Text(verbatim: "我\u{00A0}是\u{00A0}学生").foregroundStyle(Theme.primaryText)) {
                    toggle("Group words", isOn: settings.groupWords, identifier: "settings-group-words")
                }
                exampleRow("Tone colours", identifier: "settings-tone-colours", example: toneKey) {
                    toggle("Tone colours", isOn: settings.toneColours, identifier: "settings-tone-colours")
                }
                NavigationLink {
                    DisplayLanguagesView(languages: settings.displayLangs)
                } label: {
                    LabeledContent("Meaning languages",
                                   value: settings.wrappedValue.displayLangs.map(\.settingsName).joined(separator: ", "))
                        .frame(minHeight: Theme.Size.touchTarget)
                }
                .accessibilityIdentifier("settings-display-languages")
                .settingsRow()
            } header: {
                SettingsHeader("Display")
            }
            ReminderSection()
            Section {
                exampleRow("Default", identifier: "settings-variant-default",
                           example: Text("Plays automatically and when you tap a character.")) {
                    Text("Putonghua")
                        .foregroundStyle(Theme.secondaryText)
                }
                variant("Erhua 儿", example: "Adds an r sound at the end of a word. 一点 becomes 一点儿.",
                        variety: .erhua, settings: settings)
                variant("Full tones", example: "Neutral syllables get a full tone. 朋友 péngyou becomes péngyǒu.",
                        variety: .fullTone, settings: settings)
                variant("Taiwan readings 台", example: "Taiwan standard readings. 垃圾 lājī is lèsè.",
                        variety: .taiwan, settings: settings)
                variant("Southern accent 南", example: "z, c and s for zh, ch and sh. 是 shì sounds like sì. Listening only.",
                        variety: .southern, settings: settings)
            } header: {
                SettingsHeader("Pronunciation")
            }
            VoiceSection()
            Section {
                Button(action: prepareExport) {
                    Label("Export progress", systemImage: "square.and.arrow.up")
                        .frame(minHeight: Theme.Size.touchTarget)
                }
                .settingsRow()
                Button {
                    showingImporter = true
                } label: {
                    Label("Import progress", systemImage: "square.and.arrow.down")
                        .frame(minHeight: Theme.Size.touchTarget)
                }
                .settingsRow()
                if countsFailed {
                    Button("Retry progress counts") { countsRetry += 1 }
                        .frame(minHeight: Theme.Size.touchTarget)
                        .settingsRow()
                } else if let counts {
                    LabeledContent("Reviews", value: counts.reviews.formatted())
                        .frame(minHeight: Theme.Size.touchTarget)
                        .accessibilityIdentifier("settings-review-count")
                        .settingsRow()
                    LabeledContent("Flags", value: counts.flags.formatted())
                        .frame(minHeight: Theme.Size.touchTarget)
                        .accessibilityIdentifier("settings-flag-count")
                        .settingsRow()
                } else {
                    ProgressView("Loading counts…")
                        .frame(minHeight: Theme.Size.touchTarget)
                        .settingsRow()
                }
            } header: {
                SettingsHeader("Data")
            }
            SettingsAboutSection(bundle: environment.bundle, meta: environment.content.meta, counts: environment.content.counts)
        }
        .scrollContentBackground(.hidden)
        .background(colorScheme == .dark ? Theme.background : Theme.surface)
        .listSectionMargins(.horizontal, Theme.Space.lg)
        .listSectionSpacing(Theme.Space.xs)
        .environment(\.defaultMinListHeaderHeight, 0)
        .environment(\.defaultMinListRowHeight, Theme.Size.touchTarget)
        .tint(Theme.accent)
        .disabled(busy)
    }

    /// The tone colour key: each tone number and syllable in its own colour, the neutral tone last.
    private var toneKey: Text {
        let samples = ["1\u{00A0}mā", "2\u{00A0}má", "3\u{00A0}mǎ", "4\u{00A0}mà", "ma"]
        return samples.enumerated().dropFirst().reduce(sample(samples[0], tone: 1)) { key, sample in
            key + Text(verbatim: "   ") + self.sample(sample.element, tone: sample.offset + 1)
        }
    }

    private func sample(_ text: String, tone: Int) -> Text {
        Text(verbatim: text).fontWeight(.semibold).foregroundStyle(Theme.tone(tone))
    }

    /// A one-line row whose title shows or hides its example underneath. The trailing control stays
    /// a separate element, so VoiceOver reaches the example and the switch one after the other.
    private func exampleRow(
        _ title: String, identifier: String, example: Text, @ViewBuilder trailing: () -> some View
    ) -> some View {
        let shown = openExamples.contains(identifier)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.Space.sm) {
                Button {
                    withAnimation(.snappy) {
                        if shown { openExamples.remove(identifier) } else { openExamples.insert(identifier) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(title)
                            .foregroundStyle(Theme.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.down")
                            .font(Theme.smallCaption.weight(.semibold))
                            .foregroundStyle(Theme.secondaryText)
                            .rotationEffect(.degrees(shown ? 180 : 0))
                    }
                    .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(title) example")
                .accessibilityValue(shown ? "Shown" : "Hidden")
                .accessibilityHint(shown ? "Hides the example" : "Shows an example")
                .accessibilityIdentifier("\(identifier)-example")
                trailing()
            }
            if shown {
                example
                    .font(Theme.detail)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, Theme.Space.md)
                    .accessibilityIdentifier("\(identifier)-example-text")
            }
        }
        .settingsRow()
    }

    /// A switch without its visible label. The switch itself is shorter than 44 pt, so taps in the
    /// 44 pt area around it flip it too, and VoiceOver reads that whole area as the switch.
    private func toggle(_ title: String, isOn: Binding<Bool>, identifier: String) -> some View {
        Toggle(title, isOn: isOn)
            .labelsHidden()
            .frame(minWidth: Theme.Size.touchTarget, minHeight: Theme.Size.touchTarget)
            .contentShape(.rect)
            .onTapGesture { isOn.wrappedValue.toggle() }
            .accessibilityRepresentation { Toggle(title, isOn: isOn) }
            .accessibilityIdentifier(identifier)
    }

    private func variant(
        _ title: String, example: String, variety: Variety, settings: Binding<UserSettings>
    ) -> some View {
        let enabled = Binding(
            get: { settings.wrappedValue.enabledVarieties.contains(variety) },
            set: { enabled in
                var changed = settings.wrappedValue
                if enabled {
                    changed.enabledVarieties.insert(variety)
                } else {
                    changed.enabledVarieties.remove(variety)
                }
                settings.wrappedValue = changed
            }
        )
        let identifier = "settings-variant-\(variety.rawValue)"
        return exampleRow(title, identifier: identifier, example: Text(example)) {
            toggle(title, isOn: enabled, identifier: identifier)
        }
    }

    private func save(_ settings: UserSettings) {
        perform(failure: Notice(title: "Couldn’t save Settings", message: "Your previous settings are still in use.")) {
            try await environment.saveSettings(settings)
        }
    }

    private func prepareExport() {
        perform(failure: Notice(title: "Couldn’t export progress", message: "Try exporting your backup again.")) {
            let data = try await environment.progress.exportJSON()
            export = try await Task.detached { try ProgressExport(data: data) }.value
        }
    }

    private func restore(_ url: URL) {
        perform(failure: Notice(title: "Couldn’t import progress", message: "Use a valid Zideck progress backup. Your progress is unchanged.")) {
            let data = try await Task.detached {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try Data(contentsOf: url)
            }.value
            try await environment.restoreProgress(data)
            notice = Notice(title: "Progress restored", message: "Your study progress and settings have been restored.")
        }
    }

    private func perform(failure: Notice, action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await action()
            } catch {
                notice = failure
            }
        }
    }
}

private struct DailyLimitRow: View {
    let title: String
    let spokenTitle: String
    @Binding var value: Int
    let maximum: Int
    let identifier: String

    init(_ title: String, spokenTitle: String, value: Binding<Int>, maximum: Int, identifier: String) {
        self.title = title
        self.spokenTitle = spokenTitle
        _value = value
        self.maximum = maximum
        self.identifier = identifier
    }

    var body: some View {
        HStack(spacing: Theme.Space.sm) {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Space.xs) {
                step("Decrease", symbol: "minus", by: -1)
                    .disabled(value <= 0)
                Text(value, format: .number)
                    .monospacedDigit()
                    .accessibilityLabel(spokenTitle)
                    .accessibilityValue(value.formatted())
                    .accessibilityIdentifier(identifier)
                step("Increase", symbol: "plus", by: 1)
                    .disabled(value >= maximum)
            }
            .background(Theme.background, in: .rect(cornerRadius: Theme.Radius.cell))
        }
        .frame(minHeight: Theme.Size.touchTarget)
    }

    private func step(_ action: String, symbol: String, by amount: Int) -> some View {
        Button {
            value = min(maximum, max(0, value + amount))
        } label: {
            Image(systemName: symbol)
                .font(Theme.button)
                .frame(width: Theme.Size.touchTarget, height: Theme.Size.touchTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("\(action) \(spokenTitle.lowercased())")
    }
}

/// The small uppercase caption above each group of Settings rows.
struct SettingsHeader: View {
    private let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(Theme.smallCaption.weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(Theme.secondaryText)
            .padding(.leading, Theme.Space.lg)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// A compact Settings row: 44 pt controls with little padding around them, on a background that
    /// contrasts with the screen (white on grey in light mode, raised in dark mode).
    func settingsRow() -> some View {
        modifier(SettingsRow())
    }
}

private struct SettingsRow: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .listRowInsets(.init(top: Theme.Space.xs, leading: Theme.Space.lg, bottom: Theme.Space.xs, trailing: Theme.Space.lg))
            .listRowBackground(colorScheme == .dark ? Theme.surface : Theme.background)
    }
}

private struct ProgressExport: Identifiable {
    let file: URL
    var id: URL { file }

    init(data: Data) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Hanzi Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appending(path: "Zideck Progress.json")
        try data.write(to: file, options: .atomic)
    }
}
