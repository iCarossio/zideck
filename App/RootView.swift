import HanziKit
import SwiftUI

struct RootView: View {
    private enum Section {
        case today, characters, words, settings
    }

    private struct StudyRequest: Identifiable {
        let kind: ItemKind
        let newCards: Bool
        var id: ItemKind { kind }

        init(kind: ItemKind, newCards: Bool = true) {
            self.kind = kind
            self.newCards = newCards
        }
    }

    let environment: AppEnvironment
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var section: Section = .today
    @State private var study: StudyRequest?
    @State private var today = TodayViewModel()
    @State private var reminder = ReminderScheduler()

    var body: some View {
        tabs
        .background {
            StudyKeyboard(submit: startShortcut)
                .frame(width: 0, height: 0)
        }
        .fullScreenCover(item: $study, onDismiss: environment.studyDidDismiss) { request in
            SessionView(kind: request.kind, newCards: request.newCards)
                .environment(environment)
                .rubyPreferences(from: environment.settings)
                #if DEBUG
                .overlay(alignment: .topLeading) {
                    if environment.isUITesting {
                        UITestState(environment: environment)
                    }
                }
                #endif
        }
        .environment(environment)
        .environment(reminder)
        .rubyPreferences(from: environment.settings)
        .task { try? await environment.loadSettings() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase != .inactive else { return }
            reminder.reschedule(using: environment, inBackground: phase == .background)
        }
        .tint(colorScheme == .dark ? Color(red: 0.39, green: 0.82, blue: 0.76)
                                    : Color(red: 15 / 255, green: 118 / 255, blue: 110 / 255))
        // These accessibility elements are compiled out of Release builds.
        #if DEBUG
        .overlay(alignment: .topLeading) {
            if environment.isUITesting && study == nil {
                UITestState(environment: environment)
            }
        }
        #endif
    }

    private var tabs: some View {
        TabView(selection: $section) {
            Tab("Today", systemImage: "clock", value: Section.today) {
                TodayView(model: today) { kind, newCards in
                    study = StudyRequest(kind: kind, newCards: newCards)
                }
            }
            Tab("Characters", systemImage: "square.grid.2x2", value: Section.characters) {
                CharactersView()
                    .safeAreaInset(edge: .bottom) {
                        studyButton("Study characters", kind: .character, in: .characters)
                    }
            }
            Tab("Words", systemImage: "text.alignleft", value: Section.words) {
                WordsView()
                    .safeAreaInset(edge: .bottom) {
                        studyButton("Study words", kind: .word, in: .words)
                    }
            }
            Tab("Settings", systemImage: "gearshape", value: Section.settings) {
                SettingsView()
            }
        }
        .tabViewStyle(.tabBarOnly)
    }

    private func studyButton(_ title: String, kind: ItemKind, in tab: Section) -> some View {
        PrimaryButton(title) { study = StudyRequest(kind: kind) }
            .keyboardShortcut(section == tab && study == nil ? .defaultAction : nil)
            .padding(.horizontal, Theme.Space.xl)
            .padding(.vertical, Theme.Space.sm)
            .background(Theme.background)
    }

    private var startShortcut: (() -> Void)? {
        guard study == nil else { return nil }
        if section == .today {
            guard let kind = today.snapshot?.startKind else { return nil }
            return { study = StudyRequest(kind: kind) }
        }
        // Settings has no study button, so the keyboard shortcut starts nothing there either.
        guard section != .settings else { return nil }
        return { study = StudyRequest(kind: section == .words ? .word : .character) }
    }
}

struct DeckCountView: View {
    let title: LocalizedStringKey
    let count: Int
    let label: LocalizedStringKey
    let symbol: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(title)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)

                if count == 0 {
                    ContentUnavailableView("No study items", systemImage: symbol)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: symbol)
                            .font(.title2)
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text(count, format: .number)
                            .font(.largeTitle.bold())
                            .monospacedDigit()
                        Text(label)
                            .font(.body)
                            .foregroundStyle(colorScheme == .dark ? Color.secondary
                                             : Color(red: 91 / 255, green: 98 / 255, blue: 112 / 255))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
                    .background(.regularMaterial, in: .rect(cornerRadius: 20))
                    .overlay {
                        RoundedRectangle(cornerRadius: 20)
                            .strokeBorder(.quaternary, lineWidth: 1)
                    }
                }
            }
            .padding(24)
        }
        .background(colorScheme == .dark ? Color(uiColor: .systemBackground) : .white)
    }
}

#if DEBUG
private struct UITestState: View {
    let environment: AppEnvironment
    @State private var progress = ""

    var body: some View {
        VStack(spacing: 0) {
            stateElement("debug-progress-summary", value: progress)
            stateElement("debug-audio-state", value: audioState)
            // Read with the audio state, which every play request resets, so both update together.
            stateElement("debug-audio-count", value: "\(environment.audio.debugPlayCount)")
        }
        .allowsHitTesting(false)
        .task {
            while !Task.isCancelled {
                if let counts = try? await environment.progress.activityCounts() {
                    progress = "introduced=\(counts.introduced);flags=\(counts.flags);overrides=\(counts.overrides)"
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func stateElement(_ identifier: String, value: String) -> some View {
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(identifier)
            .accessibilityIdentifier(identifier)
            .accessibilityValue(value)
    }

    private var audioState: String {
        guard let playback = environment.audio.lastPlayback else { return "" }
        let source = switch playback.source {
        case .file: "file"
        case .synthesis: "synthesis"
        case .missing: "missing"
        }
        return "\(playback.key)|\(source)"
    }
}
#endif
