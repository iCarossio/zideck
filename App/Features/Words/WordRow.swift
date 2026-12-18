import HanziKit
import SwiftUI

struct WordRow: View {
    let entry: ItemListViewModel.Entry
    let locked: Bool
    let settings: UserSettings
    let open: () -> Void

    @Environment(AppEnvironment.self) private var environment
    @State private var englishOnly = false

    var body: some View {
        let row = entry.row
        let kind = StatusKind(entry.status)
        let ruby = RubyText(
            units: RubyText.units(for: row.text, pinyinMarks: row.primaryPinyinMarks),
            size: .row
        )
        let gloss = row.primaryGloss[settings.displayLangs.first ?? .en] ?? row.primaryGloss[.en] ?? ""

        Button(action: open) {
            HStack(spacing: Theme.Space.md) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Theme.Space.lg) {
                        ruby.fixedSize()
                        meanings(gloss).frame(minWidth: 88, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        ruby
                        meanings(gloss)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(locked ? 0.9 : 1)
                if locked {
                    Image(systemName: "lock.fill")
                        .font(Theme.smallCaption)
                        .foregroundStyle(Theme.secondaryText)
                }
                StatusMark(kind: kind)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, Theme.Space.sm)
            .frame(minHeight: Theme.Size.touchTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(row.text), \(row.primaryPinyinMarks), \(gloss)")
        .accessibilityValue(accessibilityStatus(kind))
        .accessibilityIdentifier("word-\(row.text)")
        .task(id: entry.id) {
            let content = environment.content
            let id = entry.id
            let item = await Task.detached { content.item(id) }.value
            if !Task.isCancelled { englishOnly = item?.hasTranslations == false }
        }
    }

    private func meanings(_ gloss: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.ruby) {
            Text(gloss)
                .font(Theme.detail)
                .foregroundStyle(locked ? Theme.secondaryText : Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            if englishOnly {
                Text("English only")
                    .font(Theme.smallCaption)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func accessibilityStatus(_ kind: StatusKind) -> String {
        var parts = ["Rank \(entry.row.rank.formatted())", kind.title]
        if locked { parts.append("Locked") }
        if englishOnly { parts.append("English only") }
        return parts.joined(separator: ", ")
    }
}
