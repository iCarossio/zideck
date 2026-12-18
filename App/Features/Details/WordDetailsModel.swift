import Foundation
import HanziKit

enum WordDetailsSubject: Hashable {
    case card(ItemID, syllables: [String]? = nil)
    case example(ExampleWord, syllables: [String]? = nil)
}

struct WordDetailsModel {
    struct Library {
        let content: ContentStore
        let progress: ProgressStore
        let audio: AudioPlayer
        let bundle: Bundle
    }

    struct CharacterDetails {
        let text: String
        let meaning: String?
        let status: StatusKind?
        let parts: [CharacterPart]

        var isBasicComponent: Bool { parts.count == 1 && parts.first?.part == text }
    }

    let text: String
    let syllables: [String]
    let reading: Pronunciation?
    let partOfSpeech: String?
    let meanings: [String]
    let characters: [CharacterDetails]

    init(subject: WordDetailsSubject, library: Library) async throws {
        let item: Item?
        let example: ExampleWord?
        let occurrence: [String]?
        switch subject {
        case let .card(id, syllables):
            guard let card = library.content.item(id) else { throw CocoaError(.fileReadCorruptFile) }
            item = card
            example = nil
            occurrence = syllables
            text = card.text
        case let .example(word, syllables):
            item = library.content.item(ItemID(kind: .word, key: word.word))
            example = word
            occurrence = syllables
            text = word.word
        }

        let exampleReading = example.map {
            Pronunciation(variety: .standard, position: 0, pinyin: $0.pinyinMarks, pinyinMarks: $0.pinyinMarks)
        }
        let standard = item.flatMap { resolve(item: $0) }
        reading = standard ?? exampleReading
        let displayedReading = exampleReading ?? standard
        let storedMarks = displayedReading?.pinyinMarks ?? ""
        let marks = storedMarks.isEmpty ? Pinyin.marks(displayedReading?.pinyin ?? "") : storedMarks
        syllables = occurrence ?? marks.split(whereSeparator: \.isWhitespace).map(String.init)

        let displayLangs = try await library.progress.loadSettings().displayLangs
        let glosses = item?.glosses.filter(\.isPrimary) ?? []
        let values = example?.gloss ?? Dictionary(grouping: glosses, by: \.lang).mapValues {
            $0.map(\.text).joined(separator: ", ")
        }
        var seen = Set<String>()
        meanings = orderedLanguages(displayLangs, available: Set(values.keys))
            .compactMap { values[$0] }
            .filter { !$0.isEmpty && seen.insert($0).inserted }

        guard let url = library.bundle.url(forResource: "parts", withExtension: "sqlite") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let partsStore = try PartsStore(path: url.path)
        partOfSpeech = try await partsStore.partOfSpeech(of: text)
        var details: [CharacterDetails] = []
        for glyph in text where !glyph.isWhitespace && !glyph.isPunctuation {
            let character = String(glyph)
            let id = ItemID(kind: .character, key: character)
            let card = item?.id == id ? item : library.content.item(id)
            let gloss = card?.glosses.filter { $0.isPrimary && $0.lang == .en }.map(\.text)
                .joined(separator: ", ")
            let meaning = if let gloss, !gloss.isEmpty { gloss } else { try await partsStore.meaning(of: character) }
            let status = if item != nil, card != nil {
                try await StatusKind(library.progress.state(for: id)?.status)
            } else {
                nil as StatusKind?
            }
            details.append(try await CharacterDetails(
                text: character, meaning: meaning, status: status, parts: partsStore.parts(of: character)
            ))
        }
        characters = details
    }
}
