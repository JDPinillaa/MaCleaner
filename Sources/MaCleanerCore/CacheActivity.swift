import CoreServices
import Foundation

public struct SpotlightMetadata: Sendable, Equatable {
    public let lastUsedDate: Date?
    public let indexedModificationDate: Date?

    public init(lastUsedDate: Date?, indexedModificationDate: Date?) {
        self.lastUsedDate = lastUsedDate
        self.indexedModificationDate = indexedModificationDate
    }
}

public struct SpotlightMetadataReader {
    private let read: (URL) throws -> SpotlightMetadata

    public init(_ read: @escaping (URL) throws -> SpotlightMetadata) {
        self.read = read
    }

    public func metadata(at url: URL) throws -> SpotlightMetadata {
        try read(url)
    }

    public static var system: SpotlightMetadataReader {
        SpotlightMetadataReader { url in
            guard let item = MDItemCreateWithURL(nil, url as CFURL) else {
                return SpotlightMetadata(lastUsedDate: nil, indexedModificationDate: nil)
            }
            guard let metadata = MDItemCopyAttributes(item, [kMDItemLastUsedDate, kMDItemFSContentChangeDate] as CFArray)
                    as? [String: Any] else {
                throw ActivityError.spotlightMetadataUnavailable
            }
            return SpotlightMetadata(
                lastUsedDate: metadata[kMDItemLastUsedDate as String] as? Date,
                indexedModificationDate: metadata[kMDItemFSContentChangeDate as String] as? Date
            )
        }
    }
}

public struct CacheActivity: Sendable, Equatable {
    public let lastAccessedAt: Date?
    public let lastOpenedAt: Date?

    public init(lastAccessedAt: Date?, lastOpenedAt: Date?) {
        self.lastAccessedAt = lastAccessedAt
        self.lastOpenedAt = lastOpenedAt
    }

    public func isProtected(since cutoff: Date) -> Bool {
        if lastAccessedAt == nil && lastOpenedAt == nil { return true }
        return lastAccessedAt.map { $0 >= cutoff } == true || lastOpenedAt.map { $0 >= cutoff } == true
    }

    /// Reads activity metadata, or returns nil when the optional cutoff protects the file.
    /// Throws when metadata that should be available cannot be read.
    public static func readCandidate(
        at url: URL,
        protectingSince cutoff: Date?,
        metadataReader: SpotlightMetadataReader = .system
    ) throws -> Self? {
        let values = try url.resourceValues(forKeys: [.contentAccessDateKey, .contentModificationDateKey])
        let lastAccess = values.contentAccessDate
        // A recent filesystem access is enough to protect the file without a Spotlight lookup.
        if let cutoff, let lastAccess, lastAccess >= cutoff { return nil }

        let activity = Self(
            lastAccessedAt: lastAccess,
            lastOpenedAt: try readOpeningDate(
                at: url,
                currentModificationDate: values.contentModificationDate,
                metadataReader: metadataReader
            )
        )
        if let cutoff, activity.isProtected(since: cutoff) { return nil }
        return activity
    }

    private static func readOpeningDate(
        at url: URL,
        currentModificationDate: Date?,
        metadataReader: SpotlightMetadataReader
    ) throws -> Date? {
        let metadata = try metadataReader.metadata(at: url)
        guard let used = metadata.lastUsedDate,
              let indexedModified = metadata.indexedModificationDate,
              // Spotlight can return the modification time even for a file that was never opened.
              used != indexedModified,
              let currentModificationDate,
              used != currentModificationDate else { return nil }
        return used
    }
}

private enum ActivityError: Error {
    case spotlightMetadataUnavailable
}
