import Foundation

/// Looks up bundled recordings by their extensionless audio keys.
public struct AudioLibrary: Sendable {
    private let root: URL

    public init(root: URL) {
        self.root = root
    }

    public func url(for audioKey: String) -> URL? {
        let components = audioKey.split(separator: "/", omittingEmptySubsequences: false)
        guard root.isFileURL, !audioKey.isEmpty, !audioKey.contains("\0"),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }

        let base = root.appending(path: audioKey, directoryHint: .notDirectory)
        for fileExtension in ["m4a", "mp3"] {
            let url = base.appendingPathExtension(fileExtension)
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return url
            }
        }
        return nil
    }
}

/// Selects the first reading of the requested variety in content order.
public func resolve(item: Item, variety: Variety = .standard) -> Pronunciation? {
    if variety == .standard {
        return item.standardPronunciations.first
    }
    return item.variants(variety).first
}
