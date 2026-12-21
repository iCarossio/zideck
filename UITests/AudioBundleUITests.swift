import CryptoKit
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

    /// K4: an imported pack's chosen speaker plays a covered single syllable, in details and in the
    /// popover, and survives a relaunch. Uncovered syllables, words, the switch turned off, a refused
    /// replacement and removal keep or return to the bundled audio. The pack is written at run time.
    func testVoicePackSpeakersFallbackAndRelaunch() throws {
        continueAfterFailure = false
        let samples = try chooseVoiceSamples()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoicePack-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let good = try writeVoicePack(at: folder.appendingPathComponent("good"), pinyin: samples.covered.pinyin)
        let invalid = try writeVoicePack(at: folder.appendingPathComponent("invalid"), pinyin: samples.covered.pinyin,
                                         corrupt: true)
        let covered = samples.covered.character
        let female = "voice/FV1/\(samples.covered.pinyin)|file"
        let male = "voice/MV1/\(samples.covered.pinyin)|file"

        var app = launchForVoices(["-resetStore", "-voicePackSource", good.path])
        var playback = app.descendants(matching: .any)["debug-audio-state"]
        openVoiceSettings(app)
        waitForText("Built-in", in: app.descendants(matching: .any)["settings-voice"].firstMatch)
        app.buttons["settings-voice-import"].tap()
        let toggle = app.switches["settings-voice-pack"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "1")
        attach("voice-pack-on", app: app)
        reveal(app.buttons["settings-voice-preview"], in: app).tap()
        waitForValue(female, in: playback)

        openDetail(samples.uncovered.character, in: app)
        app.buttons["Play pronunciation"].tap()
        waitForValue("\(samples.uncovered.key)|file", in: playback)
        app.buttons["Close details"].tap()
        openDetail(covered, in: app)
        app.buttons["Play pronunciation"].tap()
        waitForValue(female, in: playback)
        app.buttons["Close details"].tap()
        openWord(samples.word.character, in: app)
        app.buttons["Play pronunciation"].firstMatch.tap()
        waitForValue("\(samples.word.key)|file", in: playback)
        app.buttons["Close details"].firstMatch.tap()

        // Switching speaker applies at once, here through the character popover's autoplay.
        openVoiceSettings(app)
        reveal(app.buttons["settings-voice-speaker"], in: app).tap()
        let maleOption = app.buttons["Male 1"].firstMatch
        XCTAssertTrue(maleOption.waitForExistence(timeout: 10))
        maleOption.tap()
        waitForText("Male 1", in: reveal(app.buttons["settings-voice-speaker"], in: app))
        openDetail(covered, in: app)
        app.buttons["\(covered), show details"].tap()
        waitForValue(male, in: playback)
        app.terminate()

        // The choice survives a relaunch; a corrupt replacement is refused and the pack stays.
        app = launchForVoices(["-voicePackSource", invalid.path])
        playback = app.descendants(matching: .any)["debug-audio-state"]
        openDetail(covered, in: app)
        app.buttons["Play pronunciation"].tap()
        waitForValue(male, in: playback)
        app.buttons["Close details"].tap()
        openVoiceSettings(app)
        reveal(app.buttons["settings-voice-import"], in: app).tap()
        let refused = app.alerts["Couldn’t import the voice pack"]
        XCTAssertTrue(refused.waitForExistence(timeout: 20), app.debugDescription)
        attach("voice-pack-refused", app: app)
        refused.buttons["OK"].tap()
        waitForText("Male 1", in: reveal(app.buttons["settings-voice-speaker"], in: app))

        reveal(app.switches["settings-voice-pack"], in: app)
            .coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        waitForValue("0", in: app.switches["settings-voice-pack"])
        openDetail(covered, in: app)
        app.buttons["Play pronunciation"].tap()
        waitForValue("\(samples.covered.key)|file", in: playback)
        app.buttons["Close details"].tap()
        openVoiceSettings(app)
        reveal(app.switches["settings-voice-pack"], in: app)
            .coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        reveal(app.buttons["settings-voice-preview"], in: app).tap()
        waitForValue(male, in: playback)

        reveal(app.buttons["settings-voice-remove"], in: app).tap()
        waitForText("Built-in", in: app.descendants(matching: .any)["settings-voice"].firstMatch)
        openDetail(covered, in: app)
        app.buttons["Play pronunciation"].tap()
        waitForValue("\(samples.covered.key)|file", in: playback)
    }

    /// Captures the voice rows without a pack, with the pack on, the speaker list and the pack off,
    /// each with its accessibility audit. Runs only with HANZI_CAPTURE_SETTINGS=1.
    func testCaptureVoiceSettings() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HANZI_CAPTURE_SETTINGS"] == "1",
                          "Set HANZI_CAPTURE_SETTINGS in the test run configuration to capture screenshots.")
        continueAfterFailure = false
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoicePack-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let pack = try writeVoicePack(at: folder.appendingPathComponent("pack"), pinyin: "ma3")
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-noSynthesis", "-voicePackSource", pack.path,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        openVoiceSettings(app)
        captureVoiceSection("voice-none", first: app.descendants(matching: .any)["settings-voice"].firstMatch, app)
        reveal(app.buttons["settings-voice-import"], in: app).tap()
        XCTAssertTrue(app.switches["settings-voice-pack"].waitForExistence(timeout: 20))
        captureVoiceSection("voice-on", first: app.switches["settings-voice-pack"], app)
        reveal(app.buttons["settings-voice-speaker"], in: app).tap()
        XCTAssertTrue(app.buttons["Male 1"].firstMatch.waitForExistence(timeout: 10))
        captureVoice("voice-speakers", app)
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        reveal(app.switches["settings-voice-pack"], in: app)
            .coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        waitForValue("0", in: app.switches["settings-voice-pack"])
        captureVoiceSection("voice-off", first: app.switches["settings-voice-pack"], app)
    }

    /// Captures the voice section from its first row to its footer, both whole between the bars.
    /// When the section is taller than the screen, a `-footer` capture shows the lower rows and the
    /// footer, and the main capture shows the section from its first row.
    private func captureVoiceSection(_ name: String, first: XCUIElement, _ app: XCUIApplication) {
        let footer = app.staticTexts["settings-voice-footer"].firstMatch
        revealWhole(footer, in: app)
        if isWhollyVisible(first, in: app) {
            captureVoice(name, app)
            return
        }
        captureVoice("\(name)-footer", app)
        revealWhole(first, in: app)
        captureVoice(name, app)
    }

    private func isWhollyVisible(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        element.exists && element.frame.minY >= app.navigationBars.firstMatch.frame.maxY
            && element.frame.maxY <= app.tabBars.firstMatch.frame.minY
    }

    /// Scrolls Settings in short steps until the whole element sits between the bars.
    private func revealWhole(_ element: XCUIElement, in app: XCUIApplication) {
        let list = app.collectionViews.firstMatch
        for _ in 0..<30 where !isWhollyVisible(element, in: app) {
            let down = !element.exists || element.frame.maxY > app.tabBars.firstMatch.frame.minY
            let lower = list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.6))
            let upper = list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.45))
            if down { lower.press(forDuration: 0.05, thenDragTo: upper) } else { upper.press(forDuration: 0.05, thenDragTo: lower) }
        }
        XCTAssertTrue(isWhollyVisible(element, in: app), element.debugDescription)
    }

    /// Attaches a screenshot, the accessibility audit and the elements on screen in VoiceOver order.
    private func captureVoice(_ name: String, _ app: XCUIApplication) {
        attach(name, app: app)
        var issues: [String] = []
        try? app.performAccessibilityAudit(for: [.dynamicType, .textClipped, .hitRegion, .sufficientElementDescription]) { issue in
            let element = issue.element.map { "\($0.elementType.rawValue) '\($0.label)' id '\($0.identifier)' \($0.frame)" } ?? "none"
            issues.append("\(issue.auditType): \(issue.compactDescription) [\(element)]")
            return true
        }
        var elements: [String] = []
        func walk(_ element: any XCUIElementSnapshot) {
            if !element.label.isEmpty, app.frame.intersects(element.frame) {
                let value = element.value.map { " = \($0)" } ?? ""
                elements.append("\(element.elementType.rawValue) \(element.identifier) '\(element.label)'\(value) \(element.frame)")
            }
            element.children.forEach(walk)
        }
        if let snapshot = try? app.snapshot() { walk(snapshot) }
        let attachment = XCTAttachment(string: (["Audit issues: \(issues.count)"] + issues + ["", "Elements in order:"] + elements)
            .joined(separator: "\n"))
        attachment.name = "\(name)-accessibility"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private struct VoiceSample {
        let character: String
        let pinyin: String
        let key: String
    }

    /// Two recorded characters with single toned syllables, the first covered by the test pack,
    /// and a recorded word.
    private func chooseVoiceSamples() throws -> (covered: VoiceSample, uncovered: VoiceSample, word: VoiceSample) {
        let manifestURL = repoRoot().appendingPathComponent("Content/audio_manifest.json")
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        let recorded = Set(manifest.entries.keys).subtracting(manifest.missing.values.flatMap { $0 })
        let bundle = Bundle(for: AudioBundleUITests.self)
        let content = try ContentStore(path: try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite")).path)
        func sample(_ row: ContentRow) -> VoiceSample? {
            guard let reading = content.item(row.id)?.standardPronunciations.first, let key = reading.audioKey,
                  recorded.contains(key) else { return nil }
            return VoiceSample(character: row.text, pinyin: reading.pinyin, key: key)
        }
        let syllables = content.characters(range: 1...200).compactMap(sample)
            .filter { $0.pinyin.range(of: "^[a-uw-z]{1,6}[1-4]$", options: .regularExpression) != nil }
        let covered = try XCTUnwrap(syllables.first)
        let uncovered = try XCTUnwrap(syllables.first { $0.pinyin != covered.pinyin })
        let word = try XCTUnwrap(content.words(range: 1...200).compactMap(sample).first { $0.character.count > 1 })
        return (covered, uncovered, word)
    }

    /// Writes a pack with two speakers of one syllable: silent MP3 frames that differ per file.
    /// `corrupt` changes one byte after the checksum was recorded.
    private func writeVoicePack(at root: URL, pinyin: String, corrupt: Bool = false) throws -> URL {
        var recordings: [[String: Any]] = []
        for speaker in ["FV1", "MV1"] {
            let path = "\(speaker)/\(pinyin)_\(speaker).mp3"
            let label = Data(SHA256.hash(data: Data(path.utf8)))
            let frame = Data([0xFF, 0xFB, 0x90, 0xC0]) + Data(repeating: 0, count: 17)
                + Data((0..<13).flatMap { _ in label }.prefix(417 - 4 - 17))
            var data = (0..<40).reduce(Data()) { data, _ in data + frame }
            recordings.append(["pinyin": pinyin, "speaker": speaker, "path": path, "bytes": data.count,
                               "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()])
            if corrupt && speaker == "MV1" { data[data.count - 1] ^= 0xFF }
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let manifest: [String: Any] = [
            "format": "hanzi-voice-pack", "version": 1,
            "source": "Synthetic test recordings", "attribution": "AudioBundleUITests",
            "approved_by": "test", "approved_on": "2026-12-19",
            "speakers": [["id": "FV1", "label": "Female 1"], ["id": "MV1", "label": "Male 1"]],
            "recordings": recordings,
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("voices.json"))
        return root
    }

    private func launchForVoices(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestingPersistent", "-noSynthesis"] + arguments
            + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["debug-audio-state"].waitForExistence(timeout: 10))
        return app
    }

    private func openVoiceSettings(_ app: XCUIApplication) {
        selectTab("Settings", in: app)
        let voice = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier IN %@", ["settings-voice", "settings-voice-pack"])).firstMatch
        reveal(voice, in: app)
    }

    private func openWord(_ word: String, in app: XCUIApplication) {
        selectTab("Words", in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        let clear = search.buttons["Clear text"]
        if clear.exists { clear.tap() }
        search.typeText(word)
        search.typeKey("\n", modifierFlags: [])
        let cell = app.buttons["word-\(word)"].firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 10), app.debugDescription)
        cell.tap()
        XCTAssertTrue(app.staticTexts["Word details"].waitForExistence(timeout: 5))
    }

    /// Taps the tab until it is selected: a tap while details are closing can be lost.
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.firstMatch.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        for _ in 0..<3 where !tab.isSelected {
            tab.tap()
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: tab)
            _ = XCTWaiter.wait(for: [selected], timeout: 3)
        }
        XCTAssertTrue(tab.isSelected, name)
    }

    /// Scrolls Settings until the element sits between the bars, and returns it.
    @discardableResult
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        let list = app.collectionViews.firstMatch
        for _ in 0..<15 {
            if element.exists, element.isHittable,
               element.frame.midY > app.navigationBars.firstMatch.frame.maxY + 8,
               element.frame.midY < app.tabBars.firstMatch.frame.minY - 8 {
                return element
            }
            let down = !element.exists || element.frame.midY > app.tabBars.firstMatch.frame.minY - 8
            let lower = list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.75))
            let upper = list.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.32))
            if down { lower.press(forDuration: 0.05, thenDragTo: upper) } else { upper.press(forDuration: 0.05, thenDragTo: lower) }
        }
        XCTFail("Could not reveal \(element.debugDescription)")
        return element
    }

    /// Waits until the element's label or value ends with the text.
    private func waitForText(_ text: String, in element: XCUIElement) {
        let shown = NSPredicate(format: "value == %@ OR label ENDSWITH %@", text, text)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: shown, object: element)], timeout: 10),
                       .completed, element.debugDescription)
    }

    private func waitForValue(_ value: String, in element: XCUIElement) {
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 10), .completed, "\(value): \(element.value ?? "<none>")")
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
        search.typeKey("\n", modifierFlags: [])
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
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
