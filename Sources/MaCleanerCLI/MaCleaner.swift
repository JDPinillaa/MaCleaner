import ArgumentParser
import Foundation
import MaCleanerCore

@main
struct MaCleaner: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "macleaner",
        abstract: "Inspect user caches on macOS.",
        subcommands: [Scan.self]
    )
}

struct Scan: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Summarize user cache files without changing them.",
        discussion: "The top-level Homebrew cache is excluded in every scan. Summary folder rows include sorted, lowercased file extensions. Files whose requested activity metadata cannot be read are reported as unreadable and excluded from candidates."
    )

    @Flag(help: "Show candidate paths, sizes, activity dates, and unreadable paths.")
    var details = false

    @Option(help: ArgumentHelp("Protect files accessed or opened recently, or with no recorded activity dates.", valueName: "days"))
    var protectRecent: Int?

    func validate() throws {
        if let protectRecent, protectRecent < 1 {
            throw ValidationError("--protect-recent must be at least 1 day.")
        }
    }

    func run() throws {
        let directory = try CacheAnalyzer.defaultCachesDirectory()
        let runner = ScanRunner(
            directory: directory,
            details: details,
            protectRecent: protectRecent,
            metadataReader: .system,
            writeOutput: { print($0) },
            writeWarning: { message in
                FileHandle.standardError.write(Data((message + "\n").utf8))
            }
        )
        let status = try runner.run()
        if status != 0 {
            throw ExitCode(status)
        }
    }
}

struct ScanRunner {
    let directory: URL
    let details: Bool
    let protectRecent: Int?
    let metadataReader: SpotlightMetadataReader
    let writeOutput: (String) -> Void
    let writeWarning: (String) -> Void
    let scan: (URL) throws -> CacheScan

    init(
        directory: URL,
        details: Bool,
        protectRecent: Int?,
        metadataReader: SpotlightMetadataReader,
        writeOutput: @escaping (String) -> Void,
        writeWarning: @escaping (String) -> Void,
        scan: @escaping (URL) throws -> CacheScan = { directory in
            try CacheScanner().scan(
                in: directory,
                excludingTopLevelDirectories: CacheAnalyzer.defaultExcludedTopLevelDirectories
            )
        }
    ) {
        self.directory = directory
        self.details = details
        self.protectRecent = protectRecent
        self.metadataReader = metadataReader
        self.writeOutput = writeOutput
        self.writeWarning = writeWarning
        self.scan = scan
    }

    func run() throws -> Int32 {
        let analyzer = CacheAnalyzer(
            excludedTopLevelDirectories: CacheAnalyzer.defaultExcludedTopLevelDirectories,
            metadataReader: metadataReader,
            scan: { directory, _ in try scan(directory) }
        )
        let analysis = try analyzer.analyze(
            in: directory,
            includeActivity: details,
            protectRecentDays: protectRecent
        )
        if details {
            printDetails(analysis.candidates)
        } else {
            printSummary(analysis)
        }
        if analysis.cutoffDate != nil {
            writeOutput("Protected by activity filter: \(analysis.protectedCount.formatted())")
        }
        if !analysis.unreadable.isEmpty {
            if details {
                for url in analysis.unreadable {
                    writeWarning("Warning: could not inspect \(String(reflecting: url.path(percentEncoded: false))).")
                }
            } else {
                writeWarning("Warning: scan incomplete. Use --details to list unreadable paths.")
            }
            return 1
        }
        return 0
    }

    private func printDetails(_ candidates: [CacheCandidate]) {
        writeOutput("Cache candidates: \(candidates.count)")
        for candidate in candidates {
            let path = String(reflecting: candidate.file.url.path(percentEncoded: false))
            let access = candidate.activity?.lastAccessedAt?.formatted(.iso8601) ?? "unknown"
            let opened = candidate.activity?.lastOpenedAt?.formatted(.iso8601) ?? "unknown"
            writeOutput("\(candidate.file.byteCount) B\t\(path)\tLast access: \(access)\tLast opened: \(opened)")
        }
    }

    private func printSummary(_ analysis: CacheAnalysis) {
        writeOutput("Cache candidates: \(analysis.candidates.count.formatted())")
        writeOutput("Total logical size: \(CacheAnalyzer.formatByteCount(analysis.totalBytes))")
        writeOutput("Unreadable paths: \(analysis.unreadable.count.formatted())")

        if !analysis.folderGroups.isEmpty {
            writeOutput("Largest cache folders:")
            for group in analysis.folderGroups.prefix(5) {
                let label = group.folderName.map { String(reflecting: $0) } ?? "(files directly in the cache directory)"
                let extensions = group.extensions.joined(separator: ", ")
                writeOutput("  \(label): \(CacheAnalyzer.formatByteCount(group.totalBytes)); extensions: \(extensions)")
            }
        }
    }
}
