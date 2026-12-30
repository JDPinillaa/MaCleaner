import Foundation

public enum CacheFolderID: Hashable, Sendable {
    case folder(String)
    case directRoot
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
    private let scan: (URL, Set<String>) throws -> CacheScan

    public init(
        excludedTopLevelDirectories: Set<String> = defaultExcludedTopLevelDirectories,
        metadataReader: SpotlightMetadataReader = .system,
        scan: ((URL, Set<String>) throws -> CacheScan)? = nil
    ) {
        self.excludedTopLevelDirectories = excludedTopLevelDirectories
        self.metadataReader = metadataReader
        self.scan = scan ?? { directory, excluded in
            try CacheScanner().scan(in: directory, excludingTopLevelDirectories: excluded)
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
        let scanned = try scan(directory, excludedTopLevelDirectories)
        var unreadable = scanned.unreadable
        var eligible: [(CacheFile, CacheActivity?)] = []
        var protectedCount = 0

        if includeActivity || cutoff != nil {
            for file in scanned.files {
                do {
                    if let activity = try CacheActivity.readCandidate(
                        at: file.url,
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

        unreadable = Array(Set(unreadable)).sorted {
            $0.path(percentEncoded: false) < $1.path(percentEncoded: false)
        }

        let prefixes = Self.cachePrefixes(for: directory)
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
            let extensionLabel = Self.extensionLabel(for: file.url)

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
            unreadable: unreadable,
            protectRecentDays: protectRecentDays,
            cutoffDate: cutoff,
            excludedTopLevelDirectories: excludedTopLevelDirectories
        )
    }

    public static func formatByteCount(_ bytes: UInt128) -> String {
        guard bytes != 0 else { return "0 B" }
        return ByteCountFormatter.string(
            from: Measurement(value: Double(bytes), unit: .bytes),
            countStyle: .file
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
