import Foundation
import HanziKit
import Observation

@MainActor
@Observable
final class ItemListViewModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case learned = "Learned"
        case learning = "Learning"
        case new = "New"

        var id: Self { self }

        init(status: CardStatus) {
            switch status {
            case .learned: self = .learned
            case .learning, .review, .lapsed: self = .learning
            case .new: self = .new
            }
        }
    }

    struct Entry: Identifiable {
        let row: ContentRow
        let status: CardStatus

        var id: ItemID { row.id }
    }

    struct SearchRequest: Equatable, Sendable {
        let term: String
        let eligibleIDs: Set<ItemID>?
    }

    let kind: ItemKind
    var filter = Filter.all
    var query = ""
    var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private(set) var hasLoaded = false
    private(set) var loadFailed = false

    private var deckRows: [ContentRow] = []
    private var states: [ItemID: CardState] = [:]
    private var idsByFilter: [Filter: Set<ItemID>] = [:]
    private var searchRows: [ContentRow] = []
    private var completedSearch: SearchRequest?

    init(kind: ItemKind) {
        self.kind = kind
    }

    var searchRequest: SearchRequest? {
        let term = searchTerm
        guard hasLoaded, !term.isEmpty else { return nil }
        return SearchRequest(term: term, eligibleIDs: filter == .all ? nil : idsByFilter[filter, default: []])
    }

    var isSearching: Bool {
        guard let searchRequest else { return false }
        return searchRequest != completedSearch
    }

    var entries: [Entry] {
        guard !isSearching else { return [] }
        if !searchTerm.isEmpty {
            return searchRows.map { Entry(row: $0, status: states[$0.id]?.status ?? .new) }
        }
        return deckRows.compactMap { row in
            let status = states[row.id]?.status ?? .new
            guard filter == .all || Filter(status: status) == filter else { return nil }
            return Entry(row: row, status: status)
        }
    }

    var learnedRanks: [Int] {
        deckRows.compactMap { states[$0.id]?.status == .learned ? $0.rank : nil }
    }

    func count(_ filter: Filter) -> Int {
        filter == .all ? deckRows.count : idsByFilter[filter, default: []].count
    }

    func state(for id: ItemID) -> CardState? {
        states[id]
    }

    func load(using environment: AppEnvironment) async {
        loadFailed = false
        let content = environment.content
        let kind = kind
        if !hasLoaded {
            let maximumRank = kind == .character ? content.counts.characters : content.counts.words
            let expectedCount = kind == .character ? maximumRank : content.counts.wordCards
            let rows = await Task.detached(priority: .userInitiated) {
                guard maximumRank > 0 else { return [ContentRow]() }
                let ranks = 1...maximumRank
                return kind == .character ? content.characters(range: ranks) : content.words(range: ranks)
            }.value
            guard !Task.isCancelled else { return }
            guard rows.count == expectedCount else {
                loadFailed = true
                return
            }
            deckRows = rows
        }

        do {
            let saved = try await environment.listStates(kind: kind)
            guard !Task.isCancelled else { return }
            let updated = Dictionary(uniqueKeysWithValues: saved.map { ($0.item, $0) })
            if !hasLoaded || states != updated {
                states = updated
                idsByFilter = deckRows.reduce(into: [:]) { ids, row in
                    ids[Filter(status: updated[row.id]?.status ?? .new), default: []].insert(row.id)
                }
            }
            hasLoaded = true
        } catch {
            if !Task.isCancelled {
                loadFailed = true
            }
        }
    }

    func search(in content: ContentStore) async {
        guard let request = searchRequest, request != completedSearch else { return }
        let kind = kind
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let matches = await Task.detached(priority: .userInitiated) {
            content.search(request.term, kind: kind, eligibleIDs: request.eligibleIDs)
        }.value
        guard !Task.isCancelled, searchRequest == request else { return }
        searchRows = matches
        completedSearch = request
    }
}
