import Foundation
import XCTest
@testable import HanziKit

final class AudioTests: XCTestCase {
    private let ni = Pronunciation(variety: .standard, position: 0, pinyin: "ni3",
                                   pinyinMarks: "nǐ", audioKey: "syl/ni3")
    private let pengyou = Pronunciation(variety: .standard, position: 0, pinyin: "peng2 you5",
                                        pinyinMarks: "péngyou", audioKey: "word/朋友")

    func testAudioLibraryResolvesBundleKeys() throws {
        let root = try makeAudioRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = AudioLibrary(root: root)
        let niMP3 = try addFile("syl/ni3.mp3", to: root)
        XCTAssertEqual(library.url(for: "syl/ni3"), niMP3)

        let niM4A = try addFile("syl/ni3.m4a", to: root)
        XCTAssertEqual(library.url(for: "syl/ni3"), niM4A)
        let word = try addFile("word/朋友.m4a", to: root)
        XCTAssertEqual(library.url(for: "word/朋友"), word)
        let sentence = try addFile("sent/朋友.mp3", to: root)
        XCTAssertEqual(library.url(for: "sent/朋友"), sentence)
        let variant = try addFile("var/taiwan/垃圾.m4a", to: root)
        XCTAssertEqual(library.url(for: "var/taiwan/垃圾"), variant)

        try FileManager.default.createDirectory(at: root.appending(path: "syl/hao3.m4a"),
                                                withIntermediateDirectories: false)
        for key in ["syl/hao3", "", "../syl/ni3", "syl/../word/朋友"] {
            XCTAssertNil(library.url(for: key), key)
        }
    }

    @MainActor
    func testAudioReportsFileOnlyAfterPlaybackStarts() async throws {
        let root = try makeAudioRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try addFile("syl/ni3.m4a", to: root)
        let backend = FakeAudioPlayback()
        let player = AudioPlayer(library: AudioLibrary(root: root), backend: backend)
        player.onMissingFile = { XCTFail("Unexpected missing key \($0)") }

        backend.fileStarts = false
        await player.play(ni, text: "你")
        XCTAssertNil(player.lastPlayback)

        backend.fileStarts = true
        await player.play(ni, text: "你")
        XCTAssertEqual(player.lastPlayback?.key, "syl/ni3")
        XCTAssertEqual(player.lastPlayback?.source, .file)

        backend.fileStarts = false
        await player.play(ni, text: "你")
        XCTAssertNil(player.lastPlayback)
        XCTAssertEqual(backend.files, [file, file, file])
        XCTAssertTrue(backend.spoken.isEmpty)
    }

    @MainActor
    func testAudioReportsSynthesisAndCallsBackForMissingFile() async throws {
        let root = try makeAudioRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = FakeAudioPlayback()
        var missing: [String] = []
        let player = AudioPlayer(library: AudioLibrary(root: root),
                                 onMissingFile: { missing.append($0) }, backend: backend)

        await player.play(pengyou, text: "朋友")
        XCTAssertEqual(missing, ["word/朋友"])
        XCTAssertEqual(backend.spoken, ["朋友"])
        XCTAssertTrue(backend.files.isEmpty)
        XCTAssertEqual(player.lastPlayback?.key, "word/朋友")
        XCTAssertEqual(player.lastPlayback?.source, .synthesis)

        backend.speechStarts = false
        await player.play(ni, text: "你")
        XCTAssertEqual(missing, ["word/朋友", "syl/ni3"])
        XCTAssertEqual(backend.spoken, ["朋友", "你"])
        XCTAssertEqual(player.lastPlayback?.key, "syl/ni3")
        XCTAssertEqual(player.lastPlayback?.source, .missing)
    }

    @MainActor
    func testAudioReportsMissingWithSynthesisDisabled() async throws {
        let root = try makeAudioRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = FakeAudioPlayback()
        var missing: [String] = []
        let player = AudioPlayer(library: AudioLibrary(root: root), allowSynthesis: false,
                                 onMissingFile: { missing.append($0) }, backend: backend)

        await player.play(pengyou, text: "朋友")
        XCTAssertEqual(player.lastPlayback?.key, "word/朋友")
        XCTAssertEqual(player.lastPlayback?.source, .missing)

        var withoutKey = ni
        withoutKey.audioKey = nil
        await player.play(withoutKey, text: "你")
        XCTAssertEqual(player.lastPlayback?.key, "")
        XCTAssertEqual(player.lastPlayback?.source, .missing)
        XCTAssertEqual(missing, ["word/朋友", ""])
        XCTAssertTrue(backend.spoken.isEmpty)
        XCTAssertTrue(backend.files.isEmpty)
    }

    @MainActor
    func testAudioOlderSynthesisDoesNotOverwriteNewerFilePlayback() async throws {
        let root = try makeAudioRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try addFile("syl/ni3.m4a", to: root)
        let backend = FakeAudioPlayback()
        let player = AudioPlayer(library: AudioLibrary(root: root), backend: backend)
        let ni = ni
        backend.onSpeak = { [weak player] in
            XCTAssertNil(player?.lastPlayback)
            await player?.play(ni, text: "你")
        }

        await player.play(pengyou, text: "朋友")
        XCTAssertEqual(backend.spoken, ["朋友"])
        XCTAssertEqual(player.lastPlayback?.key, "syl/ni3")
        XCTAssertEqual(player.lastPlayback?.source, .file)
    }

    @MainActor
    func testAudioVariantSwitchesKeepMainPlaybackStandard() async throws {
        // Readings sampled from CC-CEDICT and Unihan, with 是's southern reading
        // derived by the zh/ch/sh merger in Spec 7.
        let cases: [(ItemKind, String, [Pronunciation], String, Variety, String)] = [
            (.character, "行", [
                Pronunciation(variety: .taiwan, position: 0, pinyin: "xing4", pinyinMarks: "xìng", audioKey: "syl/xing4"),
                Pronunciation(variety: .standard, position: 1, pinyin: "hang2", pinyinMarks: "háng", audioKey: "syl/hang2"),
                Pronunciation(variety: .standard, position: 0, pinyin: "xing2", pinyinMarks: "xíng", audioKey: "syl/xing2"),
            ], "syl/xing2", .taiwan, "syl/xing4"),
            (.character, "和", [
                Pronunciation(variety: .taiwan, position: 0, pinyin: "han4", pinyinMarks: "hàn", audioKey: "syl/han4"),
                Pronunciation(variety: .standard, position: 0, pinyin: "he2", pinyinMarks: "hé", audioKey: "syl/he2"),
            ], "syl/he2", .taiwan, "syl/han4"),
            (.word, "垃圾", [
                Pronunciation(variety: .taiwan, position: 0, pinyin: "le4 se4", pinyinMarks: "lèsè", audioKey: "var/taiwan/垃圾"),
                Pronunciation(variety: .standard, position: 0, pinyin: "la1 ji1", pinyinMarks: "lājī", audioKey: "word/垃圾"),
            ], "word/垃圾", .taiwan, "var/taiwan/垃圾"),
            (.character, "是", [
                Pronunciation(variety: .southern, position: 0, pinyin: "si4", pinyinMarks: "sì", audioKey: "syl/si4"),
                Pronunciation(variety: .standard, position: 0, pinyin: "shi4", pinyinMarks: "shì", audioKey: "syl/shi4"),
            ], "syl/shi4", .southern, "syl/si4"),
        ]
        let root = try makeAudioRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = FakeAudioPlayback()
        let player = AudioPlayer(library: AudioLibrary(root: root), allowSynthesis: false, backend: backend)
        let defaults = UserSettings()
        XCTAssertTrue(defaults.enabledVarieties.isEmpty)
        let enabled = UserSettings(enabledVarieties: [.erhua, .fullTone, .taiwan, .southern])

        for (kind, text, pronunciations, standardKey, variety, variantKey) in cases {
            let item = Item(id: ItemID(kind: kind, key: text), text: text, rank: 0,
                            pronunciations: pronunciations, glosses: [])
            let standardFile = try addFile("\(standardKey).m4a", to: root)
            let variantFile = try addFile("\(variantKey).m4a", to: root)
            XCTAssertEqual(resolve(item: item, variety: .standard)?.audioKey, standardKey, text)
            XCTAssertEqual(resolve(item: item, variety: variety)?.audioKey, variantKey, text)
            XCTAssertNil(resolve(item: item, variety: .erhua), text)

            var variantOnly = item
            variantOnly.pronunciations = item.variants(variety)
            XCTAssertNil(resolve(item: variantOnly, variety: .standard), text)

            XCTAssertTrue(item.variants(defaults.enabledVarieties).isEmpty, text)
            await player.play(item)
            XCTAssertEqual(player.lastPlayback?.key, standardKey, text)
            XCTAssertEqual(player.lastPlayback?.source, .file, text)
            XCTAssertEqual(backend.files.last, standardFile, text)

            XCTAssertEqual(item.variants(enabled.enabledVarieties).map(\.audioKey), [variantKey], text)
            await player.play(item, variety: variety)
            XCTAssertEqual(player.lastPlayback?.key, variantKey, text)
            XCTAssertEqual(backend.files.last, variantFile, text)
            await player.play(item)
            XCTAssertEqual(player.lastPlayback?.key, standardKey, text)
            XCTAssertEqual(backend.files.last, standardFile, text)
        }
    }

    private func makeAudioRoot() throws -> URL {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let root = repo.appending(path: ".tmp/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func addFile(_ path: String, to root: URL) throws -> URL {
        let file = root.appending(path: path, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data().write(to: file)
        return file
    }
}

@MainActor
private final class FakeAudioPlayback: AudioPlaybackBackend {
    var fileStarts = true
    var speechStarts = true
    var onSpeak: (() async -> Void)?
    private(set) var files: [URL] = []
    private(set) var spoken: [String] = []

    func stop() {}

    func playFile(at url: URL) -> Bool {
        files.append(url)
        return fileStarts
    }

    func speak(_ text: String) async -> Bool {
        spoken.append(text)
        await onSpeak?()
        return speechStarts
    }
}
