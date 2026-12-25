import HanziKit
import SwiftUI

struct WordsView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var model = ItemListViewModel(kind: .word)
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var deck: [ItemListViewModel.Entry] = []
    @State private var entriesByFilter: [Filter: [ItemListViewModel.Entry]] = [:]
    @State private var searchResults: [ContentRow] = []
    @State private var completedSearch: ItemListViewModel.SearchRequest?
    @State private var hasLoaded = false
    @State private var loadFailed = false
    @State private var detailFailed = false
    @State private var selection: Selection?
    @State private var mode = WordsBrowseMode.allWords

    private typealias Filter = ItemListViewModel.Filter

    private struct Selection: Identifiable {
        let item: Item
        let state: CardState?

        var id: ItemID { item.id }
    }

    private var filteredEntries: [ItemListViewModel.Entry] {
        filter == .all ? deck : entriesByFilter[filter, default: []]
    }

    private var searchRequest: ItemListViewModel.SearchRequest? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasLoaded, !term.isEmpty else { return nil }
        return .init(term: term, eligibleIDs: filter == .all ? nil : Set(filteredEntries.map(\.id)))
    }

    var body: some View {
        switch mode {
        case .allWords:
            allWords
        case .byCategory:
            CategoriesView(mode: $mode)
        }
    }

    private var allWords: some View {
        NavigationStack {
            VStack(spacing: 0) {
                WordsBrowseControl(mode: $mode)
                    .padding(.horizontal, Theme.Space.xl)
                if hasLoaded {
                    StatusFilters(kind: .word, selection: $filter, count: count)
                        .padding(.horizontal, Theme.Space.xl)
                        .padding(.top, Theme.Space.sm)
                        .padding(.bottom, Theme.Space.lg)
                }
                ScrollView {
                    results
                        .padding(.horizontal, Theme.Space.xl)
                        .padding(.bottom, Theme.Space.sm)
                }
                .scrollDismissesKeyboard(.interactively)
                .id(filter)
                .accessibilityIdentifier("words-results")
            }
            .background(Theme.background)
            .foregroundStyle(Theme.primaryText)
            .searchable(text: $query, placement: .toolbarPrincipal, prompt: "Word, pinyin or meaning")
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            title
                .background(Theme.background)
        }
        .task(id: environment.progressRevision) { await load() }
        .task(id: searchRequest) { await search(searchRequest) }
        .sheet(item: $selection) { selection in
            WordDetailView(item: selection.item, state: selection.state)
                .rubyPreferences(from: environment.settings)
        }
        .alert("Couldn’t open this card", isPresented: $detailFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try opening it again.")
        }
    }

    private var title: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.md) {
                titleLabel.fixedSize()
                Spacer(minLength: 0)
                rankedCount.fixedSize()
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                titleLabel
                rankedCount
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Space.xl)
        .padding(.vertical, Theme.Space.sm)
    }

    private var titleLabel: some View {
        Text("Words")
            .font(Theme.screenTitle)
            .foregroundStyle(Theme.primaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private var rankedCount: some View {
        HStack(spacing: Theme.Space.xs) {
            Text(environment.content.counts.words, format: .number)
            Text("ranked words")
        }
        .font(Theme.caption)
        .foregroundStyle(Theme.secondaryText)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var results: some View {
        if loadFailed {
            VStack(spacing: Theme.Space.sm) {
                EmptyState(
                    title: "Couldn’t load words", message: "Your word list could not be opened.",
                    icon: "exclamationmark.triangle", tint: Theme.error
                )
                PrimaryButton("Try Again") { Task { await load() } }
            }
        } else if !hasLoaded || (searchRequest != nil && searchRequest != completedSearch) {
            ProgressView(hasLoaded ? "Searching…" : "Loading words…")
                .padding(Theme.Space.xl)
                .frame(maxWidth: .infinity)
        } else {
            let entries = searchRequest == nil ? filteredEntries : searchResults.map {
                .init(row: $0, status: model.state(for: $0.id)?.status ?? .new)
            }
            if entries.isEmpty {
                emptyState
            } else {
                let settings = environment.settings ?? UserSettings()
                LazyVStack(spacing: 0) {
                    ForEach(entries) { entry in
                        WordRow(entry: entry, settings: settings) { open(entry.id) }
                        Divider()
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        if searchRequest != nil {
            return EmptyState(
                title: "No matches", message: "Try a different search or filter.", icon: "magnifyingglass"
            )
        }
        return switch filter {
        case .all: EmptyState(title: "No words", message: "The word deck is empty.")
        case .learned: EmptyState(title: "No learned words yet", message: "Words you learn will appear here.")
        case .learning: EmptyState(title: "No words in learning yet", message: "Study a word to see it here.")
        case .new: EmptyState(title: "No new words", message: "You’ve started every word in this deck.")
        }
    }

    private func count(_ option: Filter) -> Int {
        option == .all ? deck.count : entriesByFilter[option, default: []].count
    }

    private func load() async {
        loadFailed = false
        await model.load(using: environment)
        guard !Task.isCancelled else { return }
        guard model.hasLoaded, !model.loadFailed else {
            loadFailed = true
            return
        }

        do {
            try await environment.loadSettings()
            guard !Task.isCancelled else { return }
            let entries = model.entries
            deck = entries
            entriesByFilter = Dictionary(grouping: entries) { Filter(status: $0.status) }
            hasLoaded = true
        } catch {
            if !Task.isCancelled { loadFailed = true }
        }
    }

    private func search(_ request: ItemListViewModel.SearchRequest?) async {
        guard let request, request != completedSearch else { return }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let content = environment.content
        let matches = await Task.detached(priority: .userInitiated) {
            content.search(request.term, kind: .word, eligibleIDs: request.eligibleIDs)
        }.value
        guard !Task.isCancelled, searchRequest == request else { return }
        searchResults = matches
        completedSearch = request
    }

    private func open(_ id: ItemID) {
        guard let item = environment.content.item(id) else {
            detailFailed = true
            return
        }
        selection = Selection(item: item, state: model.state(for: id))
    }
}
