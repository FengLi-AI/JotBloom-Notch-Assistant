import Foundation
import Darwin

/// Only movies staged by the camera can become history entries. A pending
/// movie is never opened by the player or treated as a successful recording.
public struct MirrorLibrary: Sendable {
    public struct Clip: Equatable, Identifiable, Sendable {
        public let url: URL
        public let date: Date
        public let bytes: Int64
        public var id: URL { url }
    }

    public let directory: URL
    public init(parent: URL) {
        directory = parent.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent("Mirror", isDirectory: true)
    }

    private func prepare() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid() else { throw CocoaError(.fileReadNoPermission) }
    }

    public func stagingFile() throws -> URL {
        try prepare()
        return directory.appendingPathComponent(".capture-\(UUID().uuidString).mov")
    }

    @discardableResult
    public func commit(_ file: URL) throws -> Clip {
        try prepare()
        guard file.deletingLastPathComponent().standardizedFileURL.path == directory.path,
              file.lastPathComponent.hasPrefix(".capture-"), file.pathExtension == "mov",
              let id = UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.dropFirst(9))),
              attributes(file) != nil else { throw CocoaError(.fileReadCorruptFile) }
        let destination = directory.appendingPathComponent(id.uuidString + ".mov")
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try manager.moveItem(at: file, to: destination)
        guard let clip = attributes(destination) else { throw CocoaError(.fileReadCorruptFile) }
        return clip
    }

    private func attributes(_ url: URL) -> Clip? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), info.st_size > 0 else { return nil }
        let timestamp = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) * 1e-9
        return Clip(url: url, date: Date(timeIntervalSince1970: timestamp), bytes: info.st_size)
    }

    public func history() throws -> [Clip] {
        try prepare()
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                            options: .skipsHiddenFiles).compactMap { url -> Clip? in
            guard url.pathExtension == "mov", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil
            else { return nil }
            // FileManager may re-root /var at /private/var when enumerating.
            return attributes(directory.appendingPathComponent(url.lastPathComponent))
        }.sorted { $0.date > $1.date }
    }

    public func validate(_ clip: Clip) throws {
        try prepare()
        guard clip.url.deletingLastPathComponent().standardizedFileURL.path == directory.path,
              clip.url.pathExtension == "mov",
              UUID(uuidString: clip.url.deletingPathExtension().lastPathComponent) != nil,
              attributes(clip.url) == clip else { throw CocoaError(.fileReadNoSuchFile) }
    }
}
