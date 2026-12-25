import XCTest
@testable import JotBloomCore

final class MirrorLibraryTests: XCTestCase {
    func testCaptureCommitsOnlyFinalizedLocalMoviesAndDetectsReplacements() throws {
        let parent = try TestTemporaryDirectory.make()
        defer { TestTemporaryDirectory.remove(parent) }
        let library = MirrorLibrary(parent: parent)
        let pending = try library.stagingFile()
        try Data().write(to: pending)
        XCTAssertThrowsError(try library.commit(pending))
        try Data([1,2,3,4]).write(to: pending)
        XCTAssertEqual(try library.history(), [])
        let clip = try library.commit(pending)
        XCTAssertNoThrow(try library.validate(clip))
        XCTAssertEqual(try library.history(), [clip])
        let attributes = try FileManager.default.attributesOfItem(atPath: clip.url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try Data([5,6]).write(to: clip.url)
        XCTAssertThrowsError(try library.validate(clip))
    }

    func testRefusesForeignFolderAndLinkedRecordings() throws {
        let parent = try TestTemporaryDirectory.make()
        defer { TestTemporaryDirectory.remove(parent) }
        let a = MirrorLibrary(parent: parent)
        let b = MirrorLibrary(parent: parent.appendingPathComponent("different"))
        let pending = try a.stagingFile()
        try Data([1]).write(to: pending)
        XCTAssertThrowsError(try b.commit(pending))
        let linked = try b.stagingFile()
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: pending)
        XCTAssertThrowsError(try b.commit(linked))
        let clip = try a.commit(pending)
        XCTAssertThrowsError(try b.validate(clip))
        XCTAssertEqual(try b.history(), [])
        let c = MirrorLibrary(parent: parent.appendingPathComponent("different"))
        try FileManager.default.removeItem(at: c.directory)
        try FileManager.default.createSymbolicLink(at: c.directory, withDestinationURL: a.directory)
        XCTAssertThrowsError(try c.history())
    }

    func testCameraIsDeliberatelyOpenedOnly() {
        XCTAssertFalse(PanelDestination.matching("").contains { $0.target == .mirror })
        for term in ["镜子","化妆镜","镜头","录像","mirror","摄像头"] {
            XCTAssertTrue(PanelDestination.matching(term).contains { $0.target == .mirror })
        }
        XCTAssertNil(PanelSlot(rawValue: "mirror"))
    }
}
