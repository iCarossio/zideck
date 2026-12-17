import HanziKit
import SwiftUI

struct VariantButtons: View {
    let item: Item
    let enabledVarieties: Set<Variety>

    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        ForEach(playableReadings, id: \.variety) { reading in
            row(reading)
        }
    }

    private var playableReadings: [Pronunciation] {
        let readings = item.variants(enabledVarieties)
        guard !readings.isEmpty, let resources = environment.bundle.resourceURL else { return [] }
        let library = AudioLibrary(root: resources.appendingPathComponent("Audio", isDirectory: true))
        return Variety.allCases.compactMap { variety in
            readings.first { reading in
                guard reading.variety == variety, let key = reading.audioKey else { return false }
                return library.url(for: key) != nil
            }
        }
    }

    private func row(_ reading: Pronunciation) -> some View {
        let label: String
        let title: String
        switch reading.variety {
        case .erhua: (label, title) = ("儿", "Also heard, erhua")
        case .fullTone: (label, title) = ("全", "Also heard, full tone (Taiwan, south)")
        case .taiwan: (label, title) = ("台", "Also heard, Taiwan")
        case .southern: (label, title) = ("南", "Also heard, southern accent")
        case .standard: (label, title) = ("", "")
        }

        return HStack(spacing: Theme.Space.md) {
            VStack(alignment: .leading, spacing: Theme.Space.ruby) {
                Text(title)
                    .font(Theme.smallCaption)
                    .foregroundStyle(Theme.secondaryText)
                Text(displayPinyin(for: reading))
                    .font(Theme.answer)
                    .foregroundStyle(Theme.primaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            AudioButton(label: label) {
                // Speech synthesis from the written item cannot reproduce the regional reading.
                Task { await environment.audio.play(reading, text: "") }
            }
            .accessibilityIdentifier("variant-play-\(reading.variety.rawValue)")
            .accessibilityHint(title)
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, 10)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.field))
    }

    private func displayPinyin(for reading: Pronunciation) -> String {
        guard reading.variety == .erhua else { return reading.pinyinMarks }
        return RubyText.units(for: item.text, pinyinMarks: reading.pinyinMarks, joinsErhuaSuffix: true)
            .compactMap(\.pinyin)
            .joined(separator: " ")
    }
}
