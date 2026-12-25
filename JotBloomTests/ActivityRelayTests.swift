import XCTest
@testable import JotBloomCore

final class ActivityRelayTests: XCTestCase {
    func testRelayIsBoundToInstallationAndRefusesPayloads() throws {
        let bundle = PreviewWorkspace.lab.rawValue
        for event in ActivityRelay.allCases {
            let url = try XCTUnwrap(URL(string: event.address(bundle: bundle)))
            XCTAssertEqual(ActivityRelay.parse(url, bundle: bundle),event)
            XCTAssertNil(ActivityRelay.parse(url, bundle: DataDirectoryResolver.bundleIdentifier))
            for suffix in ["?open=file:///Applications", "#foo", "/more", "?command=abc"] {
                let modified = try XCTUnwrap(URL(string: url.absoluteString + suffix))
                XCTAssertNil(ActivityRelay.parse(modified, bundle: bundle))
            }
        }
        for input in ["https://activity/claude", bundle + "://user@activity/mail", bundle + "://activity/unknown",
                      bundle + "://activity/../mail", bundle + "://activity/%6dail"] {
            XCTAssertNil(ActivityRelay.parse(try XCTUnwrap(URL(string: input)), bundle: bundle))
        }
    }

    func testExportScannerDoesNotReplayExistingOrIncompleteFiles() {
        let url = URL(fileURLWithPath: "/sample/picture.png")
        let new = URL(fileURLWithPath: "/sample/result.mov")
        var watch = ExportWatch()
        let a = ExportWatch.File(bytes: 120, modified: .distantPast, inode: 1)
        let b = ExportWatch.File(bytes: 0, modified: .distantPast, inode: 2)
        let c = ExportWatch.File(bytes: 501, modified: .distantFuture, inode: 2)
        XCTAssertTrue(watch.scan([url:a]).isEmpty)
        XCTAssertFalse(watch.checking)
        XCTAssertTrue(watch.scan([url:a,new:b]).isEmpty)
        XCTAssertTrue(watch.checking)
        XCTAssertTrue(watch.scan([url:a,new:b]).isEmpty)
        XCTAssertTrue(watch.scan([url:a,new:c]).isEmpty)
        XCTAssertTrue(watch.scan([url:a,new:c]).isEmpty)
        XCTAssertEqual(watch.scan([url:a,new:c]),[new])
        XCTAssertFalse(watch.checking)
        XCTAssertTrue(watch.scan([url:a,new:c]).isEmpty)
        XCTAssertTrue(watch.scan([url:c,new:c]).isEmpty)
        XCTAssertTrue(watch.scan([new:c]).isEmpty)
        XCTAssertFalse(watch.checking)
    }
}
