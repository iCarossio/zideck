import HanziKit
import SwiftUI
import UIKit
import XCTest
@testable import Hanzi

final class WordDetailsPlaybackTests: XCTestCase {
    @MainActor
    func testPronunciationPlaysOncePerOpening() async throws {
        let bundle = Bundle.main
        let contentURL = try XCTUnwrap(bundle.url(forResource: "content", withExtension: "sqlite"))
        let content = try ContentStore(path: contentURL.path)
        let progress = try ProgressStore()
        let resources = try XCTUnwrap(bundle.resourceURL)
        let recordings = AudioLibrary(root: resources.appendingPathComponent("Audio", isDirectory: true))
        let audio = AudioPlayer(library: recordings)
        let library = WordDetailsModel.Library(content: content, progress: progress, audio: audio, bundle: bundle)
        let spy = PlaybackSpy()
        let first = try XCTUnwrap(content.item(ItemID(kind: .word, key: "学生")))
        let example = try XCTUnwrap(content.item(ItemID(kind: .word, key: "打破"))?.sentence)
        let token = try XCTUnwrap(example.tokens.first)
        let secondID = try XCTUnwrap(token.itemID)
        let second = try XCTUnwrap(content.item(secondID))
        let firstReading = try XCTUnwrap(first.standardPronunciations.first)
        let syllable = String(try XCTUnwrap(example.pinyinMarks.split(whereSeparator: \.isWhitespace).first))
        let secondReading = try XCTUnwrap(second.standardPronunciations.first { $0.pinyinMarks == syllable })
        XCTAssertNotEqual(secondReading, second.standardPronunciations.first)
        XCTAssertNotNil(recordings.url(for: try XCTUnwrap(secondReading.audioKey)))
        let firstSubject = WordDetailsSubject.card(first.id)
        let secondSubject = WordDetailsSubject.card(second.id, syllables: [syllable])

        func panel(
            _ subject: WordDetailsSubject?, autoplay: WordDetailsAutoplay, width: CGFloat = 300, presentationID: Int = 0
        ) -> some View {
            VStack {
                if let subject {
                    WordDetailsPopover(subject: subject, library: library, playback: spy, autoplay: autoplay, close: {})
                        .id(presentationID)
                        .frame(width: width, height: 150)
                }
            }
        }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let firstOpening = WordDetailsAutoplay()
        let host = UIHostingController(rootView: panel(firstSubject, autoplay: firstOpening))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        try await waitForPlays(1, spy: spy)
        XCTAssertEqual(spy.texts, [first.text])
        XCTAssertEqual(spy.readings, [firstReading])

        host.view.layoutIfNeeded()
        let scroll = try XCTUnwrap(scrollView(in: host.view))
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        scroll.setContentOffset(CGPoint(x: 0, y: 30), animated: false)
        XCTAssertEqual(scroll.contentOffset.y, 30)
        host.rootView = panel(firstSubject, autoplay: firstOpening, width: 280)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(spy.texts, [first.text])

        // Changing presentation style recreates the panel while the word remains open.
        host.rootView = panel(firstSubject, autoplay: firstOpening, presentationID: 1)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(spy.texts, [first.text])

        host.rootView = panel(nil, autoplay: firstOpening)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(spy.texts, [first.text])

        host.rootView = panel(secondSubject, autoplay: WordDetailsAutoplay())
        try await waitForPlays(2, spy: spy)
        XCTAssertEqual(spy.texts, [first.text, second.text])
        XCTAssertEqual(spy.readings, [firstReading, secondReading])
    }

    @MainActor
    private func waitForPlays(_ count: Int, spy: PlaybackSpy) async throws {
        for _ in 0..<100 where spy.texts.count < count {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(spy.texts.count, count)
    }

    @MainActor
    private func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    @MainActor
    private final class PlaybackSpy: AudioPlaying {
        private(set) var texts: [String] = []
        private(set) var readings: [Pronunciation] = []

        func play(_ reading: Pronunciation, text: String) async {
            texts.append(text)
            readings.append(reading)
        }
    }
}
