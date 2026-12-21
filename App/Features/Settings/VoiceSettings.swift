import Foundation
import HanziKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The optional voice pack the learner imported from Files, and the speaker chosen for it.
///
/// The pack and the choice live in one local folder under Application Support, never in the
/// app bundle. The choice is applied to the shared `AudioPlayer`, so cards, details and the
/// character popover all prefer the speaker for the single syllables the pack covers.
@MainActor
@Observable
final class VoiceSettings {
    private struct Selection: Codable, Equatable, Sendable {
        var enabled: Bool
        var speaker: String
    }

    private(set) var pack: ExtraVoicePack?
    /// Whether imported files are on disk, even when they no longer validate, so they can
    /// still be replaced or removed.
    private(set) var hasFiles = false
    private(set) var isLoaded = false
    private var selection: Selection?

    @ObservationIgnored private let store: ExtraVoiceStore
    @ObservationIgnored private let audio: AudioPlayer
    #if DEBUG
    /// A folder imported instead of showing the Files picker, set only by UI tests.
    @ObservationIgnored let testImportSource: URL?
    #endif

    /// The folder that holds every voice file. The live pack and its choice are in `current`,
    /// which an import replaces as a whole.
    @ObservationIgnored private let directory: URL

    #if DEBUG
    init(directory: URL, audio: AudioPlayer, testImportSource: URL? = nil) {
        self.directory = directory
        store = ExtraVoiceStore(directory: Self.currentURL(in: directory))
        self.audio = audio
        self.testImportSource = testImportSource
    }
    #else
    init(directory: URL, audio: AudioPlayer) {
        self.directory = directory
        store = ExtraVoiceStore(directory: Self.currentURL(in: directory))
        self.audio = audio
    }
    #endif

    /// Whether the pack's speaker is used; off keeps the built-in voice for everything.
    var enabled: Bool { pack != nil && selection?.enabled == true }

    /// The chosen speaker's id, always one of the installed pack's speakers.
    var speaker: String? { pack == nil ? nil : selection?.speaker }

    private var selectionURL: URL { Self.selectionURL(in: store.directory) }

    /// Validates the installed pack away from the main thread, then restores the saved choice.
    /// A pack that no longer validates, or a missing or unreadable choice, leaves the built-in voice.
    func load() async {
        let store = store
        let directory = directory
        let (pack, hasFiles) = await Task.detached {
            Self.removeLeftovers(in: directory)
            return (store.current(), Self.filesExist(in: store.directory))
        }.value
        let saved = (try? Data(contentsOf: selectionURL)).flatMap { try? JSONDecoder().decode(Selection.self, from: $0) }
        self.pack = pack
        self.hasFiles = hasFiles
        selection = pack.flatMap { Self.fitted(saved, to: $0) }
        isLoaded = true
        apply()
    }

    /// Installs the pack folder after full validation, with its choice. Importing turns the pack
    /// on and keeps the chosen speaker when the new pack has it.
    ///
    /// The pack is copied and validated in a staging folder, the choice is written beside it, and
    /// the staging folder then replaces `current` in one swap. A refused pack, a failed write or a
    /// failed swap throws and leaves the installed pack and its choice untouched, and an
    /// interruption at any point leaves either the old pair or the new pair, never a mix.
    func importPack(from url: URL) async throws {
        let directory = directory
        let previous = selection
        let installed = try await Task.detached {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let staging = directory.appending(path: "\(Self.stagingPrefix)\(UUID().uuidString)",
                                              directoryHint: .isDirectory)
            defer { try? fileManager.removeItem(at: staging) }
            let candidate = try ExtraVoiceStore(directory: staging).install(from: url)
            guard let chosen = Self.fitted(previous, to: candidate) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try Self.save(Selection(enabled: true, speaker: chosen.speaker), in: staging)
            let current = Self.currentURL(in: directory)
            if fileManager.fileExists(atPath: current.path(percentEncoded: false)) {
                _ = try fileManager.replaceItemAt(current, withItemAt: staging)
            } else {
                try fileManager.moveItem(at: staging, to: current)
            }
            return ExtraVoiceStore(directory: current).current()
        }.value
        let saved = (try? Data(contentsOf: selectionURL)).flatMap { try? JSONDecoder().decode(Selection.self, from: $0) }
        pack = installed
        hasFiles = true
        selection = installed.flatMap { Self.fitted(saved, to: $0) }
        apply()
    }

    func setEnabled(_ enabled: Bool) throws {
        guard var changed = selection else { return }
        changed.enabled = enabled
        try Self.save(changed, in: store.directory)
        selection = changed
        apply()
    }

    func select(speaker: String) throws {
        guard var changed = selection, pack?.speakers.contains(where: { $0.id == speaker }) == true else { return }
        changed.speaker = speaker
        try Self.save(changed, in: store.directory)
        selection = changed
        apply()
    }

    /// Deletes the imported files and the choice; playback returns to the built-in voice.
    /// `current` is first moved aside in one rename, so an interruption never leaves half a pack.
    func remove() throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: store.directory.path(percentEncoded: false)) {
            let removed = directory.appending(path: "\(Self.stagingPrefix)\(UUID().uuidString)", directoryHint: .isDirectory)
            try fileManager.moveItem(at: store.directory, to: removed)
            try? fileManager.removeItem(at: removed)
        }
        audio.voice = nil
        pack = nil
        hasFiles = false
        selection = nil
    }

    /// Plays one syllable the chosen speaker recorded.
    func preview() async {
        guard enabled, let pack, let speaker, let pinyin = Self.sample(in: pack, speaker: speaker) else { return }
        await audio.play(Pronunciation(variety: .standard, position: 0, pinyin: pinyin, pinyinMarks: pinyin), text: "")
    }

    private func apply() {
        if enabled, let pack, let speaker {
            audio.voice = ExtraVoice(pack: pack, speaker: speaker)
        } else {
            audio.voice = nil
        }
    }

    /// Folders that an interrupted import or removal left behind start with this prefix.
    private nonisolated static let stagingPrefix = ".staging-"

    private nonisolated static func currentURL(in directory: URL) -> URL {
        directory.appending(path: "current", directoryHint: .isDirectory)
    }

    private nonisolated static func removeLeftovers(in directory: URL) {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        for name in names where name.hasPrefix(stagingPrefix) {
            try? fileManager.removeItem(at: directory.appending(path: name, directoryHint: .isDirectory))
        }
    }

    private nonisolated static func selectionURL(in directory: URL) -> URL {
        directory.appending(path: "selection.json", directoryHint: .notDirectory)
    }

    private nonisolated static func save(_ selection: Selection, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(selection).write(to: selectionURL(in: directory), options: .atomic)
    }

    /// Whether `ExtraVoiceStore` holds pack files, valid or not, in its `pack` folder.
    private nonisolated static func filesExist(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appending(path: "pack", directoryHint: .isDirectory)
            .path(percentEncoded: false))
    }

    /// The saved choice when its speaker is still in the pack, otherwise the pack's first speaker.
    private nonisolated static func fitted(_ saved: Selection?, to pack: ExtraVoicePack) -> Selection? {
        if let saved, pack.speakers.contains(where: { $0.id == saved.speaker }) { return saved }
        return pack.speakers.first.map { Selection(enabled: saved?.enabled ?? true, speaker: $0.id) }
    }

    /// The first syllable, in alphabetical order, that the speaker recorded.
    private static func sample(in pack: ExtraVoicePack, speaker: String) -> String? {
        let folder = pack.root.appending(path: speaker, directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.compactMap { name -> String? in
            let stem = (name as NSString).deletingPathExtension
            guard stem.hasSuffix("_\(speaker)") else { return nil }
            let pinyin = String(stem.dropLast(speaker.count + 1))
            return pack.url(pinyin: pinyin, speaker: speaker) == nil ? nil : pinyin
        }.min()
    }
}

/// The voice rows of Settings: import from Files, the pack switch, speaker choice, preview and removal.
struct VoiceSection: View {
    private struct Notice: Identifiable {
        let title: String
        let message: String
        var id: String { title + message }
    }

    @Environment(AppEnvironment.self) private var environment
    @State private var showingImporter = false
    @State private var busy = false
    @State private var notice: Notice?

    var body: some View {
        let voices = environment.voices
        Section {
            if let pack = voices.pack {
                Toggle("Voice pack", isOn: Binding(get: { voices.enabled }, set: { enabled in
                    attempt { try voices.setEnabled(enabled) }
                }))
                .frame(minHeight: Theme.Size.touchTarget)
                .accessibilityIdentifier("settings-voice-pack")
                .settingsRow()
                if voices.enabled {
                    Picker("Speaker", selection: Binding(get: { voices.speaker ?? "" }, set: { speaker in
                        attempt { try voices.select(speaker: speaker) }
                    })) {
                        ForEach(pack.speakers, id: \.id) { speaker in
                            Text(speaker.label).tag(speaker.id)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .frame(minHeight: Theme.Size.touchTarget)
                    .accessibilityIdentifier("settings-voice-speaker")
                    .settingsRow()
                    Button {
                        Task { await voices.preview() }
                    } label: {
                        Label("Preview speaker", systemImage: "speaker.wave.2")
                            .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .accessibilityIdentifier("settings-voice-preview")
                    .settingsRow()
                }
            } else {
                LabeledContent("Voice", value: voices.isLoaded ? "Built-in" : "Loading…")
                    .frame(minHeight: Theme.Size.touchTarget)
                    .accessibilityIdentifier("settings-voice")
                    .settingsRow()
            }
            if voices.hasFiles {
                importButton("Replace voice pack…")
                Button(role: .destructive) {
                    attempt(failure: Notice(title: "Couldn’t remove the voice pack", message: "Try removing it again.")) {
                        try voices.remove()
                    }
                } label: {
                    Text("Remove imported files")
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget, alignment: .leading)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("settings-voice-remove")
                .settingsRow()
            } else {
                importButton("Import voice pack…")
            }
            if busy {
                ProgressView("Checking voice pack…")
                    .frame(minHeight: Theme.Size.touchTarget)
                    .settingsRow()
            }
        } footer: {
            Text(footer(voices))
                .font(Theme.detail)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings-voice-footer")
        }
        .disabled(busy || !voices.isLoaded)
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.folder]) { result in
            switch result {
            case let .success(url):
                importPack(from: url)
            case .failure:
                notice = Notice(title: "Couldn’t open the folder", message: "Choose a voice pack folder.")
            }
        }
        .alert(item: $notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("OK")))
        }
    }

    private func footer(_ voices: VoiceSettings) -> String {
        guard let pack = voices.pack else {
            return voices.hasFiles
                ? "The imported voice pack can’t be read. Built-in voice for everything."
                : "Optional. Files stay on this iPhone."
        }
        guard voices.enabled else { return "Built-in voice for everything." }
        return "Single syllables only. Words use the built-in voice.\n\(pack.source). \(pack.attribution)"
    }

    private func importButton(_ title: String) -> some View {
        Button {
            #if DEBUG
            if let source = environment.voices.testImportSource {
                importPack(from: source)
                return
            }
            #endif
            showingImporter = true
        } label: {
            Text(title)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget, alignment: .leading)
                .contentShape(.rect)
        }
        .accessibilityIdentifier("settings-voice-import")
        .settingsRow()
    }

    private func importPack(from url: URL) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await environment.voices.importPack(from: url)
            } catch {
                let reason = (error as? ExtraVoicePackError)?.description ?? "The folder could not be read or saved"
                notice = Notice(title: "Couldn’t import the voice pack",
                                message: "\(reason). Your current voices are unchanged.")
            }
        }
    }

    private func attempt(
        failure: Notice = Notice(title: "Couldn’t save the voice", message: "Your previous choice is still in use."),
        _ action: () throws -> Void
    ) {
        do {
            try action()
        } catch {
            notice = failure
        }
    }
}
