import HanziKit
import SwiftUI

struct CategoryView: View {
    let category: WordCategory

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var deck: Deck?
    @State private var progress: CategoryProgress?
    @State private var availability: SessionEngine.Summary?
    @State private var states: [ItemID: CardState] = [:]
    @State private var studying = false
    @State private var selection: Item?
    @State private var loadFailed = false
    @State private var detailFailed = false
    @State private var retry = 0

    private struct Deck: Sendable {
        let rows: [ContentRow]
        let scope: SessionScope
    }

    private struct LoadRequest: Equatable {
        let revision: Int
        let scenePhase: ScenePhase
        let retry: Int
    }

    private var settings: UserSettings { environment.settings ?? UserSettings() }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.lg) {
                    Text(category.name(for: settings.displayLangs.first ?? .en))
                        .font(Theme.screenTitle)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("category-title")
                    results
                }
                .padding(.horizontal, Theme.Space.xl)
                .padding(.bottom, Theme.Space.lg)
            }
            .accessibilityIdentifier("category-words")
            .background(Theme.background)
            .foregroundStyle(Theme.primaryText)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.backward")
                            .frame(minWidth: Theme.Size.touchTarget, minHeight: Theme.Size.touchTarget)
                    }
                    .accessibilityLabel("Back to categories")
                }
            }
        }
        .task(id: LoadRequest(revision: environment.progressRevision, scenePhase: scenePhase, retry: retry)) {
            if scenePhase == .active { await load() }
        }
        .fullScreenCover(isPresented: $studying, onDismiss: environment.studyDidDismiss) {
            if let deck {
                SessionView(kind: .word, scope: deck.scope)
                    .rubyPreferences(from: environment.settings)
            }
        }
        .sheet(item: $selection) { item in
            WordDetailView(item: item, state: states[item.id], missing: [])
                .rubyPreferences(from: environment.settings)
        }
        .alert("Couldn’t open this card", isPresented: $detailFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try opening it again.")
        }
    }

    @ViewBuilder private var results: some View {
        if loadFailed {
            EmptyState(
                title: "Couldn’t load this category", message: "Your word list could not be opened.",
                icon: "exclamationmark.triangle", tint: Theme.error
            )
            PrimaryButton("Try Again") { retry += 1 }
        } else if let deck, let progress, let availability {
            counts(progress)
            let canStudy = availability.due > 0 || availability.newAvailable > 0
            PrimaryButton("Study this category") { studying = true }
                .disabled(!canStudy)

            if deck.rows.isEmpty {
                EmptyState(title: "No words", message: "There are no words in this category.")
            } else {
                if !canStudy {
                    Text(progress.new > 0
                         ? "New cards come back tomorrow. You can raise the daily number of new words in Settings."
                         : "No cards are due right now.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("category-study-unavailable")
                }
                LazyVStack(spacing: 0) {
                    ForEach(deck.rows) { row in
                        WordRow(
                            entry: .init(row: row, status: states[row.id]?.status ?? .new),
                            locked: false, settings: settings
                        ) {
                            if let item = environment.content.item(row.id) {
                                selection = item
                            } else {
                                detailFailed = true
                            }
                        }
                        Divider()
                    }
                }
            }
        } else {
            ProgressView("Loading words…")
                .padding(Theme.Space.xl)
                .frame(maxWidth: .infinity)
        }
    }

    private func counts(_ progress: CategoryProgress) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Space.lg) {
                count("New", progress.new)
                count("Learning", progress.learning)
                count("Learned", progress.learned)
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                count("New", progress.new)
                count("Learning", progress.learning)
                count("Learned", progress.learned)
            }
        }
        .font(Theme.caption)
        .foregroundStyle(Theme.secondaryText)
    }

    private func count(_ title: String, _ value: Int) -> some View {
        Text("\(value.formatted()) \(title.lowercased())")
            .fixedSize()
            .accessibilityLabel(title)
            .accessibilityValue(value.formatted())
            .accessibilityIdentifier("category-count-\(title.lowercased())")
    }

    private func load() async {
        loadFailed = false
        do {
            try await environment.loadSettings()
            let content = environment.content
            let category = category
            let loaded: Deck
            if let deck {
                loaded = deck
            } else {
                loaded = await Task.detached(priority: .userInitiated) {
                    Deck(rows: content.wordRows(inCategory: category.id),
                         scope: CategorySession(content: content).scope(for: category))
                }.value
            }
            while !Task.isCancelled {
                let now = environment.clock.now
                let saved = try await environment.listStates(kind: .word)
                let summary = try await environment.session.summary(kind: .word, scope: loaded.scope, at: now)
                guard !Task.isCancelled else { return }
                let byID = Dictionary(uniqueKeysWithValues: saved.map { ($0.item, $0) })
                states = byID
                progress = CategoryProgress.compute(categoryID: category.id, cards: loaded.rows.map(\.id), states: byID)
                availability = summary
                deck = loaded

                let nextDay = Calendar.autoupdatingCurrent.dateInterval(of: .day, for: now)?.end ?? .distantFuture
                let refresh = min(nextDay, summary.nextDue ?? nextDay)
                try await Task.sleep(for: .seconds(max(1, refresh.timeIntervalSince(now))))
            }
        } catch {
            if !Task.isCancelled { loadFailed = true }
        }
    }
}
