import SwiftUI

enum WordsBrowseMode: String, CaseIterable {
    case allWords = "All words"
    case byCategory = "By category"
}

struct WordsBrowseControl: View {
    @Binding var mode: WordsBrowseMode

    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            ForEach(WordsBrowseMode.allCases, id: \.self) { option in
                let selected = mode == option
                Button {
                    mode = option
                } label: {
                    Text(option.rawValue)
                        .font(Theme.caption.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(selected ? Theme.primaryText : Theme.secondaryText)
                        .padding(Theme.Space.xs)
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget)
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
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.field))
    }
}
