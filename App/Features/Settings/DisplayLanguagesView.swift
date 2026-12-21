import HanziKit
import SwiftUI

/// Adds, removes and orders meaning languages: the only place where the chosen ones can be dragged.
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
                Section("Available") {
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
        Text("Drag to reorder. Every language listed is accepted as an answer.")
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
            // SwiftUI lists the last action first, so VoiceOver offers Move up, then Move down.
            .accessibilityAction(named: "Move down") { languages.move(language, by: 1) }
            .accessibilityAction(named: "Move up") { languages.move(language, by: -1) }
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
}

extension [Lang] {
    /// Moves a language one place up (-1) or down (+1), as the VoiceOver Move up and Move down actions
    /// do. A move past either end leaves the order unchanged.
    mutating func move(_ language: Lang, by offset: Int) {
        guard let index = firstIndex(of: language), indices.contains(index + offset) else { return }
        swapAt(index, index + offset)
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
