import Foundation
import MaCleanerCore
import Testing

@Test func protectionTreatsRecentOrEntirelyUnknownActivityConservatively() {
    let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
    let older = cutoff.addingTimeInterval(-1)

    #expect(CacheActivity(lastAccessedAt: cutoff, lastOpenedAt: older).isProtected(since: cutoff))
    #expect(CacheActivity(lastAccessedAt: older, lastOpenedAt: cutoff).isProtected(since: cutoff))
    #expect(CacheActivity(lastAccessedAt: nil, lastOpenedAt: nil).isProtected(since: cutoff))
    #expect(!CacheActivity(lastAccessedAt: older, lastOpenedAt: older).isProtected(since: cutoff))
    #expect(!CacheActivity(lastAccessedAt: older, lastOpenedAt: nil).isProtected(since: cutoff))
    #expect(!CacheActivity(lastAccessedAt: nil, lastOpenedAt: older).isProtected(since: cutoff))
}

@Test func readCandidateReadsOldActivityAndShortCircuitsRecentAccess() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
    let oldDate = cutoff.addingTimeInterval(-86_400)
    let recentDate = cutoff.addingTimeInterval(86_400)
    let oldFile = directory.appending(path: "old.cache")
    let recentFile = directory.appending(path: "recent.cache")
    try Data([1]).write(to: oldFile)
    try Data([1]).write(to: recentFile)
    try setAccessDate(oldDate, on: oldFile)
    try setAccessDate(recentDate, on: recentFile)

    let oldCandidate = try CacheActivity.readCandidate(at: oldFile, protectingSince: cutoff)
    let recentCandidate = try CacheActivity.readCandidate(at: recentFile, protectingSince: cutoff)

    #expect(oldCandidate?.lastAccessedAt == oldDate)
    #expect(recentCandidate == nil)
}

@Test func readCandidateThrowsWhenActivityCannotBeRead() {
    let missingFile = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString)
        .appending(path: "missing.cache")

    #expect(throws: (any Error).self) {
        try CacheActivity.readCandidate(at: missingFile, protectingSince: nil)
    }
    #expect(throws: (any Error).self) {
        try CacheActivity.readCandidate(at: missingFile, protectingSince: Date())
    }
}

private func setAccessDate(_ date: Date, on file: URL) throws {
    try setDates(access: date, modification: date.addingTimeInterval(-3_600), on: file)
}

private func setDates(access: Date, modification: Date, on file: URL) throws {
    var values = URLResourceValues()
    values.contentAccessDate = access
    values.contentModificationDate = modification
    var url = file
    try url.setResourceValues(values)
}

private struct InjectedActivityError: Error {}

@Test func readCandidateUsesInjectedSpotlightDatesAndProtectsByInjectedOpeningDate() throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "known.cache")
    try Data([1]).write(to: file)

    let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
    let oldAccess = cutoff.addingTimeInterval(-10 * 86_400)
    let currentModification = cutoff.addingTimeInterval(-5 * 86_400)
    let opened = cutoff.addingTimeInterval(-2 * 86_400)
    try setDates(access: oldAccess, modification: currentModification, on: file)

    let reader = SpotlightMetadataReader { url in
        #expect(url == file)
        return SpotlightMetadata(lastUsedDate: opened, indexedModificationDate: currentModification)
    }
    let activity = try #require(try CacheActivity.readCandidate(at: file, protectingSince: nil, metadataReader: reader))
    #expect(activity.lastAccessedAt == oldAccess)
    #expect(activity.lastOpenedAt == opened)

    let recentOpened = cutoff.addingTimeInterval(86_400)
    let protectingReader = SpotlightMetadataReader { _ in
        SpotlightMetadata(lastUsedDate: recentOpened, indexedModificationDate: currentModification)
    }
    #expect(try CacheActivity.readCandidate(at: file, protectingSince: cutoff, metadataReader: protectingReader) == nil)
}

@Test func readCandidateRejectsOpeningDateMatchingCurrentModificationWhenSpotlightIndexIsStale() throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "stale.cache")
    try Data([1]).write(to: file)

    let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
    let oldAccess = cutoff.addingTimeInterval(-10 * 86_400)
    let currentModification = cutoff.addingTimeInterval(-5 * 86_400)
    try setDates(access: oldAccess, modification: currentModification, on: file)

    let reader = SpotlightMetadataReader { _ in
        SpotlightMetadata(
            lastUsedDate: currentModification,
            indexedModificationDate: currentModification.addingTimeInterval(-86_400)
        )
    }
    let activity = try #require(try CacheActivity.readCandidate(at: file, protectingSince: nil, metadataReader: reader))
    #expect(activity.lastAccessedAt == oldAccess)
    #expect(activity.lastOpenedAt == nil)
}

@Test func readCandidateTreatsLastUsedMatchingIndexedModificationAsAmbiguous() throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "ambiguous.cache")
    try Data([1]).write(to: file)

    let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
    let oldAccess = cutoff.addingTimeInterval(-10 * 86_400)
    let indexedModification = cutoff.addingTimeInterval(-5 * 86_400)
    let currentModification = cutoff.addingTimeInterval(-86_400)
    try setDates(access: oldAccess, modification: currentModification, on: file)

    let reader = SpotlightMetadataReader { _ in
        SpotlightMetadata(lastUsedDate: indexedModification, indexedModificationDate: indexedModification)
    }
    let activity = try #require(try CacheActivity.readCandidate(at: file, protectingSince: nil, metadataReader: reader))
    #expect(activity.lastAccessedAt == oldAccess)
    #expect(activity.lastOpenedAt == nil)
}

@Test func readCandidatePropagatesInjectedSpotlightReadFailure() throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "error.cache")
    try Data([1]).write(to: file)

    let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
    try setDates(
        access: cutoff.addingTimeInterval(-10 * 86_400),
        modification: cutoff.addingTimeInterval(-5 * 86_400),
        on: file
    )
    let reader = SpotlightMetadataReader { _ in throw InjectedActivityError() }

    #expect(throws: InjectedActivityError.self) {
        try CacheActivity.readCandidate(at: file, protectingSince: nil, metadataReader: reader)
    }
    #expect(throws: InjectedActivityError.self) {
        try CacheActivity.readCandidate(at: file, protectingSince: cutoff, metadataReader: reader)
    }
}

@Test func readCandidateShortCircuitsRecentAccessWithoutCallingInjectedReader() throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "recent.cache")
    try Data([1]).write(to: file)

    let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
    let recentAccess = cutoff.addingTimeInterval(86_400)
    try setDates(access: recentAccess, modification: cutoff.addingTimeInterval(-86_400), on: file)
    let reader = SpotlightMetadataReader { _ in throw InjectedActivityError() }

    #expect(try CacheActivity.readCandidate(at: file, protectingSince: cutoff, metadataReader: reader) == nil)
}

private func makeTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}
