import HanziKit
import SwiftUI

struct CharacterGrid: View {
    private static let sectionSize = 100
    private static let hanzi = Font.custom("PingFangSC-Regular", size: 32, relativeTo: .body)

    let entries: [ItemListViewModel.Entry]
    let deckCount: Int
    let learnedRanks: [Int]
    let showsSections: Bool
    let columns: Int
    let open: (ItemID) -> Void

    @ScaledMetric(relativeTo: .body) private var tileHeight: CGFloat = 84
    @Environment(\.rubyPreferences) private var preferences

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.sm), count: columns),
            spacing: Theme.Space.sm
        ) {
            if showsSections {
                let groups = Dictionary(grouping: entries) { sectionStart(for: $0.row.rank) }
                let learned = Dictionary(grouping: learnedRanks, by: sectionStart(for:))
                ForEach(groups.keys.sorted(), id: \.self) { start in
                    Section {
                        ForEach(groups[start, default: []], content: cell)
                    } header: {
                        heading(start: start, learned: learned[start, default: []].count)
                    }
                }
            } else {
                ForEach(entries, content: cell)
            }
        }
    }

    private func sectionStart(for rank: Int) -> Int {
        ((rank - 1) / Self.sectionSize) * Self.sectionSize + 1
    }

    private func heading(start: Int, learned: Int) -> some View {
        let end = min(start + Self.sectionSize - 1, deckCount)
        return HStack(alignment: .firstTextBaseline, spacing: Theme.Space.sm) {
            Text("\(start.formatted())-\(end.formatted())")
                .font(Theme.caption.weight(.semibold))
            Spacer(minLength: 0)
            Text("\(learned.formatted()) learned")
                .font(Theme.smallCaption)
        }
        .foregroundStyle(Theme.secondaryText)
        .padding(.top, Theme.Space.xs)
        .padding(.bottom, Theme.Space.xs)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ranks \(start.formatted()) to \(end.formatted()), \(learned.formatted()) learned")
        .accessibilityAddTraits(.isHeader)
    }

    private func cell(_ entry: ItemListViewModel.Entry) -> some View {
        let kind = StatusKind(entry.status)
        return Button {
            open(entry.id)
        } label: {
            VStack(spacing: 0) {
                if preferences.showPinyin {
                    Text(entry.row.primaryPinyinMarks)
                        .font(Theme.interval)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Text(entry.row.text)
                    .font(Self.hanzi)
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .padding(.horizontal, Theme.Space.xs)
            .padding(.top, Theme.Space.md)
            .padding(.bottom, Theme.Space.xs)
            .frame(maxWidth: .infinity, minHeight: tileHeight)
            .background(kind == .learned ? Theme.accentTint.opacity(0.4) : Theme.background,
                        in: .rect(cornerRadius: Theme.Radius.field))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.field).strokeBorder(Theme.line)
            }
            .overlay(alignment: .topLeading) {
                Text(entry.row.rank, format: .number)
                    .font(Theme.interval)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .padding(.top, Theme.Space.xs + Theme.Space.ruby)
                    .padding(.leading, Theme.Space.sm)
            }
            .overlay(alignment: .topTrailing) {
                StatusMark(kind: kind)
                    .padding(Theme.Space.sm)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.row.text)
        .accessibilityValue("Rank \(entry.row.rank.formatted()), \(kind.title)")
        .accessibilityIdentifier("character-\(entry.row.text)")
    }
}
