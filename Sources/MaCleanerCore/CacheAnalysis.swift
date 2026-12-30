import Foundation

public enum CacheFolderID: Hashable, Sendable {
    case folder(String)
    case directRoot
}

public struct CacheScanProgress: Sendable, Equatable {
    public let completedFolders: Int
    public let totalFolders: Int
    public let discoveredFiles: Int
    public let discoveredBytes: UInt128

    public init(
        completedFolders: Int,
        totalFolders: Int,
        discoveredFiles: Int,
        discoveredBytes: UInt128
    ) {
        self.completedFolders = completedFolders
        self.totalFolders = totalFolders
        self.discoveredFiles = discoveredFiles
        self.discoveredBytes = discoveredBytes
    }
}

public struct CacheCandidate: Sendable, Equatable, Identifiable {
    public var id: URL { file.url }
    public let file: CacheFile
    public let activity: CacheActivity?
    public let folderName: String?
    public let relativePath: String
    public let extensionLabel: String

    public init(
        file: CacheFile,
        activity: CacheActivity?,
        folderName: String?,
        relativePath: String,
        extensionLabel: String
    ) {
        self.file = file
        self.activity = activity
        self.folderName = folderName
        self.relativePath = relativePath
        self.extensionLabel = extensionLabel
    }
}

public struct CacheFolderGroup: Sendable, Equatable, Identifiable {
    public let folderName: String?
    public var id: CacheFolderID { folderName.map(CacheFolderID.folder) ?? .directRoot }
    public let totalBytes: UInt128
    public let candidates: [CacheCandidate]
    public let extensions: [String]
    public var fileCount: Int { candidates.count }

    public init(
        folderName: String?,
        totalBytes: UInt128,
        candidates: [CacheCandidate],
        extensions: [String]
    ) {
        self.folderName = folderName
        self.totalBytes = totalBytes
        self.candidates = candidates
        self.extensions = extensions
    }
}

public struct CacheAnalysis: Sendable, Equatable {
    public let directory: URL
    public let candidates: [CacheCandidate]
    public let folderGroups: [CacheFolderGroup]
    public let totalBytes: UInt128
    public let protectedCount: Int
    public let unreadable: [URL]
    public let protectRecentDays: Int?
    public let cutoffDate: Date?
    public let excludedTopLevelDirectories: Set<String>

    public init(
        directory: URL,
        candidates: [CacheCandidate],
        folderGroups: [CacheFolderGroup],
        totalBytes: UInt128,
        protectedCount: Int,
        unreadable: [URL],
        protectRecentDays: Int?,
        cutoffDate: Date?,
        excludedTopLevelDirectories: Set<String>
    ) {
        self.directory = directory
        self.candidates = candidates
        self.folderGroups = folderGroups
        self.totalBytes = totalBytes
        self.protectedCount = protectedCount
        self.unreadable = unreadable
        self.protectRecentDays = protectRecentDays
        self.cutoffDate = cutoffDate
        self.excludedTopLevelDirectories = excludedTopLevelDirectories
    }

    /// Returns a new analysis with the specified trashed file URLs removed,
    /// recalculating totals, folder groups, and extensions without re-scanning disk.
    public func removing(trashedURLs: [URL]) -> CacheAnalysis {
        guard !trashedURLs.isEmpty else { return self }
        var removedURLs: Set<URL> = []
        removedURLs.reserveCapacity(trashedURLs.count * 4)
        for url in trashedURLs {
            removedURLs.insert(url)
            let raw = url.path(percentEncoded: false)
            removedURLs.insert(URL(filePath: raw, directoryHint: .notDirectory))
            let resolved = url.resolvingSymlinksInPath()
            removedURLs.insert(resolved)
            if raw.hasPrefix("/private/") {
                removedURLs.insert(
                    URL(filePath: String(raw.dropFirst("/private".count)), directoryHint: .notDirectory)
                )
            } else if raw.hasPrefix("/var/") || raw.hasPrefix("/tmp/") || raw.hasPrefix("/etc/") {
                removedURLs.insert(
                    URL(filePath: "/private" + raw, directoryHint: .notDirectory)
                )
            }
        }

        let remainingCandidates = candidates.filter { !removedURLs.contains($0.file.url) }

        var totalBytes: UInt128 = 0
        var updatedGroups: [CacheFolderGroup] = []
        updatedGroups.reserveCapacity(folderGroups.count)

        for group in folderGroups {
            var groupCandidates: [CacheCandidate] = []
            var groupBytes: UInt128 = 0
            var groupExtensions: Set<String> = []
            for candidate in group.candidates {
                if removedURLs.contains(candidate.file.url) { continue }
                groupCandidates.append(candidate)
                groupBytes += UInt128(candidate.file.byteCount)
                groupExtensions.insert(candidate.extensionLabel)
            }
            guard !groupCandidates.isEmpty else { continue }
            updatedGroups.append(
                CacheFolderGroup(
                    folderName: group.folderName,
                    totalBytes: groupBytes,
                    candidates: groupCandidates,
                    extensions: groupExtensions.sorted()
                )
            )
        }

        for candidate in remainingCandidates {
            totalBytes += UInt128(candidate.file.byteCount)
        }

        updatedGroups.sort {
            $0.totalBytes == $1.totalBytes
                ? ($0.folderName ?? "") < ($1.folderName ?? "")
                : $0.totalBytes > $1.totalBytes
        }

        return CacheAnalysis(
            directory: directory,
            candidates: remainingCandidates,
            folderGroups: updatedGroups,
            totalBytes: totalBytes,
            protectedCount: protectedCount,
            unreadable: unreadable,
            protectRecentDays: protectRecentDays,
            cutoffDate: cutoffDate,
            excludedTopLevelDirectories: excludedTopLevelDirectories
        )
    }
}

public enum CacheAnalysisError: LocalizedError, Equatable, Sendable {
    case invalidProtectRecentDays(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidProtectRecentDays:
            "Protection window must be at least 1 day."
        }
    }
}

public struct CacheAnalyzer {
    public static let defaultExcludedTopLevelDirectories: Set<String> = ["Homebrew"]

    public let excludedTopLevelDirectories: Set<String>
    public let metadataReader: SpotlightMetadataReader
    private let scan: (URL, Set<String>, Bool) throws -> CacheScan

    public init(
        excludedTopLevelDirectories: Set<String> = defaultExcludedTopLevelDirectories,
        metadataReader: SpotlightMetadataReader = .system,
        scan: ((URL, Set<String>) throws -> CacheScan)? = nil
    ) {
        self.excludedTopLevelDirectories = excludedTopLevelDirectories
        self.metadataReader = metadataReader
        if let scan {
            self.scan = { directory, excluded, _ in
                try scan(directory, excluded)
            }
        } else {
            self.scan = { directory, excluded, includeTimestamps in
                try CacheScanner().scan(
                    in: directory,
                    excludingTopLevelDirectories: excluded,
                    includeTimestamps: includeTimestamps
                )
            }
        }
    }

    public static func defaultCachesDirectory() throws -> URL {
        try FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )
    }

    public func analyze(
        in directory: URL,
        includeActivity: Bool,
        protectRecentDays: Int?,
        referenceDate: Date = .now
    ) throws -> CacheAnalysis {
        if let protectRecentDays, protectRecentDays < 1 {
            throw CacheAnalysisError.invalidProtectRecentDays(protectRecentDays)
        }
        let cutoff = protectRecentDays.map { referenceDate.addingTimeInterval(-Double($0) * 86_400) }
        let needsActivity = includeActivity || cutoff != nil
        let scanned = try scan(directory, excludedTopLevelDirectories, needsActivity)
        var unreadable = scanned.unreadable
        var eligible: [(CacheFile, CacheActivity?)] = []
        var protectedCount = 0

        if needsActivity {
            eligible.reserveCapacity(scanned.files.count)
            for file in scanned.files {
                do {
                    if let activity = try CacheActivity.readCandidate(
                        for: file,
                        protectingSince: cutoff,
                        metadataReader: metadataReader
                    ) {
                        eligible.append((file, activity))
                    } else {
                        protectedCount += 1
                    }
                } catch {
                    unreadable.append(file.url)
                }
            }
        } else {
            eligible = scanned.files.map { ($0, nil) }
        }

        return Self.buildAnalysis(
            directory: directory,
            eligible: eligible,
            unreadable: unreadable,
            protectedCount: protectedCount,
            protectRecentDays: protectRecentDays,
            cutoffDate: cutoff,
            excludedTopLevelDirectories: excludedTopLevelDirectories
        )
    }

    /// Scans top-level cache folders concurrently with bounded parallelism,
    /// cooperative cancellation, and live progress reporting while producing
    /// deterministic results equivalent to `analyze(...)`.
    public func analyzeAsync(
        in directory: URL,
        includeActivity: Bool,
        protectRecentDays: Int?,
        referenceDate: Date = .now,
        maxConcurrency: Int = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount)),
        metadataReader: @escaping @Sendable (URL) throws -> SpotlightMetadata = {
            try SpotlightMetadataReader.system.metadata(at: $0)
        },
        onProgress: (@Sendable (CacheScanProgress) -> Void)? = nil
    ) async throws -> CacheAnalysis {
        if let protectRecentDays, protectRecentDays < 1 {
            throw CacheAnalysisError.invalidProtectRecentDays(protectRecentDays)
        }
        try Task.checkCancellation()

        let rootValues = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .canonicalPathKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink == false else {
            throw ScanError.invalidDirectory(directory)
        }

        let canonicalRoot = rootValues.canonicalPath ?? directory.path(percentEncoded: false)
        let scanRoot = URL(filePath: canonicalRoot, directoryHint: .isDirectory)
        let cutoff = protectRecentDays.map { referenceDate.addingTimeInterval(-Double($0) * 86_400) }
        let needsActivity = includeActivity || cutoff != nil
        let excluded = excludedTopLevelDirectories

        var topKeys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        if needsActivity {
            topKeys.insert(.contentAccessDateKey)
            topKeys.insert(.contentModificationDateKey)
        }

        let topLevelEntries: [URL]
        do {
            topLevelEntries = try FileManager.default.contentsOfDirectory(
                at: scanRoot,
                includingPropertiesForKeys: Array(topKeys),
                options: []
            )
        } catch {
            onProgress?(
                CacheScanProgress(
                    completedFolders: 0,
                    totalFolders: 0,
                    discoveredFiles: 0,
                    discoveredBytes: 0
                )
            )
            return Self.buildAnalysis(
                directory: directory,
                eligible: [],
                unreadable: [URL(filePath: canonicalRoot, directoryHint: .notDirectory)],
                protectedCount: 0,
                protectRecentDays: protectRecentDays,
                cutoffDate: cutoff,
                excludedTopLevelDirectories: excluded
            )
        }

        var topLevelDirectories: [URL] = []
        var directRootFiles: [(path: String, file: CacheFile)] = []
        var allUnreadable: [URL] = []
        var totalProtected = 0
        var discoveredBytes: UInt128 = 0

        for entry in topLevelEntries {
            try Task.checkCancellation()
            do {
                let values = try entry.resourceValues(forKeys: topKeys)
                guard values.isSymbolicLink == false else { continue }
                if values.isDirectory == true {
                    if excluded.contains(entry.lastPathComponent) { continue }
                    topLevelDirectories.append(entry)
                } else if values.isRegularFile == true {
                    guard let byteCount = values.fileSize else {
                        allUnreadable.append(entry)
                        continue
                    }
                    let file = CacheFile(
                        url: entry,
                        byteCount: byteCount,
                        lastAccessedAt: needsActivity ? values.contentAccessDate : nil,
                        lastModifiedAt: needsActivity ? values.contentModificationDate : nil,
                        hasPrefetchedTimestamps: needsActivity
                    )
                    if let cutoff, let lastAccess = file.lastAccessedAt, lastAccess >= cutoff {
                        totalProtected += 1
                    } else {
                        directRootFiles.append((entry.path(percentEncoded: false), file))
                        discoveredBytes += UInt128(byteCount)
                    }
                }
            } catch {
                allUnreadable.append(entry)
            }
        }

        let totalFolders = topLevelDirectories.count
        var completedFolders = 0
        var discoveredFiles = directRootFiles.count
        let concurrency = max(1, maxConcurrency)

        onProgress?(
            CacheScanProgress(
                completedFolders: 0,
                totalFolders: totalFolders,
                discoveredFiles: discoveredFiles,
                discoveredBytes: discoveredBytes
            )
        )

        // Phase 1: Parallel directory enumeration with timestamp prefetch and immediate access-date short-circuit.
        var scannedFiles = directRootFiles

        if !topLevelDirectories.isEmpty {
            try await withThrowingTaskGroup(of: RawFolderScanChunk.self) { group in
                var nextIndex = 0

                func enqueueNext() {
                    guard nextIndex < topLevelDirectories.count else { return }
                    let subdir = topLevelDirectories[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        try Self.enumerateFolderConcurrent(
                            subdir: subdir,
                            includeTimestamps: needsActivity,
                            cutoff: cutoff
                        )
                    }
                }

                for _ in 0..<min(concurrency, topLevelDirectories.count) {
                    enqueueNext()
                }

                while let chunk = try await group.next() {
                    try Task.checkCancellation()
                    scannedFiles.append(contentsOf: chunk.files)
                    allUnreadable.append(contentsOf: chunk.unreadable)
                    totalProtected += chunk.protectedCount
                    discoveredFiles += chunk.files.count
                    discoveredBytes += chunk.bytes
                    completedFolders += 1

                    if !needsActivity {
                        onProgress?(
                            CacheScanProgress(
                                completedFolders: completedFolders,
                                totalFolders: totalFolders,
                                discoveredFiles: discoveredFiles,
                                discoveredBytes: discoveredBytes
                            )
                        )
                    }

                    enqueueNext()
                }
            }
        }

        try Task.checkCancellation()

        // Phase 2: When activity/Spotlight evaluation is needed, shard across balanced file chunks
        // so one huge folder (e.g. JetBrains) utilizes all CPU cores instead of straggling on one core.
        var allEligible: [(path: String, file: CacheFile, activity: CacheActivity?)] = []
        if needsActivity {
            let chunkSize = 512
            let chunkCount = scannedFiles.isEmpty ? 0 : (scannedFiles.count + chunkSize - 1) / chunkSize
            let progressTotal = max(totalFolders, chunkCount)
            var evaluatedChunks = 0
            var eligibleFiles = 0
            var eligibleBytes: UInt128 = 0
            allEligible.reserveCapacity(scannedFiles.count)

            if chunkCount > 0 {
                try await withThrowingTaskGroup(of: EvaluatedChunk.self) { group in
                    var nextChunk = 0

                    func enqueueChunk() {
                        guard nextChunk < chunkCount else { return }
                        let start = nextChunk * chunkSize
                        let end = min(start + chunkSize, scannedFiles.count)
                        let slice = Array(scannedFiles[start..<end])
                        nextChunk += 1
                        group.addTask {
                            try Self.evaluateActivityChunk(
                                slice: slice,
                                cutoff: cutoff,
                                metadataReader: metadataReader
                            )
                        }
                    }

                    for _ in 0..<min(concurrency, chunkCount) {
                        enqueueChunk()
                    }

                    while let chunk = try await group.next() {
                        try Task.checkCancellation()
                        allEligible.append(contentsOf: chunk.entries)
                        allUnreadable.append(contentsOf: chunk.unreadable)
                        totalProtected += chunk.protectedCount
                        eligibleFiles += chunk.entries.count
                        eligibleBytes += chunk.bytes
                        evaluatedChunks += 1

                        let scaledCompleted: Int
                        if totalFolders > 0 {
                            scaledCompleted = evaluatedChunks == chunkCount
                                ? totalFolders
                                : min(totalFolders - 1, (evaluatedChunks * totalFolders) / chunkCount)
                        } else {
                            scaledCompleted = evaluatedChunks
                        }
                        onProgress?(
                            CacheScanProgress(
                                completedFolders: scaledCompleted,
                                totalFolders: totalFolders > 0 ? totalFolders : progressTotal,
                                discoveredFiles: eligibleFiles,
                                discoveredBytes: eligibleBytes
                            )
                        )

                        enqueueChunk()
                    }
                }
            } else {
                onProgress?(
                    CacheScanProgress(
                        completedFolders: totalFolders,
                        totalFolders: totalFolders,
                        discoveredFiles: 0,
                        discoveredBytes: 0
                    )
                )
            }
        } else {
            allEligible = scannedFiles.map { ($0.path, $0.file, nil) }
        }

        try Task.checkCancellation()
        allEligible.sort { $0.path < $1.path }

        return Self.buildAnalysis(
            directory: directory,
            eligible: allEligible.map { ($0.file, $0.activity) },
            unreadable: allUnreadable,
            protectedCount: totalProtected,
            protectRecentDays: protectRecentDays,
            cutoffDate: cutoff,
            excludedTopLevelDirectories: excluded
        )
    }

    public static func formatByteCount(_ bytes: UInt128) -> String {
        guard bytes != 0 else { return "0 B" }
        return ByteCountFormatter.string(
            from: Measurement(value: Double(bytes), unit: .bytes),
            countStyle: .file
        )
    }

    private struct RawFolderScanChunk: Sendable {
        let files: [(path: String, file: CacheFile)]
        let unreadable: [URL]
        let protectedCount: Int
        let bytes: UInt128
    }

    private struct EvaluatedChunk: Sendable {
        let entries: [(path: String, file: CacheFile, activity: CacheActivity?)]
        let unreadable: [URL]
        let protectedCount: Int
        let bytes: UInt128
    }

    private static func enumerateFolderConcurrent(
        subdir: URL,
        includeTimestamps: Bool,
        cutoff: Date?
    ) throws -> RawFolderScanChunk {
        try Task.checkCancellation()
        var keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        if includeTimestamps {
            keys.insert(.contentAccessDateKey)
            keys.insert(.contentModificationDateKey)
        }

        var files: [(path: String, file: CacheFile)] = []
        var unreadable: [URL] = []
        var protectedCount = 0
        var bytes: UInt128 = 0

        guard let enumerator = FileManager.default.enumerator(
            at: subdir,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { url, _ in
                unreadable.append(url)
                return true
            }
        ) else {
            return RawFolderScanChunk(files: [], unreadable: [subdir], protectedCount: 0, bytes: 0)
        }

        var processed = 0
        for case let url as URL in enumerator {
            processed += 1
            if processed & 255 == 0 {
                try Task.checkCancellation()
            }
            do {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isSymbolicLink == false else { continue }
                guard values.isRegularFile == true else { continue }
                guard let byteCount = values.fileSize else {
                    unreadable.append(url)
                    continue
                }
                let lastAccess = includeTimestamps ? values.contentAccessDate : nil
                if let cutoff, let lastAccess, lastAccess >= cutoff {
                    protectedCount += 1
                    continue
                }
                let file = CacheFile(
                    url: url,
                    byteCount: byteCount,
                    lastAccessedAt: lastAccess,
                    lastModifiedAt: includeTimestamps ? values.contentModificationDate : nil,
                    hasPrefetchedTimestamps: includeTimestamps
                )
                files.append((url.path(percentEncoded: false), file))
                bytes += UInt128(byteCount)
            } catch {
                unreadable.append(url)
            }
        }

        return RawFolderScanChunk(
            files: files,
            unreadable: unreadable,
            protectedCount: protectedCount,
            bytes: bytes
        )
    }

    private static func evaluateActivityChunk(
        slice: [(path: String, file: CacheFile)],
        cutoff: Date?,
        metadataReader: @Sendable (URL) throws -> SpotlightMetadata
    ) throws -> EvaluatedChunk {
        var entries: [(path: String, file: CacheFile, activity: CacheActivity?)] = []
        entries.reserveCapacity(slice.count)
        var unreadable: [URL] = []
        var protectedCount = 0
        var bytes: UInt128 = 0

        for (index, item) in slice.enumerated() {
            if index & 63 == 0 {
                try Task.checkCancellation()
            }
            do {
                if let activity = try CacheActivity.readCandidate(
                    for: item.file,
                    protectingSince: cutoff,
                    readMetadata: metadataReader
                ) {
                    entries.append((item.path, item.file, activity))
                    bytes += UInt128(item.file.byteCount)
                } else {
                    protectedCount += 1
                }
            } catch {
                unreadable.append(item.file.url)
            }
        }

        return EvaluatedChunk(
            entries: entries,
            unreadable: unreadable,
            protectedCount: protectedCount,
            bytes: bytes
        )
    }

    private static func buildAnalysis(
        directory: URL,
        eligible: [(CacheFile, CacheActivity?)],
        unreadable: [URL],
        protectedCount: Int,
        protectRecentDays: Int?,
        cutoffDate: Date?,
        excludedTopLevelDirectories: Set<String>
    ) -> CacheAnalysis {
        let dedupedUnreadable = Array(Set(unreadable))
            .map { (path: $0.path(percentEncoded: false), url: $0) }
            .sorted { $0.path < $1.path }
            .map(\.url)

        let prefixes = cachePrefixes(for: directory)
        var totalBytes: UInt128 = 0
        var candidates: [CacheCandidate] = []
        candidates.reserveCapacity(eligible.count)

        var folderBytes: [String?: UInt128] = [:]
        var folderCandidates: [String?: [CacheCandidate]] = [:]
        var folderExtensions: [String?: Set<String>] = [:]

        for (file, activity) in eligible {
            let bytes = UInt128(file.byteCount)
            totalBytes += bytes

            let path = file.url.path(percentEncoded: false)
            let extensionLabel = extensionLabel(for: file.url)

            if let prefix = prefixes.first(where: { path.hasPrefix($0) }) {
                let relativePath = String(path.dropFirst(prefix.count))
                let parts = relativePath.split(separator: "/", maxSplits: 1)
                let folderName = parts.count > 1 ? String(parts[0]) : nil
                let candidate = CacheCandidate(
                    file: file,
                    activity: activity,
                    folderName: folderName,
                    relativePath: relativePath,
                    extensionLabel: extensionLabel
                )
                candidates.append(candidate)
                folderBytes[folderName, default: 0] += bytes
                folderCandidates[folderName, default: []].append(candidate)
                folderExtensions[folderName, default: []].insert(extensionLabel)
            } else {
                candidates.append(
                    CacheCandidate(
                        file: file,
                        activity: activity,
                        folderName: nil,
                        relativePath: path,
                        extensionLabel: extensionLabel
                    )
                )
            }
        }

        let folderGroups = folderBytes.map { folderName, bytes in
            CacheFolderGroup(
                folderName: folderName,
                totalBytes: bytes,
                candidates: folderCandidates[folderName] ?? [],
                extensions: (folderExtensions[folderName] ?? []).sorted()
            )
        }.sorted {
            $0.totalBytes == $1.totalBytes
                ? ($0.folderName ?? "") < ($1.folderName ?? "")
                : $0.totalBytes > $1.totalBytes
        }

        return CacheAnalysis(
            directory: directory,
            candidates: candidates,
            folderGroups: folderGroups,
            totalBytes: totalBytes,
            protectedCount: protectedCount,
            unreadable: dedupedUnreadable,
            protectRecentDays: protectRecentDays,
            cutoffDate: cutoffDate,
            excludedTopLevelDirectories: excludedTopLevelDirectories
        )
    }

    private static func cachePrefixes(for directory: URL) -> [String] {
        let cachePath = directory.path(percentEncoded: false)
        let canonicalPath = (try? directory.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath
        return [canonicalPath ?? cachePath, cachePath].map { $0.hasSuffix("/") ? $0 : $0 + "/" }
    }

    private static func extensionLabel(for url: URL) -> String {
        let pathExtension = url.pathExtension
        return pathExtension.isEmpty ? "(no extension)" : ".\(pathExtension.lowercased())"
    }
}
