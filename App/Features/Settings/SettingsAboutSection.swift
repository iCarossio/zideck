import HanziKit
import SwiftUI

struct SettingsAboutSection: View {
    let bundle: Bundle
    let meta: [String: String]
    let counts: ContentStore.Counts

    var body: some View {
        Section("About") {
            if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
               let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                LabeledContent("Version", value: "\(version) (\(build))")
                    .listRowBackground(Theme.surface)
            }
            LabeledContent("Content build", value: meta["build_date"] ?? "Unavailable")
                .listRowBackground(Theme.surface)
            LabeledContent("Characters", value: count("character_count", fallback: counts.characters))
                .listRowBackground(Theme.surface)
            LabeledContent("Words", value: count("word_count", fallback: counts.words))
                .listRowBackground(Theme.surface)
            LabeledContent("Word cards", value: count("word_card_count", fallback: counts.wordCards))
                .listRowBackground(Theme.surface)
            NavigationLink {
                AttributionsView(bundle: bundle)
            } label: {
                Text("Attributions")
                    .frame(minHeight: Theme.Size.touchTarget)
            }
            .accessibilityIdentifier("settings-attributions")
            .listRowBackground(Theme.surface)
        }
    }

    private func count(_ key: String, fallback: Int) -> String {
        (meta[key].flatMap(Int.init) ?? fallback).formatted()
    }
}

private struct AttributionsView: View {
    private struct Source: Decodable {
        let name: String
        let licence: String
        let credit: String
        let shipped: Bool
    }

    let bundle: Bundle
    @State private var sources: [Source]?
    @State private var failed = false

    var body: some View {
        Group {
            if let sources {
                if sources.isEmpty {
                    ContentUnavailableView("No attributions", systemImage: "books.vertical")
                } else {
                    List {
                        ForEach(sources.indices, id: \.self) { index in
                            let source = sources[index]
                            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                                Text(source.name)
                                    .font(Theme.body.weight(.semibold))
                                    .accessibilityAddTraits(.isHeader)
                                Text(source.licence)
                                    .font(Theme.caption.weight(.medium))
                                    .foregroundStyle(Theme.accent)
                                Text(source.credit)
                                    .font(Theme.detail)
                                    .foregroundStyle(Theme.secondaryText)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, Theme.Space.sm)
                            .listRowBackground(Theme.surface)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .listSectionMargins(.horizontal, Theme.Space.xl)
                    .scrollContentBackground(.hidden)
                }
            } else if failed {
                ContentUnavailableView("Attributions unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text("The source credits could not be loaded."))
            } else {
                ProgressView("Loading attributions…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.primaryText)
        .background(Theme.background)
        .navigationTitle("Attributions")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                let files = bundle.urls(forResourcesWithExtension: "json", subdirectory: "sources") ?? []
                let decoder = JSONDecoder()
                sources = try files.map { try decoder.decode(Source.self, from: Data(contentsOf: $0)) }
                    .filter(\.shipped)
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } catch {
                failed = true
            }
        }
    }
}
