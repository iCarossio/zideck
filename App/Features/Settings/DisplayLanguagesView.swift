import HanziKit
import SwiftUI

struct DisplayLanguagesView: View {
    @Binding var languages: [Lang]

    var body: some View {
        Form {
            Section {
                ForEach(languages, id: \.self) { language in
                    Button(role: .destructive) {
                        languages.removeAll { $0 == language }
                    } label: {
                        label(language, symbol: "minus.circle")
                    }
                    .accessibilityLabel("Remove \(language.settingsName)")
                    .disabled(languages.count == 1)
                    .listRowBackground(Theme.surface)
                }
                .onMove { from, to in languages.move(fromOffsets: from, toOffset: to) }
            } header: {
                Text("Shown on cards")
            } footer: {
                Text("The first available translation is shown as the main meaning. Choose Edit to change the order.")
                    .foregroundStyle(Theme.secondaryText)
            }

            let available = Lang.allCases.filter { !languages.contains($0) }
            if !available.isEmpty {
                Section("Available languages") {
                    ForEach(available, id: \.self) { language in
                        Button {
                            languages.append(language)
                        } label: {
                            label(language, symbol: "plus.circle")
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
        .navigationTitle("Card languages")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton().disabled(languages.count < 2) }
    }

    private func label(_ language: Lang, symbol: String) -> some View {
        Label(language.settingsName, systemImage: symbol)
            .foregroundStyle(Theme.primaryText)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget, alignment: .leading)
            .contentShape(.rect)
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
