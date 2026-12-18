import HanziKit
import SwiftUI

struct CharactersView: View {
    @Environment(AppEnvironment.self) private var environment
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
                }
                // Search can extend the scroll content beneath the tab's Study button.
                .contentMargins(.bottom, resultsBottomMargin, for: .scrollContent)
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
                StatusKey()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.vertical, Theme.Space.sm)
                    .background(Theme.background)
            }
        }
        .task(id: environment.progressRevision) { await model.load(using: environment) }
        .task(id: model.searchRequest) { await model.search(in: environment.content) }
        .sheet(item: $selection) { selection in
            CharacterDetailView(item: selection.item, state: selection.state)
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

    private static let filterOrder: [ItemListViewModel.Filter] = [.all, .new, .learning, .learned]

    private var filters: some View {
        FilterFlow(spacing: Theme.Space.xs + Theme.Space.ruby) {
            ForEach(Self.filterOrder, content: segment)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(_ filter: ItemListViewModel.Filter) -> String {
        switch filter {
        case .all: "All"
        case .new: StatusKind.new.title
        case .learning: StatusKind.inProgress.title
        case .learned: StatusKind.learned.title
        }
    }

    private func kind(_ filter: ItemListViewModel.Filter) -> StatusKind? {
        switch filter {
        case .all: nil
        case .new: .new
        case .learning: .inProgress
        case .learned: .learned
        }
    }

    private func segment(_ filter: ItemListViewModel.Filter) -> some View {
        let selected = model.filter == filter
        return Button {
            model.filter = filter
        } label: {
            HStack(spacing: Theme.Space.xs + Theme.Space.ruby) {
                if let kind = kind(filter) {
                    StatusMark(kind: kind, size: Theme.Size.statusDot - 2)
                        .accessibilityHidden(true)
                }
                Text("\(title(filter)) \(model.count(filter).formatted())")
                    .font(Theme.caption.weight(selected ? .semibold : .medium))
                    .monospacedDigit()
            }
            .foregroundStyle(selected ? Theme.background : Theme.primaryText)
            .multilineTextAlignment(.center)
            .padding(.horizontal, filter == .all ? Theme.Space.md : Theme.Space.sm + Theme.Space.ruby)
            .padding(.vertical, Theme.Space.xs)
            .frame(minWidth: Theme.Size.touchTarget, minHeight: 34)
            .background(selected ? Theme.primaryText : Theme.background, in: .capsule)
            .overlay {
                if !selected {
                    Capsule().strokeBorder(Theme.line)
                }
            }
            .frame(minHeight: Theme.Size.touchTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title(filter))
        .accessibilityValue(model.count(filter).formatted())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("characters-filter-\(filter.rawValue.lowercased())")
    }

    @ScaledMetric(relativeTo: .body) private var minimumTileWidth: CGFloat = 72

    private var resultsBottomMargin: CGFloat {
        guard !model.searchTerm.isEmpty else { return Theme.Space.sm }
        return Theme.Size.button + 3 * Theme.Space.sm
    }

    private var columnCount: Int {
        let gridWidth = width - 2 * Theme.Space.xl
        let fitting = Int((gridWidth + Theme.Space.sm) / (minimumTileWidth + Theme.Space.sm))
        return min(4, max(2, fitting))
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

    private func open(_ id: ItemID) {
        guard let item = environment.content.item(id) else {
            detailFailed = true
            return
        }
        selection = Selection(item: item, state: model.state(for: id))
    }
}

private struct FilterFlow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(for: subviews, maxWidth: proposal.width ?? .infinity)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(for: subviews, maxWidth: bounds.width)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading, proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(for subviews: Subviews, maxWidth: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let idealWidth = subview.sizeThatFits(.unspecified).width
            let size = subview.sizeThatFits(ProposedViewSize(width: min(idealWidth, maxWidth), height: nil))
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return frames
    }
}
