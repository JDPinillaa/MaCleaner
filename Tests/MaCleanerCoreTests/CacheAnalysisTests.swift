import Foundation
import MaCleanerCore
import Testing

private struct InjectedError: Error {}

@Test func analyzerGroupsFoldersListsExtensionsExcludesHomebrewAndRanksDeterministically() throws {
    try withFixture { caches in
        let files = [
            ("Homebrew/ignored.cache", 99),
            ("Studio/first.cache", 8),
            ("Studio/Sub/second.LOG", 5),
            ("Alpha/a.cache", 5),
            ("Beta/b", 5),
            ("loose.CACHE", 2),
            ("plain", 1),
        ]
        for (path, bytes) in files {
            try makeFile(in: caches, path: path, bytes: bytes)
        }

        let reader = SpotlightMetadataReader { url in
            Issue.record("Unexpected metadata read for \(url.path(percentEncoded: false))")
            throw InjectedError()
        }

        let analysis = try CacheAnalyzer(metadataReader: reader).analyze(
            in: caches,
            includeActivity: false,
            protectRecentDays: nil
        )

        #expect(analysis.candidates.count == 6)
        #expect(analysis.totalBytes == 26)
        #expect(analysis.protectedCount == 0)
        #expect(analysis.unreadable.isEmpty)
        #expect(analysis.folderGroups.map(\.folderName) == ["Studio", "Alpha", "Beta", nil])

        let studio = try #require(analysis.folderGroups.first { $0.folderName == "Studio" })
        #expect(studio.totalBytes == 13)
        #expect(studio.fileCount == 2)
        #expect(studio.extensions == [".cache", ".log"])
        #expect(studio.candidates.allSatisfy { $0.activity == nil })

        let direct = try #require(analysis.folderGroups.first { $0.folderName == nil })
        #expect(direct.id == .directRoot)
        #expect(direct.totalBytes == 3)
        #expect(direct.extensions == ["(no extension)", ".cache"])
        #expect(direct.candidates.map(\.relativePath) == ["loose.CACHE", "plain"])
    }
}

@Test func analyzerFiltersProtectedFilesReportsUnreadableActivityAndDeduplicatesUnreadable() throws {
    try withFixture { caches in
        let old = caches.appending(path: "Older/old.cache")
        let broken = caches.appending(path: "Broken/broken.cache")
        let recent = caches.appending(path: "Recent/new.cache")
        try makeFile(at: old, bytes: 4)
        try makeFile(at: broken, bytes: 9)
        try makeFile(at: recent, bytes: 7)

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let oldAccess = now.addingTimeInterval(-60 * 86_400)
        let oldModification = oldAccess.addingTimeInterval(-3_600)
        let oldOpened = now.addingTimeInterval(-45 * 86_400)
        let brokenAccess = now.addingTimeInterval(-50 * 86_400)
        let brokenModification = brokenAccess.addingTimeInterval(-3_600)
        let recentAccess = now.addingTimeInterval(-86_400)
        let recentModification = recentAccess.addingTimeInterval(-3_600)
        try setDates(access: oldAccess, modification: oldModification, on: old)
        try setDates(access: brokenAccess, modification: brokenModification, on: broken)
        try setDates(access: recentAccess, modification: recentModification, on: recent)

        let duplicateUnreadable = caches.appending(path: "AAA/unreadable.cache")
        let reader = SpotlightMetadataReader { url in
            switch url.lastPathComponent {
            case "old.cache":
                return SpotlightMetadata(lastUsedDate: oldOpened, indexedModificationDate: oldModification)
            case "broken.cache":
                throw InjectedError()
            default:
                Issue.record("Unexpected metadata read for \(url.path(percentEncoded: false))")
                return SpotlightMetadata(lastUsedDate: nil, indexedModificationDate: nil)
            }
        }

        let analyzer = CacheAnalyzer(
            metadataReader: reader,
            scan: { directory, excluded in
                let scanned = try CacheScanner().scan(in: directory, excludingTopLevelDirectories: excluded)
                return CacheScan(
                    files: scanned.files,
                    unreadable: scanned.unreadable + [duplicateUnreadable, duplicateUnreadable]
                )
            }
        )

        let analysis = try analyzer.analyze(
            in: caches,
            includeActivity: true,
            protectRecentDays: 30,
            referenceDate: now
        )

        #expect(analysis.candidates.count == 1)
        #expect(analysis.candidates[0].relativePath == "Older/old.cache")
        #expect(analysis.candidates[0].activity?.lastAccessedAt == oldAccess)
        #expect(analysis.candidates[0].activity?.lastOpenedAt == oldOpened)
        #expect(analysis.totalBytes == 4)
        #expect(analysis.protectedCount == 1)
        #expect(analysis.folderGroups.map(\.folderName) == ["Older"])
        #expect(analysis.unreadable.count == 2)
        #expect(analysis.unreadable.map(\.lastPathComponent) == ["unreadable.cache", "broken.cache"])
    }
}

@Test func analyzerRejectsNonPositiveProtectRecentDays() throws {
    try withFixture { caches in
        #expect(throws: CacheAnalysisError.self) {
            try CacheAnalyzer().analyze(in: caches, includeActivity: false, protectRecentDays: 0)
        }
    }
}

private func withFixture(_ body: (URL) throws -> Void) throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let caches = root.appending(path: "Caches", directoryHint: .isDirectory)
    try manager.createDirectory(at: caches, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }
    let canonical = try #require(caches.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
    try body(URL(filePath: canonical, directoryHint: .isDirectory))
}

private func makeFile(in caches: URL, path: String, bytes: Int) throws {
    try makeFile(at: caches.appending(path: path), bytes: bytes)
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
