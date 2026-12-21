import HanziKit
import SwiftUI
import UIKit
import XCTest
@testable import Hanzi

/// The VoiceOver Move up and Move down actions on the meaning language rows. XCUITest can hear
/// "Actions available" but cannot run a custom action, so this test shows the real languages screen in
/// a window, finds each row in the accessibility tree VoiceOver reads, and runs its named actions.
@MainActor
final class MeaningLanguageMoveTests: XCTestCase {
    func testMoveUpAndDownReorderAndStopAtTheEnds() throws {
        let model = Model()
        // As the first hosted test, it can start while the host scene is still activating.
        var activeScene: UIWindowScene?
        let sceneDeadline = Date().addingTimeInterval(10)
        while activeScene == nil, Date() < sceneDeadline {
            activeScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
            if activeScene == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        }
        let scene = try XCTUnwrap(activeScene, "Expected an active host window scene. \(hostState())")
        try loadAccessibilityRuntime()
        let previousKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Screen(model: model))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKeyWindow?.makeKey()
        }
        XCTAssertTrue(window.isKeyWindow, "Expected the hosted languages window to become key. \(hostState(window))")

        let cases: [(language: String, action: String, expected: [Lang], value: String)] = [
            ("English", "Move up", [.en, .fr, .es], "1 of 3"),
            ("English", "Move up", [.en, .fr, .es], "1 of 3"),
            ("French", "Move down", [.en, .es, .fr], "3 of 3"),
            ("French", "Move down", [.en, .es, .fr], "3 of 3"),
            ("Spanish", "Move up", [.es, .en, .fr], "1 of 3"),
            ("English", "Move down", [.es, .fr, .en], "3 of 3"),
        ]
        for entry in cases {
            let row = try waitForElement(labelled: entry.language, in: window)
            let names = (row.accessibilityCustomActions ?? []).map(\.name)
            XCTAssertEqual(names, ["Move up", "Move down"], entry.language)
            let action = try XCTUnwrap(row.accessibilityCustomActions?.first { $0.name == entry.action })
            XCTAssertTrue(try XCTUnwrap(action.actionHandler)(action))
            XCTAssertEqual(model.languages, entry.expected, "\(entry.language) \(entry.action)")
            let moved = try waitForElement(labelled: entry.language, value: entry.value, in: window)
            XCTAssertEqual(moved.accessibilityValue, entry.value, "\(entry.language) \(entry.action)")
        }
    }

    private func loadAccessibilityRuntime() throws {
        #if targetEnvironment(simulator)
        // Hosted tests can start before any accessibility client has loaded the accessibility bundles.
        // Initialize only the UIKit and SwiftUI bundles needed by the hosted screen.
        let selector = NSSelectorFromString("accessibilityInitializeBundle")
        for framework in ["UIKit", "SwiftUI"] {
            let path = "/System/Library/AccessibilityBundles/\(framework).axbundle/\(framework)"
            // Keep the bundle loaded for the lifetime of the test host.
            _ = try XCTUnwrap(dlopen(path, RTLD_NOW), dlerror().map { String(cString: $0) } ?? path)
            let principalClass: AnyClass = try XCTUnwrap(NSClassFromString("AX\(framework)Glue"))
            let method = try XCTUnwrap(class_getClassMethod(principalClass, selector))
            typealias InitializeBundle = @convention(c) (AnyClass, Selector) -> Void
            unsafeBitCast(method_getImplementation(method), to: InitializeBundle.self)(principalClass, selector)
        }
        #endif
    }

    @Observable fileprivate final class Model {
        var languages: [Lang] = [.fr, .en, .es]
    }

    fileprivate struct Screen: View {
        @Bindable var model: Model

        var body: some View {
            NavigationStack { DisplayLanguagesView(languages: $model.languages) }
        }
    }

    /// Gives SwiftUI time to publish the row and its new accessibility value after a move.
    private func waitForElement(labelled label: String, value: String? = nil, in window: UIWindow) throws -> NSObject {
        let deadline = Date().addingTimeInterval(5)
        var labels = Set<String>()
        var row: NSObject?
        while true {
            window.layoutIfNeeded()
            row = element(labelled: label, in: window, labels: &labels)
            if let row, value == nil || row.accessibilityValue == value { return row }

            let now = Date()
            guard now < deadline else { break }
            RunLoop.main.run(until: min(deadline, now.addingTimeInterval(0.05)))
        }
        return try XCTUnwrap(row, """
            Timed out waiting for \(label). Accessibility labels found: \(labels.sorted())
            \(hostState(window))
            """)
    }

    private func hostState(_ testWindow: UIWindow? = nil) -> String {
        let app = UIApplication.shared
        let scenes = app.connectedScenes.compactMap { $0 as? UIWindowScene }.map { scene in
            "\(scene.session.persistentIdentifier) state=\(scene.activationState) windows=\(scene.windows.map(windowState))"
        }.sorted()
        return """
            Application state: \(app.applicationState)
            Test window: \(testWindow.map(windowState) ?? "none")
            Connected window scenes: \(scenes)
            """
    }

    private func windowState(_ window: UIWindow) -> String {
        let rootView = window.rootViewController?.viewIfLoaded
        return """
            \(type(of: window)) scene=\(window.windowScene?.session.persistentIdentifier ?? "none") \
            frame=\(window.frame) hidden=\(window.isHidden) key=\(window.isKeyWindow) \
            rootViewAttached=\(rootView?.window === window) rootViewFrame=\(String(describing: rootView?.frame))
            """
    }

    private func element(labelled label: String, in window: UIWindow, labels: inout Set<String>) -> NSObject? {
        var queue: [NSObject] = [window]
        var seen = Set<ObjectIdentifier>()
        while !queue.isEmpty {
            let object = queue.removeFirst()
            guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
            if object.isAccessibilityElement, let foundLabel = object.accessibilityLabel {
                labels.insert(foundLabel)
                if foundLabel == label, !(object.accessibilityCustomActions ?? []).isEmpty {
                    return object
                }
            }
            if let view = object as? UIView { queue += view.subviews }
            if let children = object.accessibilityElements as? [NSObject] {
                queue += children
            } else {
                let count = object.accessibilityElementCount()
                if count != NSNotFound, count > 0 {
                    queue += (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
                }
            }
        }
        return nil
    }
}
