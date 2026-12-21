import AVFoundation
import CryptoKit
import Foundation

/// Why a local voice pack was refused. Refusal never changes the installed pack.
public struct ExtraVoicePackError: Error, Equatable, CustomStringConvertible {
    public let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// A validated, user-supplied pack of human recordings of single toned syllables.
///
/// The pack format is written by `tools/hanzi_tools/voices.py` and documented in
/// `docs/notes/ANT-2831.md`. Recordings are indexed by normalized numbered pinyin
/// with an exact tone 1-4 (for example `lv4`) and by speaker. The app never bundles
/// a pack; it reads one the user imported into Application Support.
public struct ExtraVoicePack: Sendable, Equatable {
    public struct Speaker: Sendable, Hashable, Codable {
        public let id: String
        public let label: String

        public init(from decoder: any Decoder) throws {
            try ExtraVoicePack.requireKeys(["id", "label"], in: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            label = try container.decode(String.self, forKey: .label)
        }
    }

    public static let format = "hanzi-voice-pack"
    public static let version = 1
    public static let manifestName = "voices.json"
    static let minBytes = 64
    static let maxBytes = 2 * 1024 * 1024
    static let maxTotalBytes = 512 * 1024 * 1024
    static let maxRecordings = 20_000
    static let maxManifestBytes = 16 * 1024 * 1024
    static let maxSeconds = 30.0

    public let root: URL
    public let source: String
    public let attribution: String
    public let speakers: [Speaker]
    private let paths: [String: String]

    /// Loads a pack after checking its schema, paths, file types, sizes, duplicates and checksums.
    ///
    /// The manifest is checked in full, including the total size, before any recording is
    /// read, and each file's actual size is checked before its content is read. With
    /// `decodingAudio`, every recording must also decode with AVFoundation.
    public init(contentsOf root: URL, decodingAudio: Bool = false) throws {
        let root = root.standardizedFileURL
        guard root.isFileURL, Self.isDirectory(root) else {
            throw ExtraVoicePackError("pack is not a directory")
        }
        let manifestURL = root.appending(path: Self.manifestName, directoryHint: .notDirectory)
        guard let manifestSize = Self.regularFileSize(manifestURL), manifestSize <= Self.maxManifestBytes else {
            throw ExtraVoicePackError("\(Self.manifestName) is missing or too large")
        }
        let manifest: Manifest
        do {
            manifest = try JSONDecoder().decode(Manifest.self, from: Self.read(manifestURL, size: manifestSize))
        } catch {
            throw ExtraVoicePackError("\(Self.manifestName) does not match the pack schema")
        }
        guard manifest.format == Self.format, manifest.version == Self.version else {
            throw ExtraVoicePackError("expected \(Self.format) version \(Self.version)")
        }
        for (name, value) in [("source", manifest.source), ("attribution", manifest.attribution),
                              ("approved_by", manifest.approvedBy), ("approved_on", manifest.approvedOn)]
            where value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ExtraVoicePackError("\(name) is empty")
        }
        guard Self.isDate(manifest.approvedOn) else {
            throw ExtraVoicePackError("approved_on must be a YYYY-MM-DD date")
        }

        var speakerIDs = Set<String>()
        for speaker in manifest.speakers {
            guard Self.isSpeakerID(speaker.id),
                  !speaker.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  speakerIDs.insert(speaker.id).inserted else {
                throw ExtraVoicePackError("invalid or duplicate speaker \(speaker.id)")
            }
        }
        guard !speakerIDs.isEmpty,
              (1...Self.maxRecordings).contains(manifest.recordings.count) else {
            throw ExtraVoicePackError("pack needs speakers and 1-\(Self.maxRecordings) recordings")
        }

        var paths: [String: String] = [:]
        var digests = Set<String>()
        var total = 0
        for recording in manifest.recordings {
            let name = "\(recording.speaker)/\(recording.pinyin)"
            guard Self.normalizedPinyin(recording.pinyin) == recording.pinyin else {
                throw ExtraVoicePackError("\(recording.pinyin) is not normalized pinyin with tone 1-4")
            }
            guard speakerIDs.contains(recording.speaker) else {
                throw ExtraVoicePackError("\(name): unknown speaker")
            }
            guard ["mp3", "m4a"].contains(where: { recording.path == "\(name)_\(recording.speaker).\($0)" }) else {
                throw ExtraVoicePackError("\(name): unexpected path \(recording.path)")
            }
            guard (Self.minBytes...Self.maxBytes).contains(recording.bytes) else {
                throw ExtraVoicePackError("\(name): size out of range")
            }
            guard recording.sha256.count == 64,
                  recording.sha256.unicodeScalars.allSatisfy({ "0123456789abcdef".unicodeScalars.contains($0) }) else {
                throw ExtraVoicePackError("\(name): sha256 must be 64 lowercase hex digits")
            }
            guard paths[Self.key(recording.pinyin, recording.speaker)] == nil else {
                throw ExtraVoicePackError("\(name): duplicate recording")
            }
            guard digests.insert(recording.sha256).inserted else {
                throw ExtraVoicePackError("\(name): same audio as another recording")
            }
            total += recording.bytes
            guard total <= Self.maxTotalBytes else {
                throw ExtraVoicePackError("pack is too large")
            }
            paths[Self.key(recording.pinyin, recording.speaker)] = recording.path
        }

        for recording in manifest.recordings {
            let url = root.appending(path: recording.path, directoryHint: .notDirectory)
            guard !Self.isSymbolicLink(url.deletingLastPathComponent()),
                  let size = Self.regularFileSize(url) else {
                throw ExtraVoicePackError("\(recording.path) is not a regular file")
            }
            guard size == recording.bytes, let data = try? Self.read(url, size: size) else {
                throw ExtraVoicePackError("\(recording.path): size does not match")
            }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == recording.sha256 else {
                throw ExtraVoicePackError("\(recording.path): checksum mismatch")
            }
            let fileExtension = url.pathExtension
            guard Self.isComplete(data, fileExtension: fileExtension),
                  !decodingAudio || Self.decodes(url) else {
                throw ExtraVoicePackError("\(recording.path): content is not playable \(fileExtension) audio")
            }
        }

        // Only folders of speakers that have recordings may exist, and only as real folders.
        let folders = Set(manifest.recordings.map(\.speaker))
        let listed = folders.union([Self.manifestName]).union(paths.values)
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil, options: [.producesRelativePathURLs])
        while let url = enumerator?.nextObject() as? URL {
            let relative = url.relativePath
            guard listed.contains(relative) else {
                throw ExtraVoicePackError("\(relative) is not listed in \(Self.manifestName)")
            }
            if folders.contains(relative), !Self.isDirectory(url) {
                throw ExtraVoicePackError("\(relative) is not a speaker folder")
            }
        }

        self.root = root
        source = manifest.source
        attribution = manifest.attribution
        speakers = manifest.speakers
        self.paths = paths
    }

    /// Number of recordings available for a speaker.
    public func coverage(speaker: String) -> Int {
        paths.keys.filter { $0.hasSuffix("|\(speaker)") }.count
    }

    /// The speaker's recording of one normalized toned syllable, such as `ma3`.
    public func url(pinyin: String, speaker: String) -> URL? {
        guard let normalized = Self.normalizedPinyin(pinyin),
              let path = paths[Self.key(normalized, speaker)] else { return nil }
        return root.appending(path: path, directoryHint: .notDirectory)
    }

    /// The speaker's recording for a standard single-syllable reading with tone 1-4.
    /// Neutral tones, multi-syllable words and regional variants return `nil`
    /// so playback falls back to the bundled audio.
    public func url(for pronunciation: Pronunciation, speaker: String) -> URL? {
        guard pronunciation.variety == .standard else { return nil }
        return url(pinyin: pronunciation.pinyin, speaker: speaker)
    }

    /// Returns the deck's numbered form (`lv4`, `xue2`) when the text is one
    /// syllable with an exact tone 1-4, otherwise `nil`.
    static func normalizedPinyin(_ text: String) -> String? {
        var syllable = text.trimmingCharacters(in: .whitespaces).lowercased()
            .precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "u:", with: "v")
            .replacingOccurrences(of: "ü", with: "v")
        guard let tone = syllable.last, ("1"..."4").contains(tone) else { return nil }
        syllable.removeLast()
        if let first = syllable.first, "jqxy".contains(first) {
            syllable = String(first) + syllable.dropFirst().replacingOccurrences(of: "v", with: "u")
        }
        guard (1...6).contains(syllable.count),
              syllable.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }) else { return nil }
        return syllable + String(tone)
    }

    // MARK: - Audio checks (the same rules as `voices.py`)

    /// Whether the bytes are a complete file of the extension's container.
    static func isComplete(_ data: Data, fileExtension: String) -> Bool {
        let bytes = [UInt8](data)
        switch fileExtension {
        case "mp3": return mp3Seconds(bytes) != nil
        case "m4a": return isCompleteMP4(bytes)
        default: return false
        }
    }

    /// Walks every MPEG Layer III frame and returns the duration in seconds.
    /// The bytes after an optional ID3v2 tag must be whole frames up to the end or an
    /// ID3v1 tag. A tag without frames, a truncated last frame or stray bytes fail.
    static func mp3Seconds(_ bytes: [UInt8]) -> Double? {
        var offset = 0
        if bytes.count >= 10, bytes.starts(with: Array("ID3".utf8)) {
            guard bytes[6..<10].allSatisfy({ $0 < 0x80 }) else { return nil }
            let size = bytes[6..<10].reduce(0) { $0 << 7 | Int($1) }
            offset = 10 + size + (bytes[5] & 0x10 != 0 ? 10 : 0)
        }
        var end = bytes.count
        if bytes.count >= 128, bytes[(bytes.count - 128)..<(bytes.count - 125)].elementsEqual("TAG".utf8) {
            end -= 128
        }
        let mpeg1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
        let mpeg2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
        let rates: [UInt8: [Int]] = [3: [44100, 48000, 32000], 2: [22050, 24000, 16000], 0: [11025, 12000, 8000]]
        var frames = 0
        var seconds = 0.0
        while offset < end {
            guard offset + 4 <= end, bytes[offset] == 0xFF, bytes[offset + 1] & 0xE0 == 0xE0 else { return nil }
            let version = bytes[offset + 1] >> 3 & 3
            let layer = bytes[offset + 1] >> 1 & 3
            let index = Int(bytes[offset + 2] >> 4)
            let rateIndex = Int(bytes[offset + 2] >> 2 & 3)
            let padding = Int(bytes[offset + 2] >> 1 & 1)
            guard version != 1, layer == 1, (1..<15).contains(index), rateIndex < 3,
                  let rate = rates[version]?[rateIndex] else { return nil }
            let samples = version == 3 ? 1152 : 576
            let length = samples / 8 * (version == 3 ? mpeg1 : mpeg2)[index] * 1000 / rate + padding
            guard offset + length <= end else { return nil }
            offset += length
            frames += 1
            seconds += Double(samples) / Double(rate)
        }
        guard frames > 0, seconds <= maxSeconds else { return nil }
        return seconds
    }

    /// Walks the top-level MP4 boxes: `ftyp` first, `moov` and `mdat` present, no truncation.
    static func isCompleteMP4(_ bytes: [UInt8]) -> Bool {
        func number(_ range: Range<Int>) -> UInt64 {
            bytes[range].reduce(0) { $0 << 8 | UInt64($1) }
        }
        var offset = 0
        var kinds: [String] = []
        while offset < bytes.count {
            let left = UInt64(bytes.count - offset)
            guard left >= 8 else { return false }
            var size = number(offset..<(offset + 4))
            var header: UInt64 = 8
            if size == 1 {
                guard left >= 16 else { return false }
                size = number((offset + 8)..<(offset + 16))
                header = 16
            } else if size == 0 {
                size = left
            }
            guard header <= size, size <= left else { return false }
            kinds.append(String(decoding: bytes[(offset + 4)..<(offset + 8)], as: UTF8.self))
            offset += Int(size)
        }
        return kinds.first == "ftyp" && kinds.contains("moov") && kinds.contains("mdat")
    }

    /// Whether AVFoundation decodes the whole file into at least one audio frame,
    /// without stopping before the length the file reports.
    static func decodes(_ url: URL) -> Bool {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              Double(file.length) <= maxSeconds * file.processingFormat.sampleRate,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil else { return false }
        return buffer.frameLength > 0 && AVAudioFramePosition(buffer.frameLength) == file.length
    }

    // MARK: - Files and schema

    private static func key(_ pinyin: String, _ speaker: String) -> String {
        "\(pinyin)|\(speaker)"
    }

    private static func isSpeakerID(_ id: String) -> Bool {
        (1...16).contains(id.count) && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0)
        }
    }

    /// Matches `YYYY-MM-DD` with ASCII digits and a real calendar date.
    static func isDate(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [4, 2, 2],
              parts.allSatisfy({ $0.unicodeScalars.allSatisfy { ("0"..."9").contains($0) } }),
              let year = Int(parts[0]), year > 0, let month = Int(parts[1]), let day = Int(parts[2]) else {
            return false
        }
        let calendar = Calendar(identifier: .gregorian)
        return DateComponents(calendar: calendar, year: year, month: month, day: day).isValidDate
    }

    private static func resourceValues(_ url: URL) -> URLResourceValues? {
        try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
    }

    /// The size of a regular file that is not a symbolic link, otherwise `nil`.
    static func regularFileSize(_ url: URL) -> Int? {
        let values = resourceValues(url)
        guard values?.isRegularFile == true, values?.isSymbolicLink != true else { return nil }
        return values?.fileSize
    }

    static func isDirectory(_ url: URL) -> Bool {
        let values = resourceValues(url)
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    static func isSymbolicLink(_ url: URL) -> Bool {
        resourceValues(url)?.isSymbolicLink == true
    }

    /// Reads a file whose size was checked, never more than one byte past `size`.
    private static func read(_ url: URL, size: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: size + 1) ?? Data()
        guard data.count == size else { throw ExtraVoicePackError("\(url.lastPathComponent) changed while reading") }
        return data
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// Rejects missing and unknown keys, as the Python validator does.
    fileprivate static func requireKeys(_ keys: Set<String>, in decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        guard Set(container.allKeys.map(\.stringValue)) == keys else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "expected exactly \(keys.sorted())"))
        }
    }

    private struct Manifest: Decodable {
        let format: String
        let version: Int
        let source: String
        let attribution: String
        let approvedBy: String
        let approvedOn: String
        let speakers: [Speaker]
        let recordings: [Recording]

        enum CodingKeys: String, CodingKey, CaseIterable {
            case format, version, source, attribution, speakers, recordings
            case approvedBy = "approved_by"
            case approvedOn = "approved_on"
        }

        init(from decoder: any Decoder) throws {
            try ExtraVoicePack.requireKeys(Set(CodingKeys.allCases.map(\.rawValue)), in: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            format = try container.decode(String.self, forKey: .format)
            version = try container.decode(Int.self, forKey: .version)
            source = try container.decode(String.self, forKey: .source)
            attribution = try container.decode(String.self, forKey: .attribution)
            approvedBy = try container.decode(String.self, forKey: .approvedBy)
            approvedOn = try container.decode(String.self, forKey: .approvedOn)
            speakers = try container.decode([Speaker].self, forKey: .speakers)
            recordings = try container.decode([Recording].self, forKey: .recordings)
        }
    }

    private struct Recording: Decodable {
        let pinyin: String
        let speaker: String
        let path: String
        let bytes: Int
        let sha256: String

        enum CodingKeys: String, CodingKey, CaseIterable {
            case pinyin, speaker, path, bytes, sha256
        }

        init(from decoder: any Decoder) throws {
            try ExtraVoicePack.requireKeys(Set(CodingKeys.allCases.map(\.rawValue)), in: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            pinyin = try container.decode(String.self, forKey: .pinyin)
            speaker = try container.decode(String.self, forKey: .speaker)
            path = try container.decode(String.self, forKey: .path)
            bytes = try container.decode(Int.self, forKey: .bytes)
            sha256 = try container.decode(String.self, forKey: .sha256)
        }
    }
}

/// Keeps one imported voice pack in a local directory, such as Application Support.
public struct ExtraVoiceStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    var packURL: URL {
        directory.appending(path: "pack", directoryHint: .isDirectory)
    }

    /// The installed pack, or `nil` when none is installed or it no longer validates.
    public func current() -> ExtraVoicePack? {
        try? ExtraVoicePack(contentsOf: packURL)
    }

    /// Validates `source`, copies it into a staging folder, validates the copy (decoding
    /// every recording) and then swaps it in. Any failure throws and leaves the installed
    /// pack unchanged.
    @discardableResult
    public func install(from source: URL) throws -> ExtraVoicePack {
        _ = try ExtraVoicePack(contentsOf: source)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appending(path: ".staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fileManager.removeItem(at: staging) }
        try fileManager.copyItem(at: source, to: staging)
        _ = try ExtraVoicePack(contentsOf: staging, decodingAudio: true)
        if fileManager.fileExists(atPath: packURL.path(percentEncoded: false)) {
            _ = try fileManager.replaceItemAt(packURL, withItemAt: staging)
        } else {
            try fileManager.moveItem(at: staging, to: packURL)
        }
        return try ExtraVoicePack(contentsOf: packURL)
    }

    /// Removes the installed pack; playback then uses the bundled audio only.
    public func remove() throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: packURL.path(percentEncoded: false)) else { return }
        try fileManager.removeItem(at: packURL)
    }
}
