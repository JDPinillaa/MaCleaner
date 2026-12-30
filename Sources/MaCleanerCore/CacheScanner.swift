import Foundation

public struct CacheFile: Sendable, Equatable {
    public let url: URL
    public let byteCount: Int
    public let lastAccessedAt: Date?
    public let lastModifiedAt: Date?
    internal let hasPrefetchedTimestamps: Bool

    public init(
        url: URL,
        byteCount: Int,
        lastAccessedAt: Date? = nil,
        lastModifiedAt: Date? = nil
    ) {
        self.url = url
        self.byteCount = byteCount
        self.lastAccessedAt = lastAccessedAt
        self.lastModifiedAt = lastModifiedAt
        self.hasPrefetchedTimestamps = false
    }

    internal init(
        url: URL,
        byteCount: Int,
        lastAccessedAt: Date?,
        lastModifiedAt: Date?,
        hasPrefetchedTimestamps: Bool
    ) {
        self.url = url
        self.byteCount = byteCount
        self.lastAccessedAt = lastAccessedAt
        self.lastModifiedAt = lastModifiedAt
        self.hasPrefetchedTimestamps = hasPrefetchedTimestamps
    }

    public static func == (lhs: CacheFile, rhs: CacheFile) -> Bool {
        lhs.url == rhs.url
            && lhs.byteCount == rhs.byteCount
            && lhs.lastAccessedAt == rhs.lastAccessedAt
            && lhs.lastModifiedAt == rhs.lastModifiedAt
    }
}

public struct CacheScan: Sendable, Equatable {
    public let files: [CacheFile]
    public let unreadable: [URL]

    public init(files: [CacheFile], unreadable: [URL]) {
        self.files = files
        self.unreadable = unreadable
    }
}

public struct CacheScanner: Sendable {
    public init() {}

    public func scan(in directory: URL) throws -> CacheScan {
        try scan(in: directory, excludingTopLevelDirectories: [], includeTimestamps: false)
    }

    /// Skips directories with the given exact names immediately under the scan root.
    public func scan(in directory: URL, excludingTopLevelDirectories excludedNames: Set<String>) throws -> CacheScan {
        try scan(in: directory, excludingTopLevelDirectories: excludedNames, includeTimestamps: false)
    }

    public func scan(
        in directory: URL,
        excludingTopLevelDirectories excludedNames: Set<String>,
        includeTimestamps: Bool
    ) throws -> CacheScan {
        let rootValues = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink == false else {
            throw ScanError.invalidDirectory(directory)
        }

        var keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        if !excludedNames.isEmpty { keys.insert(.isDirectoryKey) }
        if includeTimestamps {
            keys.insert(.contentAccessDateKey)
            keys.insert(.contentModificationDateKey)
        }

        var keyedFiles: [(path: String, file: CacheFile)] = []
        var unreadable: [URL] = []
        guard let entries = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { url, _ in
                unreadable.append(url)
                return true
            }
        ) else {
            throw ScanError.cannotEnumerate(directory)
        }

        for case let url as URL in entries {
            do {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isSymbolicLink == false else { continue }
                if values.isDirectory == true, entries.level == 1, excludedNames.contains(url.lastPathComponent) {
                    entries.skipDescendants()
                    continue
                }
                guard values.isRegularFile == true else { continue }
                if let byteCount = values.fileSize {
                    let file = CacheFile(
                        url: url,
                        byteCount: byteCount,
                        lastAccessedAt: includeTimestamps ? values.contentAccessDate : nil,
                        lastModifiedAt: includeTimestamps ? values.contentModificationDate : nil,
                        hasPrefetchedTimestamps: includeTimestamps
                    )
                    keyedFiles.append((url.path(percentEncoded: false), file))
                } else {
                    unreadable.append(url)
                }
            } catch {
                unreadable.append(url)
            }
        }
        keyedFiles.sort { $0.path < $1.path }
        return CacheScan(files: keyedFiles.map(\.file), unreadable: unreadable)
    }
}

internal enum ScanError: LocalizedError {
    case invalidDirectory(URL)
    case cannotEnumerate(URL)

    var errorDescription: String? {
        switch self {
        case .invalidDirectory(let url):
            "Expected a non-symlink directory at \(String(reflecting: url.path(percentEncoded: false)))."
        case .cannotEnumerate(let url):
            "Could not enumerate \(String(reflecting: url.path(percentEncoded: false)))."
        }
    }
}
