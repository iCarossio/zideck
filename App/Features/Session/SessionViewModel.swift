import Foundation
import HanziKit
import Observation

@MainActor
@Observable
final class SessionViewModel {
    enum Phase {
        case loading
        case introduction(Item)
        case front(Item)
        case back(Item, AnswerVerdict)
        case flipped(Item)
        case complete
        case failed
    }

    private let kind: ItemKind
    private let scope: SessionScope
    private let newCards: Bool
    private var environment: AppEnvironment?
    private var started = false
    private var prefersTyping = false
    @ObservationIgnored private var isClosed = false
    /// The current card's autoplay or replay, cancelled when the session advances or closes so a request
    /// still waiting for the saved voice never plays over a later card.
    @ObservationIgnored private var playback: Task<Void, Never>?

    private(set) var phase: Phase = .loading
    private(set) var settings = UserSettings()
    private(set) var progress: SessionEngine.Activity?
    private(set) var isBusy = false
    private(set) var overridden = false
    private(set) var flagged = false
    /// The stored status of the current card, read when the card is shown and kept until the session advances.
    private(set) var status: StatusKind = .new
    /// The grade highlighted when the learner flips the card and rates themselves.
    private(set) var suggestedRating: Rating = .good
    var pinyin = ""
    var meaning = ""
    var rating: Rating = .good
    var operationError: String?

    var typesAnswers: Bool { settings.typeAnswers || prefersTyping }
    var canCheck: Bool { typesAnswers && !pinyin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var isFlipped: Bool {
        if case .flipped = phase { return true }
        return false
    }

    init(kind: ItemKind, scope: SessionScope, newCards: Bool = true) {
        self.kind = kind
        self.scope = scope
        self.newCards = newCards
    }

    func open(using environment: AppEnvironment) async {
        guard self.environment == nil else { return }
        self.environment = environment
        await load()
    }

    func load() async {
        guard let environment, !isBusy else { return }
        phase = .loading
        isBusy = true
        defer { isBusy = false }
        do {
            if !started {
                settings = try await environment.progress.loadSettings()
                try await environment.session.start(kind: kind, scope: scope, newCards: newCards)
                started = true
            }
            try await advance(in: environment.session)
        } catch {
            phase = .failed
        }
    }

    func gotIt() async {
        guard case .introduction = phase, let engine = environment?.session, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await advance(in: engine)
        } catch {
            phase = .failed
        }
    }

    func reveal(skipped: Bool = false) async {
        guard case let .front(item) = phase, let environment,
              !isClosed, !isBusy, !typesAnswers || skipped || canCheck else { return }
        // Release the preparation lock before playback so grading does not wait for audio.
        let flipped: Bool
        do {
            isBusy = true
            defer { isBusy = false }
            if typesAnswers {
                if skipped {
                    pinyin = ""
                    meaning = ""
                }
                let verdict = await environment.session.answer(item: item, pinyin: pinyin, meaning: meaning)
                rating = verdict.rating
                phase = .back(item, verdict)
                flipped = false
            } else {
                phase = .flipped(item)
                flipped = true
            }
        }
        if flipped, let task = playPronunciation(for: item) {
            await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        }
    }

    @discardableResult
    func playPronunciation(for item: Item) -> Task<Void, Never>? {
        guard let environment, !isClosed, !isBusy else { return nil }
        switch phase {
        case let .flipped(current), let .back(current, _):
            guard current.id == item.id else { return nil }
        default:
            return nil
        }
        cancelPlayback()
        let task = Task {
            guard !Task.isCancelled else { return }
            await environment.audio.play(item)
        }
        playback = task
        return task
    }

    /// Stops any pending card playback when the learner leaves the session.
    func close() {
        isClosed = true
        cancelPlayback()
    }

    private func cancelPlayback() {
        playback?.cancel()
        playback = nil
    }

    /// Whether the header offers to type the answer of the card shown instead of flipping it.
    var offersTyping: Bool {
        guard case .front = phase else { return false }
        return !typesAnswers
    }

    func useTyping() {
        guard case .front = phase, !typesAnswers, !isBusy else { return }
        prefersTyping = true
    }

    func overrideMeaning() {
        guard case let .back(item, verdict) = phase, verdict.meaning != .correct, !isBusy else { return }
        var corrected = verdict
        corrected.meaning = .correct
        overridden = true
        rating = corrected.rating
        phase = .back(item, corrected)
    }

    func flag() async {
        guard case let .back(item, _) = phase, let environment, !isBusy, !flagged else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await environment.progress.flag(item.id, reason: "Flagged during study")
            flagged = true
        } catch {
            operationError = "The card couldn’t be flagged. Try again."
        }
    }

    func commit(selfRating: Rating? = nil) async {
        guard let engine = environment?.session, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            switch (phase, selfRating) {
            case let (.back(item, verdict), nil) where typesAnswers:
                try await engine.commit(item: item, verdict: verdict, rating: rating, overridden: overridden)
            case let (.flipped, rating?) where !typesAnswers:
                try await engine.selfGrade(rating)
            default:
                return
            }
        } catch {
            operationError = "Your review couldn’t be saved. Try again."
            return
        }
        do {
            try await advance(in: engine)
        } catch {
            phase = .failed
        }
    }

    private func advance(in engine: SessionEngine) async throws {
        cancelPlayback()
        let step = try await engine.next()
        // next() stores a new card as learning before it is quizzed, so the status is read after it.
        var stored: CardStatus?
        var suggested = Rating.good
        if case let .quiz(item) = step, let environment {
            stored = try await environment.progress.state(for: item.id)?.status
            suggested = try await engine.suggestedRating(for: item)
        }
        progress = await engine.sessionProgress()
        status = StatusKind(stored)
        suggestedRating = suggested
        pinyin = ""
        meaning = ""
        overridden = false
        flagged = false
        // Typing chosen for one card stays on that card; every new presentation, retries included, follows the setting.
        prefersTyping = false
        phase = switch step {
        case let .introduce(item): .introduction(item)
        case let .quiz(item): .front(item)
        case nil: .complete
        }
    }
}
