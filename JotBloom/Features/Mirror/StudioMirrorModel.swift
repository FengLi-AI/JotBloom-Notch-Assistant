import AppKit
import AVFoundation
import JotBloomCore
import UniformTypeIdentifiers

@MainActor
final class StudioMirrorModel: ObservableObject {
    enum Stage: Equatable { case idle, explain, denied, starting, offline, live, history, playback }
    enum Take: Equatable { case ready, countdown(Int), preparing, active(Date), saving }
    @Published private(set) var stage: Stage = .idle
    @Published private(set) var take: Take = .ready
    @Published private(set) var mirrored = true
    @Published private(set) var supportsMirroring = true
    @Published private(set) var aspect: CGFloat = 16.0 / 9
    @Published var sound = true
    @Published var message: String?
    @Published var removeRequested = false
    @Published private(set) var history: [MirrorLibrary.Clip] = []
    @Published private(set) var selection: MirrorLibrary.Clip?
    @Published private(set) var player: AVPlayer?
    @Published var needsAudioPermission = false
    private(set) var recorder: MirrorRecorder?
    private var generation = UUID()
    private var recordingID: UUID?
    private var finalizer: MirrorRecorder?
    private var countdown: Task<Void, Never>?
    private var dismissNote: Task<Void, Never>?
    private var historyLoad: Task<Void, Never>?
    @Published private(set) var loadingHistory = false
    private var observations: [NSObjectProtocol] = []
    private var completionWaiters: [CheckedContinuation<Void, Never>] = []
    var systemDialog: (Bool) -> Void = { _ in }
    var saved: (MirrorLibrary.Clip, Bool) -> Void = { _, _ in }
    var saveFailed: (String) -> Void = { _ in }
    var isFinalizing: Bool { recordingID != nil }
    private var library: MirrorLibrary {
        get throws {
            let parent = try BloomInstall.isPreview ? BloomInstall.workspace.directory() : DataDirectoryResolver.productionDirectory()
            return MirrorLibrary(parent: parent)
        }
    }

    func enter() {
        guard stage == .idle else { return }
        stage = .explain
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: preview()
        case .notDetermined: break
        default: stage = .denied
        }
    }

    func allowCamera() {
        guard stage == .explain || stage == .denied else { return }
        let current = generation
        stage = .starting
        Task {
            let allowed = await permission(.video)
            guard current == generation, stage == .starting else { return }
            if allowed { preview() } else { stage = .denied }
        }
    }

    func privacy(_ device: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + device) {
            NSWorkspace.shared.open(url)
        }
    }

    private func permission(_ type: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return true
        case .notDetermined:
            systemDialog(true)
            defer { systemDialog(false) }
            return await AVCaptureDevice.requestAccess(for: type)
        default: return false
        }
    }

    func preview() {
        if isFinalizing {
            stage = .starting
            let visit = generation
            Task { [weak self] in
                guard let self else { return }
                await waitForFile()
                if generation == visit, stage == .starting { preview() }
            }
            return
        }
        leave()
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { enter(); return }
        stage = .starting
        let visit = generation
        let recorder = MirrorRecorder { [weak self] in self?.receive($0, visit: visit) }
        self.recorder = recorder
        for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
            // Never synchronously hop from a capture notification to AppKit.
            observations.append(NotificationCenter.default.addObserver(forName: name, object: recorder.session, queue: nil) {
                [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == visit else { return }
                    self.leave()
                    self.stage = .offline
                }
            })
        }
        recorder.start(mirrored: mirrored)
    }

    private func receive(_ event: MirrorRecorder.Event, visit: UUID) {
        switch event {
        case let .ready(mirror, ratio) where visit == generation:
            supportsMirroring = mirror
            mirrored = mirrored && mirror
            aspect = ratio
            stage = .live
        case .unavailable where visit == generation:
            leave()
            stage = .offline
        case .began(let date) where visit == generation && take == .preparing:
            take = .active(date)
        case let .written(clip, silent) where recordingID == visit:
            finishWriting()
            if stage == .history { refreshHistory() }
            if stage != .idle { note(silent ? "已保存画面，没有录到声音" : "已保存到历史") }
            saved(clip, silent)
        case let .failed(detail) where recordingID == visit:
            finishWriting()
            if stage == .idle { saveFailed(detail) }
            else { note(detail, seconds: 6) }
        default: break
        }
    }

    func leave() {
        generation = UUID()
        observations.forEach(NotificationCenter.default.removeObserver)
        observations = []
        countdown?.cancel()
        countdown = nil
        historyLoad?.cancel()
        historyLoad = nil
        loadingHistory = false
        if isFinalizing, let recorder { finalizer = recorder }
        recorder?.stop(leave: true)
        recorder = nil
        player?.pause()
        player = nil
        selection = nil
        removeRequested = false
        dismissNote?.cancel()
        message = nil
        needsAudioPermission = false
        stage = .idle
        take = isFinalizing ? .saving : .ready
    }

    func toggleMirror() {
        guard stage == .live, take == .ready, supportsMirroring else { return }
        mirrored.toggle()
        recorder?.setMirrored(mirrored)
    }

    func shoot() {
        switch take {
        case .ready:
            guard stage == .live, let recorder, countdown == nil else { return }
            let current = generation, audio = sound
            needsAudioPermission = false
            message = nil
            countdown = Task { [weak self] in
                guard let self else { return }
                if audio {
                    let allowed = await permission(.audio)
                    guard !Task.isCancelled, current == generation else { return }
                    if !allowed {
                        needsAudioPermission = true
                        countdown = nil
                        return
                    }
                }
                guard !Task.isCancelled, current == generation else { return }
                for n in (1...3).reversed() {
                    take = .countdown(n)
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                }
                guard !Task.isCancelled, current == generation, stage == .live else { return }
                countdown = nil
                do {
                    let destination = try library
                    recordingID = current
                    take = .preparing
                    recorder.record(in: destination, mirrored: mirrored, sound: audio)
                } catch { take = .ready; note("无法准备本机录像文件夹。") }
            }
        case .countdown:
            countdown?.cancel()
            countdown = nil
            take = .ready
        case .preparing, .active:
            take = .saving
            recorder?.stop(leave: false)
        case .saving: break
        }
    }

    private func finishWriting() {
        recordingID = nil
        finalizer = nil
        take = .ready
        let pending = completionWaiters
        completionWaiters = []
        pending.forEach { $0.resume() }
    }

    func waitForFile() async {
        guard isFinalizing else { return }
        await withCheckedContinuation { completionWaiters.append($0) }
    }

    func showHistory() {
        leave()
        stage = .history
        refreshHistory()
    }

    private func refreshHistory() {
        historyLoad?.cancel()
        let visit = generation
        loadingHistory = true
        historyLoad = Task { [weak self] in
            guard let self, !Task.isCancelled, generation == visit else { return }
            defer { if !Task.isCancelled, generation == visit { loadingHistory = false } }
            do {
                let source = try library
                let clips = try await Task.detached(priority: .userInitiated) { try source.history() }.value
                guard !Task.isCancelled, generation == visit else { return }
                history = clips
            } catch {
                guard !Task.isCancelled, generation == visit else { return }
                history = []
                note("无法打开录像文件夹。")
            }
        }
    }

    func play(_ clip: MirrorLibrary.Clip) {
        do {
            try library.validate(clip)
            selection = clip
            let player = AVPlayer(url: clip.url)
            self.player = player
            stage = .playback
            player.play()
        } catch { refreshHistory(); note("这段录像已被移走或更改。") }
    }

    func trash() {
        guard let clip = selection else { return }
        do {
            try library.validate(clip)
            player?.pause()
            try FileManager.default.trashItem(at: clip.url, resultingItemURL: nil)
            showHistory()
            note("已移到废纸篓")
        } catch { note("移除失败，录像已保留。") }
    }

    func reveal() {
        if let selection { NSWorkspace.shared.activateFileViewerSelecting([selection.url]) }
        else if let directory = try? library.directory { NSWorkspace.shared.open(directory) }
    }

    func export() {
        guard let clip = selection else { return }
        player?.pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.nameFieldStringValue = "镜子 " + clip.date.formatted(date: .numeric, time: .standard)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".") + ".mov"
        systemDialog(true)
        defer { systemDialog(false) }
        guard panel.runModal() == .OK, let destination = panel.url, destination != clip.url else { return }
        Task {
            do {
                try library.validate(clip)
                try await Task.detached(priority: .utility) {
                    let fm = FileManager.default
                    let temp = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                          appropriateFor: destination, create: true)
                    defer { try? fm.removeItem(at: temp) }
                    let copy = temp.appendingPathComponent(clip.url.lastPathComponent)
                    try fm.copyItem(at: clip.url, to: copy)
                    if fm.fileExists(atPath: destination.path) {
                        _ = try fm.replaceItemAt(destination, withItemAt: copy)
                    } else { try fm.moveItem(at: copy, to: destination) }
                }.value
                note("已另存一份")
            } catch { note("另存失败，原录像已保留。") }
        }
    }

    func note(_ text: String, seconds: UInt64 = 3) {
        dismissNote?.cancel()
        message = text
        dismissNote = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            self?.message = nil
        }
    }
}
