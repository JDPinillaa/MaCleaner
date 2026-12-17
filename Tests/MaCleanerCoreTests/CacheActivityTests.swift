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
    var values = URLResourceValues()
    values.contentAccessDate = date
    values.contentModificationDate = date.addingTimeInterval(-3_600)
    var url = file
    try url.setResourceValues(values)
}
