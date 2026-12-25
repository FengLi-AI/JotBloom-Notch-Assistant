import Foundation
import CryptoKit
import CoreServices
import Darwin

public struct ReleaseSchedule: Sendable {
    public static func delay(since last: Date?, now: Date) -> TimeInterval {
        guard let last, last <= now else { return 0 }
        return max(0, 86_400 - now.timeIntervalSince(last))
    }

    public static func shouldAnnounce(_ version: ReleaseVersion, current: ReleaseVersion, announced: String?) -> Bool {
        guard version > current else { return false }
        guard let announced, let seen = ReleaseVersion(announced) else { return true }
        return version > seen
    }
}

public struct ReleaseInstaller: Sendable, Equatable {
    public enum Issue: Error { case unexpectedResponse, invalidFile, quarantineFailed }
    public let url: URL
    public let bytes: Int
    private let sha256: String

    init?(tag: String, size: Int, digest: String?, address: String?) {
        guard (1...536_870_912).contains(size), let version = ReleaseVersion(tag),
              let digest, digest.hasPrefix("sha256:"), digest.utf8.count == 71,
              digest.dropFirst(7).allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let file = "JotBloom-\(version.description)-universal.dmg"
        let expected = ReleaseChecker.releasesURL.appendingPathComponent("download")
            .appendingPathComponent(tag).appendingPathComponent(file)
        guard expected.absoluteString == address else { return nil }
        url = expected
        sha256 = digest.dropFirst(7).lowercased()
        bytes = size
    }

    func permits(_ address: URL?) -> Bool {
        guard let address, address.scheme == "https", address.port == nil, address.user == nil,
              address.password == nil, address.fragment == nil else { return false }
        if address == url { return true }
        return ["release-assets.githubusercontent.com","objects.githubusercontent.com"].contains(address.host)
            && address.path.hasPrefix("/github-production-release-asset/")
    }

    public func verify(_ file: URL) throws {
        var st = stat()
        guard file.isFileURL, lstat(file.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_size == bytes, st.st_nlink == 1, st.st_uid == getuid() else { throw Issue.invalidFile }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == sha256 else { throw Issue.invalidFile }
    }

    func markDownloaded(_ file: URL) throws {
        let origin = ReleaseChecker.releasesURL
        var location = file
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
            kLSQuarantineDataURLKey as String: url,
            kLSQuarantineOriginURLKey as String: origin
        ]
        try location.setResourceValues(values)
        let saved = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.quarantinePropertiesKey])
        guard saved.quarantineProperties != nil else { throw Issue.quarantineFailed }
    }

    /// The CDN may ignore Range and send a fresh 200. In that case overwrite
    /// from zero. Never append bytes from a different position or total size.
    func startOffset(for response: HTTPURLResponse, requested: Int) throws -> Int {
        guard permits(response.url), (0..<bytes).contains(requested),
              (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
        else { throw Issue.unexpectedResponse }
        let start: Int
        switch response.statusCode {
        case 200 where response.value(forHTTPHeaderField: "Content-Range") == nil:
            start = 0
        case 206 where requested > 0 && response.value(forHTTPHeaderField: "Content-Range") == "bytes \(requested)-\(bytes - 1)/\(bytes)":
            start = requested
        default:
            throw Issue.unexpectedResponse
        }
        guard response.expectedContentLength < 0 || response.expectedContentLength == bytes - start
        else { throw Issue.unexpectedResponse }
        return start
    }

    /// Caller must be responding to a user-initiated download. The unique
    /// temporary folder avoids replacing existing files. No installer executes.
    public func fetch(progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await fetch(configuration: .ephemeral, progress: progress)
    }

    func fetch(configuration config: URLSessionConfiguration, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 75
        config.timeoutIntervalForResource = 5_400
        let fm = FileManager.default
        let destination = fm.temporaryDirectory.appendingPathComponent("JotBloom-Update-" + UUID().uuidString, isDirectory: true)
        let file = destination.appendingPathComponent(url.lastPathComponent)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            for attempt in 0...3 {
                try Task.checkCancellation()
                do {
                    try await download(to: file, configuration: config, progress: progress)
                    break
                } catch let error as URLError where attempt < 3 &&
                    [.timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet].contains(error.code) {
                    // Resume only this foreground download. Asking GitHub again
                    // gives us a fresh signed redirect after a long disconnect.
                    try await Task.sleep(for: .seconds(1 << attempt))
                }
            }
            try Task.checkCancellation()
            try verify(file)
            try markDownloaded(file)
            try Task.checkCancellation()
            return file
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    private func download(to file: URL, configuration: URLSessionConfiguration,
                          progress: @escaping @Sendable (Double) -> Void) async throws {
        let transfer = try Transfer(asset: self, file: file, progress: progress)
        guard transfer.offset < bytes else { return }
        let session = URLSession(configuration: configuration, delegate: transfer, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: transfer.request(url))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                transfer.start(task, continuation: continuation)
            }
        } onCancel: { task.cancel() }
    }

    /// One transfer per serial session delegate queue. Reject oversized
    /// responses before writing them, including unknown-length responses.
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let asset: ReleaseInstaller
        let report: @Sendable (Double) -> Void
        let output: FileHandle
        let offset: Int
        private var continuation: CheckedContinuation<Void, Error>?
        private var received = 0
        private var failure: Error?
        private var progress = -1
        private let lock = NSLock()
        private var finished: Result<Void, Error>?

        init(asset: ReleaseInstaller, file: URL, progress: @escaping @Sendable (Double) -> Void) throws {
            self.asset = asset
            output = try FileHandle(forWritingTo: file)
            offset = Int(try output.seekToEnd())
            report = progress
        }

        func request(_ url: URL) -> URLRequest {
            var req = URLRequest(url: url, timeoutInterval: 75)
            req.setValue("JotBloom-Mac", forHTTPHeaderField: "User-Agent")
            req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if offset > 0 { req.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
            return req
        }

        func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<Void, Error>) {
            lock.lock()
            if let finished {
                lock.unlock()
                continuation.resume(with: finished)
                return
            }
            self.continuation = continuation
            lock.unlock()
            task.resume()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, asset.permits(url) else { completionHandler(nil); return }
            completionHandler(self.request(url))
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            do {
                guard let http = response as? HTTPURLResponse else { throw Issue.unexpectedResponse }
                received = try asset.startOffset(for: http, requested: offset)
                if received != offset {
                    try output.truncate(atOffset: 0)
                    try output.seek(toOffset: 0)
                }
            } catch {
                failure = error
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard failure == nil else { return }
            do {
                guard data.count <= asset.bytes - received else { throw Issue.invalidFile }
                try output.write(contentsOf: data)
                received += data.count
                let step = 100 * received / asset.bytes
                if step != progress {
                    report(Double(received) / Double(asset.bytes))
                    progress = step
                }
            } catch {
                failure = error
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let result: Result<Void, Error> = Result {
                try output.close()
                if let reason = failure ?? error { throw reason }
                guard received == asset.bytes else { throw URLError(.networkConnectionLost) }
            }
            lock.lock()
            finished = result
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(with: result)
        }
    }
}
