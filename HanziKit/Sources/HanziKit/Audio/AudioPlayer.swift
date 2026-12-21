import AVFoundation
import Foundation
import Observation

@MainActor
public protocol AudioPlaying {
    func play(_ p: Pronunciation, text: String) async
}

public extension AudioPlaying {
    func play(_ item: Item, variety: Variety = .standard) async {
        guard let pronunciation = resolve(item: item, variety: variety) else { return }
        await play(pronunciation, text: item.text)
    }
}

public enum PlaybackSource: Equatable, Sendable {
    case file
    case synthesis
    case missing
}

/// A speaker of an imported voice pack, preferred over the bundled audio for the
/// single standard syllables the pack covers.
public struct ExtraVoice: Sendable, Equatable {
    public let pack: ExtraVoicePack
    public let speaker: String

    public init(pack: ExtraVoicePack, speaker: String) {
        self.pack = pack
        self.speaker = speaker
    }

    /// The pack recording for a standard reading with one syllable and tone 1-4, and the
    /// key playback reports for it, such as `voice/FV1/ma3`. Every other reading, and a
    /// syllable the speaker did not record, returns `nil`.
    func recording(for pronunciation: Pronunciation) -> (url: URL, key: String)? {
        guard let url = pack.url(for: pronunciation, speaker: speaker),
              let pinyin = ExtraVoicePack.normalizedPinyin(pronunciation.pinyin) else { return nil }
        return (url, "voice/\(speaker)/\(pinyin)")
    }
}

/// Plays bundled audio, with optional on-device speech for missing recordings.
@MainActor
@Observable
public final class AudioPlayer: AudioPlaying {
    public var allowSynthesis: Bool
    public var onMissingFile: ((String) -> Void)?
    /// The imported speaker to prefer for covered single syllables; `nil` uses the bundled audio only.
    public var voice: ExtraVoice?

    /// The result of the current request, cleared when a new request begins.
    /// A pronunciation without an audio key reports an empty key.
    public private(set) var lastPlayback: (key: String, source: PlaybackSource)?

    private let library: AudioLibrary
    private let backend: any AudioPlaybackBackend
    @ObservationIgnored private var requestID = 0
    @ObservationIgnored private var voiceRestoration: Task<Void, Never>?

    public convenience init(
        library: AudioLibrary,
        allowSynthesis: Bool = true,
        onMissingFile: ((String) -> Void)? = nil
    ) {
        self.init(library: library, allowSynthesis: allowSynthesis, onMissingFile: onMissingFile,
                  backend: SystemAudioPlayback())
    }

    init(
        library: AudioLibrary,
        allowSynthesis: Bool = true,
        onMissingFile: ((String) -> Void)? = nil,
        backend: any AudioPlaybackBackend
    ) {
        self.library = library
        self.allowSynthesis = allowSynthesis
        self.onMissingFile = onMissingFile
        self.backend = backend
    }

    /// Runs `restore`, which sets `voice` from the saved choice. Until it finishes, standard
    /// single syllables wait for it so a saved speaker is never skipped; every other reading
    /// plays at once. A waiting request that is replaced or cancelled meanwhile plays nothing.
    public func restoreVoice(_ restore: @escaping @MainActor @Sendable () async -> Void) {
        voiceRestoration = Task { await restore() }
    }

    public func play(_ p: Pronunciation, text: String) async {
        requestID &+= 1
        let currentRequest = requestID
        lastPlayback = nil
        backend.stop()

        if let restoration = voiceRestoration, p.variety == .standard,
           ExtraVoicePack.normalizedPinyin(p.pinyin) != nil {
            await restoration.value
            guard requestID == currentRequest, !Task.isCancelled else { return }
        }

        // A pack recording that does not start falls back to the bundled audio.
        if let recording = voice?.recording(for: p), backend.playFile(at: recording.url) {
            lastPlayback = (recording.key, .file)
            return
        }

        let key = p.audioKey ?? ""
        if let url = library.url(for: key) {
            if backend.playFile(at: url) {
                lastPlayback = (key, .file)
            }
            return
        }

        onMissingFile?(key)
        let started = allowSynthesis ? await backend.speak(text) : false
        guard requestID == currentRequest else { return }
        lastPlayback = (key, started ? .synthesis : .missing)
    }
}

#if DEBUG
public extension AudioPlayer {
    /// How many play requests this player has received, for the UI tests' debug state. Read only.
    var debugPlayCount: Int { requestID }
}
#endif

@MainActor
protocol AudioPlaybackBackend {
    func stop()
    func playFile(at url: URL) -> Bool
    func speak(_ text: String) async -> Bool
}

@MainActor
private final class SystemAudioPlayback: NSObject, AudioPlaybackBackend, AVAudioPlayerDelegate,
    AVSpeechSynthesizerDelegate
{
    private var filePlayer: AVAudioPlayer?
    private lazy var synthesizer: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        return synthesizer
    }()
    private var utterance: AVSpeechUtterance?
    private var speechStart: CheckedContinuation<Bool, Never>?
    #if os(iOS)
    private var sessionIsActive = false
    #endif

    isolated deinit {
        stop()
    }

    func stop() {
        filePlayer?.stop()
        filePlayer = nil
        if utterance != nil {
            utterance = nil
            synthesizer.stopSpeaking(at: .immediate)
            reportSpeechStart(false)
        }
        deactivateSession()
    }

    func playFile(at url: URL) -> Bool {
        guard let player = try? AVAudioPlayer(contentsOf: url), activateSession() else { return false }
        player.delegate = self
        guard player.play(), player.isPlaying else {
            player.stop()
            deactivateSession()
            return false
        }
        filePlayer = player
        return true
    }

    func speak(_ text: String) async -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let voice = AVSpeechSynthesisVoice.speechVoices()
                .filter({ $0.language == "zh-CN" })
                .max(by: { $0.quality.rawValue < $1.quality.rawValue }),
              activateSession() else { return false }

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        self.utterance = utterance
        return await withCheckedContinuation { continuation in
            speechStart = continuation
            synthesizer.speak(utterance)
        }
    }

    private func reportSpeechStart(_ started: Bool) {
        let continuation = speechStart
        speechStart = nil
        continuation?.resume(returning: started)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard filePlayer === player else { return }
        stop()
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        guard filePlayer === player else { return }
        stop()
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance
    ) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.utterance.map(ObjectIdentifier.init) == id else { return }
            reportSpeechStart(true)
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
    ) {
        finishSpeech(id: ObjectIdentifier(utterance), started: true)
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance
    ) {
        finishSpeech(id: ObjectIdentifier(utterance), started: false)
    }

    private nonisolated func finishSpeech(id: ObjectIdentifier, started: Bool) {
        Task { @MainActor in
            guard utterance.map(ObjectIdentifier.init) == id else { return }
            utterance = nil
            deactivateSession()
            reportSpeechStart(started)
        }
    }

    private func activateSession() -> Bool {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            // Playback remains audible in Silent mode and interrupts other audio.
            try session.setCategory(.playback, options: [])
            try session.setActive(true)
            sessionIsActive = true
        } catch {
            return false
        }
        #endif
        return true
    }

    private func deactivateSession() {
        #if os(iOS)
        guard sessionIsActive else { return }
        sessionIsActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}
