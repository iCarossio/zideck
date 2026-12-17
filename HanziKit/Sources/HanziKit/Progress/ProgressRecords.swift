import Foundation
import GRDB

/// The answers, grade and scheduling transition recorded for one review.
public struct ReviewLog: Codable, Equatable, Sendable {
    public var reviewedAt: Date
    public var rating: Rating
    public var pinyinInput: String
    public var meaningInput: String
    public var pinyinVerdict: FieldVerdict
    public var meaningVerdict: FieldVerdict
    public var overridden: Bool
    public var elapsedMS: Int
    public var stateBefore: CardState?
    public var stateAfter: CardState
    public var item: ItemID { stateAfter.item }

    public init(
        reviewedAt: Date,
        rating: Rating,
        pinyinInput: String,
        meaningInput: String,
        pinyinVerdict: FieldVerdict,
        meaningVerdict: FieldVerdict,
        overridden: Bool,
        elapsedMS: Int,
        stateBefore: CardState?,
        stateAfter: CardState
    ) {
        self.reviewedAt = reviewedAt
        self.rating = rating
        self.pinyinInput = pinyinInput
        self.meaningInput = meaningInput
        self.pinyinVerdict = pinyinVerdict
        self.meaningVerdict = meaningVerdict
        self.overridden = overridden
        self.elapsedMS = elapsedMS
        self.stateBefore = stateBefore
        self.stateAfter = stateAfter
    }

    func insert(_ db: Database, id: Int64? = nil) throws {
        let encoder = JSONEncoder()
        let before = String(decoding: try encoder.encode(stateBefore), as: UTF8.self)
        let after = String(decoding: try encoder.encode(stateAfter), as: UTF8.self)
        try db.execute(sql: """
            INSERT INTO review_log (
                id, item_kind, item_key, reviewed_at, rating, pinyin_input, meaning_input,
                pinyin_verdict, meaning_verdict, overridden, elapsed_ms, state_before, state_after
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                id, item.kind, item.key, reviewedAt.timeIntervalSinceReferenceDate, rating,
                pinyinInput, meaningInput, pinyinVerdict, meaningVerdict, overridden, elapsedMS, before, after,
            ])
    }
}

extension ItemKind: DatabaseValueConvertible {}
extension CardStatus: DatabaseValueConvertible {}
extension Rating: DatabaseValueConvertible {}
extension FieldVerdict: DatabaseValueConvertible {}

struct StoredCard: FetchableRecord, Codable, Equatable, Sendable {
    var state: CardState
    var introducedAt: Date?

    init(state: CardState, introducedAt: Date?) {
        self.state = state
        self.introducedAt = introducedAt
    }

    init(row: Row) throws {
        let lastReview: Double? = try row.decode(forColumn: "last_review")
        let introducedAt: Double? = try row.decode(forColumn: "introduced_at")
        self.init(
            state: try CardState(
                item: ItemID(kind: row.decode(forColumn: "item_kind"), key: row.decode(forColumn: "item_key")),
                status: row.decode(forColumn: "status"),
                stability: row.decode(forColumn: "stability"),
                difficulty: row.decode(forColumn: "difficulty"),
                due: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "due")),
                lastReview: lastReview.map(Date.init(timeIntervalSinceReferenceDate:)),
                reps: row.decode(forColumn: "reps"),
                lapses: row.decode(forColumn: "lapses"),
                step: row.decode(forColumn: "step")
            ),
            introducedAt: introducedAt.map(Date.init(timeIntervalSinceReferenceDate:))
        )
    }

    func upsert(_ db: Database, keepIntroduction: Bool) throws {
        // Normal saves retain the first introduction. An import restores the snapshot's timestamp.
        try db.execute(sql: """
            INSERT INTO card_state (
                item_kind, item_key, status, stability, difficulty, due, last_review, reps, lapses, step, introduced_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (item_kind, item_key) DO UPDATE SET
                status = excluded.status,
                stability = excluded.stability,
                difficulty = excluded.difficulty,
                due = excluded.due,
                last_review = excluded.last_review,
                reps = excluded.reps,
                lapses = excluded.lapses,
                step = excluded.step,
                introduced_at = CASE WHEN ? THEN COALESCE(card_state.introduced_at, excluded.introduced_at)
                                     ELSE excluded.introduced_at END
            """, arguments: [
                state.item.kind, state.item.key, state.status, state.stability, state.difficulty,
                state.due.timeIntervalSinceReferenceDate, state.lastReview?.timeIntervalSinceReferenceDate,
                state.reps, state.lapses, state.step, introducedAt?.timeIntervalSinceReferenceDate, keepIntroduction,
            ])
    }
}

struct StoredReview: FetchableRecord, Codable, Equatable, Sendable {
    let id: Int64
    let log: ReviewLog

    init(row: Row) throws {
        let decoder = JSONDecoder()
        let before: String = try row.decode(forColumn: "state_before")
        let after: String = try row.decode(forColumn: "state_after")
        id = try row.decode(forColumn: "id")
        log = try ReviewLog(
            reviewedAt: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "reviewed_at")),
            rating: row.decode(forColumn: "rating"),
            pinyinInput: row.decode(forColumn: "pinyin_input"),
            meaningInput: row.decode(forColumn: "meaning_input"),
            pinyinVerdict: row.decode(forColumn: "pinyin_verdict"),
            meaningVerdict: row.decode(forColumn: "meaning_verdict"),
            overridden: row.decode(forColumn: "overridden"),
            elapsedMS: row.decode(forColumn: "elapsed_ms"),
            stateBefore: decoder.decode(CardState?.self, from: Data(before.utf8)),
            stateAfter: decoder.decode(CardState.self, from: Data(after.utf8))
        )
    }
}

struct StoredFlag: FetchableRecord, Codable, Equatable, Sendable {
    let id: Int64
    let item: ItemID
    let createdAt: Date
    let reason: String

    init(row: Row) throws {
        id = try row.decode(forColumn: "id")
        item = try ItemID(kind: row.decode(forColumn: "item_kind"), key: row.decode(forColumn: "item_key"))
        createdAt = try Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "created_at"))
        reason = try row.decode(forColumn: "reason")
    }

    func insert(_ db: Database) throws {
        try db.execute(sql: """
            INSERT INTO flag (id, item_kind, item_key, created_at, reason) VALUES (?, ?, ?, ?, ?)
            """, arguments: [id, item.kind, item.key, createdAt.timeIntervalSinceReferenceDate, reason])
    }
}

struct ProgressSnapshot: Codable, Equatable, Sendable {
    struct Header: Decodable {
        let schemaVersion: Int
    }

    let schemaVersion: Int
    let settings: UserSettings
    let cardStates: [StoredCard]
    let reviewLog: [StoredReview]
    // Older exports did not contain flags.
    let flags: [StoredFlag]?
}
