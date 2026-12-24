import Foundation

public actor SessionEngine {
    private static let characterBatchSize = 20
    private static let introductionGap = 3

    public struct Activity: Sendable {
        public fileprivate(set) var done = 0
        public fileprivate(set) var total = 0
        public fileprivate(set) var reviewed = 0
        public fileprivate(set) var introduced = 0
        public fileprivate(set) var again = 0
    }

    public struct Summary: Sendable {
        public let due: Int
        public let reviewOnly: Int
        public let newAvailable: Int
        /// New cards `learnMore` can add once today's are used up, at most another day's worth.
        public let moreAvailable: Int
        public let learned: Int
        public let inProgress: Int
        public let total: Int
        public let nextDue: Date?
        /// Always false: word study no longer waits for character progress. Kept until Today stops reading it.
        public let isLocked: Bool
        public let hasResumableWork: Bool
        public let characterBatch: (number: Int, ranks: ClosedRange<Int>)?
    }

    private struct Tally: Codable {
        private let scopeIDs: Set<ItemID>?
        /// Missing in checkpoints saved by older builds, whose count is not continued.
        private let startedAt: Date?
        /// Planned cards that left the queue without being shown here.
        private var retained: Int?
        private var presented: Set<ItemID>?
        private var unfinished: Set<ItemID>
        var reviewed = 0
        var introduced = 0
        var again = 0
        var reviewPlan: Set<ItemID>?

        private enum CodingKeys: String, CodingKey {
            case scopeIDs, startedAt, retained, presented, reviewed, introduced, again, reviewPlan
            case unfinished = "unpassed"
        }

        init(scope: SessionScope, startedAt: Date) {
            if case let .cards(ids) = scope {
                scopeIDs = ids
            } else {
                scopeIDs = nil
            }
            self.startedAt = startedAt
            presented = []
            unfinished = []
        }

        var scope: SessionScope {
            scopeIDs.map { .cards($0) } ?? .all
        }

        var activity: Activity {
            let done = (presented?.subtracting(unfinished).count ?? 0) + (retained ?? 0)
            return Activity(done: done, total: done + unfinished.count, reviewed: reviewed,
                            introduced: introduced, again: again)
        }

        var remaining: Set<ItemID> { unfinished }

        /// Whether a session opened at `now` goes on with this count. A new study day starts its own.
        func continues(in scope: SessionScope, at now: Date, calendar: Calendar) -> Bool {
            guard let startedAt else { return false }
            return self.scope == scope && calendar.isDate(startedAt, inSameDayAs: now)
        }

        /// Queues the cards planned for Study. Those already finished in this count stay finished.
        mutating func planStudy(_ planned: Set<ItemID>) {
            unfinished = planned.subtracting(presented?.subtracting(unfinished) ?? [])
        }

        mutating func present(_ id: ItemID) {
            if presented?.insert(id).inserted == true { unfinished.insert(id) }
        }

        mutating func finish(_ id: ItemID) {
            unfinished.remove(id)
        }

        mutating func excludeUnseenCards(_ ids: Set<ItemID>) {
            unfinished.subtract(ids.subtracting(presented ?? []))
        }

        mutating func finishSession() {
            unfinished.removeAll()
        }

        mutating func planReviews(_ eligible: Set<ItemID>) {
            let previous = reviewPlan ?? []
            unfinished.formIntersection(eligible)
            unfinished.formUnion(eligible.subtracting(previous))
            let planned = previous.union(eligible)
            reviewPlan = planned
            if presented == nil { presented = [] }
            // Total is derived from presented cards. A card that leaves the eligible
            // set is no longer queued, but it stays in the total.
            let queued = (presented ?? []).union(unfinished)
            retained = planned.subtracting(queued).count
        }
    }

    private struct StoredCheckpoint: Codable {
        var session: SessionCheckpoint
        var deferredIntroduction: SessionCheckpoint.Presentation?
        var tally: Tally?

        private enum CodingKeys: String, CodingKey {
            case deferredIntroduction
            case tally
        }

        init(session: SessionCheckpoint, deferredIntroduction: SessionCheckpoint.Presentation? = nil,
             tally: Tally? = nil) {
            self.session = session
            self.deferredIntroduction = deferredIntroduction
            self.tally = tally
        }

        init(payload: Data?) throws {
            self = try payload.map { try JSONDecoder().decode(Self.self, from: $0) }
                ?? Self(session: SessionCheckpoint())
        }

        /// Whether the session was left with a card open or waiting to come back.
        func hasWork(available: Set<ItemID>, states: [ItemID: CardState], now: Date) -> Bool {
            session.current != nil || deferredIntroduction != nil
                || session.followUps.contains { available.contains($0.id) }
                || session.known.contains { id in
                    guard available.contains(id), let state = states[id] else { return false }
                    return state.status == .learning && state.due <= now
                }
        }

        init(from decoder: any Decoder) throws {
            session = try SessionCheckpoint(from: decoder)
            let values = try decoder.container(keyedBy: CodingKeys.self)
            deferredIntroduction = try values.decodeIfPresent(
                SessionCheckpoint.Presentation.self, forKey: .deferredIntroduction
            )
            tally = try values.decodeIfPresent(Tally.self, forKey: .tally)
        }

        func encode(to encoder: any Encoder) throws {
            // Keep the existing checkpoint fields at the top level.
            try session.encode(to: encoder)
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encodeIfPresent(deferredIntroduction, forKey: .deferredIntroduction)
            try values.encodeIfPresent(tally, forKey: .tally)
        }
    }

    private struct Run {
        let session: Session
        let available: Set<ItemID>
        let characterBatchIDs: Set<ItemID>?
        var states: [ItemID: CardState]
        var due: ArraySlice<CardState>
        var new: ArraySlice<ContentRow>
        var checkpoint: SessionCheckpoint
        var payload: Data?
        var deferredIntroduction: SessionCheckpoint.Presentation?
        var replayIntroduction = false
        var dailyLimitReached = false
        var tally: Tally

        var kind: ItemKind { session.kind }
    }

    private let content: ContentStore
    private let progress: ProgressStore
    private let fsrs: FSRS
    private let clock: any Clock
    private let meaningMatcher: MeaningMatcher

    private var active: Run?
    private var completed = Activity()
    private var inputs: (pinyin: String, meaning: String)?
    private var ranked: [ItemKind: [ContentRow]] = [:]

    public init(
        content: ContentStore,
        progress: ProgressStore,
        fsrs: FSRS = FSRS(),
        clock: any Clock = SystemClock(),
        meaningMatcher: MeaningMatcher = MeaningMatcher()
    ) {
        self.content = content
        self.progress = progress
        self.fsrs = fsrs
        self.clock = clock
        self.meaningMatcher = meaningMatcher
    }

    public func summary(
        kind: ItemKind,
        scope: SessionScope = .all,
        at date: Date? = nil
    ) throws -> Summary {
        let now = date ?? clock.now
        let saved = try progress.sessionProgress(kind: kind, now: now)
        let rows = rankedRows(kind: kind, scope: scope)
        let available = Set(rows.map(\.id))
        let stored = try restoredCheckpoint(
            kind: kind, scope: scope, saved: saved, available: available, now: now
        )
        let checkpoint = stored.session
        let new = pickNewCards(
            rows: rows, progress: saved, scope: scope, limit: saved.remainingNewCards,
            characterBatch: checkpoint.characterBatch
        )
        let more = saved.remainingNewCards > 0 ? [] : pickNewCards(
            rows: rows, progress: saved, scope: scope, limit: saved.settings.newCardsPerDay(kind),
            characterBatch: checkpoint.characterBatch
        )
        let scheduled = saved.states.values.filter { $0.status != .new && available.contains($0.item) }
        let ready = try readyIDs(states: saved.states, available: available, now: now)
        var characterBatch: (number: Int, ranks: ClosedRange<Int>)?
        if kind == .character, let first = new.first, let last = ranked[kind]?.last {
            let batch = Self.characterBatch(for: first)
            let start = batch * Self.characterBatchSize + 1
            characterBatch = (batch + 1, start...min(start + Self.characterBatchSize - 1, last.rank))
        }
        let learned = scheduled.count { $0.status == .learned }
        return Summary(
            due: ready.count,
            reviewOnly: ready.count,
            newAvailable: new.count,
            moreAvailable: more.count,
            learned: learned,
            inProgress: scheduled.count - learned,
            total: rows.count,
            nextDue: scheduled.lazy.map(\.due).filter { $0 > now }.min(),
            isLocked: false,
            hasResumableWork: stored.hasWork(available: available, states: saved.states, now: now),
            characterBatch: characterBatch
        )
    }

    /// Lets the learner go past the daily limit: adds the summary's `moreAvailable` new cards to today's.
    /// Does nothing while today's new cards are not used up.
    public func learnMore(kind: ItemKind) throws {
        let count = try summary(kind: kind).moreAvailable
        if count > 0 { try progress.allowMoreNewCards(count, kind: kind, on: clock.now) }
    }

    @discardableResult
    public func start(kind: ItemKind, scope: SessionScope = .all, newCards: Bool = true) throws -> Session {
        let now = clock.now
        let saved = try progress.sessionProgress(kind: kind, now: now, newCards: newCards)
        let rows = rankedRows(kind: kind, scope: scope)
        let available = Set(rows.map(\.id))
        let ready = try readyIDs(states: saved.states, available: available, now: now)
        let eligibleReviews = newCards ? [] : ready
        let storedCheckpoint = try restoredCheckpoint(
            kind: kind, scope: scope, saved: saved, available: newCards ? available : eligibleReviews, now: now
        )
        var checkpoint = storedCheckpoint.session
        // The count goes on only while there is a session to resume. Otherwise it starts from the first card.
        let resumedTally = storedCheckpoint.hasWork(available: available, states: saved.states, now: now)
            ? storedCheckpoint.tally.flatMap { $0.continues(in: scope, at: now, calendar: progress.calendar) ? $0 : nil }
            : nil
        if resumedTally == nil {
            // Pending reviews carry over to a new session, but a miss belongs to the session it was made in.
            for index in checkpoint.followUps.indices { checkpoint.followUps[index].afterMistake = nil }
            checkpoint.current?.isRetryAfterMistake = nil
        }

        let pending = Set(checkpoint.followUps.map(\.id) + checkpoint.known)
        var tally = resumedTally ?? Tally(scope: scope, startedAt: now)
        if !newCards {
            tally.planReviews(eligibleReviews)
            if let current = checkpoint.current { tally.present(current.id) }
        }
        let due = pickDueCards(
            states: saved.states,
            available: (newCards ? ready : tally.remaining.intersection(ready)).subtracting(pending)
        ).filter { $0.item != checkpoint.current?.id }
        let limit = newCards ? saved.remainingNewCards : 0
        let new = pickNewCards(
            rows: rows, progress: saved, scope: scope, limit: limit, characterBatch: checkpoint.characterBatch
        )
        if kind == .character, checkpoint.characterBatch == nil, let first = new.first {
            checkpoint.characterBatch = Self.characterBatch(for: first)
            checkpoint.characterBatchScope = scope == .all ? nil : available
        }
        let characterBatchIDs = checkpoint.characterBatch.map { batch in
            Set(rows.lazy.filter { Self.characterBatch(for: $0) == batch }.map(\.id))
        }

        let session = Session(kind: kind, scope: scope, newCards: newCards)
        var run = Run(
            session: session,
            available: newCards ? available : eligibleReviews,
            characterBatchIDs: characterBatchIDs,
            states: saved.states,
            due: due[...],
            new: new[...],
            checkpoint: checkpoint,
            payload: saved.checkpoint,
            deferredIntroduction: storedCheckpoint.deferredIntroduction,
            replayIntroduction: checkpoint.current?.kind == .introduction,
            tally: tally
        )
        if newCards { run.tally.planStudy(plannedCards(in: run, limit: limit)) }
        try persist(&run)
        active = run
        inputs = nil
        return session
    }

    private func plannedCards(in run: Run, limit: Int) -> Set<ItemID> {
        var planned = Set(run.due.map(\.item))
        planned.formUnion(run.checkpoint.followUps.lazy.map(\.id).filter { run.available.contains($0) })
        if let id = run.checkpoint.current?.id { planned.insert(id) }
        if let id = run.deferredIntroduction?.id { planned.insert(id) }

        let known = run.checkpoint.known.filter { isEligibleKnown($0, in: run) && !planned.contains($0) }
        let knownNew = known.filter { (run.states[$0]?.status ?? .new) == .new }
        let knownQuizzes = knownNew.prefix(limit)
        planned.formUnion(known.filter { run.states[$0]?.status == .learning })
        planned.formUnion(knownQuizzes)
        let newIDs = run.new.lazy.map(\.id).filter { !planned.contains($0) }
        let introductions = Array(newIDs.prefix(limit - knownQuizzes.count))
        planned.formUnion(introductions)
        return planned
    }

    private func restoredCheckpoint(
        kind: ItemKind, scope: SessionScope, saved: SessionProgress, available: Set<ItemID>, now: Date
    ) throws -> StoredCheckpoint {
        var stored = try StoredCheckpoint(payload: saved.checkpoint)
        stored.deferredIntroduction = try restoredFirstPresentation(
            stored.deferredIntroduction, saved: saved, available: available, now: now
        )
        if let current = stored.session.current, current.kind != .quiz {
            stored.session.current = try restoredFirstPresentation(
                current, saved: saved, available: available, now: now
            )
        }
        let pendingIntroductions = Set([stored.session.current, stored.deferredIntroduction]
            .compactMap { $0?.kind == .introduction ? $0?.id : nil })
        try stored.session.followUps.removeAll { followUp in
            guard let state = saved.states[followUp.id] else { return true }
            if followUp.retryDate != nil {
                // Only misses are retried, including one repeated by the other study mode since it was
                // queued. Older builds also queued minute steps after a pass.
                return try !isOutstandingMiss(state)
            }
            return !pendingIntroductions.contains(followUp.id) && (state.status != .learning || state.reps != 0)
        }
        stored.session.known.removeAll { id in
            guard let state = saved.states[id] else { return false }
            return state.status != .new && (state.status != .learning || state.reps != 0)
        }
        if let current = stored.session.current {
            if try !available.contains(current.id) || saved.states[current.id] != current.state
                || isFuturePass(current.state, now: now) {
                stored.session.current = nil
            } else if kind == .word, current.kind == .introduction,
                      scope != .all || (stored.tally?.scope ?? .all) != scope {
                // A word introduction reopened in a scoped session, or in another scope than the one
                // it was left open in, waits until the due reviews in this scope are done.
                stored.deferredIntroduction = current
                stored.session.current = nil
            }
        }
        return stored
    }

    private func restoredFirstPresentation(
        _ presentation: SessionCheckpoint.Presentation?, saved: SessionProgress, available: Set<ItemID>, now: Date
    ) throws -> SessionCheckpoint.Presentation? {
        guard var presentation, available.contains(presentation.id),
              let state = saved.states[presentation.id], state.status != .new,
              try !isFuturePass(state, now: now) else { return nil }
        // Review only can grade the card while Study still has its introduction or known quiz open.
        presentation.state = state
        return presentation
    }

    /// A card whose latest rating is Again. It stays ready even if an older build delayed it by minutes.
    private func isOutstandingMiss(_ state: CardState) throws -> Bool {
        guard state.status == .learning || state.status == .lapsed else { return false }
        return try progress.ratingHistory(for: state.item).last?.rating == .again
    }

    /// A card passed until a later date, which no saved presentation may bring back early.
    private func isFuturePass(_ state: CardState, now: Date) throws -> Bool {
        try state.reps > 0 && state.due > now && !isOutstandingMiss(state)
    }

    /// The introduction advances on the next call. A quiz stays current until committed.
    public func next() throws -> Step? {
        guard var run = active else { return nil }
        if let current = run.checkpoint.current {
            if current.kind != .introduction || run.replayIntroduction {
                let item = try loadItem(current.id)
                run.replayIntroduction = false
                active = run
                return current.step(for: item)
            }
            run.checkpoint.current = nil
        }

        let now = clock.now
        while let (id, kind) = selectNext(in: &run) {
            let item = try loadItem(id)
            let previous = run.states[id]
            let isNew = previous == nil || previous?.status == .new
            var state = previous ?? CardState(item: id)
            var update: SessionCardUpdate?
            if isNew {
                state.status = .learning
                state.due = now
                update = SessionCardUpdate(previous: previous, state: state, introducedAt: now)
            }

            var presented = run
            presented.tally.present(id)
            if isNew {
                presented.tally.introduced += 1
            }
            let current: SessionCheckpoint.Presentation
            if kind == .introduction, let deferred = presented.deferredIntroduction, deferred.id == id {
                current = deferred
                presented.deferredIntroduction = nil
            } else {
                let followUp = presented.checkpoint.followUps.first { $0.id == id }
                current = SessionCheckpoint.Presentation(
                    kind: kind, state: state, shownAt: now,
                    isRetryAfterMistake: kind == .quiz && followUp?.afterMistake == true ? true : nil
                )
                presented.checkpoint.shown += 1
                if kind == .introduction {
                    presented.checkpoint.followUps.append(.init(
                        id: id,
                        timing: .afterSteps(presented.checkpoint.shown + Self.introductionGap)
                    ))
                }
            }
            presented.checkpoint.current = current
            presented.states[id] = state
            do {
                try persist(&presented, update: update)
            } catch SessionEngineError.dailyLimitReached {
                run.dailyLimitReached = true
                run.tally.excludeUnseenCards(Set(run.new.map(\.id) + run.checkpoint.known + [id]))
                continue
            }
            active = presented
            inputs = nil
            return current.step(for: item)
        }

        if run.session.newCards, run.session.scope == .all
            || run.checkpoint.characterBatchScope?.isSubset(of: run.available) == true {
            // Only a scope that covers the batch's original scope can finish it.
            run.checkpoint.characterBatch = nil
            run.checkpoint.characterBatchScope = nil
        }
        try persist(&run, keepingTally: false)
        run.tally.finishSession()
        completed = run.tally.activity
        active = nil
        inputs = nil
        return nil
    }

    /// Whether the presented quiz is a card rated Again earlier in this session and now shown again.
    /// A card first seen in the session, or resumed from a stored learning state, is not.
    public var isRetryAfterMistake: Bool {
        guard let current = active?.checkpoint.current, current.kind != .introduction else { return false }
        return current.isRetryAfterMistake == true
    }

    /// Counts a planned card once it passes or has no further attempts in this session.
    public func sessionProgress() -> Activity {
        active?.tally.activity ?? completed
    }

    /// Whole study days until each rating's due date, in seconds. A miss is 0.
    public func gradeIntervals(for item: Item) throws -> [Rating: TimeInterval] {
        let current = try presentedQuiz(for: item.id)
        let now = clock.now
        let history = try progress.ratingHistory(for: item.id)
        let calendar = CalendarReviews(calendar: progress.calendar)
        return Dictionary(uniqueKeysWithValues: Rating.allCases.map { rating in
            let due = nextState(for: current, rating: rating, now: now, history: history).due
            return (rating, TimeInterval(calendar.scheduledDays(from: now, to: due)) * 86_400)
        })
    }

    /// The grade offered first when learners rate themselves: Hard for a card missed the last time it was
    /// answered, Easy for one that a Good answer now makes learned, otherwise Good.
    public func suggestedRating(for item: Item) throws -> Rating {
        let state = try presentedQuiz(for: item.id).state
        if try isOutstandingMiss(state) { return .hard }
        let passed = fsrs.next(state: state, rating: .good, now: clock.now)
        return state.status != .learned && passed.status == .learned ? .easy : .good
    }

    public func answer(item: Item, pinyin: String, meaning: String) -> AnswerVerdict {
        let sound = Pinyin.check(input: pinyin, accepted: item.pronunciations)
        // CC-CEDICT can group short alternatives in one gloss, separated by semicolons.
        // Keep the full gloss and also let the matcher compare each alternative on its own.
        let glosses = item.glosses.flatMap { gloss in
            let alternatives = TextNormalizer.removingParentheticals(gloss.text).split(separator: ";")
            guard alternatives.count > 1 else { return [gloss] }
            return [gloss] + alternatives.map { Gloss(lang: gloss.lang, text: String($0), isPrimary: gloss.isPrimary) }
        }
        let definition = meaningMatcher.check(answer: meaning, glosses: glosses)
        if let current = active?.checkpoint.current, current.id == item.id, current.kind != .introduction {
            inputs = (pinyin, meaning)
        }
        return AnswerVerdict(
            pinyin: sound.verdict,
            meaning: definition.verdict,
            note: sound.note,
            toneMismatchSyllables: sound.toneMismatchSyllables,
            matchedPronunciation: sound.matchedPronunciation
        )
    }

    public func commit(
        item: Item,
        verdict: AnswerVerdict,
        rating: Rating,
        overridden: Bool
    ) throws {
        try commit(id: item.id, verdict: verdict, rating: rating, overridden: overridden, inputs: inputs)
    }

    /// Grades the current quiz without matching or storing typed answers.
    public func selfGrade(_ rating: Rating) throws {
        guard let id = active?.checkpoint.current?.id else { throw SessionEngineError.sessionChanged }
        let verdict = AnswerVerdict(pinyin: .selfRated, meaning: .selfRated)
        try commit(id: id, verdict: verdict, rating: rating, overridden: false, inputs: nil)
    }

    private func commit(
        id: ItemID,
        verdict: AnswerVerdict,
        rating: Rating,
        overridden: Bool,
        inputs: (pinyin: String, meaning: String)?
    ) throws {
        guard var run = active else {
            throw SessionEngineError.quizNotPresented(id)
        }
        let current = try presentedQuiz(for: id)
        let now = clock.now
        let before = current.state
        let history = try progress.ratingHistory(for: id)
        let after = nextState(for: current, rating: rating, now: now, history: history)

        let log = ReviewLog(
            reviewedAt: now,
            rating: rating,
            pinyinInput: inputs?.pinyin ?? "",
            meaningInput: inputs?.meaning ?? "",
            pinyinVerdict: verdict.pinyin,
            meaningVerdict: verdict.meaning,
            overridden: overridden,
            elapsedMS: Int(max(0, now.timeIntervalSince(current.shownAt)) * 1_000),
            stateBefore: before,
            stateAfter: after
        )

        run.checkpoint.followUps.removeAll { $0.id == id }
        run.checkpoint.known.removeAll { $0 == id }
        if rating == .again {
            run.checkpoint.followUps.append(.init(
                id: id, timing: .at(after.due), afterMistake: true
            ))
        }
        run.checkpoint.current = nil
        run.states[id] = after
        run.tally.reviewed += 1
        if rating == .again {
            run.tally.again += 1
        }
        if rating != .again {
            run.tally.finish(id)
        }
        try persist(&run, update: .init(previous: before, state: after, log: log))
        active = run
        self.inputs = nil
    }

    private func presentedQuiz(for id: ItemID) throws -> SessionCheckpoint.Presentation {
        guard let current = active?.checkpoint.current, current.id == id, current.kind != .introduction else {
            throw SessionEngineError.quizNotPresented(id)
        }
        return current
    }

    private func nextState(
        for current: SessionCheckpoint.Presentation, rating: Rating, now: Date,
        history: [CalendarReviews.PastRating]
    ) -> CardState {
        var state = fsrs.next(state: current.state, rating: rating, now: now)
        state.due = CalendarReviews(calendar: progress.calendar).schedule(
            rating: rating, now: now, previous: current.state, history: history
        ).due
        state.step = 0
        if rating == .again {
            let prior = current.state.status
            state.status = prior == .review || prior == .learned || prior == .lapsed ? .lapsed : .learning
        }
        return state
    }

    /// Queues a first quiz without displaying the answer. Starting a session
    /// applies its scope, the character batch, and the daily allowance.
    public func markKnown(item: Item) throws {
        let kind = item.id.kind
        let saved = try progress.sessionProgress(kind: kind, now: clock.now)
        guard (saved.states[item.id]?.status ?? .new) == .new else { return }
        _ = try loadItem(item.id)

        if var run = active, run.kind == kind, run.session.newCards {
            guard !run.checkpoint.known.contains(item.id) else { return }
            run.checkpoint.known.append(item.id)
            try persist(&run)
            active = run
        } else {
            var checkpoint = try StoredCheckpoint(payload: saved.checkpoint)
            guard !checkpoint.session.known.contains(item.id) else { return }
            checkpoint.session.known.append(item.id)
            _ = try persist(kind: kind, checkpoint: checkpoint, replacing: saved.checkpoint)
        }
    }

    /// Whether a new card waits in the study queue for the first quiz that markKnown queued.
    public func isKnownQueued(_ id: ItemID) throws -> Bool {
        let saved = try progress.sessionProgress(kind: id.kind, now: clock.now)
        guard (saved.states[id]?.status ?? .new) == .new else { return false }
        if let run = active, run.kind == id.kind, run.session.newCards {
            return run.checkpoint.known.contains(id)
        }
        return try StoredCheckpoint(payload: saved.checkpoint).session.known.contains(id)
    }

    /// Introduced cards that are due, plus outstanding misses.
    private func readyIDs(
        states: [ItemID: CardState], available: Set<ItemID>, now: Date
    ) throws -> Set<ItemID> {
        Set(try states.values.filter { state in
            guard available.contains(state.item), state.status != .new else { return false }
            return try state.due <= now || isOutstandingMiss(state)
        }.map(\.item))
    }

    private func pickDueCards(states: [ItemID: CardState], available: Set<ItemID>) -> [CardState] {
        states.values
            .filter { available.contains($0.item) }
            .sorted { ($0.due, $0.item.key) < ($1.due, $1.item.key) }
    }

    func pickNewCards(
        rows: [ContentRow],
        progress: SessionProgress,
        scope: SessionScope,
        limit: Int,
        characterBatch: Int? = nil
    ) -> [ContentRow] {
        guard limit > 0 else { return [] }
        var cards: [ContentRow] = []
        var batch = characterBatch
        for row in rows where scope.includes(row.id) && (progress.states[row.id]?.status ?? .new) == .new {
            if row.id.kind == .character {
                let rowBatch = Self.characterBatch(for: row)
                let activeBatch = batch ?? rowBatch
                if rowBatch < activeBatch { continue }
                if rowBatch > activeBatch { break }
                batch = activeBatch
            }
            cards.append(row)
            if cards.count == limit { break }
        }
        return cards
    }

    private static func characterBatch(for row: ContentRow) -> Int {
        (row.rank - 1) / characterBatchSize
    }

    private func selectNext(
        in run: inout Run
    ) -> (ItemID, SessionCheckpoint.Presentation.Kind)? {
        let followUps = run.checkpoint.followUps.filter { run.available.contains($0.id) }
        // A miss is due at once but waits for other ready work.
        let retry = followUps.first { $0.retryDate != nil }
        if let due = run.due.popFirst() { return (due.item, .quiz) }
        guard run.session.newCards else { return retry.map { ($0.id, .quiz) } }

        if let introduction = run.deferredIntroduction { return (introduction.id, .introduction) }

        if let known = run.checkpoint.known.first(where: { isEligibleKnown($0, in: run) }) {
            return (known, .knownQuiz)
        }

        let spaced = followUps.first { $0.isSpaced(after: run.checkpoint.shown) }
        if !run.dailyLimitReached {
            // Leave enough introductions and quizzes to space the last few cards.
            if run.new.count > Self.introductionGap, let spaced { return (spaced.id, .quiz) }
            while let row = run.new.popFirst() {
                if (run.states[row.id]?.status ?? .new) == .new {
                    return (row.id, .introduction)
                }
            }
        }
        return (spaced ?? followUps.first { $0.retryDate == nil } ?? retry).map { ($0.id, .quiz) }
    }

    private func isEligibleKnown(_ id: ItemID, in run: Run) -> Bool {
        guard run.available.contains(id) else { return false }
        if let state = run.states[id], state.status == .learning { return state.due <= clock.now }
        guard run.characterBatchIDs?.contains(id) ?? true else { return false }
        return !run.dailyLimitReached && (run.states[id]?.status ?? .new) == .new
    }

    private func rankedRows(kind: ItemKind, scope: SessionScope) -> [ContentRow] {
        if ranked[kind] == nil {
            ranked[kind] = kind == .character
                ? content.characters(range: 1...Int.max)
                : content.words(range: 1...Int.max)
        }
        return (ranked[kind] ?? []).filter { scope.includes($0.id) }
    }

    private func loadItem(_ id: ItemID) throws -> Item {
        guard let item = content.item(id) else { throw SessionEngineError.contentUnavailable(id) }
        return item
    }

    private func persist(_ run: inout Run, update: SessionCardUpdate? = nil, keepingTally: Bool = true) throws {
        run.payload = try persist(
            kind: run.kind,
            newCards: run.session.newCards,
            checkpoint: StoredCheckpoint(
                session: run.checkpoint,
                deferredIntroduction: run.deferredIntroduction,
                tally: keepingTally ? run.tally : nil
            ),
            replacing: run.payload,
            update: update
        )
    }

    private func persist(
        kind: ItemKind,
        newCards: Bool = true,
        checkpoint: StoredCheckpoint,
        replacing previous: Data?,
        update: SessionCardUpdate? = nil
    ) throws -> Data {
        var checkpoint = checkpoint
        checkpoint.session.revision = UUID()
        let payload = try JSONEncoder().encode(checkpoint)
        try progress.saveSessionCheckpoint(kind: kind, newCards: newCards, replacing: previous, with: payload, update: update)
        return payload
    }
}
