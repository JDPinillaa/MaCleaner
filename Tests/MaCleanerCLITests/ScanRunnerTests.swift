import Foundation
@testable import MaCleanerCore
import Testing
@testable import MaCleanerCLI

private struct InjectedMetadataError: Error {}

private struct RunnerResult {
    let status: Int32
    let output: String
    let warning: String
}

@Test func activityReadFailureKeepsOtherCandidatesAndReportsExactAccounting() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let old = fixture.caches.appending(path: "Older/old.cache")
    let broken = fixture.caches.appending(path: "Broken/broken.cache")
    let recent = fixture.caches.appending(path: "Recent/new.cache")
    try makeFile(at: old, bytes: 3)
    try makeFile(at: broken, bytes: 9)
    try makeFile(at: recent, bytes: 7)

    let now = Date.now
    let oldAccess = now.addingTimeInterval(-60 * 86_400)
    let oldModification = oldAccess.addingTimeInterval(-3_600)
    let opened = now.addingTimeInterval(-40 * 86_400)
    let brokenAccess = now.addingTimeInterval(-50 * 86_400)
    let brokenModification = brokenAccess.addingTimeInterval(-3_600)
    let recentAccess = now.addingTimeInterval(-86_400)
    let recentModification = recentAccess.addingTimeInterval(-3_600)
    try setDates(access: oldAccess, modification: oldModification, on: old)
    try setDates(access: brokenAccess, modification: brokenModification, on: broken)
    try setDates(access: recentAccess, modification: recentModification, on: recent)

    let scanned = try CacheScanner().scan(in: fixture.caches)
    let oldURL = try #require(scanned.files.first { $0.url.lastPathComponent == "old.cache" }?.url)
    let brokenURL = try #require(scanned.files.first { $0.url.lastPathComponent == "broken.cache" }?.url)
    let recentURL = try #require(scanned.files.first { $0.url.lastPathComponent == "new.cache" }?.url)

    var readPaths: [URL] = []
    let reader = SpotlightMetadataReader { url in
        readPaths.append(url)
        switch url.lastPathComponent {
        case "old.cache":
            return SpotlightMetadata(lastUsedDate: opened, indexedModificationDate: oldModification)
        case "broken.cache":
            throw InjectedMetadataError()
        default:
            Issue.record("Unexpected metadata read for \(url.path(percentEncoded: false))")
            return SpotlightMetadata(lastUsedDate: nil, indexedModificationDate: nil)
        }
    }

    let summary = try runRunner(
        directory: fixture.caches,
        details: false,
        protectRecent: 30,
        metadataReader: reader
    )
    #expect(summary.status == 1)
    #expect(summary.output.contains("Cache candidates: 1\n"))
    #expect(summary.output.contains("Total logical size: \(size(3))\n"))
    #expect(summary.output.contains("Unreadable paths: 1\n"))
    #expect(summary.output.contains("  \"Older\": \(size(3)); extensions: .cache\n"))
    #expect(!summary.output.contains("Broken"))
    #expect(!summary.output.contains("Recent"))
    #expect(summary.output.contains("Protected by activity filter: 1\n"))
    #expect(summary.warning == "Warning: scan incomplete. Use --details to list unreadable paths.\n")

    let details = try runRunner(
        directory: fixture.caches,
        details: true,
        protectRecent: 30,
        metadataReader: reader
    )
    #expect(details.status == 1)
    #expect(details.output.hasPrefix("Cache candidates: 1\n"))
    #expect(details.output.contains(
        "3 B\t\(String(reflecting: oldURL.path(percentEncoded: false)))\tLast access: \(oldAccess.formatted(.iso8601))\tLast opened: \(opened.formatted(.iso8601))\n"
    ))
    #expect(!details.output.contains("broken.cache"))
    #expect(!details.output.contains("new.cache"))
    #expect(details.output.contains("Protected by activity filter: 1\n"))
    #expect(details.warning == "Warning: could not inspect \(String(reflecting: brokenURL.path(percentEncoded: false))).\n")

    #expect(readPaths.filter { $0.lastPathComponent == "new.cache" }.isEmpty)

    let dates = try [
        (oldURL, oldAccess, oldModification),
        (brokenURL, brokenAccess, brokenModification),
        (recentURL, recentAccess, recentModification),
    ].map { url, access, modification in
        let values = try url.resourceValues(forKeys: [.contentAccessDateKey, .contentModificationDateKey])
        return (values.contentAccessDate, values.contentModificationDate, access, modification)
    }
    for (actualAccess, actualModification, access, modification) in dates {
        #expect(actualAccess == access)
        #expect(actualModification == modification)
    }
    #expect(try Data(contentsOf: oldURL) == Data(repeating: 1, count: 3))
    #expect(try Data(contentsOf: brokenURL) == Data(repeating: 1, count: 9))
    #expect(try Data(contentsOf: recentURL) == Data(repeating: 1, count: 7))
}

@Test func unfilteredSummaryDoesNotReadActivityMetadata() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let first = fixture.caches.appending(path: "One/first.cache")
    let second = fixture.caches.appending(path: "Two/second.cache")
    try makeFile(at: first, bytes: 3)
    try makeFile(at: second, bytes: 5)

    let reader = SpotlightMetadataReader { url in
        Issue.record("Unexpected metadata read for \(url.path(percentEncoded: false))")
        throw InjectedMetadataError()
    }

    let result = try runRunner(
        directory: fixture.caches,
        details: false,
        protectRecent: nil,
        metadataReader: reader
    )

    #expect(result.status == 0)
    #expect(result.warning.isEmpty)
    #expect(result.output.contains("Cache candidates: 2\n"))
    #expect(result.output.contains("Total logical size: \(size(8))\n"))
    #expect(result.output.contains("Unreadable paths: 0\n"))
    #expect(!result.output.contains("Protected by activity filter:"))
}

@Test func unreadablePathsAreSortedAndDeduplicatedInDetailedWarnings() throws {
    let first = URL(filePath: "/cache/A.cache")
    let second = URL(filePath: "/cache/Z.cache")
    var output = ""
    var warning = ""
    let runner = ScanRunner(
        directory: URL(filePath: "/cache", directoryHint: .isDirectory),
        details: true,
        protectRecent: nil,
        metadataReader: .system,
        writeOutput: { output += $0 + "\n" },
        writeWarning: { warning += $0 + "\n" },
        scan: { _ in CacheScan(files: [], unreadable: [second, first, second]) }
    )

    let status = try runner.run()

    #expect(status == 1)
    #expect(output == "Cache candidates: 0\n")
    #expect(warning == "Warning: could not inspect \"/cache/A.cache\".\nWarning: could not inspect \"/cache/Z.cache\".\n")
}

private struct Fixture {
    let root: URL
    let caches: URL
}

private func makeFixture() throws -> Fixture {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let caches = root.appending(path: "Caches", directoryHint: .isDirectory)
    try manager.createDirectory(at: caches, withIntermediateDirectories: true)
    return Fixture(root: root, caches: caches)
}

private func makeFile(at file: URL, bytes: Int) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 1, count: bytes).write(to: file)
}

private func setDates(access: Date, modification: Date, on file: URL) throws {
    var values = URLResourceValues()
    values.contentAccessDate = access
    values.contentModificationDate = modification
    var url = file
    try url.setResourceValues(values)
}

private func runRunner(
    directory: URL,
    details: Bool,
    protectRecent: Int?,
    metadataReader: SpotlightMetadataReader
) throws -> RunnerResult {
    var output = ""
    var warning = ""
    let runner = ScanRunner(
        directory: directory,
        details: details,
        protectRecent: protectRecent,
        metadataReader: metadataReader,
        writeOutput: { output += $0 + "\n" },
        writeWarning: { warning += $0 + "\n" }
    )
    let status = try runner.run()
    return RunnerResult(status: status, output: output, warning: warning)
}

private func size(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
