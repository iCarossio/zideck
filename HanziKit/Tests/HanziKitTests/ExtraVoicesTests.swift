import AVFoundation
import CryptoKit
import Foundation
import XCTest
@testable import HanziKit

final class ExtraVoicesTests: XCTestCase {
    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory
            .appending(path: "ExtraVoicesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temp)
    }

    func testTwoSpeakersOfOneExactToneAreDistinctAndOthersFallBack() throws {
        let pack = try ExtraVoicePack(contentsOf: makePack("good"), decodingAudio: true)
        XCTAssertEqual(pack.speakers.map(\.id), ["FV1", "MV1"])
        XCTAssertEqual(pack.coverage(speaker: "FV1"), 2)

        // The two speakers' recordings of ma3 decode to tones of different pitch.
        let ma3 = Pronunciation(variety: .standard, position: 0, pinyin: "ma3", pinyinMarks: "mǎ")
        let female = try XCTUnwrap(pack.url(for: ma3, speaker: "FV1"))
        let male = try XCTUnwrap(pack.url(for: ma3, speaker: "MV1"))
        XCTAssertEqual(female.lastPathComponent, "ma3_FV1.m4a")
        let femaleCrossings = try zeroCrossings(female)
        let maleCrossings = try zeroCrossings(male)
        XCTAssertGreaterThan(maleCrossings, femaleCrossings * 5 / 4)
        XCTAssertEqual(pack.url(pinyin: "lü4", speaker: "FV1"), pack.url(pinyin: "lv4", speaker: "FV1"))

        let fallbacks = [
            Pronunciation(variety: .standard, position: 0, pinyin: "ma5", pinyinMarks: "ma"),
            Pronunciation(variety: .standard, position: 0, pinyin: "ma2", pinyinMarks: "má"),
            Pronunciation(variety: .standard, position: 0, pinyin: "ma1 ma5", pinyinMarks: "māma"),
            Pronunciation(variety: .taiwan, position: 0, pinyin: "ma3", pinyinMarks: "mǎ"),
        ]
        for pronunciation in fallbacks {
            XCTAssertNil(pack.url(for: pronunciation, speaker: "FV1"), pronunciation.pinyin)
        }
        XCTAssertNil(pack.url(for: ma3, speaker: "ZZ9"))
    }

    func testInvalidPackCannotReplaceInstalledPack() throws {
        let store = ExtraVoiceStore(directory: temp.appending(path: "store", directoryHint: .isDirectory))
        let installed = try store.install(from: makePack("good"))

        let mp3 = Self.silentMP3("FV1/lv4")
        let corruptions: [(String, String, (URL) throws -> Void)] = [
            ("checksum", "checksum mismatch", {
                let url = $0.appending(path: "FV1/lv4_FV1.mp3")
                var data = try Data(contentsOf: url)
                data[data.count - 1] ^= 0xFF
                try data.write(to: url)
            }),
            ("not audio", "not playable mp3", { try self.replaceFirstRecording(in: $0, with: Data(repeating: 7, count: 80)) }),
            ("ID3 tag only", "not playable mp3", { try self.replaceFirstRecording(in: $0, with: Self.id3Tag(padding: 100)) }),
            ("truncated", "not playable mp3", { try self.replaceFirstRecording(in: $0, with: mp3.prefix(mp3.count - 50)) }),
            ("bad side info", "not playable mp3", {
                try self.replaceFirstRecording(in: $0, with: Self.silentMP3("bad", sideInfo: 0xFF))
            }),
            ("undecodable m4a", "not playable m4a", {
                // Complete ftyp, moov and mdat boxes that hold no decodable audio.
                let box = { (kind: String) in Data([0, 0, 0, 32]) + Data(kind.utf8) + Data(repeating: 1, count: 24) }
                try self.replaceRecording(1, in: $0, with: box("ftyp") + box("moov") + box("mdat"))
            }),
            ("traversal", "unexpected path", { try self.editFirstRecording(in: $0) { $0["path"] = "../FV1/lv4_FV1.mp3" } }),
            ("tone", "not normalized", { try self.editFirstRecording(in: $0) { $0["pinyin"] = "lv5" } }),
            ("size", "size out of range", { try self.editFirstRecording(in: $0) { $0["bytes"] = 10 } }),
            ("unknown key", "schema", { try self.editFirstRecording(in: $0) { $0["extra"] = 1 } }),
            ("date", "YYYY-MM-DD", { try self.editManifest(in: $0) { $0["approved_on"] = "today" } }),
            ("duplicate", "duplicate recording", { try self.editManifest(in: $0) {
                var recordings = $0["recordings"] as! [[String: Any]]
                recordings.append(recordings[0])
                $0["recordings"] = recordings
            } }),
            ("unused speaker file", "ZZ1 is not listed", {
                try self.editManifest(in: $0) {
                    $0["speakers"] = ($0["speakers"] as! [[String: Any]]) + [["id": "ZZ1", "label": "Unused"]]
                }
                try Data("x".utf8).write(to: $0.appending(path: "ZZ1"))
            }),
            ("stray file", "FV1/notes.txt is not listed", { try Data("x".utf8).write(to: $0.appending(path: "FV1/notes.txt")) }),
            ("schema", "schema", { try Data("{}".utf8).write(to: $0.appending(path: ExtraVoicePack.manifestName)) }),
        ]
        for (name, expected, corrupt) in corruptions {
            let bad = try makePack(name)
            try corrupt(bad)
            XCTAssertThrowsError(try store.install(from: bad), name) { error in
                XCTAssert(String(describing: error).contains(expected), "\(name): \(error)")
            }
            XCTAssertEqual(store.current(), installed, name)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory.path), ["pack"], name)
        }

        try store.remove()
        XCTAssertNil(store.current())
    }

    // MARK: - Synthetic fixtures

    /// An ID3 tag of `padding` zero bytes and no audio frames.
    private static func id3Tag(padding: UInt8) -> Data {
        Data("ID3".utf8) + Data([4, 0, 0, 0, 0, 0, padding]) + Data(repeating: 0, count: Int(padding))
    }

    /// A playable MP3: silent MPEG-1 Layer III frames (128 kbit/s, 44.1 kHz, mono)
    /// whose ancillary bytes are unique to the label. Other side information keeps
    /// every frame whole but makes it undecodable.
    private static func silentMP3(_ label: String, sideInfo: UInt8 = 0) -> Data {
        let payload = Data((0..<13).flatMap { _ in SHA256.hash(data: Data(label.utf8)) }.prefix(417 - 4 - 17))
        let frame = Data([0xFF, 0xFB, 0x90, 0xC0]) + Data(repeating: sideInfo, count: 17) + payload
        return id3Tag(padding: 0) + (0..<8).reduce(Data()) { data, _ in data + frame }
    }

    /// Encodes a 0.3 s sine tone as AAC in an M4A file.
    private func writeTone(hertz: Double, to url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                                       AVNumberOfChannelsKey: 1]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(format.sampleRate * 0.3)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for index in 0..<Int(frames) {
            samples[index] = Float(0.5 * sin(2 * Double.pi * hertz * Double(index) / format.sampleRate))
        }
        try file.write(from: buffer)
        file.close()
    }

    /// Counts sign changes in the decoded audio, which grows with pitch.
    private func zeroCrossings(_ url: URL) throws -> Int {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        return (1..<Int(buffer.frameLength)).filter { (samples[$0 - 1] < 0) != (samples[$0] < 0) }.count
    }

    /// Writes a pack whose first recording is an MP3 and whose two `ma3` recordings are
    /// AAC tones of different pitch.
    private func makePack(_ name: String) throws -> URL {
        let root = temp.appending(path: name, directoryHint: .isDirectory)
        var recordings: [[String: Any]] = []
        for (speaker, pinyin, ext, hertz) in [("FV1", "lv4", "mp3", 0.0), ("FV1", "ma3", "m4a", 220.0),
                                              ("MV1", "ma3", "m4a", 440.0)] {
            let path = "\(speaker)/\(pinyin)_\(speaker).\(ext)"
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: root.appending(path: speaker), withIntermediateDirectories: true)
            if ext == "mp3" {
                try Self.silentMP3(path).write(to: url)
            } else {
                try writeTone(hertz: hertz, to: url)
            }
            let data = try Data(contentsOf: url)
            recordings.append(["pinyin": pinyin, "speaker": speaker, "path": path, "bytes": data.count,
                               "sha256": Self.digest(data)])
        }
        let manifest: [String: Any] = [
            "format": ExtraVoicePack.format, "version": ExtraVoicePack.version,
            "source": "Synthetic test recordings", "attribution": "ExtraVoicesTests",
            "approved_by": "test", "approved_on": "2026-12-19",
            "speakers": [["id": "FV1", "label": "Female 1"], ["id": "MV1", "label": "Male 1"]],
            "recordings": recordings,
        ]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: root.appending(path: ExtraVoicePack.manifestName))
        return root
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func editManifest(in root: URL, _ change: (inout [String: Any]) -> Void) throws {
        let url = root.appending(path: ExtraVoicePack.manifestName)
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        change(&manifest)
        try JSONSerialization.data(withJSONObject: manifest).write(to: url)
    }

    private func editFirstRecording(in root: URL, _ change: @escaping (inout [String: Any]) -> Void) throws {
        try editManifest(in: root) {
            var recordings = $0["recordings"] as! [[String: Any]]
            change(&recordings[0])
            $0["recordings"] = recordings
        }
    }

    /// Replaces the first recording (`FV1/lv4_FV1.mp3`) and updates its size and checksum,
    /// so only the audio content is wrong.
    private func replaceFirstRecording(in root: URL, with data: Data) throws {
        try replaceRecording(0, in: root, with: data)
    }

    private func replaceRecording(_ index: Int, in root: URL, with data: Data) throws {
        try data.write(to: root.appending(path: index == 0 ? "FV1/lv4_FV1.mp3" : "FV1/ma3_FV1.m4a"))
        try editManifest(in: root) {
            var recordings = $0["recordings"] as! [[String: Any]]
            recordings[index]["bytes"] = data.count
            recordings[index]["sha256"] = Self.digest(data)
            $0["recordings"] = recordings
        }
    }
}
