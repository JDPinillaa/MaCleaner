import Foundation
import MaCleanerCore
import Testing

@Test func reportsPathsAndByteCountsWithoutChangingFiles() throws {
    try withFixture { fixture in
        let caches = fixture.appending(path: "Caches")
        let nested = caches.appending(path: "ExampleApp")
        let first = nested.appending(path: "a.cache")
        let second = caches.appending(path: "z.cache")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let firstContents = Data([1, 2, 3])
        let secondContents = Data([4])
        try firstContents.write(to: first)
        try secondContents.write(to: second)

        let result = try CacheScanner().scan(in: caches)

        let actualPaths = result.files.map { $0.url.resolvingSymlinksInPath().path }
        let expectedPaths = [first, second].map { $0.resolvingSymlinksInPath().path }
        #expect(actualPaths == expectedPaths)
        #expect(result.files.map(\.byteCount) == [3, 1])
        #expect(result.unreadable.isEmpty)
        #expect(try Data(contentsOf: first) == firstContents)
        #expect(try Data(contentsOf: second) == secondContents)
        #expect(try FileManager.default.contentsOfDirectory(atPath: caches.path).sorted() == ["ExampleApp", "z.cache"])
    }
}

@Test func skipsLinksWithoutScanningTheirTargets() throws {
    try withFixture { fixture in
        let caches = fixture.appending(path: "Caches")
        let outside = fixture.appending(path: "Outside")
        let outsideFile = outside.appending(path: "not-a-cache")
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try Data([1]).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(at: caches.appending(path: "directory-link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: caches.appending(path: "file-link"), withDestinationURL: outsideFile)

        let result = try CacheScanner().scan(in: caches)

        #expect(result.files.isEmpty)
        #expect(result.unreadable.isEmpty)
    }
}

@Test func rejectsASymbolicLinkAsTheRoot() throws {
    try withFixture { fixture in
        let link = fixture.appending(path: "Caches")
        let outside = fixture.appending(path: "Outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        #expect(throws: (any Error).self) { try CacheScanner().scan(in: link) }
    }
}

@Test func reportsAnEmptyCacheDirectory() throws {
    try withFixture { fixture in
        let result = try CacheScanner().scan(in: fixture)
        #expect(result.files.isEmpty)
        #expect(result.unreadable.isEmpty)
    }
}

private func withFixture(_ body: (URL) throws -> Void) throws {
    let manager = FileManager.default
    let temporaryDirectory = ProcessInfo.processInfo.environment["TMPDIR"]
        .map { URL(filePath: $0, directoryHint: .isDirectory) } ?? manager.temporaryDirectory
    let root = temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root) }
    try body(root)
}
