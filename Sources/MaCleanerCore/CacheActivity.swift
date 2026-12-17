import CoreServices
import Foundation

public struct CacheActivity {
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
    public static func readCandidate(at url: URL, protectingSince cutoff: Date?) throws -> Self? {
        let lastAccess = try url.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate
        // A recent filesystem access is enough to protect the file without a Spotlight lookup.
        if let cutoff, let lastAccess, lastAccess >= cutoff { return nil }

        let activity = Self(lastAccessedAt: lastAccess, lastOpenedAt: try readOpeningDate(at: url))
        if let cutoff, activity.isProtected(since: cutoff) { return nil }
        return activity
    }

    private static func readOpeningDate(at url: URL) throws -> Date? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
        guard let metadata = MDItemCopyAttributes(item, [kMDItemLastUsedDate, kMDItemFSContentChangeDate] as CFArray)
                as? [String: Any] else {
            throw ActivityError.spotlightMetadataUnavailable
        }
        guard let used = metadata[kMDItemLastUsedDate as String] as? Date,
              let modified = metadata[kMDItemFSContentChangeDate as String] as? Date,
              // Spotlight can return the modification time even for a file that was never opened.
              used != modified else { return nil }
        return used
    }
}

private enum ActivityError: Error {
    case spotlightMetadataUnavailable
}
