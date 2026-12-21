import HanziKit
import XCTest
@testable import Hanzi

final class SessionPlaybackTests: XCTestCase {
    @MainActor
    func testGradingOrClosingCancelsFlipWaitingForVoiceRestoration() async throws {
        for exit in [Exit.grade, .close] {
            try await checkPendingPlayback(on: exit, replay: false)
        }
    }

    @MainActor
    func testGradingOrClosingCancelsTappedPronunciationWaitingForVoiceRestoration() async throws {
        for exit in [Exit.grade, .close] {
            try await checkPendingPlayback(on: exit, replay: true)
        }
    }

    private enum Exit {
        case grade, close
    }

    @MainActor
    private func checkPendingPlayback(on exit: Exit, replay: Bool) async throws {
        let environment = try AppEnvironment(arguments: ["-uiTesting", "-noSynthesis"])
        var settings = UserSettings()
        settings.typeAnswers = false
        try await environment.saveSettings(settings)

        let id = ItemID(kind: .character, key: "你")
        try await environment.progress.save(state: CardState(
            item: id, status: .review, stability: 5, difficulty: 5, due: environment.clock.now, reps: 1
        ))
        let model = SessionViewModel(kind: .character, scope: .cards([id]), newCards: false)
        await model.open(using: environment)
        guard case let .front(item) = model.phase else {
            return XCTFail("Expected a character ready to review")
        }
        XCTAssertEqual(item.id, id)
        let key = try XCTUnwrap(item.standardPronunciations.first?.audioKey)

        let audio = environment.audio
        let (gate, release) = AsyncStream<Void>.makeStream()
        audio.restoreVoice { for await _ in gate {} }
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            XCTFail("Voice restoration gate timed out during \(exit)")
            release.finish()
        }
        defer {
            release.finish()
            deadline.cancel()
        }

        // A word plays through the gate. The character request clears its key before it waits.
        let word = try XCTUnwrap(environment.content.item(ItemID(kind: .word, key: "学生")))
        await audio.play(word)
        XCTAssertEqual(audio.lastPlayback?.source, .file)
        let reveal = Task { await model.reveal() }
        func waitForPendingPlayback() async throws {
            for _ in 0..<100 where audio.lastPlayback != nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(audio.lastPlayback, "\(exit)")
        }
        try await waitForPendingPlayback()
        XCTAssertTrue(model.isFlipped, "\(exit)")
        XCTAssertFalse(model.isBusy, "\(exit)")

        var tapped: Task<Void, Never>?
        if replay {
            // Restore a visible playback key so clearing it proves the tap reached the gate.
            await audio.play(word)
            XCTAssertEqual(audio.lastPlayback?.source, .file)
            tapped = try XCTUnwrap(model.playPronunciation(for: item))
            try await waitForPendingPlayback()
        }

        switch exit {
        case .grade:
            await model.commit(selfRating: .good)
            XCTAssertEqual(model.progress?.reviewed, 1)
            if case .complete = model.phase {} else { XCTFail("Grade did not advance the session") }
        case .close:
            model.close()
        }
        XCTAssertNil(audio.lastPlayback, "\(exit)")
        release.finish()
        await reveal.value
        await tapped?.value
        XCTAssertNil(audio.lastPlayback, "Stale pronunciation played after \(exit)")

        await audio.play(item)
        XCTAssertEqual(audio.lastPlayback?.key, key)
        XCTAssertEqual(audio.lastPlayback?.source, .file)
    }
}
