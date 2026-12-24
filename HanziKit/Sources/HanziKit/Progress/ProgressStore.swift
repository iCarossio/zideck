import Foundation
import GRDB

public enum ProgressStoreError: Error, Equatable {
    case reviewDoesNotMatchState
    case unsupportedSchemaVersion(Int)
}

/// The learner's local progress. GRDB serializes writes and provides a consistent snapshot for reads.
public struct ProgressStore: Sendable {
    private static let schemaVersion = 1
    private let database: DatabaseQueue
    private let clock: any Clock
    let calendar: Calendar

    public init(clock: any Clock = SystemClock(), calendar: Calendar = .autoupdatingCurrent) throws {
        try self.init(database: DatabaseQueue(), clock: clock, calendar: calendar)
    }

    public init(
        path: String,
        clock: any Clock = SystemClock(),
        calendar: Calendar = .autoupdatingCurrent
    ) throws {
        try self.init(database: DatabaseQueue(path: path), clock: clock, calendar: calendar)
    }

    private init(database: DatabaseQueue, clock: any Clock, calendar: Calendar) throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE card_state (
                    item_kind TEXT NOT NULL,
                    item_key TEXT NOT NULL,
                    status TEXT NOT NULL,
                    stability REAL NOT NULL,
                    difficulty REAL NOT NULL,
                    due REAL NOT NULL,
                    last_review REAL,
                    reps INTEGER NOT NULL,
                    lapses INTEGER NOT NULL,
                    step INTEGER NOT NULL,
                    introduced_at REAL,
                    PRIMARY KEY (item_kind, item_key)
                );
                CREATE INDEX card_state_due ON card_state (item_kind, due, item_key);
                CREATE INDEX card_state_introduced ON card_state (item_kind, introduced_at);

                CREATE TABLE review_log (
                    id INTEGER PRIMARY KEY,
                    item_kind TEXT NOT NULL,
                    item_key TEXT NOT NULL,
                    reviewed_at REAL NOT NULL,
                    rating INTEGER NOT NULL,
                    pinyin_input TEXT NOT NULL,
                    meaning_input TEXT NOT NULL,
                    pinyin_verdict TEXT NOT NULL,
                    meaning_verdict TEXT NOT NULL,
                    overridden INTEGER NOT NULL,
                    elapsed_ms INTEGER NOT NULL CHECK (elapsed_ms >= 0),
                    state_before TEXT NOT NULL,
                    state_after TEXT NOT NULL
                );
                CREATE TABLE flag (
                    id INTEGER PRIMARY KEY,
                    item_kind TEXT NOT NULL,
                    item_key TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    reason TEXT NOT NULL
                );
                CREATE TABLE setting (
                    key TEXT NOT NULL PRIMARY KEY,
                    value TEXT NOT NULL
                );
                """)
        }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: """
                CREATE TABLE session_checkpoint (
                    item_kind TEXT NOT NULL PRIMARY KEY,
                    payload BLOB NOT NULL
                )
                """)
        }
        migrator.registerMigration("v3") { db in
            try db.execute(sql: "CREATE INDEX review_log_reviewed_at ON review_log (reviewed_at)")
        }
        migrator.registerMigration("v4") { db in
            try db.execute(sql: """
                CREATE TABLE review_only_checkpoint (
                    item_kind TEXT NOT NULL PRIMARY KEY,
                    payload BLOB NOT NULL
                )
                """)
        }
        migrator.registerMigration("v5") { db in
            try db.execute(sql: "CREATE INDEX review_log_item_history ON review_log (item_kind, item_key, reviewed_at, id)")
        }
        try migrator.migrate(database)
        self.database = database
        self.clock = clock
        self.calendar = calendar
    }

    func ratingHistory(for item: ItemID) throws -> [CalendarReviews.PastRating] {
        try database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT reviewed_at, rating FROM review_log
                WHERE item_kind = ? AND item_key = ? ORDER BY reviewed_at, id
                """, arguments: [item.kind, item.key]).map { row in
                    CalendarReviews.PastRating(
                        reviewedAt: Date(timeIntervalSinceReferenceDate: try row.decode(forColumn: "reviewed_at")),
                        rating: try row.decode(forColumn: "rating")
                    )
                }
        }
    }

    /// Opens the application's durable, backup-eligible progress database.
    public static func applicationStore(
        clock: any Clock = SystemClock(),
        calendar: Calendar = .autoupdatingCurrent
    ) throws -> ProgressStore {
        try openApplicationDatabase(at: applicationDatabaseURL(), clock: clock, calendar: calendar)
    }

    public static func applicationDatabaseURL() throws -> URL {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        return support.appendingPathComponent("Hanzi", isDirectory: true)
            .appendingPathComponent("progress.sqlite", isDirectory: false)
    }

    static func openApplicationDatabase(
        at url: URL,
        clock: any Clock = SystemClock(),
        calendar: Calendar = .autoupdatingCurrent
    ) throws -> ProgressStore {
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var backup = URLResourceValues()
        backup.isExcludedFromBackup = false
        try directory.setResourceValues(backup)

        let store = try ProgressStore(path: url.path, clock: clock, calendar: calendar)
        var file = url
        try file.setResourceValues(backup)
        return store
    }

    public func state(for item: ItemID) async throws -> CardState? {
        try await database.read { db in
            try StoredCard.fetchOne(db, sql: """
                SELECT * FROM card_state WHERE item_kind = ? AND item_key = ?
                """, arguments: [item.kind.rawValue, item.key])?.state
        }
    }

    public func states(kind: ItemKind) async throws -> [CardState] {
        try await database.read { db in
            try StoredCard.fetchAll(db, sql: """
                SELECT * FROM card_state WHERE item_kind = ? ORDER BY item_key
                """, arguments: [kind.rawValue]).map(\.state)
        }
    }

    /// The introduction date is recorded on the first transition out of New.
    public func save(state: CardState, log: ReviewLog? = nil) async throws {
        if let log {
            guard log.stateAfter == state, (log.stateBefore?.item ?? state.item) == state.item else {
                throw ProgressStoreError.reviewDoesNotMatchState
            }
        }
        let introducedAt = state.status == .new ? nil : (log?.reviewedAt ?? clock.now)
        try await database.write { db in
            try StoredCard(state: state, introducedAt: introducedAt).upsert(db, keepIntroduction: true)
            if let log {
                try log.insert(db)
            }
        }
    }

    /// Returns due states for current content IDs in due order, up to the limit.
    public func dueCards(
        kind: ItemKind,
        now: Date,
        limit: Int,
        availableIDs: Set<ItemID>
    ) async throws -> [CardState] {
        guard limit > 0, !availableIDs.isEmpty else { return [] }
        return try await database.read { db in
            let query = """
                SELECT * FROM card_state
                WHERE item_kind = ? AND due <= ? AND status <> ?
                ORDER BY due, item_key
                """
            let arguments: StatementArguments = [kind, now.timeIntervalSinceReferenceDate, CardStatus.new]
            let rows = try StoredCard.fetchCursor(db, sql: query, arguments: arguments)
            var cards: [CardState] = []
            while cards.count < limit, let card = try rows.next()?.state {
                if availableIDs.contains(card.item) {
                    cards.append(card)
                }
            }
            return cards
        }
    }

    /// Counts persisted cards, with zero for statuses absent from this deck's progress.
    public func counts(kind: ItemKind) async throws -> [CardStatus: Int] {
        try await database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT status, COUNT(*) AS count FROM card_state WHERE item_kind = ? GROUP BY status
                """, arguments: [kind.rawValue])
            var counts = Dictionary(uniqueKeysWithValues: CardStatus.allCases.map { ($0, 0) })
            for row in rows {
                counts[try row.decode(forColumn: "status")] = try row.decode(forColumn: "count")
            }
            return counts
        }
    }

    public func introducedCharacterIDs() async throws -> Set<ItemID> {
        try await database.read { db in try Self.introducedCharacterIDs(in: db) }
    }

    /// Counts consecutive local review days across both decks. Today's streak can
    /// still be continued if the most recent review was yesterday.
    public func reviewStreak(asOf now: Date) async throws -> Int {
        let calendar = calendar
        let lastReviewTime = now.timeIntervalSinceReferenceDate
        return try await database.read { db in
            let reviews = try Double.fetchCursor(db, sql: """
                SELECT reviewed_at FROM review_log WHERE reviewed_at <= ? ORDER BY reviewed_at DESC
                """, arguments: [lastReviewTime])
            guard var day = calendar.dateInterval(of: .day, for: now) else { return 0 }
            var streak = 0
            while let timestamp = try reviews.next() {
                let review = Date(timeIntervalSinceReferenceDate: timestamp)
                if review >= day.end { continue }
                if review < day.start, streak == 0,
                   let yesterday = calendar.dateInterval(of: .day, for: day.start.addingTimeInterval(-1)) {
                    day = yesterday
                }
                guard review >= day.start else { break }
                streak += 1
                guard let previous = calendar.dateInterval(of: .day, for: day.start.addingTimeInterval(-1)) else {
                    break
                }
                day = previous
            }
            return streak
        }
    }

    /// Counts introduced cards across both decks, flags, and overridden reviews in one snapshot.
    public func activityCounts() async throws -> (introduced: Int, flags: Int, overrides: Int) {
        try await database.read { db in
            let introduced = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM card_state WHERE introduced_at IS NOT NULL
                """) ?? 0
            let flags = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM flag") ?? 0
            let overrides = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM review_log WHERE overridden = 1") ?? 0
            return (introduced, flags, overrides)
        }
    }

    /// Counts all reviews and flags across both decks in one snapshot.
    public func backupCounts() async throws -> (reviews: Int, flags: Int) {
        try await database.read { db in
            let reviews = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM review_log") ?? 0
            let flags = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM flag") ?? 0
            return (reviews, flags)
        }
    }

    public func newCardsIntroduced(kind: ItemKind, on day: Date) async throws -> Int {
        try await database.read { db in try newCardsIntroduced(kind: kind, on: day, in: db) }
    }

    func sessionProgress(kind: ItemKind, now: Date, newCards: Bool = true) throws -> SessionProgress {
        try database.read { db in
            let cards = try StoredCard.fetchAll(db, sql: """
                SELECT * FROM card_state WHERE item_kind = ?
                """, arguments: [kind])
            return try SessionProgress(
                states: Dictionary(uniqueKeysWithValues: cards.map { ($0.state.item, $0.state) }),
                remainingNewCards: remainingNewCards(kind: kind, on: now, in: db),
                settings: Self.readSettings(db),
                checkpoint: Self.sessionCheckpoint(kind: kind, newCards: newCards, in: db)
            )
        }
    }

    func saveSessionCheckpoint(
        kind: ItemKind,
        newCards: Bool,
        replacing previous: Data?,
        with payload: Data,
        update: SessionCardUpdate? = nil
    ) throws {
        try database.write { db in
            guard try Self.sessionCheckpoint(kind: kind, newCards: newCards, in: db) == previous else {
                throw SessionEngineError.sessionChanged
            }
            if let update {
                let id = update.state.item
                let stored = try StoredCard.fetchOne(db, sql: """
                    SELECT * FROM card_state WHERE item_kind = ? AND item_key = ?
                    """, arguments: [id.kind, id.key])
                guard stored?.state == update.previous else {
                    throw SessionEngineError.sessionChanged
                }
                if let date = update.introducedAt, stored?.introducedAt == nil {
                    guard try remainingNewCards(kind: kind, on: date, in: db) > 0 else {
                        throw SessionEngineError.dailyLimitReached
                    }
                }
                try StoredCard(state: update.state, introducedAt: update.introducedAt)
                    .upsert(db, keepIntroduction: true)
                try update.log?.insert(db)
            }
            try db.execute(sql: """
                INSERT INTO \(Self.checkpointTable(newCards: newCards)) (item_kind, payload) VALUES (?, ?)
                ON CONFLICT (item_kind) DO UPDATE SET payload = excluded.payload
                """, arguments: [kind, payload])
        }
    }

    private static func checkpointTable(newCards: Bool) -> String {
        newCards ? "session_checkpoint" : "review_only_checkpoint"
    }

    private static func sessionCheckpoint(kind: ItemKind, newCards: Bool, in db: Database) throws -> Data? {
        try Data.fetchOne(db, sql: """
            SELECT payload FROM \(checkpointTable(newCards: newCards)) WHERE item_kind = ?
            """, arguments: [kind])
    }

    private static func introducedCharacterIDs(in db: Database) throws -> Set<ItemID> {
        let keys = try String.fetchAll(db, sql: """
            SELECT item_key FROM card_state WHERE item_kind = ? AND introduced_at IS NOT NULL
            """, arguments: [ItemKind.character])
        return Set(keys.map { ItemID(kind: .character, key: $0) })
    }

    private func newCardsIntroduced(kind: ItemKind, on day: Date, in db: Database) throws -> Int {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return 0 }
        return try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM card_state
            WHERE item_kind = ? AND introduced_at >= ? AND introduced_at < ?
            """, arguments: [
                kind, interval.start.timeIntervalSinceReferenceDate, interval.end.timeIntervalSinceReferenceDate,
            ]) ?? 0
    }

    /// A limit on new cards that replaces the lower daily setting on the local day of `day`.
    private struct RaisedLimit: Codable {
        let day: Date
        let limit: Int

        static func key(_ kind: ItemKind) -> String { "raisedLimit.\(kind.rawValue)" }
    }

    /// Allows `count` more new cards on the local day of `now` than were introduced so far.
    /// The daily setting is unchanged and applies again the next day.
    func allowMoreNewCards(_ count: Int, kind: ItemKind, on now: Date) throws {
        try database.write { db in
            let limit = try newCardsIntroduced(kind: kind, on: now, in: db) + count
            try Self.writeSetting(RaisedLimit(day: now, limit: limit), key: RaisedLimit.key(kind), to: db)
        }
    }

    private func remainingNewCards(kind: ItemKind, on now: Date, in db: Database) throws -> Int {
        var limit = try Self.readSettings(db).newCardsPerDay(kind)
        if let raised = try Self.readSetting(RaisedLimit.self, key: RaisedLimit.key(kind), in: db),
           calendar.isDate(raised.day, inSameDayAs: now) {
            limit = max(limit, raised.limit)
        }
        return max(0, limit - (try newCardsIntroduced(kind: kind, on: now, in: db)))
    }

    public func flag(_ item: ItemID, reason: String) async throws {
        let createdAt = clock.now.timeIntervalSinceReferenceDate
        try await database.write { db in
            try db.execute(sql: """
                INSERT INTO flag (item_kind, item_key, created_at, reason) VALUES (?, ?, ?, ?)
                """, arguments: [item.kind.rawValue, item.key, createdAt, reason])
        }
    }

    public func isFlagged(_ item: ItemID) async throws -> Bool {
        try await database.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM flag WHERE item_kind = ? AND item_key = ?)
                """, arguments: [item.kind.rawValue, item.key]) ?? false
        }
    }

    public func loadSettings() async throws -> UserSettings {
        try await database.read { db in try Self.readSettings(db) }
    }

    public func save(settings: UserSettings) async throws {
        try await database.write { db in try Self.writeSettings(settings, to: db) }
    }

    private static func readSettings(_ db: Database) throws -> UserSettings {
        try readSetting(UserSettings.self, key: "user", in: db) ?? UserSettings()
    }

    private static func writeSettings(_ settings: UserSettings, to db: Database) throws {
        try writeSetting(settings, key: "user", to: db)
    }

    private static func readSetting<Value: Decodable>(_ type: Value.Type, key: String, in db: Database) throws -> Value? {
        let json = try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key])
        return try json.map { try JSONDecoder().decode(type, from: Data($0.utf8)) }
    }

    private static func writeSetting(_ value: some Encodable, key: String, to db: Database) throws {
        let json = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        try db.execute(sql: """
            INSERT INTO setting (key, value) VALUES (?, ?)
            ON CONFLICT (key) DO UPDATE SET value = excluded.value
            """, arguments: [key, json])
    }

    public func exportJSON() async throws -> Data {
        let snapshot = try await database.read { db in
            try ProgressSnapshot(
                schemaVersion: Self.schemaVersion,
                settings: Self.readSettings(db),
                cardStates: StoredCard.fetchAll(db, sql: "SELECT * FROM card_state ORDER BY item_kind, item_key"),
                reviewLog: StoredReview.fetchAll(db, sql: "SELECT * FROM review_log ORDER BY id"),
                flags: StoredFlag.fetchAll(db, sql: "SELECT * FROM flag ORDER BY id")
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(snapshot)
    }

    /// Merges settings and card states and appends review and flag rows with their original IDs.
    /// A conflicting review or flag ID rolls back the import.
    public func importJSON(_ data: Data) async throws {
        _ = try await restoreSnapshot(data, replacing: false)
    }

    /// Replaces all progress and settings in a single transaction. An unfinished session is discarded.
    @discardableResult
    public func replaceProgress(with data: Data) async throws -> UserSettings {
        try await restoreSnapshot(data, replacing: true)
    }

    private func restoreSnapshot(_ data: Data, replacing: Bool) async throws -> UserSettings {
        let decoder = JSONDecoder()
        let header = try decoder.decode(ProgressSnapshot.Header.self, from: data)
        guard header.schemaVersion == Self.schemaVersion else {
            throw ProgressStoreError.unsupportedSchemaVersion(header.schemaVersion)
        }
        let snapshot = try decoder.decode(ProgressSnapshot.self, from: data)
        try await database.write { db in
            if replacing {
                try db.execute(sql: """
                    DELETE FROM session_checkpoint;
                    DELETE FROM review_only_checkpoint;
                    DELETE FROM flag;
                    DELETE FROM review_log;
                    DELETE FROM card_state;
                    DELETE FROM setting;
                    """)
            }
            try Self.writeSettings(snapshot.settings, to: db)
            for card in snapshot.cardStates {
                try card.upsert(db, keepIntroduction: false)
            }
            for review in snapshot.reviewLog {
                try review.log.insert(db, id: review.id)
            }
            for flag in snapshot.flags ?? [] {
                try flag.insert(db)
            }
        }
        return snapshot.settings
    }
}
