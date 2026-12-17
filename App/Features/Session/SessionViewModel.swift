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
        case complete
        case failed
    }

    private let kind: ItemKind
    private let scope: SessionScope
    private var environment: AppEnvironment?
    private var started = false

    private(set) var phase: Phase = .loading
    private(set) var settings = UserSettings()
    private(set) var progress: SessionEngine.Activity?
    private(set) var intervals: [Rating: String] = [:]
    private(set) var isBusy = false
    private(set) var overridden = false
    private(set) var flagged = false
    var pinyin = ""
    var meaning = ""
    var rating: Rating = .good
    var operationError: String?

    var canCheck: Bool { !pinyin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    init(kind: ItemKind, scope: SessionScope) {
        self.kind = kind
        self.scope = scope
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
                try await environment.session.start(kind: kind, scope: scope)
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
        guard case let .front(item) = phase, let engine = environment?.session,
              !isBusy, skipped || canCheck else { return }
        isBusy = true
        defer { isBusy = false }
        if skipped {
            pinyin = ""
            meaning = ""
        }
        let verdict = await engine.answer(item: item, pinyin: pinyin, meaning: meaning)
        do {
            let previews = try await engine.gradeIntervals(for: item)
            intervals = previews.mapValues(Self.intervalLabel)
            rating = verdict.rating
            phase = .back(item, verdict)
        } catch {
            operationError = "The answer couldn’t be checked. Try again."
        }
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

    func commit() async {
        guard case let .back(item, verdict) = phase, let engine = environment?.session, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await engine.commit(item: item, verdict: verdict, rating: rating, overridden: overridden)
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
        progress = await engine.sessionProgress()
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
