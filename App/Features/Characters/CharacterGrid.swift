import HanziKit
import SwiftUI

struct CharacterGrid: View {
    private static let sectionSize = 100

    let entries: [ItemListViewModel.Entry]
    let deckCount: Int
    let learnedRanks: [Int]
    let showsSections: Bool
    let columns: Int
    let open: (ItemID) -> Void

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
        let dot = StatusDot(status: entry.status)
        let ink = entry.status == .learned ? Theme.onAccent : Theme.primaryText
        return Button {
            open(entry.id)
        } label: {
            RoundedRectangle(cornerRadius: Theme.Radius.cell)
                .fill(dot.fill)
                .strokeBorder(Theme.line, lineWidth: entry.status == .new ? 1 : 0)
                .aspectRatio(1, contentMode: .fit)
                .frame(minHeight: Theme.Size.touchTarget)
                .overlay {
                    Text(entry.row.text)
                        .font(Theme.hanziCell)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
                .overlay(alignment: .topTrailing) {
                    dot
                        .overlay {
                            RoundedRectangle(cornerRadius: Theme.Radius.dot)
                                .strokeBorder(ink.opacity(0.6), lineWidth: 1.5)
                        }
                        .scaleEffect(0.6)
                        .padding(2)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.row.text)
        .accessibilityValue("Rank \(entry.row.rank.formatted()), \(dot.title)")
        .accessibilityIdentifier("character-\(entry.row.text)")
    }
}
