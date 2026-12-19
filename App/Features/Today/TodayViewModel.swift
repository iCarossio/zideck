import Foundation
import HanziKit
import Observation

@MainActor
@Observable
final class TodayViewModel {
    struct Snapshot {
        let date: Date
        let characters: SessionEngine.Summary
        let words: SessionEngine.Summary
        let streak: Int

        var nextDue: Date? {
            [characters.nextDue, words.nextDue].compactMap { $0 }.min()
        }

        var startKind: ItemKind? {
            if canStart(.character) { return .character }
            if canStart(.word) { return .word }
            return nil
        }

        func canStart(_ kind: ItemKind, newCards: Bool = true) -> Bool {
            let deck = summary(kind)
            if !newCards { return deck.reviewOnly > 0 }
            return deck.hasResumableWork || deck.due > 0 || deck.newAvailable > 0
        }

        func summary(_ kind: ItemKind) -> SessionEngine.Summary {
            kind == .character ? characters : words
        }

        /// Rough study time for a deck's queue, in whole minutes: about 25 seconds per review
        /// and 36 seconds per new card (its introduction plus the first typed answer).
        func estimatedMinutes(_ kind: ItemKind) -> Int {
            let deck = summary(kind)
            let seconds = deck.due * 25 + deck.newAvailable * 36
            return seconds == 0 ? 0 : max(1, Int((Double(seconds) / 60).rounded()))
        }

        var refreshDate: Date? {
            let dayEnd = Calendar.autoupdatingCurrent.dateInterval(of: .day, for: date)?.end
            return [dayEnd, nextDue].compactMap { $0 }.min()
        }
    }

    private(set) var snapshot: Snapshot?
    private(set) var loadFailed = false

    func refresh(using environment: AppEnvironment) async -> Snapshot? {
        loadFailed = false
        let date = environment.clock.now
        do {
            let characters = try await environment.session.summary(kind: .character, at: date)
            let words = try await environment.session.summary(kind: .word, at: date)
            let streak = try await environment.progress.reviewStreak(asOf: date)
            guard !Task.isCancelled else { return nil }
            let updated = Snapshot(date: date, characters: characters, words: words, streak: streak)
            snapshot = updated
            return updated
        } catch {
            if !Task.isCancelled {
                snapshot = nil
                loadFailed = true
            }
            return nil
        }
    }
}
