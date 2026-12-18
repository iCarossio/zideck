import HanziKit
import SwiftUI

/// Adds and removes meaning languages. The chosen ones keep their numbered, draggable rows here too.
struct DisplayLanguagesView: View {
    @Binding var languages: [Lang]

    var body: some View {
        Form {
            Section {
                MeaningLanguageRows(languages: $languages, removable: true)
            } header: {
                Text("Shown on cards")
            } footer: {
                MeaningLanguageRows.footer
            }

            let available = Lang.allCases.filter { !languages.contains($0) }
            if !available.isEmpty {
                Section("Available languages") {
                    ForEach(available, id: \.self) { language in
                        Button {
                            languages.append(language)
                        } label: {
                            Label(language.settingsName, systemImage: "plus.circle")
                                .foregroundStyle(Theme.primaryText)
                                .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .accessibilityLabel("Add \(language.settingsName)")
                        .listRowBackground(Theme.surface)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .listSectionMargins(.horizontal, Theme.Space.xl)
        .navigationTitle("Meaning languages")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The chosen meaning languages as numbered rows. A long press drags a row to a new place, without an
/// Edit button; VoiceOver users get Move up and Move down actions instead.
struct MeaningLanguageRows: View {
    static var footer: Text {
        Text("Drag to reorder. The first language is shown first on cards and in details. Every language listed is accepted as an answer.")
            .foregroundStyle(Theme.secondaryText)
    }

    @Binding var languages: [Lang]
    var removable = false
    var rowBackground = Theme.surface

    var body: some View {
        ForEach(Array(languages.enumerated()), id: \.element) { index, language in
            row(language, number: index + 1)
                .listRowBackground(rowBackground)
                .listRowInsets(.init(top: 0, leading: Theme.Space.lg, bottom: 0, trailing: Theme.Space.sm))
        }
        .onMove { from, to in languages.move(fromOffsets: from, toOffset: to) }
    }

    private func row(_ language: Lang, number: Int) -> some View {
        HStack(spacing: Theme.Space.md) {
            HStack(spacing: Theme.Space.md) {
                Text(number, format: .number)
                    .font(Theme.smallCaption.bold())
                    .foregroundStyle(Theme.onAccent)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(Theme.accentFill, in: .circle)
                Text(language.settingsName)
                    .foregroundStyle(Theme.primaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(language.settingsName)
            .accessibilityValue("\(number) of \(languages.count)")
            .accessibilityIdentifier("settings-language-\(language.rawValue)")
            .accessibilityAction(named: "Move up") { move(language, by: -1) }
            .accessibilityAction(named: "Move down") { move(language, by: 1) }
            if removable {
                Button(role: .destructive) {
                    languages.removeAll { $0 == language }
                } label: {
                    Image(systemName: "minus.circle")
                        .frame(width: Theme.Size.touchTarget, height: Theme.Size.touchTarget)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(language.settingsName)")
                .disabled(languages.count == 1)
            }
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(Theme.secondaryText)
                .frame(width: Theme.Size.touchTarget, height: Theme.Size.touchTarget)
                .accessibilityHidden(true)
        }
        .frame(minHeight: Theme.Size.touchTarget)
    }

    private func move(_ language: Lang, by offset: Int) {
        guard let index = languages.firstIndex(of: language), languages.indices.contains(index + offset) else { return }
        languages.swapAt(index, index + offset)
    }
}

extension Lang {
    var settingsName: String {
        switch self {
        case .fr: "French"
        case .en: "English"
        case .es: "Spanish"
        }
    }
}
