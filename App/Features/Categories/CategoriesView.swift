import HanziKit
import SwiftUI

struct CategoriesView: View {
    @Binding var mode: WordsBrowseMode
    @Environment(AppEnvironment.self) private var environment
    @State private var tiles: [Tile]?
    @State private var selection: WordCategory?
    @State private var loadFailed = false
    @State private var retry = 0

    private struct Tile: Identifiable {
        let category: WordCategory
        let progress: CategoryProgress
        var id: String { category.id }
    }

    var body: some View {
        VStack(spacing: Theme.Space.lg) {
            VStack(spacing: Theme.Space.lg) {
                header
                WordsBrowseControl(mode: $mode)
            }
            .padding(.horizontal, Theme.Space.xl)
            .padding(.top, Theme.Space.sm)

            GeometryReader { geometry in
                let width = max(0, (geometry.size.width - 2 * Theme.Space.xl - Theme.Space.md) / 2)
                ScrollView {
                    results(tileWidth: width)
                        .padding(.horizontal, Theme.Space.xl)
                        .padding(.bottom, Theme.Space.sm)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("categories-grid")
            }
        }
        .background(Theme.background)
        .foregroundStyle(Theme.primaryText)
        .task(id: [environment.progressRevision, retry]) { await load() }
        .fullScreenCover(item: $selection) { category in
            CategoryView(category: category)
                .rubyPreferences(from: environment.settings)
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.md) {
                title
                Spacer(minLength: 0)
                counts.fixedSize()
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                title
                counts
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var title: some View {
        Text("Words")
            .font(Theme.screenTitle)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var counts: some View {
        if let tiles, !tiles.isEmpty {
            let learned = tiles.reduce(0) { $0 + $1.progress.learned }
            let total = tiles.reduce(0) { $0 + $1.progress.total }
            Text("\(learned, format: .number) of \(total, format: .number)")
                .font(Theme.caption)
                .foregroundStyle(Theme.secondaryText)
                .accessibilityLabel("\(learned, format: .number) of \(total, format: .number) words learned")
        }
    }

    @ViewBuilder private func results(tileWidth: CGFloat) -> some View {
        if loadFailed {
            VStack(spacing: Theme.Space.sm) {
                EmptyState(
                    title: "Couldn’t load categories", message: "Your word categories could not be opened.",
                    icon: "exclamationmark.triangle", tint: Theme.error
                )
                PrimaryButton("Try Again") { retry += 1 }
            }
        } else if let tiles {
            if tiles.isEmpty {
                EmptyState(title: "No categories", message: "There are no word categories in this deck.")
            } else {
                let language = environment.settings?.displayLangs.first ?? .en
                Grid(horizontalSpacing: Theme.Space.md, verticalSpacing: Theme.Space.md) {
                    ForEach(Array(stride(from: 0, to: tiles.count, by: 2)), id: \.self) { start in
                        GridRow {
                            ForEach(tiles[start..<min(start + 2, tiles.count)]) { tile in
                                categoryTile(tile, name: tile.category.name(for: language))
                                    .frame(width: tileWidth)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ProgressView("Loading categories…")
                .padding(Theme.Space.xl)
                .frame(maxWidth: .infinity)
        }
    }

    private func categoryTile(_ tile: Tile, name: String) -> some View {
        let progress = tile.progress
        let label = "\(progress.learned.formatted()) of \(progress.total.formatted()) learned"
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.button)
        return Button {
            selection = tile.category
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                let spacing = Theme.Space.xs + Theme.Space.ruby
                VStack(alignment: .leading, spacing: spacing) {
                    Image(systemName: tile.category.symbol)
                        .font(.system(size: 24))
                        .foregroundStyle(Theme.accent)
                    Text(name)
                        .font(Theme.detail.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: spacing)
                Text(label)
                    .font(Theme.smallCaption)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, spacing)
                GeometryReader { geometry in
                    Capsule()
                        .fill(Theme.surface)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(Theme.accentFill)
                                .frame(width: geometry.size.width * CGFloat(progress.learned) / CGFloat(max(1, progress.total)))
                        }
                }
                .frame(height: 4)
            }
            .padding(Theme.Space.md)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.background, in: shape)
            .overlay { shape.strokeBorder(Theme.line) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(label)
        .accessibilityIdentifier("category-\(tile.id)")
    }

    private func load() async {
        let content = environment.content
        loadFailed = false
        do {
            try await environment.loadSettings()
            let states = try await environment.listStates(kind: .word)
            let result = await Task.detached(priority: .userInitiated) {
                let progress = CategoryProgress.compute(content: content, states: states)
                return content.categories().map { category in
                    Tile(
                        category: category,
                        progress: progress[category.id] ?? .init(categoryID: category.id, new: 0, learning: 0, learned: 0)
                    )
                }
            }.value
            if !Task.isCancelled { tiles = result }
        } catch {
            if !Task.isCancelled { loadFailed = true }
        }
    }
}
