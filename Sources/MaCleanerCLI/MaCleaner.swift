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
        let directory = try FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )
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
            try CacheScanner().scan(in: directory, excludingTopLevelDirectories: ["Homebrew"])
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
        let cutoff = protectRecent.map { Date.now.addingTimeInterval(-Double($0) * 86_400) }
        let result = try scan(directory)
        var unreadable = result.unreadable
        var entries = [(CacheFile, CacheActivity)]()
        var protectedCount = 0
        if details || cutoff != nil {
            for file in result.files {
                do {
                    if let activity = try CacheActivity.readCandidate(
                        at: file.url,
                        protectingSince: cutoff,
                        metadataReader: metadataReader
                    ) {
                        entries.append((file, activity))
                    } else {
                        protectedCount += 1
                    }
                } catch {
                    unreadable.append(file.url)
                }
            }
        }
        unreadable = Array(Set(unreadable)).sorted {
            $0.path(percentEncoded: false) < $1.path(percentEncoded: false)
        }
        if details {
            printDetails(entries)
        } else {
            let files = cutoff != nil ? entries.map { $0.0 } : result.files
            printSummary(files, unreadableCount: unreadable.count)
        }
        if cutoff != nil {
            writeOutput("Protected by activity filter: \(protectedCount.formatted())")
        }
        if !unreadable.isEmpty {
            if details {
                for url in unreadable {
                    writeWarning("Warning: could not inspect \(String(reflecting: url.path(percentEncoded: false))).")
                }
            } else {
                writeWarning("Warning: scan incomplete. Use --details to list unreadable paths.")
            }
            return 1
        }
        return 0
    }

    private func printDetails(_ entries: [(CacheFile, CacheActivity)]) {
        writeOutput("Cache candidates: \(entries.count)")
        for (file, activity) in entries {
            let path = String(reflecting: file.url.path(percentEncoded: false))
            let access = activity.lastAccessedAt?.formatted(.iso8601) ?? "unknown"
            let opened = activity.lastOpenedAt?.formatted(.iso8601) ?? "unknown"
            writeOutput("\(file.byteCount) B\t\(path)\tLast access: \(access)\tLast opened: \(opened)")
        }
    }

    private func printSummary(_ files: [CacheFile], unreadableCount: Int) {
        let cachePath = directory.path(percentEncoded: false)
        let canonicalPath = (try? directory.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath
        let prefixes = [canonicalPath ?? cachePath, cachePath].map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        var total: UInt128 = 0
        var folderSizes: [String?: UInt128] = [:]
        var folderExtensions: [String?: Set<String>] = [:]

        for file in files {
            let bytes = UInt128(file.byteCount)
            total += bytes
            let path = file.url.path(percentEncoded: false)
            guard let prefix = prefixes.first(where: { path.hasPrefix($0) }) else { continue }
            let parts = path.dropFirst(prefix.count).split(separator: "/", maxSplits: 1)
            let folder = parts.count > 1 ? String(parts[0]) : nil
            folderSizes[folder, default: 0] += bytes
            let pathExtension = file.url.pathExtension
            let extensionLabel = pathExtension.isEmpty ? "(no extension)" : ".\(pathExtension.lowercased())"
            folderExtensions[folder, default: []].insert(extensionLabel)
        }

        writeOutput("Cache candidates: \(files.count.formatted())")
        writeOutput("Total logical size: \(formattedSize(total))")
        writeOutput("Unreadable paths: \(unreadableCount.formatted())")

        if !folderSizes.isEmpty {
            writeOutput("Largest cache folders:")
            let largest = folderSizes.sorted {
                $0.value == $1.value ? ($0.key ?? "") < ($1.key ?? "") : $0.value > $1.value
            }.prefix(5)
            for (folder, bytes) in largest {
                let label = folder.map { String(reflecting: $0) } ?? "(files directly in the cache directory)"
                let extensions = (folderExtensions[folder] ?? []).sorted().joined(separator: ", ")
                writeOutput("  \(label): \(formattedSize(bytes)); extensions: \(extensions)")
            }
        }
    }

    private func formattedSize(_ bytes: UInt128) -> String {
        guard bytes != 0 else { return "0 B" }
        return ByteCountFormatter.string(from: Measurement(value: Double(bytes), unit: .bytes), countStyle: .file)
    }
}
