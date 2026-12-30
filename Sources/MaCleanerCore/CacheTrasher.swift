import Foundation

public enum CacheTrashError: LocalizedError, Equatable, Sendable {
    case invalidCacheDirectory(URL)

    public var errorDescription: String? {
        switch self {
        case .invalidCacheDirectory(let url):
            "Expected a non-symlink cache directory at \(String(reflecting: url.path(percentEncoded: false)))."
        }
    }
}

public enum CacheTrashFailureReason: Equatable, Sendable, CustomStringConvertible {
    case outsideCacheDirectory
    case symbolicLink
    case notRegularFile
    case excludedDirectory(String)
    case unreadableMetadata(String)
    case trashOperationFailed(String)

    public var description: String {
        switch self {
        case .outsideCacheDirectory:
            "File is outside the cache directory."
        case .symbolicLink:
            "Symbolic links are never moved to Trash."
        case .notRegularFile:
            "Only regular files can be moved to Trash."
        case .excludedDirectory(let folder):
            "Files inside excluded directory \(String(reflecting: folder)) cannot be moved to Trash."
        case .unreadableMetadata(let message):
            "Could not verify file metadata: \(message)"
        case .trashOperationFailed(let message):
            "Could not move file to Trash: \(message)"
        }
    }
}

public struct CacheTrashedItem: Equatable, Sendable {
    public let originalURL: URL
    public let trashedURL: URL?
    public let byteCount: Int

    public init(originalURL: URL, trashedURL: URL?, byteCount: Int) {
        self.originalURL = originalURL
        self.trashedURL = trashedURL
        self.byteCount = byteCount
    }
}

public struct CacheTrashFailure: Equatable, Sendable, Identifiable {
    public var id: URL { url }
    public let url: URL
    public let reason: CacheTrashFailureReason

    public init(url: URL, reason: CacheTrashFailureReason) {
        self.url = url
        self.reason = reason
    }
}

public struct CacheTrashReport: Equatable, Sendable {
    public let trashed: [CacheTrashedItem]
    public let skippedProtected: [URL]
    public let failed: [CacheTrashFailure]
    public let reclaimedBytes: UInt128

    public init(
        trashed: [CacheTrashedItem],
        skippedProtected: [URL],
        failed: [CacheTrashFailure],
        reclaimedBytes: UInt128
    ) {
        self.trashed = trashed
        self.skippedProtected = skippedProtected
        self.failed = failed
        self.reclaimedBytes = reclaimedBytes
    }
}

public struct CacheTrasher {
    public let excludedTopLevelDirectories: Set<String>
    public let metadataReader: SpotlightMetadataReader
    private let trashItem: (URL) throws -> URL?

    public init(
        excludedTopLevelDirectories: Set<String> = CacheAnalyzer.defaultExcludedTopLevelDirectories,
        metadataReader: SpotlightMetadataReader = .system,
        trashItem: ((URL) throws -> URL?)? = nil
    ) {
        self.excludedTopLevelDirectories = excludedTopLevelDirectories
        self.metadataReader = metadataReader
        self.trashItem = trashItem ?? { url in
            var destination: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
            return destination as URL?
        }
    }

    public func trash(
        folderGroup: CacheFolderGroup,
        in cacheDirectory: URL,
        protectRecentDays: Int?,
        referenceDate: Date = .now
    ) throws -> CacheTrashReport {
        try trash(
            candidates: folderGroup.candidates,
            in: cacheDirectory,
            protectRecentDays: protectRecentDays,
            referenceDate: referenceDate
        )
    }

    public func trash(
        candidates: [CacheCandidate],
        in cacheDirectory: URL,
        protectRecentDays: Int?,
        referenceDate: Date = .now
    ) throws -> CacheTrashReport {
        try trash(
            files: candidates.map(\.file.url),
            in: cacheDirectory,
            protectRecentDays: protectRecentDays,
            referenceDate: referenceDate
        )
    }

    public func trash(
        files: [URL],
        in cacheDirectory: URL,
        protectRecentDays: Int?,
        referenceDate: Date = .now
    ) throws -> CacheTrashReport {
        if let protectRecentDays, protectRecentDays < 1 {
            throw CacheAnalysisError.invalidProtectRecentDays(protectRecentDays)
        }

        guard cacheDirectory.isFileURL else {
            throw CacheTrashError.invalidCacheDirectory(cacheDirectory)
        }
        var freshRoot = URL(
            filePath: cacheDirectory.path(percentEncoded: false),
            directoryHint: .isDirectory
        )
        freshRoot.removeAllCachedResourceValues()
        let rootValues = try freshRoot.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .canonicalPathKey]
        )
        guard rootValues.isDirectory == true,
              rootValues.isSymbolicLink == false,
              let canonicalRoot = rootValues.canonicalPath,
              !canonicalRoot.isEmpty else {
            throw CacheTrashError.invalidCacheDirectory(cacheDirectory)
        }
        let canonicalRootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        let cutoff = protectRecentDays.map { referenceDate.addingTimeInterval(-Double($0) * 86_400) }

        var seenInputs: Set<URL> = []
        var seenCanonicalPaths: Set<String> = []
        var trashed: [CacheTrashedItem] = []
        var skippedProtected: [URL] = []
        var failed: [CacheTrashFailure] = []
        var reclaimedBytes: UInt128 = 0

        for url in files {
            if !seenInputs.insert(url).inserted {
                continue
            }

            if !url.isFileURL || url.pathComponents.contains("..") {
                failed.append(CacheTrashFailure(url: url, reason: .outsideCacheDirectory))
                continue
            }

            var freshURL = URL(filePath: url.path(percentEncoded: false))
            freshURL.removeAllCachedResourceValues()
            let values: URLResourceValues
            do {
                values = try freshURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .canonicalPathKey, .fileSizeKey]
                )
            } catch {
                failed.append(CacheTrashFailure(url: url, reason: .unreadableMetadata(error.localizedDescription)))
                continue
            }

            if values.isSymbolicLink == true {
                failed.append(CacheTrashFailure(url: url, reason: .symbolicLink))
                continue
            }

            guard values.isRegularFile == true else {
                failed.append(CacheTrashFailure(url: url, reason: .notRegularFile))
                continue
            }

            guard let canonicalPath = values.canonicalPath,
                  canonicalPath.hasPrefix(canonicalRootPrefix) else {
                failed.append(CacheTrashFailure(url: url, reason: .outsideCacheDirectory))
                continue
            }

            if let ancestorFailure = validateAncestors(of: freshURL, upToCanonicalRoot: canonicalRoot) {
                failed.append(CacheTrashFailure(url: url, reason: ancestorFailure))
                continue
            }

            let relativePath = canonicalPath.dropFirst(canonicalRootPrefix.count)
            let parts = relativePath.split(separator: "/", maxSplits: 1)
            if parts.count > 1 {
                let topLevelFolder = String(parts[0])
                if excludedTopLevelDirectories.contains(topLevelFolder) {
                    failed.append(CacheTrashFailure(url: url, reason: .excludedDirectory(topLevelFolder)))
                    continue
                }
            }

            if !seenCanonicalPaths.insert(canonicalPath).inserted {
                continue
            }

            let canonicalURL = URL(filePath: canonicalPath, directoryHint: .notDirectory)

            if let cutoff {
                do {
                    let activity = try CacheActivity.readCandidate(
                        at: canonicalURL,
                        protectingSince: cutoff,
                        metadataReader: metadataReader
                    )
                    if activity == nil {
                        skippedProtected.append(canonicalURL)
                        continue
                    }
                } catch {
                    failed.append(
                        CacheTrashFailure(url: canonicalURL, reason: .unreadableMetadata(error.localizedDescription))
                    )
                    continue
                }
            }

            let byteCount = values.fileSize ?? 0
            do {
                let destination = try trashItem(canonicalURL)
                trashed.append(
                    CacheTrashedItem(
                        originalURL: canonicalURL,
                        trashedURL: destination,
                        byteCount: byteCount
                    )
                )
                reclaimedBytes += UInt128(byteCount)
            } catch {
                failed.append(
                    CacheTrashFailure(url: canonicalURL, reason: .trashOperationFailed(error.localizedDescription))
                )
            }
        }

        return CacheTrashReport(
            trashed: trashed,
            skippedProtected: skippedProtected,
            failed: failed,
            reclaimedBytes: reclaimedBytes
        )
    }

    private func validateAncestors(of url: URL, upToCanonicalRoot canonicalRoot: String) -> CacheTrashFailureReason? {
        var current = url.deletingLastPathComponent()
        let maxSteps = max(url.pathComponents.count, 1)
        for _ in 0..<maxSteps {
            current.removeAllCachedResourceValues()
            let values: URLResourceValues
            do {
                values = try current.resourceValues(forKeys: [.isSymbolicLinkKey, .canonicalPathKey])
            } catch {
                return .unreadableMetadata(error.localizedDescription)
            }
            if values.isSymbolicLink == true {
                return .symbolicLink
            }
            if values.canonicalPath == canonicalRoot {
                return nil
            }
            let parent = current.deletingLastPathComponent()
            if parent.path(percentEncoded: false) == current.path(percentEncoded: false) {
                return .outsideCacheDirectory
            }
            current = parent
        }
        return .outsideCacheDirectory
    }
}
