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

@Test func analyzeAsyncMatchesSynchronousAnalysisAndReportsProgress() async throws {
    try await withAsyncFixture { caches in
        let oldA = caches.appending(path: "Alpha/old.cache")
        let oldB = caches.appending(path: "Beta/Sub/deep.LOG")
        let recentC = caches.appending(path: "Gamma/new.cache")
        let direct = caches.appending(path: "loose.tmp")
        let homebrew = caches.appending(path: "Homebrew/ignored.cache")
        for (file, bytes) in [(oldA, 10), (oldB, 25), (recentC, 15), (direct, 4), (homebrew, 99)] {
            try makeFile(at: file, bytes: bytes)
        }

        let symlink = caches.appending(path: "Alpha/link.cache")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: oldA)

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let oldAccess = now.addingTimeInterval(-60 * 86_400)
        let oldMod = oldAccess.addingTimeInterval(-3_600)
        let oldOpened = now.addingTimeInterval(-45 * 86_400)
        let recentAccess = now.addingTimeInterval(-86_400)
        let recentMod = recentAccess.addingTimeInterval(-3_600)

        for file in [oldA, oldB, direct] {
            try setDates(access: oldAccess, modification: oldMod, on: file)
        }
        try setDates(access: recentAccess, modification: recentMod, on: recentC)

        let syncReader = SpotlightMetadataReader { _ in
            SpotlightMetadata(lastUsedDate: oldOpened, indexedModificationDate: oldMod)
        }
        let syncResult = try CacheAnalyzer(metadataReader: syncReader).analyze(
            in: caches,
            includeActivity: true,
            protectRecentDays: 30,
            referenceDate: now
        )

        final class ProgressBox: @unchecked Sendable {
            private let lock = NSLock()
            var snapshots: [CacheScanProgress] = []
            func append(_ progress: CacheScanProgress) {
                lock.lock()
                snapshots.append(progress)
                lock.unlock()
            }
        }
        let progressBox = ProgressBox()

        let asyncResult = try await CacheAnalyzer().analyzeAsync(
            in: caches,
            includeActivity: true,
            protectRecentDays: 30,
            referenceDate: now,
            maxConcurrency: 4,
            metadataReader: { _ in
                SpotlightMetadata(lastUsedDate: oldOpened, indexedModificationDate: oldMod)
            },
            onProgress: { progress in
                progressBox.append(progress)
            }
        )

        #expect(asyncResult == syncResult)
        #expect(!progressBox.snapshots.isEmpty)
        let finalProgress = try #require(progressBox.snapshots.last)
        #expect(finalProgress.completedFolders == finalProgress.totalFolders)
        #expect(finalProgress.totalFolders == 3)
    }
}

@Test func analysisRemovingTrashedURLsUpdatesTotalsExtensionsAndDropsEmptyFolders() throws {
    try withFixture { caches in
        try makeFile(in: caches, path: "Studio/keep.cache", bytes: 10)
        try makeFile(in: caches, path: "Studio/drop.log", bytes: 30)
        try makeFile(in: caches, path: "Single/only.tmp", bytes: 25)
        try makeFile(in: caches, path: "root.dat", bytes: 5)

        let initial = try CacheAnalyzer().analyze(in: caches, includeActivity: false, protectRecentDays: nil)
        #expect(initial.folderGroups.map(\.folderName) == ["Studio", "Single", nil])
        #expect(initial.totalBytes == 70)

        let dropLog = try #require(initial.candidates.first { $0.relativePath == "Studio/drop.log" }?.file.url)
        let onlyTmp = try #require(initial.candidates.first { $0.relativePath == "Single/only.tmp" }?.file.url)

        let updated = initial.removing(trashedURLs: [dropLog, onlyTmp])

        #expect(updated.candidates.count == 2)
        #expect(updated.totalBytes == 15)
        #expect(updated.folderGroups.map(\.folderName) == ["Studio", nil])
        let studio = try #require(updated.folderGroups.first { $0.folderName == "Studio" })
        #expect(studio.totalBytes == 10)
        #expect(studio.extensions == [".cache"])
        #expect(studio.fileCount == 1)
    }
}

@Test(.enabled(if: geteuid() != 0)) func analyzeAsyncRecordsUnreadableTopLevelDirectoryLikeSyncScan() async throws {
    try await withAsyncFixture { caches in
        let blocked = caches.appending(path: "Blocked", directoryHint: .isDirectory)
        let visible = caches.appending(path: "Visible/ok.cache")
        try makeFile(at: blocked.appending(path: "hidden.cache"), bytes: 9)
        try makeFile(at: visible, bytes: 4)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blocked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path) }

        let syncResult = try CacheAnalyzer().analyze(in: caches, includeActivity: false, protectRecentDays: nil)
        let asyncResult = try await CacheAnalyzer().analyzeAsync(
            in: caches,
            includeActivity: false,
            protectRecentDays: nil,
            maxConcurrency: 2
        )

        #expect(asyncResult == syncResult)
        #expect(asyncResult.unreadable.count == 1)
        #expect(asyncResult.unreadable[0].lastPathComponent == "Blocked")
        #expect(asyncResult.candidates.count == 1)
    }
}

@Test func analyzeAsyncRespectsTaskCancellation() async throws {
    try await withAsyncFixture { caches in
        try makeFile(in: caches, path: "Alpha/a.cache", bytes: 4)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await CacheAnalyzer().analyzeAsync(in: caches, includeActivity: false, protectRecentDays: nil)
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}

@Test(.enabled(if: geteuid() != 0)) func analyzeAsyncMatchesSyncOnUnreadableRootDirectory() async throws {
    try await withAsyncFixture { caches in
        try makeFile(in: caches, path: "a.cache", bytes: 5)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: caches.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: caches.path) }

        let syncResult = try CacheAnalyzer().analyze(in: caches, includeActivity: false, protectRecentDays: nil)
        let asyncResult = try await CacheAnalyzer().analyzeAsync(in: caches, includeActivity: false, protectRecentDays: nil)
        #expect(asyncResult == syncResult)
        #expect(asyncResult.candidates.isEmpty)
        #expect(asyncResult.unreadable.count == 1)
    }
}

@Test func analysisRemovingTrashedURLsMatchesNonCanonicalVarURLAfterDeletion() throws {
    try withFixture { caches in
        try makeFile(in: caches, path: "Medium/m.tmp", bytes: 20)
        try makeFile(in: caches, path: "Keep/k.cache", bytes: 10)

        let initial = try CacheAnalyzer().analyze(in: caches, includeActivity: false, protectRecentDays: nil)
        let medURL = try #require(initial.candidates.first { $0.relativePath == "Medium/m.tmp" }?.file.url)
        try FileManager.default.removeItem(at: medURL)

        let rawCanonical = medURL.path(percentEncoded: false)
        if rawCanonical.hasPrefix("/private/") {
            let nonCanonical = URL(filePath: String(rawCanonical.dropFirst("/private".count)), directoryHint: .notDirectory)
            let updated = initial.removing(trashedURLs: [nonCanonical])
            #expect(updated.folderGroups.map(\.folderName) == ["Keep"])
            #expect(updated.totalBytes == 10)
        }
    }
}

@Test func trasherStillReReadsFreshDiskTimestampsAfterPrefetchedAsyncScan() async throws {
    try await withAsyncFixture { caches in
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let old = now.addingTimeInterval(-60 * 86_400)
        let file = caches.appending(path: "App/item.cache")
        try makeFile(at: file, bytes: 10)
        try setDates(access: old, modification: old, on: file)

        let analysis = try await CacheAnalyzer().analyzeAsync(
            in: caches,
            includeActivity: true,
            protectRecentDays: 30,
            referenceDate: now,
            metadataReader: { _ in SpotlightMetadata(lastUsedDate: nil, indexedModificationDate: nil) }
        )
        #expect(analysis.candidates.count == 1)

        try setDates(access: now.addingTimeInterval(-60), modification: old, on: file)

        let report = try CacheTrasher(
            metadataReader: SpotlightMetadataReader { _ in
                SpotlightMetadata(lastUsedDate: nil, indexedModificationDate: nil)
            },
            trashItem: { $0 }
        ).trash(
            candidates: analysis.candidates,
            in: caches,
            protectRecentDays: 30,
            referenceDate: now
        )

        #expect(report.trashed.isEmpty)
        #expect(report.skippedProtected.count == 1)
    }
}

private func withAsyncFixture(_ body: (URL) async throws -> Void) async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let caches = root.appending(path: "Caches", directoryHint: .isDirectory)
    try manager.createDirectory(at: caches, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }
    let canonical = try #require(caches.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
    try await body(URL(filePath: canonical, directoryHint: .isDirectory))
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
