import Foundation

public struct CacheFile: Sendable, Equatable {
    public let url: URL
    public let byteCount: Int

    public init(url: URL, byteCount: Int) {
        self.url = url
        self.byteCount = byteCount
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
        try scan(in: directory, excludingTopLevelDirectories: [])
    }

    /// Skips directories with the given exact names immediately under the scan root.
    public func scan(in directory: URL, excludingTopLevelDirectories excludedNames: Set<String>) throws -> CacheScan {
        let rootValues = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink == false else {
            throw ScanError.invalidDirectory(directory)
        }

        var keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        if !excludedNames.isEmpty { keys.insert(.isDirectoryKey) }
        var files: [CacheFile] = []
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
                    files.append(CacheFile(url: url, byteCount: byteCount))
                } else {
                    unreadable.append(url)
                }
            } catch {
                unreadable.append(url)
            }
        }
        files.sort { $0.url.path(percentEncoded: false) < $1.url.path(percentEncoded: false) }
        return CacheScan(files: files, unreadable: unreadable)
    }
}

private enum ScanError: LocalizedError {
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
