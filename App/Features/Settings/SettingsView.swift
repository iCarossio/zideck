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
                notice = Notice(title: "Couldn’t open the file", message: "Choose a Hanzi progress backup in JSON format.")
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
                DailyLimitRow("New characters per day", value: settings.newCharactersPerDay, maximum: 50,
                              identifier: "settings-character-limit")
                    .listRowBackground(Theme.surface)
                DailyLimitRow("New words per day", value: settings.newWordsPerDay, maximum: 100,
                              identifier: "settings-word-limit")
                    .listRowBackground(Theme.surface)
            } header: {
                Text("Study")
            } footer: {
                let counts = environment.content.counts
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Theme.Space.xs) {
                        Text(counts.characters + counts.wordCards, format: .number)
                        Text("study cards available offline")
                    }
                    Text("\(counts.characters + counts.wordCards, format: .number) study cards available offline")
                }
                .foregroundStyle(Theme.secondaryText)
            }
            ReminderSection()
            Section("Display") {
                NavigationLink {
                    DisplayLanguagesView(languages: settings.displayLangs)
                } label: {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text("Card languages")
                        Text(saved.displayLangs.map(\.settingsName).formatted(.list(type: .and)))
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .frame(minHeight: Theme.Size.touchTarget)
                }
                .accessibilityIdentifier("settings-display-languages")
                .listRowBackground(Theme.surface)
                Toggle("Tone colours", isOn: settings.toneColours)
                    .frame(minHeight: Theme.Size.touchTarget)
                    .listRowBackground(Theme.surface)
            }
            Section("Pronunciation") {
                Text("Standard Putonghua is used for automatic playback and the main play button.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .listRowBackground(Theme.surface)
                variant("Erhua 儿", detail: "Adds an r sound to the end of a word. 一点 becomes 一点儿.", variety: .erhua, settings: settings)
                variant("Full tones", detail: "Uses a full tone on a normally neutral syllable. 朋友 péngyou becomes péngyǒu.", variety: .fullTone, settings: settings)
                variant("Taiwan readings 台", detail: "Shows readings standard in Taiwan. 垃圾 lājī is lèsè in Taiwan.", variety: .taiwan, settings: settings)
                variant("Southern accent 南", detail: "Uses z, c and s sounds for zh, ch and sh. 是 shì sounds like sì. Listening only.", variety: .southern, settings: settings)
            }
            Section("Data") {
                Button(action: prepareExport) {
                    Label("Export progress", systemImage: "square.and.arrow.up")
                        .frame(minHeight: Theme.Size.touchTarget)
                }
                .listRowBackground(Theme.surface)
                Button {
                    showingImporter = true
                } label: {
                    Label("Import progress", systemImage: "square.and.arrow.down")
                        .frame(minHeight: Theme.Size.touchTarget)
                }
                .listRowBackground(Theme.surface)
                if countsFailed {
                    Button("Retry progress counts") { countsRetry += 1 }
                        .frame(minHeight: Theme.Size.touchTarget)
                        .listRowBackground(Theme.surface)
                } else if let counts {
                    LabeledContent("Reviews", value: counts.reviews.formatted())
                        .listRowBackground(Theme.surface)
                    LabeledContent("Flags", value: counts.flags.formatted())
                        .listRowBackground(Theme.surface)
                } else {
                    ProgressView("Loading counts…")
                        .listRowBackground(Theme.surface)
                }
            }
            SettingsAboutSection(bundle: environment.bundle, meta: environment.content.meta, counts: environment.content.counts)
        }
        .scrollContentBackground(.hidden)
        .listSectionMargins(.horizontal, Theme.Space.xl)
        .tint(Theme.accent)
        .disabled(busy)
    }

    private func variant(
        _ title: LocalizedStringKey, detail: LocalizedStringKey, variety: Variety, settings: Binding<UserSettings>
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
        return Toggle(isOn: enabled) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(title)
                Text(detail)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            .padding(.vertical, Theme.Space.xs)
        }
        .frame(minHeight: Theme.Size.touchTarget)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(detail))
        .accessibilityIdentifier("settings-variant-\(variety.rawValue)")
        .listRowBackground(Theme.surface)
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
        perform(failure: Notice(title: "Couldn’t import progress", message: "Use a valid Hanzi progress backup. Your progress is unchanged.")) {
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
    @Binding var value: Int
    let maximum: Int
    let identifier: String

    init(_ title: String, value: Binding<Int>, maximum: Int, identifier: String) {
        self.title = title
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
                    .accessibilityLabel(title)
                    .accessibilityValue(value.formatted())
                    .accessibilityIdentifier(identifier)
                step("Increase", symbol: "plus", by: 1)
                    .disabled(value >= maximum)
            }
            .background(Theme.background, in: .rect(cornerRadius: Theme.Radius.cell))
        }
        .padding(.vertical, Theme.Space.xs)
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
        .accessibilityLabel("\(action) \(title.lowercased())")
    }
}

private struct ProgressExport: Identifiable {
    let file: URL
    var id: URL { file }

    init(data: Data) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Hanzi Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appending(path: "Hanzi Progress.json")
        try data.write(to: file, options: .atomic)
    }
}
