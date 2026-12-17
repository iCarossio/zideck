import HanziKit
import SwiftUI

struct IntroductionView: View {
    let item: Item
    let settings: UserSettings
    let gotIt: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.lg) {
                    Text("New \(item.id.kind == .character ? "character" : "word")")
                        .font(Theme.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                    SessionPronunciation(item: item, toneColours: settings.toneColours)
                    VariantButtons(item: item, enabledVarieties: settings.enabledVarieties)
                    SessionGlosses(item: item, displayLangs: settings.displayLangs)
                    SessionExamples(item: item, settings: settings)
                }
                .padding(Theme.Space.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            PrimaryButton("Got it", action: gotIt)
                .keyboardShortcut(.defaultAction)
                .padding(.horizontal, Theme.Space.xl)
                .padding(.vertical, Theme.Space.md)
        }
    }
}
