import HanziKit
import SwiftUI

struct CharactersView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var model = ItemListViewModel(kind: .character)
    @State private var selection: Selection?
    @State private var detailFailed = false
    @State private var width: CGFloat = 0

    private struct Selection: Identifiable {
        let item: Item
        let state: CardState?

        var id: ItemID { item.id }
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            VStack(spacing: 0) {
                if model.hasLoaded {
                    filters
                        .padding(.horizontal, Theme.Space.xl)
                        .padding(.top, Theme.Space.sm)
                        .padding(.bottom, Theme.Space.lg)
                }
                ScrollView {
                    resultContent(columns: columnCount)
                        .padding(.horizontal, Theme.Space.xl)
                        .padding(.bottom, Theme.Space.sm)
                }
                .scrollDismissesKeyboard(.interactively)
                .id(model.filter)
                .accessibilityIdentifier("characters-results")
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background(Theme.background)
            .foregroundStyle(Theme.primaryText)
            .searchable(
                text: $model.query, placement: .toolbarPrincipal,
                prompt: "Character, pinyin or meaning"
            )
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            title
                .background(Theme.background)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.hasLoaded && model.searchTerm.isEmpty && !model.loadFailed {
                legend
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.vertical, Theme.Space.sm)
                    .background(Theme.background)
            }
        }
        .task(id: environment.progressRevision) { await model.load(using: environment) }
        .task(id: model.searchRequest) { await model.search(in: environment.content) }
        .sheet(item: $selection) { selection in
            CharacterDetailView(item: selection.item, state: selection.state)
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
                progress.fixedSize()
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                titleLabel
                progress
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Space.xl)
        .padding(.vertical, Theme.Space.sm)
    }

    private var titleLabel: some View {
        Text("Characters")
            .font(Theme.screenTitle)
            .foregroundStyle(Theme.primaryText)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var progress: some View {
        if model.hasLoaded {
            HStack(spacing: 0) {
                Text("\(model.count(.learned).formatted()) of ")
                Text(model.count(.all), format: .number)
            }
            .font(Theme.caption)
            .foregroundStyle(Theme.secondaryText)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Learned progress")
        }
    }

    private var filters: some View {
        Grid(horizontalSpacing: Theme.Space.xs, verticalSpacing: Theme.Space.xs) {
            if typeSize.isAccessibilitySize {
                GridRow {
                    segment(.all)
                    segment(.learned)
                }
                GridRow {
                    segment(.learning)
                    segment(.new)
                }
            } else {
                GridRow {
                    ForEach(ItemListViewModel.Filter.allCases) { filter in
                        segment(filter)
                    }
                }
            }
        }
        .padding(3)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.field))
    }

    private func segment(_ filter: ItemListViewModel.Filter) -> some View {
        let selected = model.filter == filter
        return Button {
            model.filter = filter
        } label: {
            VStack(spacing: Theme.Space.ruby) {
                Text(filter.rawValue)
                    .font(Theme.caption.weight(.semibold))
                Text(model.count(filter), format: .number)
                    .font(Theme.smallCaption.monospacedDigit())
            }
            .foregroundStyle(selected ? Theme.primaryText : Theme.secondaryText)
            .multilineTextAlignment(.center)
            .padding(.vertical, Theme.Space.xs)
            .frame(minWidth: Theme.Size.touchTarget, maxWidth: .infinity, minHeight: Theme.Size.touchTarget)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: Theme.Radius.cell)
                        .fill(Theme.background)
                        .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(filter.rawValue)
        .accessibilityValue(model.count(filter).formatted())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("characters-filter-\(filter.rawValue.lowercased())")
    }

    private var columnCount: Int {
        let gridWidth = width - 2 * Theme.Space.xl
        let sixColumns = 6 * Theme.Size.touchTarget + 5 * Theme.Space.sm
        return gridWidth >= sixColumns && typeSize < .xxLarge ? 6 : 5
    }

    @ViewBuilder private func resultContent(columns: Int) -> some View {
        if model.loadFailed {
            VStack(spacing: Theme.Space.sm) {
                EmptyState(
                    title: "Couldn’t load characters", message: "Your character list could not be opened.",
                    icon: "exclamationmark.triangle", tint: Theme.error
                )
                PrimaryButton("Try Again") { Task { await model.load(using: environment) } }
            }
        } else if !model.hasLoaded || model.isSearching {
            ProgressView(model.hasLoaded ? "Searching…" : "Loading characters…")
                .padding(Theme.Space.xl)
                .frame(maxWidth: .infinity)
        } else {
            let entries = model.entries
            if entries.isEmpty {
                emptyState
            } else {
                CharacterGrid(
                    entries: entries, deckCount: model.count(.all),
                    learnedRanks: model.searchTerm.isEmpty ? model.learnedRanks : [],
                    showsSections: model.searchTerm.isEmpty, columns: columns, open: open
                )
            }
        }
    }

    private var emptyState: some View {
        if !model.searchTerm.isEmpty {
            return EmptyState(
                title: "No matches", message: "Try a different search or filter.", icon: "magnifyingglass"
            )
        }
        return switch model.filter {
        case .all: EmptyState(title: "No characters", message: "The character deck is empty.")
        case .learned: EmptyState(title: "No learned characters yet", message: "Characters you learn will appear here.")
        case .learning: EmptyState(title: "No characters in learning yet", message: "Study a character to see it here.")
        case .new: EmptyState(title: "No new characters", message: "You’ve started every character in this deck.")
        }
    }

    private var legend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Space.lg) { legendLabels }
                .fixedSize()
            VStack(alignment: .leading, spacing: Theme.Space.xs) { legendLabels }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var legendLabels: some View {
        ForEach([CardStatus.learned, .learning, .new], id: \.self) { status in
            let dot = StatusDot(status: status)
            HStack(spacing: Theme.Space.xs + Theme.Space.ruby) {
                dot.accessibilityHidden(true)
                Text(dot.title)
                    .font(Theme.smallCaption)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func open(_ id: ItemID) {
        guard let item = environment.content.item(id) else {
            detailFailed = true
            return
        }
        selection = Selection(item: item, state: model.state(for: id))
    }
}
