import XCTest
@testable import JotBloomCore

/// A real URLSession and file writer driven by a deterministic disconnect.
private final class InterruptedTransfer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let offset = request.value(forHTTPHeaderField: "Range")
        guard offset == nil || offset == "bytes=1-" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let headers = offset == nil ? ["Content-Length":"3"] :
            ["Content-Length":"2", "Content-Range":"bytes 1-2/3"]
        let response = HTTPURLResponse(url: request.url!, statusCode: offset == nil ? 200 : 206,
                                       httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((offset == nil ? "a" : "bc").utf8))
        // Finish the first HTTP response after only 1 of the declared 3
        // bytes. Failing URLProtocol synchronously discards queued data.
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ReleaseInstallerTests: XCTestCase {
    let address = "https://github.com/FengLi-AI/JotBloom-Notch-Assistant/releases/download/v1.2.0/JotBloom-1.2.0-universal.dmg"
    // SHA-256 of the 3 ASCII bytes "abc".
    let digest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    func testInstallerOnlyForValidReleaseAndCanonicalOrigin() throws {
        func release(_ url: String, _ hash: String) throws -> AvailableRelease {
            let data = try JSONSerialization.data(withJSONObject: [
                ["tag_name":"v1.2.0", "draft":false, "prerelease":false, "body":"## 版本\n\n这次的改进\n\nhttps://example.org",
                 "assets": [["name":"JotBloom-1.2.0-universal.dmg", "size":3, "state":"uploaded",
                             "digest":hash, "browser_download_url":url]]] as [String: Any]
            ])
            return try XCTUnwrap(ReleaseChecker.latest(in: data, statusCode: 200))
        }
        let metadata = try release(address, digest)
        let asset = try XCTUnwrap(metadata.installer)
        XCTAssertEqual(metadata.summary, "这次的改进")
        XCTAssertTrue(asset.permits(URL(string:address)))
        XCTAssertTrue(asset.permits(URL(string:"https://release-assets.githubusercontent.com/github-production-release-asset/1/2?sig=code")))
        for url in ["https://other.com/malware.dmg", address + "?x", address + ".zip",
                    "http://release-assets.githubusercontent.com/github-production-release-asset/1",
                    "https://release-assets.githubusercontent.com@other.com/github-production-release-asset/2",
                    "https://objects.githubusercontent.com/elsewhere", address.replacingOccurrences(of:"1.2.0", with:"1.9.0")] {
            XCTAssertFalse(asset.permits(URL(string:url)))
            XCTAssertNil(try release(url, digest).installer)
        }
        XCTAssertNil(try release(address, digest + "A").installer)
        XCTAssertNil(try release(address, "md5:abc").installer)
        XCTAssertNil(ReleaseInstaller(tag: "v1.2.0", size: Int.max, digest: digest, address: address))
    }

    func testDownloadedContentMustMatchEvenWhenLengthIdentical() throws {
        let asset = try XCTUnwrap(ReleaseInstaller(tag:"v1.2.0",size:3,digest:digest,address:address))
        let dir = try TestTemporaryDirectory.make()
        defer { TestTemporaryDirectory.remove(dir) }
        let file = dir.appendingPathComponent("test.dmg")
        try Data("abc".utf8).write(to:file)
        try asset.verify(file)
        let alias = dir.appendingPathComponent("other.dmg")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        XCTAssertThrowsError(try asset.verify(alias))
        try Data("abc123".utf8).write(to:file)
        XCTAssertThrowsError(try asset.verify(file))
        try Data("abd".utf8).write(to:file)
        XCTAssertThrowsError(try asset.verify(file))
    }

    func testResumeRequiresExactRangeAndFullResponseRestartsAtZero() throws {
        let asset = try XCTUnwrap(ReleaseInstaller(tag: "v1.2.0", size: 3, digest: digest, address: address))
        func http(_ code: Int, _ size: Int, _ range: String? = nil, encoding: String = "identity") -> HTTPURLResponse {
            var fields = ["Content-Length": String(size), "Content-Encoding": encoding]
            fields["Content-Range"] = range
            return HTTPURLResponse(url: asset.url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: fields)!
        }
        XCTAssertEqual(try asset.startOffset(for: http(206, 2, "bytes 1-2/3"), requested: 1), 1)
        XCTAssertEqual(try asset.startOffset(for: http(200, 3), requested: 1), 0)
        for response in [http(206, 1, "bytes 1-2/3"), http(206, 2, "bytes 0-1/3"),
                         http(206, 2, "bytes 1-2/4"), http(206, 2), http(200, 2), http(404, 3),
                         http(200, 3, "bytes 0-2/3"), http(200, 3, encoding: "gzip")] {
            XCTAssertThrowsError(try asset.startOffset(for: response, requested: 1))
        }
    }

    func testDisconnectResumesAtLastWrittenByteAndVerifiesCompleteFile() async throws {
        let asset = try XCTUnwrap(ReleaseInstaller(tag: "v1.2.0", size: 3, digest: digest, address: address))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InterruptedTransfer.self]
        let file = try await asset.fetch(configuration: config) { _ in }
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertEqual(try Data(contentsOf: file), Data("abc".utf8))
        XCTAssertNotNil(try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
    }

    func testStaysQuietForADayAcrossWakeAndRelaunch() throws {
        let time = Date()
        XCTAssertEqual(ReleaseSchedule.delay(since: nil, now: time),0)
        XCTAssertEqual(ReleaseSchedule.delay(since: time, now: time),86_400)
        XCTAssertEqual(ReleaseSchedule.delay(since: time, now: time.addingTimeInterval(86_399)),1)
        XCTAssertEqual(ReleaseSchedule.delay(since: time, now: time.addingTimeInterval(90_000)),0)
        XCTAssertEqual(ReleaseSchedule.delay(since: time, now: time.addingTimeInterval(-60)),0)
        let old = try XCTUnwrap(ReleaseVersion("1.2.0"))
        let next = try XCTUnwrap(ReleaseVersion("1.2.1"))
        XCTAssertTrue(ReleaseSchedule.shouldAnnounce(next, current: old, announced:nil))
        XCTAssertFalse(ReleaseSchedule.shouldAnnounce(next, current: old, announced:"1.2.1"))
        XCTAssertFalse(ReleaseSchedule.shouldAnnounce(old, current: next, announced:nil))
        XCTAssertFalse(ReleaseSchedule.shouldAnnounce(next, current: next, announced:nil))
    }
}
