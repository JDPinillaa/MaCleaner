import Foundation
import MaCleanerCore
import Testing

private struct InjectedTrashError: Error, LocalizedError {
    var errorDescription: String? { "Injected trash error" }
}

private struct InjectedMetadataError: Error {}

@Test func trasherMovesValidatedCandidateFilesAndPreservesProtectedSiblingsInFolder() throws {
    try withFixture { root, caches in
        let oldFile = caches.appending(path: "Studio/old.cache")
        let recentFile = caches.appending(path: "Studio/recent.cache")
        try makeFile(at: oldFile, bytes: 12)
        try makeFile(at: recentFile, bytes: 20)

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let oldAccess = now.addingTimeInterval(-60 * 86_400)
        let oldMod = oldAccess.addingTimeInterval(-3_600)
        let recentAccess = now.addingTimeInterval(-86_400)
        let recentMod = recentAccess.addingTimeInterval(-3_600)
        try setDates(access: oldAccess, modification: oldMod, on: oldFile)
        try setDates(access: recentAccess, modification: recentMod, on: recentFile)

        let reader = SpotlightMetadataReader { _ in
            SpotlightMetadata(lastUsedDate: now.addingTimeInterval(-45 * 86_400), indexedModificationDate: oldMod)
        }
        let analysis = try CacheAnalyzer(metadataReader: reader).analyze(
            in: caches,
            includeActivity: true,
            protectRecentDays: 30,
            referenceDate: now
        )
        let studioGroup = try #require(analysis.folderGroups.first { $0.folderName == "Studio" })
        #expect(studioGroup.candidates.count == 1)

        let fakeTrashDir = root.appending(path: "FakeTrash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fakeTrashDir, withIntermediateDirectories: true)

        var trashedInputs: [URL] = []
        let trasher = CacheTrasher(
            metadataReader: reader,
            trashItem: { url in
                trashedInputs.append(url)
                let destination = fakeTrashDir.appending(path: url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }
        )

        let report = try trasher.trash(
            folderGroup: studioGroup,
            in: caches,
            protectRecentDays: 30,
            referenceDate: now
        )

        #expect(report.trashed.count == 1)
        #expect(report.reclaimedBytes == 12)
        #expect(report.skippedProtected.isEmpty)
        #expect(report.failed.isEmpty)
        #expect(trashedInputs.count == 1)
        #expect(!FileManager.default.fileExists(atPath: oldFile.path))
        #expect(FileManager.default.fileExists(atPath: recentFile.path))
        #expect(FileManager.default.fileExists(atPath: fakeTrashDir.appending(path: "old.cache").path))
    }
}

@Test func trasherRejectsOutsidePathsSymlinksDirectoriesAndExcludedHomebrew() throws {
    try withFixture { root, caches in
        let outside = root.appending(path: "Outside/secret.txt")
        let insideReal = caches.appending(path: "App/real.cache")
        let fileSymlink = caches.appending(path: "App/link.cache")
        let dirSymlink = caches.appending(path: "LinkedApp")
        let homebrewFile = caches.appending(path: "Homebrew/downloads/pkg.cache")
        let homebrewRegularAtRoot = caches.appending(path: "HomebrewFile")
        let subDirectory = caches.appending(path: "EmptyDir", directoryHint: .isDirectory)

        try makeFile(at: outside, bytes: 5)
        try makeFile(at: insideReal, bytes: 4)
        try makeFile(at: homebrewFile, bytes: 8)
        try makeFile(at: homebrewRegularAtRoot, bytes: 3)
        try FileManager.default.createDirectory(at: subDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fileSymlink, withDestinationURL: insideReal)
        try FileManager.default.createSymbolicLink(at: dirSymlink, withDestinationURL: caches.appending(path: "App"))

        let viaDirSymlink = dirSymlink.appending(path: "real.cache")

        var trashedPaths: [String] = []
        let trasher = CacheTrasher(trashItem: { url in
            trashedPaths.append(url.lastPathComponent)
            return nil
        })

        let report = try trasher.trash(
            files: [outside, fileSymlink, viaDirSymlink, homebrewFile, subDirectory, homebrewRegularAtRoot, homebrewRegularAtRoot],
            in: caches,
            protectRecentDays: nil
        )

        #expect(trashedPaths == ["HomebrewFile"])
        #expect(report.trashed.count == 1)
        #expect(report.reclaimedBytes == 3)
        #expect(report.skippedProtected.isEmpty)
        #expect(report.failed.map(\.reason) == [
            .outsideCacheDirectory,
            .symbolicLink,
            .symbolicLink,
            .excludedDirectory("Homebrew"),
            .notRegularFile,
        ])
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(FileManager.default.fileExists(atPath: insideReal.path))
        #expect(FileManager.default.fileExists(atPath: homebrewFile.path))
    }
}

@Test func trasherAllowsTopLevelRegularFileNamedHomebrewAndRejectsParentTraversal() throws {
    try withFixture { root, caches in
        let outside = root.appending(path: "escape.txt")
        let regularHomebrew = caches.appending(path: "Homebrew")
        try makeFile(at: outside, bytes: 5)
        try makeFile(at: regularHomebrew, bytes: 6)

        let traversal = URL(fileURLWithPath: caches.path(percentEncoded: false) + "/../escape.txt")
        var trashedNames: [String] = []
        let trasher = CacheTrasher(trashItem: { url in
            trashedNames.append(url.lastPathComponent)
            return nil
        })

        let report = try trasher.trash(
            files: [traversal, regularHomebrew],
            in: caches,
            protectRecentDays: nil
        )

        #expect(trashedNames == ["Homebrew"])
        #expect(report.trashed.count == 1)
        #expect(report.reclaimedBytes == 6)
        #expect(report.failed.map(\.reason) == [.outsideCacheDirectory])
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }
}

@Test func trasherRevalidatesRecencyProtectionAtTrashTimeAndContinuesAfterPartialFailure() throws {
    try withFixture { _, caches in
        let becameRecent = caches.appending(path: "App/became-recent.cache")
        let brokenMetadata = caches.appending(path: "App/broken-meta.cache")
        let failTrash = caches.appending(path: "App/fail-trash.cache")
        let okFile = caches.appending(path: "App/ok.cache")

        try makeFile(at: becameRecent, bytes: 10)
        try makeFile(at: brokenMetadata, bytes: 11)
        try makeFile(at: failTrash, bytes: 12)
        try makeFile(at: okFile, bytes: 13)

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let oldAccess = now.addingTimeInterval(-60 * 86_400)
        let oldMod = oldAccess.addingTimeInterval(-3_600)
        let recentAccess = now.addingTimeInterval(-2 * 86_400)
        let recentMod = recentAccess.addingTimeInterval(-3_600)
        try setDates(access: recentAccess, modification: recentMod, on: becameRecent)
        try setDates(access: oldAccess, modification: oldMod, on: brokenMetadata)
        try setDates(access: oldAccess, modification: oldMod, on: failTrash)
        try setDates(access: oldAccess, modification: oldMod, on: okFile)

        let reader = SpotlightMetadataReader { url in
            switch url.lastPathComponent {
            case "broken-meta.cache":
                throw InjectedMetadataError()
            default:
                return SpotlightMetadata(lastUsedDate: now.addingTimeInterval(-45 * 86_400), indexedModificationDate: oldMod)
            }
        }

        let trasher = CacheTrasher(
            metadataReader: reader,
            trashItem: { url in
                if url.lastPathComponent == "fail-trash.cache" {
                    throw InjectedTrashError()
                }
                return nil
            }
        )

        let report = try trasher.trash(
            files: [becameRecent, brokenMetadata, failTrash, okFile],
            in: caches,
            protectRecentDays: 30,
            referenceDate: now
        )

        #expect(report.trashed.map(\.originalURL.lastPathComponent) == ["ok.cache"])
        #expect(report.reclaimedBytes == 13)
        #expect(report.skippedProtected.map(\.lastPathComponent) == ["became-recent.cache"])
        #expect(report.failed.map(\.url.lastPathComponent) == ["broken-meta.cache", "fail-trash.cache"])
    }
}

@Test func trasherRejectsSymlinkRootAndInvalidProtectionWindow() throws {
    try withFixture { root, caches in
        let linkRoot = root.appending(path: "CachesLink")
        try FileManager.default.createSymbolicLink(at: linkRoot, withDestinationURL: caches)

        #expect(throws: CacheTrashError.self) {
            try CacheTrasher().trash(files: [], in: linkRoot, protectRecentDays: nil)
        }
        #expect(throws: CacheAnalysisError.self) {
            try CacheTrasher().trash(files: [], in: caches, protectRecentDays: 0)
        }
    }
}

private struct TransientTrashFailure: Error {}

@Test func trasherIgnoresStaleURLResourceCacheWhenCandidateReplacedBySymlinkOrDirectory() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let caches = root.appending(path: "Caches", directoryHint: .isDirectory)
    try fm.createDirectory(at: caches, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let symVictim = caches.appending(path: "App/sym-victim.cache")
    let dirVictim = caches.appending(path: "App/dir-victim.cache")
    let precious = caches.appending(path: "App/precious.cache")
    for (url, size) in [(symVictim, 10), (dirVictim, 12), (precious, 20)] {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: size).write(to: url)
    }

    let analysis = try CacheAnalyzer().analyze(in: caches, includeActivity: false, protectRecentDays: nil)
    let group = try #require(analysis.folderGroups.first { $0.folderName == "App" })
    let symCandidate = try #require(group.candidates.first { $0.file.url.lastPathComponent == "sym-victim.cache" })
    let dirCandidate = try #require(group.candidates.first { $0.file.url.lastPathComponent == "dir-victim.cache" })

    // First attempt fails transiently, populating URL resource value caches on candidate URLs.
    let firstReport = try CacheTrasher(trashItem: { _ in throw TransientTrashFailure() })
        .trash(candidates: [symCandidate, dirCandidate], in: caches, protectRecentDays: nil)
    #expect(firstReport.failed.count == 2)

    // Replace both candidates on disk before retry.
    try fm.removeItem(at: symVictim)
    try fm.createSymbolicLink(at: symVictim, withDestinationURL: precious)

    try fm.removeItem(at: dirVictim)
    try fm.createDirectory(at: dirVictim, withIntermediateDirectories: true)
    try Data(repeating: 2, count: 8).write(to: dirVictim.appending(path: "keep.dat"))

    var trashed: [URL] = []
    let retryReport = try CacheTrasher(trashItem: { url in
        trashed.append(url)
        return nil
    }).trash(candidates: [symCandidate, dirCandidate], in: caches, protectRecentDays: nil)

    #expect(trashed.isEmpty)
    #expect(retryReport.trashed.isEmpty)
    #expect(retryReport.failed.map(\.reason) == [.symbolicLink, .notRegularFile])
}

@Test func trasherIgnoresStaleCacheRootURLResourceCacheWhenRootReplacedBySymlink() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let caches = root.appending(path: "Caches", directoryHint: .isDirectory)
    let targetDir = root.appending(path: "TargetDir", directoryHint: .isDirectory)
    try fm.createDirectory(at: caches, withIntermediateDirectories: true)
    try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let nsRoot = NSURL(fileURLWithPath: caches.path(percentEncoded: false))
    let cachedRoot = nsRoot as URL
    _ = try CacheTrasher(trashItem: { _ in nil }).trash(files: [], in: cachedRoot, protectRecentDays: nil)

    try fm.removeItem(at: caches)
    try fm.createSymbolicLink(at: caches, withDestinationURL: targetDir)

    #expect(throws: CacheTrashError.self) {
        try CacheTrasher(trashItem: { _ in nil }).trash(files: [], in: cachedRoot, protectRecentDays: nil)
    }
}

@Test func trasherRejectsSiblingPrefixCollisionAndDeepAncestorSymlinkUnderNonCanonicalRoot() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let realParent = root.appending(path: "RealParent", directoryHint: .isDirectory)
    let linkParent = root.appending(path: "LinkParent")
    let realCaches = realParent.appending(path: "Caches", directoryHint: .isDirectory)
    let siblingCaches2 = realParent.appending(path: "Caches2", directoryHint: .isDirectory)
    try fm.createDirectory(at: realCaches.appending(path: "RealDir/Sub"), withIntermediateDirectories: true)
    try fm.createDirectory(at: siblingCaches2, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: linkParent, withDestinationURL: realParent)
    defer { try? fm.removeItem(at: root) }

    let deepFile = realCaches.appending(path: "RealDir/Sub/deep.cache")
    let siblingFile = siblingCaches2.appending(path: "outside.cache")
    try Data(repeating: 1, count: 5).write(to: deepFile)
    try Data(repeating: 1, count: 5).write(to: siblingFile)

    let symDir = realCaches.appending(path: "SymDir")
    try fm.createSymbolicLink(at: symDir, withDestinationURL: realCaches.appending(path: "RealDir"))

    let nonCanonicalCaches = linkParent.appending(path: "Caches", directoryHint: .isDirectory)
    let viaDeepAncestorSymlink = nonCanonicalCaches.appending(path: "SymDir/Sub/deep.cache")

    var trashed: [URL] = []
    let report = try CacheTrasher(trashItem: { url in
        trashed.append(url)
        return nil
    }).trash(files: [siblingFile, viaDeepAncestorSymlink], in: nonCanonicalCaches, protectRecentDays: nil)

    #expect(trashed.isEmpty)
    #expect(report.trashed.isEmpty)
    #expect(report.failed.map(\.reason) == [.outsideCacheDirectory, .symbolicLink])
}

private func withFixture(_ body: (URL, URL) throws -> Void) throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let caches = root.appending(path: "Caches", directoryHint: .isDirectory)
    try manager.createDirectory(at: caches, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }
    let canonicalRoot = try #require(root.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
    let canonicalCaches = try #require(caches.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
    try body(
        URL(filePath: canonicalRoot, directoryHint: .isDirectory),
        URL(filePath: canonicalCaches, directoryHint: .isDirectory)
    )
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
