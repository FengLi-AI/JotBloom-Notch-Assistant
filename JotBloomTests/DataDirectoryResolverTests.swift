import Foundation
import XCTest
@testable import JotBloomCore

final class DataDirectoryResolverTests: XCTestCase {
    func testLocalBuildsNeverShareAWorkspace() throws {
        let root = try TestTemporaryDirectory.make()
        defer { TestTemporaryDirectory.remove(root) }
        let paths = try PreviewWorkspace.allCases.map { try $0.prepare(in: root) }
        XCTAssertEqual(Set(paths).count, PreviewWorkspace.allCases.count)
        XCTAssertFalse(paths.contains { $0.lastPathComponent == DataDirectoryResolver.bundleIdentifier })
        // Swapping the debug and evaluation folders must not bypass ownership checks.
        let first = paths[0].appendingPathComponent(".studio-workspace")
        try Data(PreviewWorkspace.development.rawValue.utf8).write(to: first)
        XCTAssertThrowsError(try PreviewWorkspace.evaluation.prepare(in: root))
    }

    func testDebugPathRejectsDatabaseLinksInsideTemporaryDirectory() throws {
        let root = try TestTemporaryDirectory.make()
        defer { TestTemporaryDirectory.remove(root) }
        let file = root.appendingPathComponent("other.sqlite")
        try Data("fixture".utf8).write(to: file)
        let alias = root.appendingPathComponent(DataDirectoryResolver.databaseFileName)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        XCTAssertThrowsError(try DataDirectoryResolver.validatedDebugDirectory(path: root.path))
    }

    func testPreviewReopensOnlyItsOwnDatabase() async throws {
        let support = try TestTemporaryDirectory.make()
        defer { TestTemporaryDirectory.remove(support) }
        let other = support.appendingPathComponent(DataDirectoryResolver.bundleIdentifier)
        let outside = try JotBloomStore(dataDirectoryURL: other)
        _ = try await outside.saveExternalInspiration("other", timestampUTCms: 1000)
        outside.close()
        let original = try Data(contentsOf: outside.databaseURL)
        let url = try PreviewWorkspace.evaluation.prepare(in: support)
        XCTAssertNotEqual(url, other)
        let first = try JotBloomStore(dataDirectoryURL: url)
        XCTAssertTrue(try first.listRecentInspirationsSynchronously().isEmpty)
        _ = try await first.saveExternalInspiration("preview", timestampUTCms: 2000)
        first.close()
        let reopened = try JotBloomStore(dataDirectoryURL: PreviewWorkspace.evaluation.prepare(in: support))
        defer { reopened.close() }
        XCTAssertEqual(try reopened.listRecentInspirationsSynchronously().map(\.body), ["preview"])
        XCTAssertEqual(try Data(contentsOf: outside.databaseURL), original)
    }

    func testPreviewRejectsForeignDirectoryAndRedirects() throws {
        let support = try TestTemporaryDirectory.make()
        defer { TestTemporaryDirectory.remove(support) }
        let root = support.appendingPathComponent(PreviewWorkspace.evaluation.rawValue)
        let fm = FileManager.default
        let foreign = support.appendingPathComponent("other")
        try fm.createDirectory(at: foreign, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: root, withDestinationURL: foreign)
        XCTAssertThrowsError(try PreviewWorkspace.evaluation.prepare(in: support))
        try fm.removeItem(at: root)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        let file = root.appendingPathComponent(DataDirectoryResolver.databaseFileName)
        try Data("foreign".utf8).write(to: file)
        XCTAssertThrowsError(try PreviewWorkspace.evaluation.prepare(in: support))
        try fm.removeItem(at: file)
        _ = try PreviewWorkspace.evaluation.prepare(in: support)
        let outside = foreign.appendingPathComponent("external")
        try Data("untouched".utf8).write(to: outside)
        for name in ["jotbloom.sqlite", "jotbloom.sqlite-wal", "jotbloom.sqlite-shm",
                     "jotbloom.sqlite-journal", "Clipboard", "data-location-v1.json"] {
            let target = root.appendingPathComponent(name)
            try fm.createSymbolicLink(at: target, withDestinationURL: outside)
            XCTAssertThrowsError(try PreviewWorkspace.evaluation.prepare(in: support), name)
            try fm.removeItem(at: target)
        }
        try fm.linkItem(at: outside, to: file)
        XCTAssertThrowsError(try PreviewWorkspace.evaluation.prepare(in: support))
        try fm.removeItem(at: file)
        try Data("{}".utf8).write(to: root.appendingPathComponent("data-location-v1.json"))
        XCTAssertThrowsError(try PreviewWorkspace.evaluation.prepare(in: support))
        XCTAssertEqual(try Data(contentsOf: outside), Data("untouched".utf8))
    }

    func testProductionDirectoryUsesApplicationSupportAndBundleIdentifier() throws {
        let applicationSupport = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        )

        let result = try DataDirectoryResolver.productionDirectory()

        XCTAssertEqual(
            result.path,
            applicationSupport
                .appendingPathComponent(DataDirectoryResolver.bundleIdentifier)
                .standardizedFileURL
                .path
        )
    }

    func testDebugDirectoryAcceptsStrictTemporaryDescendant() throws {
        let candidate = FileManager.default.temporaryDirectory
            .appendingPathComponent("jotbloom-debug-\(UUID().uuidString)")

        let result = try DataDirectoryResolver.validatedDebugDirectory(
            path: candidate.path
        )

        XCTAssertEqual(
            result.path,
            candidate.standardizedFileURL.resolvingSymlinksInPath().path
        )
    }

    func testDebugDirectoryRejectsRelativeAndBroadPaths() {
        for path in ["relative/path", "/", "/private/tmp2/jotbloom"] {
            XCTAssertThrowsError(
                try DataDirectoryResolver.validatedDebugDirectory(path: path),
                "Expected rejection for \(path)"
            )
        }
    }

    func testDebugDirectoryRejectsSymlinkThatEscapesTemporaryRoot() throws {
        let parent = try TestTemporaryDirectory.make(prefix: "jotbloom-symlink")
        defer { TestTemporaryDirectory.remove(parent) }
        let link = parent.appendingPathComponent("escaped", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: FileManager.default.homeDirectoryForCurrentUser
        )

        XCTAssertThrowsError(
            try DataDirectoryResolver.validatedDebugDirectory(path: link.path)
        )
    }

    func testEphemeralDirectoryIsUniqueAndInsideSystemTemporaryDirectory() {
        let first = DataDirectoryResolver.makeEphemeralDirectory(prefix: "jotbloom-smoke")
        let second = DataDirectoryResolver.makeEphemeralDirectory(prefix: "jotbloom-smoke")
        let temporaryRoot = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let prefix = temporaryRoot.path.hasSuffix("/")
            ? temporaryRoot.path
            : temporaryRoot.path + "/"

        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.resolvingSymlinksInPath().path.hasPrefix(prefix))
        XCTAssertTrue(second.resolvingSymlinksInPath().path.hasPrefix(prefix))
    }
}
