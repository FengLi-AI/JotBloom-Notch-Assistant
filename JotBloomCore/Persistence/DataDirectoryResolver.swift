import Darwin
import Foundation

/// Preview installations own one fixed workspace. They never read a release
/// location record, follow a migration, or accept an existing unmarked store.
public enum PreviewWorkspace: String, CaseIterable {
    case evaluation = "com.jotbloom.mengsheng.studio2"
    case polish = "com.jotbloom.mengsheng.studio2.polish"
    case lab = "com.jotbloom.mengsheng.studio2.lab"
    case development = "com.jotbloom.mengsheng.studio2.debug"
    case assistant = "com.jotbloom.mengsheng.studio2.assistant"

    public func directory() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        return try prepare(in: support)
    }

    func prepare(in support: URL) throws -> URL {
        let identifier = rawValue
        let fm = FileManager.default
        let root = support.appendingPathComponent(identifier, isDirectory: true)
        let marker = root.appendingPathComponent(".studio-workspace")
        let stamp = Data((identifier + "\n").utf8)
        if try !Self.check(root, directory: true) {
            try fm.createDirectory(at: root, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        }
        if try Self.check(marker, directory: false) {
            guard try Data(contentsOf: marker) == stamp else { throw SettingsError.unavailableDirectory }
        } else {
            guard try fm.contentsOfDirectory(atPath: root.path).isEmpty else {
                throw SettingsError.unavailableDirectory
            }
            try stamp.write(to: marker, options: .withoutOverwriting)
        }
        try Self.validateFiles(in: root)
        return root
    }

    private static func check(_ url: URL, directory: Bool) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            guard errno == ENOENT else { throw SettingsError.unavailableDirectory }
            return false
        }
        guard directory ? (info.st_mode & S_IFMT == S_IFDIR)
                : (info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1)
        else { throw SettingsError.unavailableDirectory }
        return true
    }

    static func validateFiles(in root: URL) throws {
        for name in ["data-location-v1.json", "data-migration-v1.json"] {
            if try check(root.appendingPathComponent(name), directory: false) {
                throw SettingsError.unavailableDirectory
            }
        }
        for suffix in ["", "-wal", "-shm", "-journal"] {
            _ = try check(root.appendingPathComponent(DataDirectoryResolver.databaseFileName + suffix), directory: false)
        }
        _ = try check(root.appendingPathComponent(DataDirectoryResolver.clipboardDirectoryName), directory: true)
    }
}

public enum DataDirectoryResolver {
    public static let bundleIdentifier = "com.jotbloom.mengsheng"
    public static let databaseFileName = "jotbloom.sqlite"
    public static let clipboardDirectoryName = "Clipboard"

    public static func productionDirectory(fileManager: FileManager = .default) throws -> URL {
        guard let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw PersistenceError.dataDirectoryUnavailable(path: "Application Support")
        }

        return applicationSupport
            .appendingPathComponent(bundleIdentifier, isDirectory: true)
            .standardizedFileURL
    }

    public static func validatedDebugDirectory(
        path: String,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard path.hasPrefix("/") else {
            throw PersistenceError.invalidDebugDataDirectory(path: path)
        }

        let candidate = URL(fileURLWithPath: path, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let allowedRoots = [
            fileManager.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath(),
            URL(fileURLWithPath: "/private/tmp", isDirectory: true)
                .standardizedFileURL
                .resolvingSymlinksInPath()
        ]

        guard allowedRoots.contains(where: { isStrictDescendant(candidate, of: $0) }) else {
            throw PersistenceError.invalidDebugDataDirectory(path: candidate.path)
        }

        // A permitted temporary directory can still contain a link to a live database.
        do {
            try PreviewWorkspace.validateFiles(in: candidate)
        } catch {
            throw PersistenceError.invalidDebugDataDirectory(path: candidate.path)
        }

        return candidate
    }

    public static func makeEphemeralDirectory(
        prefix: String,
        fileManager: FileManager = .default
    ) -> URL {
        fileManager.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
    }

    private static func isStrictDescendant(_ candidate: URL, of root: URL) -> Bool {
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return candidate.path.hasPrefix(rootPath)
    }
}
