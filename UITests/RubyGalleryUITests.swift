import XCTest

final class RubyGalleryUITests: XCTestCase {
    @MainActor
    func testGallery() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-designGallery", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let rubyPage = app.buttons["Ruby"]
        let sentencePage = app.buttons["Sentence"]
        let controlsPage = app.buttons["Controls"]
        let statesPage = app.buttons["States"]
        XCTAssertTrue(rubyPage.waitForExistence(timeout: 10))
        for segment in [rubyPage, sentencePage, controlsPage, statesPage] {
            assertTouchTarget(segment)
        }
        XCTAssertTrue(rubyPage.isSelected)
        let character = app.descendants(matching: .any)["ruby-character"]
        XCTAssertTrue(character.waitForExistence(timeout: 5))
        XCTAssertEqual(character.label, "好")
        XCTAssertEqual(character.value as? String, "hǎo")

        let word = app.descendants(matching: .any)["ruby-word"]
        XCTAssertEqual(word.label, "朋友")
        XCTAssertEqual(word.value as? String, "péng you")

        let longWord = app.descendants(matching: .any)["ruby-long-word"]
        XCTAssertEqual(longWord.label, "中华人民共和国")
        XCTAssertEqual(longWord.value as? String, "zhōng huá rén mín gòng hé guó")
        XCTAssertLessThanOrEqual(longWord.frame.maxX, app.frame.maxX)

        XCTAssertGreaterThan(longWord.frame.height, word.frame.height * 1.5)
        XCTAssertLessThan(longWord.frame.maxY, app.frame.maxY)
        attach("gallery-ruby", app: app)

        tapSegment(sentencePage)
        let sentence = app.descendants(matching: .any)["ruby-sentence"]
        XCTAssertTrue(sentence.waitForExistence(timeout: 5))
        XCTAssertEqual(sentence.label, "天下无难事，只怕有心人")
        XCTAssertEqual(sentence.value as? String, "tiān xià wú nán shì zhǐ pà yǒu xīn rén")
        XCTAssertLessThanOrEqual(sentence.frame.maxX, app.frame.maxX)
        XCTAssertLessThan(sentence.frame.maxY, app.frame.maxY)
        assertTouchTarget(app.buttons["Play sentence"])
        attach("gallery-sentence", app: app)

        tapSegment(rubyPage)
        let tones = app.switches["Tone colours"]
        assertTouchTarget(tones)
        XCTAssertEqual(tones.value as? String, "0")
        tones.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.1)).tap()
        XCTAssertEqual(tones.value as? String, "1")
        attach("gallery-tones", app: app)

        tapSegment(controlsPage)
        XCTAssertTrue(app.buttons["Play pronunciation"].waitForExistence(timeout: 5))
        assertTouchTarget(app.buttons["Play pronunciation"])
        let regionalAudio = app.buttons["Play regional variant"]
        assertTouchTarget(regionalAudio)
        XCTAssertTrue(app.staticTexts["péng yǒu"].exists)
        XCTAssertTrue(app.staticTexts["gallery-gloss"].exists)

        let grades = ["Again", "Hard", "Good", "Easy"].map { app.buttons[$0] }
        for grade in grades {
            assertTouchTarget(grade)
        }
        let start = app.buttons["Start session"]
        if !start.isHittable { app.swipeUp() }
        XCTAssertTrue(start.isHittable)
        assertTouchTarget(start)
        XCTAssertTrue(grades[2].isSelected)
        attach("gallery-controls", app: app)
        grades[1].tap()
        XCTAssertTrue(grades[1].isSelected)
        XCTAssertFalse(grades[2].isSelected)
        start.tap()
        XCTAssertTrue(character.waitForExistence(timeout: 5))

        tapSegment(controlsPage)
        let unavailable = app.staticTexts["Audio unavailable"]
        XCTAssertFalse(unavailable.exists)
        regionalAudio.tap()
        if unavailable.waitForExistence(timeout: 2) {
            attach("gallery-variant-unavailable", app: app)
        }

        tapSegment(statesPage)
        XCTAssertTrue(app.staticTexts["Nothing due"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Audio unavailable"].exists)
        XCTAssertTrue(app.staticTexts["Opening study library…"].exists)
        attach("gallery-states", app: app)
    }

    @MainActor
    private func tapSegment(_ segment: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        segment.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(segment.isSelected, file: file, line: line)
    }

    @MainActor
    private func assertTouchTarget(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(control.exists, file: file, line: line)
        // Accessibility frame conversions can introduce floating-point error below a millionth of a point.
        let frame = control.frame
        let roundingError: CGFloat = 0.000_001
        XCTAssertGreaterThanOrEqual(frame.width + roundingError, 44, file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.height + roundingError, 44, file: file, line: line)
    }

    @MainActor
    private func attach(_ name: String, app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
