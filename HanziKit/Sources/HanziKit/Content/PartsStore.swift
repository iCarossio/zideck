import Foundation
import GRDB

/// One component leaf of a character with its meaning.
///
/// A basic component (a character that cannot be split further) has a single part equal to
/// the character itself, whose meaning is its etymology type and hint, such as
/// `pictograph: A cover-cloth`, or `basic component` when no etymology is known.
public struct CharacterPart: Sendable, Hashable {
    public let part: String
    /// The part's definition, a basic component description, or an empty string.
    public let meaning: String

    public init(part: String, meaning: String) {
        self.part = part
        self.meaning = meaning
    }
}

/// Read-only access to bundled character parts and parts of speech, keyed by spelling.
public struct PartsStore: Sendable {
    private let database: DatabaseQueue

    public init(path: String) throws {
        var configuration = Configuration()
        configuration.readonly = true
        database = try DatabaseQueue(path: path, configuration: configuration)
    }

    /// Returns the component leaves of a character in reading order, or an empty array for an unknown character.
    public func parts(of character: String) async throws -> [CharacterPart] {
        try await database.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT part, meaning FROM char_part WHERE char = ? ORDER BY position",
                arguments: [character]
            ).map { row in
                try CharacterPart(part: row.decode(forColumn: "part"), meaning: row.decode(forColumn: "meaning"))
            }
        }
    }

    /// Returns the character's own definition, or nil when the character is unknown or has none.
    public func meaning(of character: String) async throws -> String? {
        try await database.read { db in
            try String.fetchOne(db, sql: "SELECT meaning FROM char_def WHERE char = ?", arguments: [character])
        }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Returns the part of speech for a word or character, or nil when no tag is available.
    public func partOfSpeech(of text: String) async throws -> String? {
        try await database.read { db in
            try String.fetchOne(db, sql: "SELECT tag FROM pos WHERE text = ?", arguments: [text])
        }
    }
}
