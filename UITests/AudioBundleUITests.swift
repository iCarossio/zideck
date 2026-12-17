import HanziKit
import XCTest

@MainActor
final class AudioBundleUITests: XCTestCase {
    private struct Manifest: Decodable {
        let entries: [String: String]
        let missing: [String: [String]]
    }

    private struct Sample {
        let character: String
        let key: String
    }

    func testRecordedAndUnresolvedSyllables() throws {
        continueAfterFailure = false
        let samples = try chooseSamples()
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-noSynthesis", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let playback = app.descendants(matching: .any)["debug-audio-state"]
        XCTAssertTrue(playback.waitForExistence(timeout: 10))
        openDetail(samples.recorded.character, in: app)
        app.buttons["Play pronunciation"].tap()
        waitForPlayback(samples.recorded.key, source: "file", element: playback)
        XCTAssertFalse(app.staticTexts["Audio unavailable"].exists)
        XCTAssertFalse(app.staticTexts["Synthetic voice"].exists)
        attach("audio-file", app: app)
        app.buttons["Close details"].tap()

        openDetail(samples.unresolved.character, in: app)
        app.buttons["Play pronunciation"].tap()
        waitForPlayback(samples.unresolved.key, source: "missing", element: playback)
        XCTAssertTrue(app.staticTexts["Audio unavailable"].waitForExistence(timeout: 5))
        attach("audio-missing", app: app)
    }

    private func chooseSamples() throws -> (recorded: Sample, unresolved: Sample) {
        let manifestURL = repoRoot().appendingPathComponent("Content/audio_manifest.json")
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        let recordedKeys = Set(manifest.entries.keys)
        let unresolvedKeys = Set(manifest.missing.values.flatMap { $0 })
        let bundle = Bundle(for: AudioBundleUITests.self)
        let database = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: database.path)

        var recorded: Sample?
        var unresolved: Sample?
        for row in content.characters(range: 1...content.counts.characters) {
            guard let key = content.item(row.id)?.standardPronunciations.first?.audioKey else { continue }
            if recorded == nil, recordedKeys.contains(key), !unresolvedKeys.contains(key) {
                recorded = Sample(character: row.text, key: key)
            }
            if unresolved == nil, unresolvedKeys.contains(key), !recordedKeys.contains(key) {
                unresolved = Sample(character: row.text, key: key)
            }
            if recorded != nil, unresolved != nil { break }
        }
        return (try XCTUnwrap(recorded, "No recorded standard syllable"),
                try XCTUnwrap(unresolved, "No unresolved standard syllable"))
    }

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func openDetail(_ character: String, in app: XCUIApplication) {
        let tab = app.tabBars.firstMatch.buttons["Characters"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        if !tab.isSelected { tab.tap() }
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        let clear = search.buttons["Clear text"]
        if clear.exists { clear.tap() }
        search.typeText(character)
        let cell = app.buttons["character-\(character)"]
        XCTAssertTrue(cell.waitForExistence(timeout: 5))
        cell.tap()
        XCTAssertTrue(app.staticTexts["Character details"].waitForExistence(timeout: 5))
        let play = app.buttons["Play pronunciation"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
    }

    private func waitForPlayback(_ key: String, source: String, element: XCUIElement) {
        let expected = "\(key)|\(source)"
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 10), .completed, "Playback: \(element.value ?? "<none>")")
        XCTAssertTrue((element.value as? String)?.hasSuffix("|\(source)") == true)
    }

    private func attach(_ name: String, app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
