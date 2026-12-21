import SwiftUI

@main
struct HanziApp: App {
    @State private var launch: Result<AppEnvironment, any Error>?

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-designGallery") {
                DesignGallery()
            } else {
                library
            }
            #else
            library
            #endif
        }
    }

    private var library: some View {
        Group {
            switch launch {
            case let .success(environment):
                RootView(environment: environment)
            case .failure:
                ContentUnavailableView {
                    Label("Couldn’t open Zideck", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Your study library or progress could not be opened.")
                } actions: {
                    Button(action: openLibrary) {
                        Text("Try Again")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
            case nil:
                ProgressView("Opening study library…")
            }
        }
        .task {
            if launch == nil {
                openLibrary()
            }
        }
    }

    private func openLibrary() {
        launch = Result { try AppEnvironment() }
    }
}
