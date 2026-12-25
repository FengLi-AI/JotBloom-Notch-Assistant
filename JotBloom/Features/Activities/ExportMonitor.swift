import AppKit
import Darwin
import JotBloomCore

/// Observe just the directory the user chose. Changes to a child's contents
/// don't always trigger another directory change, so a newly seen file gets
/// two follow-up size checks. Do not open or execute received media.
@MainActor
final class ExportMonitor {
    var ready: (URL, Int) -> Void = { _, _ in }
    var unavailable: (Bool) -> Void = { _ in }
    private var source: DispatchSourceFileSystemObject?
    private var worker: Task<Void, Never>?
    private var dirty = false
    private var probe = ExportWatch()

    func start(_ directory: URL) {
        stop()
        guard directory.isFileURL,
              (try? directory.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else {
            unavailable(true)
            return
        }
        let fd = open(directory.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY)
        guard fd >= 0 else { unavailable(true); return }
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .revoke], queue: .main)
        watcher.setCancelHandler { close(fd) }
        watcher.setEventHandler { [weak self] in
            guard let self, let source else { return }
            if !source.data.intersection([.delete,.rename,.revoke]).isEmpty {
                stop()
                unavailable(true)
                return
            }
            scan(directory)
        }
        source = watcher
        watcher.resume()
        scan(directory)
    }

    func stop() {
        source?.cancel()
        source = nil
        worker?.cancel()
        worker = nil
        dirty = false
        probe = ExportWatch()
    }

    private func scan(_ directory: URL) {
        guard worker == nil else { dirty = true; return }
        worker = Task { [weak self] in
            guard let self else { return }
            repeat {
                dirty = false
                let snapshot = await Task.detached(priority: .utility) { Self.files(directory) }.value
                guard !Task.isCancelled else { return }
                guard let snapshot else { stop(); unavailable(true); return }
                unavailable(false)
                let new = probe.scan(snapshot)
                if let latest = new.last { ready(latest, new.count) }
                guard probe.checking || dirty else { break }
                do { try await Task.sleep(nanoseconds: 1_350_000_000) } catch { return }
            } while !Task.isCancelled
            worker = nil
        }
    }

    nonisolated private static func files(_ directory: URL) -> [URL: ExportWatch.File]? {
        let manager = FileManager.default
        guard let entries = manager.enumerator(at: directory, includingPropertiesForKeys: [],
                                               options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { return nil }
        var result: [URL: ExportWatch.File] = [:]
        var inspected = 0
        for case let url as URL in entries {
            inspected += 1
            guard inspected <= 4_096 else { return nil }
            guard ExportWatch.extensions.contains(url.pathExtension.lowercased()), let info = details(url) else { continue }
            result[url] = info
        }
        return result
    }

    nonisolated static func details(_ url: URL) -> ExportWatch.File? {
        var file = stat()
        guard url.isFileURL, lstat(url.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
              file.st_uid == getuid(), file.st_nlink == 1 else { return nil }
        let time = Double(file.st_mtimespec.tv_sec) + Double(file.st_mtimespec.tv_nsec) / 1e9
        return .init(bytes: file.st_size, modified: Date(timeIntervalSince1970: time), inode: file.st_ino)
    }
}
