import HanziKit
import SwiftUI

struct SettingsAboutSection: View {
    let bundle: Bundle
    let meta: [String: String]
    let counts: ContentStore.Counts

    var body: some View {
        Section {
            if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
               let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                row("Version", value: "\(version) (\(build))")
            }
            row("Content build", value: meta["build_date"] ?? "Unavailable")
            row("Characters", value: count("character_count", fallback: counts.characters))
            row("Words", value: count("word_count", fallback: counts.words))
            row("Word cards", value: count("word_card_count", fallback: counts.wordCards))
            row("Cards offline", value: (counts.characters + counts.wordCards).formatted())
            NavigationLink {
                AttributionsView(bundle: bundle)
            } label: {
                Text("Attributions")
                    .frame(minHeight: Theme.Size.touchTarget)
            }
            .accessibilityIdentifier("settings-attributions")
            .settingsRow()
        } header: {
            SettingsHeader("About")
        }
    }

    private func row(_ title: LocalizedStringKey, value: String) -> some View {
        LabeledContent(title, value: value)
            .frame(minHeight: Theme.Size.touchTarget)
            .settingsRow()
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
        let url: URL?
        let upstreamURL: URL?
        let licenceURL: URL?
        let extractionScript: URL?

        enum CodingKeys: String, CodingKey {
            case name, licence, credit, shipped, url
            case upstreamURL = "upstream_url"
            case licenceURL = "licence_url"
            case extractionScript = "extraction_script"
        }

        /// Links shown under the credit: the project page, the licence text and the extraction script.
        var links: [(title: String, url: URL)] {
            [("Source", upstreamURL ?? url), ("Licence", licenceURL), ("Extraction script", extractionScript)]
                .compactMap { title, url in url.map { (title, $0) } }
        }
    }

    let bundle: Bundle
    @State private var sources: [Source]?
    @State private var failed = false

    private func links(of source: Source) -> some View {
        ForEach(source.links, id: \.title) { link in
            // The 44 pt frame sits inside the link so the whole area opens it, not only the word.
            Link(destination: link.url) {
                Text(link.title)
                    .frame(minWidth: Theme.Size.touchTarget, minHeight: Theme.Size.touchTarget, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .font(Theme.detail.weight(.medium))
            .foregroundStyle(Theme.accent)
        }
    }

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
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: Theme.Space.lg) { links(of: source) }
                                    VStack(alignment: .leading, spacing: 0) { links(of: source) }
                                }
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
