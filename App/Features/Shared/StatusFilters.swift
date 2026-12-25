import HanziKit
import SwiftUI

/// The status filters above a card list. At most one is on; tapping it again shows every card.
struct StatusFilters: View {
    let kind: ItemKind
    @Binding var selection: ItemListViewModel.Filter
    let count: (ItemListViewModel.Filter) -> Int

    private static let order: [StatusKind] = [.new, .inProgress, .learned]

    private var noun: String { kind == .character ? "characters" : "words" }

    var body: some View {
        FilterFlow(spacing: Theme.Space.xs) {
            ForEach(Self.order, id: \.self, content: filterButton)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func filter(for kind: StatusKind) -> ItemListViewModel.Filter {
        switch kind {
        case .new: .new
        case .inProgress: .learning
        case .learned: .learned
        }
    }

    private func filterButton(_ kind: StatusKind) -> some View {
        let filter = filter(for: kind)
        let selected = selection == filter
        return Button {
            selection = selected ? .all : filter
        } label: {
            HStack(spacing: Theme.Space.xs) {
                StatusMark(kind: kind, size: Theme.Size.statusDot - 2)
                    .accessibilityHidden(true)
                Text("\(kind.title) \(count(filter).formatted())")
                    .font(Theme.caption.weight(selected ? .semibold : .medium))
                    .monospacedDigit()
            }
            .foregroundStyle(selected ? Theme.background : Theme.primaryText)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Theme.Space.sm)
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
        .accessibilityLabel(kind.title)
        .accessibilityValue(count(filter).formatted())
        .accessibilityHint(selected ? "Shows all \(noun)" : "Shows only these \(noun)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("\(noun)-filter-\(filter.rawValue.lowercased())")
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
