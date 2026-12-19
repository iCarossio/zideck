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

    private(set) var phase: Phase = .loading
    private(set) var settings = UserSettings()
    private(set) var progress: SessionEngine.Activity?
    private(set) var intervals: [Rating: String] = [:]
    private(set) var isBusy = false
    private(set) var overridden = false
    private(set) var flagged = false
    /// The stored status of the current card, read when the card is shown and kept until the session advances.
    private(set) var status: StatusKind = .new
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
              !isBusy, !typesAnswers || skipped || canCheck else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let previews = try await environment.session.gradeIntervals(for: item)
            intervals = previews.mapValues(Self.intervalLabel)
            if typesAnswers {
                if skipped {
                    pinyin = ""
                    meaning = ""
                }
                let verdict = await environment.session.answer(item: item, pinyin: pinyin, meaning: meaning)
                rating = verdict.rating
                phase = .back(item, verdict)
            } else {
                phase = .flipped(item)
                await environment.audio.play(item)
            }
        } catch {
            operationError = typesAnswers
                ? "The answer couldn’t be checked. Try again."
                : "The answer couldn’t be shown. Try again."
        }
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
        let step = try await engine.next()
        // next() stores a new card as learning before it is quizzed, so the status is read after it.
        var stored: CardStatus?
        if case let .quiz(item) = step, let environment {
            stored = try await environment.progress.state(for: item.id)?.status
        }
        progress = await engine.sessionProgress()
        status = StatusKind(stored)
        pinyin = ""
        meaning = ""
        overridden = false
        flagged = false
        phase = switch step {
        case let .introduce(item): .introduction(item)
        case let .quiz(item): .front(item)
        case nil: .complete
        }
    }

    private static func intervalLabel(_ interval: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.maximumUnitCount = 1
        let unit: TimeInterval
        if interval >= 86_400 {
            formatter.allowedUnits = [.day]
            unit = 86_400
        } else if interval >= 3_600 {
            formatter.allowedUnits = [.hour]
            unit = 3_600
        } else {
            formatter.allowedUnits = [.minute]
            unit = 60
        }
        return formatter.string(from: max(1, (interval / unit).rounded()) * unit) ?? ""
    }
}
