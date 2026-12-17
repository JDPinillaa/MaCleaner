import Darwin
import Foundation
import Testing

@Test func scanSummarizesBytesRanksFoldersAndListsTheirExtensions() throws {
    try withCacheFixture { caches, run in
        let files = [
            ("Studio/first.cache", 8), ("Studio/Sub/second.LOG", 5), ("Browser/a.cache", 7),
            ("Mail/a.cache", 5), ("Photos/a.cache", 4), ("Maps/a", 3),
            ("Misc/a.cache", 2), ("loose.cache", 1),
        ]
        for (path, bytes) in files { try makeFile(in: caches, path: path, bytes: bytes) }

        let result = try run(["scan"])

        #expect(result.status == 0)
        #expect(result.error.isEmpty)
        #expect(result.output.contains("Cache candidates: 8\n"))
        #expect(result.output.contains("Total logical size: \(size(35))\n"))
        #expect(result.output.contains("Unreadable paths: 0\n"))
        let ranked = result.output.split(separator: "\n").filter { $0.hasPrefix("  ") }.map(String.init)
        #expect(ranked == [
            "  \"Studio\": \(size(13)); extensions: .cache, .log",
            "  \"Browser\": \(size(7)); extensions: .cache",
            "  \"Mail\": \(size(5)); extensions: .cache",
            "  \"Photos\": \(size(4)); extensions: .cache",
            "  \"Maps\": \(size(3)); extensions: (no extension)",
        ])
        #expect(!result.output.contains("first.cache"))
        for (path, bytes) in files {
            #expect(try Data(contentsOf: caches.appending(path: path)) == Data(repeating: 1, count: bytes))
        }
    }
}

@Test func summaryListsExtensionsForFilesDirectlyInTheCacheDirectory() throws {
    try withCacheFixture { caches, run in
        try makeFile(in: caches, path: "plain", bytes: 1)
        try makeFile(in: caches, path: "second.CACHE", bytes: 2)

        let result = try run(["scan"])

        #expect(result.status == 0)
        #expect(result.error.isEmpty)
        #expect(result.output.contains("  (files directly in the cache directory): \(size(3)); extensions: (no extension), .cache\n"))
    }
}

@Test func detailsShowsAccessAndOpeningDatesAlongsidePathAndSize() throws {
    try withCacheFixture { caches, run in
        try makeFile(in: caches, path: "one.cache", bytes: 3)
        let file = caches.appending(path: "one.cache")
        let path = try canonicalPath(file)
        let lastAccess = Date(timeIntervalSince1970: 1_700_000_000)
        try setAccessDate(lastAccess, on: file)

        let result = try run(["scan", "--details"])

        #expect(result.status == 0)
        #expect(result.error.isEmpty)
        #expect(result.output == "Cache candidates: 1\n3 B\t\(String(reflecting: path))\tLast access: \(lastAccess.formatted(.iso8601))\tLast opened: unknown\n")
        #expect(try file.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate == lastAccess)
    }
}

@Test func protectionFiltersTheSummaryAndTheDetailedCandidates() throws {
    try withCacheFixture { caches, run in
        try makeFile(in: caches, path: "Older/old.cache", bytes: 3)
        try makeFile(in: caches, path: "Recent/new.cache", bytes: 9)
        let old = caches.appending(path: "Older/old.cache")
        let new = caches.appending(path: "Recent/new.cache")
        try setAccessDate(Date(timeIntervalSinceNow: -60 * 86_400), on: old)
        try setAccessDate(Date(timeIntervalSinceNow: -86_400), on: new)

        let unfiltered = try run(["scan"])
        let summary = try run(["scan", "--protect-recent", "30"])
        let details = try run(["scan", "--protect-recent", "30", "--details"])

        #expect(unfiltered.status == 0)
        #expect(unfiltered.output.contains("Cache candidates: 2\n"))
        #expect(!unfiltered.output.contains("Protected by activity filter:"))
        #expect(summary.status == 0)
        #expect(summary.error.isEmpty)
        #expect(summary.output.contains("Cache candidates: 1\n"))
        #expect(summary.output.contains("Total logical size: \(size(3))\n"))
        #expect(summary.output.contains("  \"Older\": \(size(3)); extensions: .cache\n"))
        #expect(!summary.output.contains("Recent"))
        #expect(summary.output.contains("Protected by activity filter: 1\n"))
        #expect(details.status == 0)
        #expect(details.error.isEmpty)
        #expect(details.output.contains("/Older/old.cache"))
        #expect(!details.output.contains("/Recent/new.cache"))
        #expect(details.output.contains("Protected by activity filter: 1\n"))
        #expect(try Data(contentsOf: new) == Data(repeating: 1, count: 9))
    }
}

@Test func protectionRejectsAZeroLengthWindow() throws {
    try withCacheFixture { _, run in
        let result = try run(["scan", "--protect-recent", "0"])

        #expect(result.status == 64)
        #expect(result.output.isEmpty)
        #expect(result.error.contains("--protect-recent must be at least 1 day."))
    }
}

@Test func excludesOnlyTheTopLevelHomebrewCacheBeforeReporting() throws {
    try withCacheFixture { caches, run in
        let hidden = caches.appending(path: "Homebrew/downloads")
        let protected = hidden.appending(path: "package.cache")
        let retained = ["JetBrains/Homebrew/project.cache", "HomebrewLogs/other.cache"]
        try makeFile(in: caches, path: "Homebrew/downloads/package.cache", bytes: 9)
        try makeFile(in: caches, path: "Homebrew/visible.cache", bytes: 6)
        let visible = caches.appending(path: "Homebrew/visible.cache")
        try setAccessDate(Date(timeIntervalSinceNow: -60 * 86_400), on: visible)
        for path in retained {
            try makeFile(in: caches, path: path, bytes: 3)
            try setAccessDate(Date(timeIntervalSinceNow: -60 * 86_400), on: caches.appending(path: path))
        }
        if geteuid() != 0 {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: hidden.path)
        }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hidden.path) }

        let summary = try run(["scan"])
        let details = try run(["scan", "--details", "--protect-recent", "30"])

        #expect(summary.status == 0)
        #expect(summary.error.isEmpty)
        #expect(summary.output.contains("Cache candidates: 2\n"))
        #expect(summary.output.contains("Total logical size: \(size(6))\n"))
        #expect(summary.output.contains("Unreadable paths: 0\n"))
        #expect(summary.output.contains("  \"JetBrains\": \(size(3)); extensions: .cache\n"))
        #expect(!summary.output.contains("  \"Homebrew\":"))
        #expect(details.status == 0)
        #expect(details.error.isEmpty)
        #expect(details.output.contains("Protected by activity filter: 0\n"))
        for path in retained { #expect(details.output.contains(path)) }
        #expect(!details.output.contains("package.cache"))
        #expect(!details.output.contains("/Homebrew/visible.cache"))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hidden.path)
        #expect(try Data(contentsOf: protected) == Data(repeating: 1, count: 9))
        #expect(try Data(contentsOf: visible) == Data(repeating: 1, count: 6))
    }
}

@Test func aRegularFileNamedHomebrewDoesNotExcludeItOrOtherFolders() throws {
    try withCacheFixture { caches, run in
        let paths = ["Blocked/keep.cache", "Homebrew", "JetBrains/visible.cache"]
        for path in paths { try makeFile(in: caches, path: path, bytes: 1) }

        let result = try run(["scan", "--details"])

        #expect(result.status == 0)
        #expect(result.error.isEmpty)
        #expect(result.output.contains("Cache candidates: 3\n"))
        for path in paths {
            #expect(result.output.contains("/\(path)\"\t"))
        }
    }
}

@Test(.enabled(if: geteuid() != 0)) func bothModesKeepPartialResultsAndTheFailureCode() throws {
    try withCacheFixture { caches, run in
        try makeFile(in: caches, path: "Blocked/hidden.cache", bytes: 9)
        try makeFile(in: caches, path: "visible.cache", bytes: 3)
        let blocked = try canonicalPath(caches.appending(path: "Blocked"))
        let visible = try canonicalPath(caches.appending(path: "visible.cache"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blocked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked) }

        let summary = try run(["scan"])
        let details = try run(["scan", "--details"])

        #expect(summary.status == 1)
        #expect(summary.output.contains("Cache candidates: 1\n"))
        #expect(summary.output.contains("Total logical size: \(size(3))\n"))
        #expect(summary.output.contains("Unreadable paths: 1\n"))
        #expect(summary.error == "Warning: scan incomplete. Use --details to list unreadable paths.\n")
        #expect(!summary.output.contains("visible.cache"))
        #expect(details.status == 1)
        #expect(details.output.hasPrefix("Cache candidates: 1\n3 B\t\(String(reflecting: visible))\tLast access: "))
        #expect(details.error == "Warning: could not inspect \(String(reflecting: blocked)).\n")
        #expect(try Data(contentsOf: caches.appending(path: "visible.cache")) == Data([1, 1, 1]))
        #expect(FileManager.default.fileExists(atPath: blocked))
    }
}

private final class TestBundleMarker: NSObject {}

private struct ProcessResult {
    let status: Int32
    let output: String
    let error: String
}

private func withCacheFixture(_ body: (URL, ([String]) throws -> ProcessResult) throws -> Void) throws {
    let manager = FileManager.default
    let temporaryDirectory = ProcessInfo.processInfo.environment["TMPDIR"]
        .map { URL(filePath: $0, directoryHint: .isDirectory) } ?? manager.temporaryDirectory
    let home = temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let caches = home.appending(path: "Library/Caches", directoryHint: .isDirectory)
    try manager.createDirectory(at: caches, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: home) }

    let executable = Bundle(for: TestBundleMarker.self).bundleURL.deletingLastPathComponent().appending(path: "macleaner")
    try #require(manager.isExecutableFile(atPath: executable.path))
    var environment = [
        "HOME": home.path, "CFFIXED_USER_HOME": home.path, "TMPDIR": home.path,
        "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8",
    ]
    environment["DEVELOPER_DIR"] = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
    let probe = try runProcess(URL(filePath: "/usr/bin/swift"), [
        "-module-cache-path", home.appending(path: "Modules").path, "-e",
        "import Foundation; print(try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false).path)",
    ], environment: environment)
    try #require(probe.status == 0, "\(probe.error)")
    let resolved = URL(filePath: probe.output.trimmingCharacters(in: .newlines), directoryHint: .isDirectory)
    try #require(try canonicalPath(resolved) == canonicalPath(caches))

    try body(caches, { try runProcess(executable, $0, environment: environment) })
}

private func runProcess(_ executable: URL, _ arguments: [String], environment: [String: String]) throws -> ProcessResult {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    // Each call produces only a few lines in its verified fixture.
    process.waitUntilExit()
    return ProcessResult(
        status: process.terminationStatus,
        output: String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
        error: String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    )
}

private func makeFile(in caches: URL, path: String, bytes: Int) throws {
    let file = caches.appending(path: path)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 1, count: bytes).write(to: file)
}

private func canonicalPath(_ url: URL) throws -> String {
    try #require(url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
}

private func setAccessDate(_ date: Date, on file: URL) throws {
    var values = URLResourceValues()
    values.contentAccessDate = date
    values.contentModificationDate = date.addingTimeInterval(-3_600)
    var url = file
    try url.setResourceValues(values)
}

private func size(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
