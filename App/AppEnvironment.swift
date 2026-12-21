import Foundation
import HanziKit
import Observation

@MainActor
@Observable
final class AppEnvironment {
    let bundle: Bundle
    let content: ContentStore
    let progress: ProgressStore
    let session: SessionEngine
    let audio: AudioPlayer
    let voices: VoiceSettings
    let clock: any Clock
    private(set) var progressRevision = 0
    private(set) var settings: UserSettings?

    #if DEBUG
    let isUITesting: Bool
    private let seededProgress: Task<Void, any Error>?
    #endif

    init(bundle: Bundle = .main, arguments: [String] = ProcessInfo.processInfo.arguments) throws {
        guard let contentURL = bundle.url(forResource: "content", withExtension: "sqlite"),
              let resources = bundle.resourceURL else {
            throw CocoaError(.fileNoSuchFile)
        }

        self.bundle = bundle
        content = try ContentStore(path: contentURL.path)

        #if DEBUG
        let persistent = arguments.contains("-uiTestingPersistent")
        let seed = arguments.contains("-seedProgress")
        isUITesting = seed || persistent || arguments.contains("-uiTesting")
        clock = isUITesting ? TestClock(now: Date(timeIntervalSince1970: 1_765_800_000)) : SystemClock()
        if persistent && !seed {
            progress = try Self.persistentTestStore(clock: clock, reset: arguments.contains("-resetStore"))
        } else if isUITesting {
            progress = try ProgressStore(clock: clock)
        } else {
            progress = try ProgressStore.applicationStore(clock: clock)
        }
        seededProgress = seed ? Task { [content, progress, clock] in
            try await Self.seedCharacterProgress(content: content, progress: progress, now: clock.now)
        } : nil
        let allowSynthesis = !arguments.contains("-noSynthesis")
        let voiceDirectory = try Self.testVoiceDirectory(persistent: persistent && !seed, uiTesting: isUITesting)
            ?? Self.voiceDirectory()
        let voiceSource = isUITesting
            ? arguments.firstIndex(of: "-voicePackSource").flatMap { index in
                arguments.indices.contains(index + 1) ? URL(fileURLWithPath: arguments[index + 1]) : nil
            }
            : nil
        #else
        clock = SystemClock()
        progress = try ProgressStore.applicationStore(clock: clock)
        let allowSynthesis = true
        let voiceDirectory = try Self.voiceDirectory()
        #endif

        let lexicon: any LexiconProviding
        if let url = bundle.url(forResource: "lexicon", withExtension: "sqlite"),
           let bundledLexicon = try? SQLiteLexicon(url: url) {
            lexicon = bundledLexicon
        } else {
            lexicon = NoLexicon()
        }

        session = SessionEngine(
            content: content, progress: progress, clock: clock,
            meaningMatcher: MeaningMatcher(lexicon: lexicon)
        )
        audio = AudioPlayer(
            library: AudioLibrary(root: resources.appendingPathComponent("Audio", isDirectory: true)),
            allowSynthesis: allowSynthesis
        )
        #if DEBUG
        voices = VoiceSettings(directory: voiceDirectory, audio: audio, testImportSource: voiceSource)
        #else
        voices = VoiceSettings(directory: voiceDirectory, audio: audio)
        #endif
        audio.restoreVoice { [voices] in await voices.load() }
    }

    /// The imported voice pack and speaker choice, beside the progress database in Application Support.
    private static func voiceDirectory() throws -> URL {
        try ProgressStore.applicationDatabaseURL().deletingLastPathComponent()
            .appendingPathComponent("Voices", isDirectory: true)
    }

    func studyDidDismiss() {
        progressRevision += 1
    }

    func loadSettings() async throws {
        guard settings == nil else { return }
        let saved = try await progress.loadSettings()
        if settings == nil { settings = saved }
    }

    func saveSettings(_ settings: UserSettings) async throws {
        try await progress.save(settings: settings)
        self.settings = settings
        progressRevision += 1
    }

    func restoreProgress(_ data: Data) async throws {
        settings = try await progress.replaceProgress(with: data)
        progressRevision += 1
    }

    func listStates(kind: ItemKind) async throws -> [CardState] {
        #if DEBUG
        try await seededProgress?.value
        #endif
        return try await progress.states(kind: kind)
    }

    #if DEBUG
    private static func seedCharacterProgress(content: ContentStore, progress: ProgressStore, now: Date) async throws {
        for row in content.characters(range: 1...200) {
            let (status, stability, interval): (CardStatus, Double, TimeInterval) = switch (row.rank - 1) % 40 {
            case 0..<20: (.learned, 30, 30 * 86_400)
            case 20..<24: (.learning, 0.4, 600)
            case 24..<27: (.review, 5, 5 * 86_400)
            case 27..<30: (.lapsed, 2, 60)
            default: (.new, 0, 0)
            }
            let state = status == .new ? CardState(item: row.id) : CardState(
                item: row.id, status: status, stability: stability, difficulty: 5,
                due: now.addingTimeInterval(interval), lastReview: now, reps: 1
            )
            try await progress.save(state: state)
        }
    }

    /// UI tests keep voices apart from the learner's: beside the persistent test store, which
    /// `-resetStore` clears, or in a folder emptied at every launch. Other launches use `nil`.
    private static func testVoiceDirectory(persistent: Bool, uiTesting: Bool) throws -> URL? {
        guard uiTesting else { return nil }
        if persistent {
            return try ProgressStore.applicationDatabaseURL().deletingLastPathComponent()
                .appendingPathComponent("UITesting/Voices", isDirectory: true)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UITestingVoices", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        return directory
    }

    private static func persistentTestStore(clock: any Clock, reset: Bool) throws -> ProgressStore {
        let directory = try ProgressStore.applicationDatabaseURL().deletingLastPathComponent()
            .appendingPathComponent("UITesting", isDirectory: true)
        let files = FileManager.default
        if reset {
            do {
                try files.removeItem(at: directory)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                // A first run has no database to reset.
            }
        }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        return try ProgressStore(path: directory.appendingPathComponent("progress.sqlite").path, clock: clock)
    }
    #endif
}
