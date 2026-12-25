import AVFoundation
import Foundation
import JotBloomCore
import os

/// The preview is a child of the capture session, not of a particular view.
/// Only the transport queue touches its connection. AppKit mounts, sizes and
/// unmounts the layer without ever reconfiguring a running session.
final class MirrorRecorder: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    enum Event {
        case ready(mirroring: Bool, aspect: CGFloat)
        case unavailable
        case began(Date)
        case written(MirrorLibrary.Clip, missingSound: Bool)
        case failed(String)
    }
    let session = AVCaptureSession()
    let preview = AVCaptureVideoPreviewLayer()
    // A quick return from History must queue behind the previous stopRunning.
    private static let transport = DispatchQueue(label: "com.jotbloom.mirror.capture", qos: .userInitiated)
    private var queue: DispatchQueue { Self.transport }
    private lazy var movie = AVCaptureMovieFileOutput()
    private let notify: @MainActor (Event) -> Void
    private var microphone: AVCaptureDeviceInput?
    private var writing: (URL, MirrorLibrary, Bool)?
    // A previous camera may still be winding down when this visit is
    // abandoned. Publish cancellation immediately, without ever holding
    // the lock while calling into AVFoundation.
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    private var leaving: Bool { cancelled.withLock { $0 } }
    private var stopping = false
    private var closed = false

    init(notify: @escaping @MainActor (Event) -> Void) {
        self.notify = notify
        super.init()
        preview.videoGravity = .resizeAspect
    }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [notify] in notify(event) }
    }

    func start(mirrored: Bool) {
        queue.async { [self] in
            guard !leaving, !closed else { return }
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                  let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { emit(.unavailable); return }
            session.beginConfiguration()
            if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
            session.addInput(input)
            session.commitConfiguration()
            guard !leaving else { closeSession(); return }
            preview.session = session
            guard !leaving else { closeSession(); return }
            session.startRunning()
            guard !leaving else { closeSession(); return }
            guard session.isRunning, let video = preview.connection else {
                closeSession()
                emit(.unavailable)
                return
            }
            configurePreview(mirrored)
            let format = input.ports.first { $0.mediaType == .video }?.formatDescription ?? device.activeFormat.formatDescription
            let size = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true,
                                                                          useCleanAperture: true)
            let aspect = size.height > 0 && size.width > 0 ? size.width / size.height : 16.0 / 9
            emit(.ready(mirroring: video.isVideoMirroringSupported, aspect: aspect))
        }
    }

    func setMirrored(_ value: Bool) {
        queue.async { [self] in
            guard !leaving, !closed, writing == nil else { return }
            configurePreview(value)
        }
    }

    private func configurePreview(_ mirrored: Bool) {
        guard let connection = preview.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        if connection.isVideoMirrored != mirrored { connection.isVideoMirrored = mirrored }
    }

    func record(in library: MirrorLibrary, mirrored: Bool, sound: Bool) {
        queue.async { [self] in
            guard writing == nil, !leaving, !closed, session.isRunning else {
                emit(.failed("摄像头不可用，请重新打开镜子。"))
                return
            }
            // Plain mirror visits never need an encoder, movie output, or microphone.
            if !session.outputs.contains(where: { $0 === movie }) {
                guard session.canAddOutput(movie) else {
                    emit(.failed("当前摄像头不能录像，仍可使用镜子。"))
                    return
                }
                session.beginConfiguration()
                session.addOutput(movie)
                movie.minFreeDiskSpaceLimit = 100 * 1024 * 1024
                session.commitConfiguration()
                configurePreview(mirrored)
            }
            guard let connection = movie.connection(with: .video) else {
                emit(.failed("暂时无法录制画面。"))
                return
            }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = mirrored
            } else if mirrored {
                emit(.failed("该摄像头不支持镜像录像，请切到原方向。"))
                return
            }
            if sound {
                guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                      let device = AVCaptureDevice.default(for: .audio),
                      let input = try? AVCaptureDeviceInput(device: device),
                      session.canAddInput(input) else {
                    emit(.failed("麦克风不可用，可关闭声音再试。"))
                    return
                }
                session.beginConfiguration()
                session.addInput(input)
                session.commitConfiguration()
                microphone = input
                guard movie.connection(with: .audio) != nil else {
                    releaseMicrophone()
                    emit(.failed("没有可用的音轨，请检查麦克风。"))
                    return
                }
            }
            do {
                let url = try library.stagingFile()
                stopping = false
                writing = (url, library, sound)
                movie.startRecording(to: url, recordingDelegate: self)
            } catch {
                releaseMicrophone()
                emit(.failed("无法创建文件，请检查本机空间和写入权限。"))
            }
        }
    }

    func stop(leave: Bool) {
        if leave { cancelled.withLock { $0 = true } }
        queue.async { [self] in
            guard !closed else { return }
            if writing != nil {
                guard !stopping else { return }
                stopping = true
                if movie.isRecording { movie.stopRecording() }
            } else if leaving { closeSession() }
        }
    }

    private func closeSession() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !closed else { return }
        closed = true
        if session.isRunning { session.stopRunning() }
        // Disconnect only after the synchronous stop has returned. Never ask
        // the main thread to wait for this queue, including on rapid re-entry.
        preview.session = nil
        session.beginConfiguration()
        for output in session.outputs { session.removeOutput(output) }
        for input in session.inputs { session.removeInput(input) }
        session.commitConfiguration()
        microphone = nil
    }

    private func releaseMicrophone() {
        guard let microphone else { return }
        session.beginConfiguration()
        session.removeInput(microphone)
        session.commitConfiguration()
        self.microphone = nil
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        queue.async { [self] in
            guard writing?.0.lastPathComponent == fileURL.lastPathComponent else { return }
            if leaving || stopping { if movie.isRecording { movie.stopRecording() } }
            else { emit(.began(Date())) }
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        let valid = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        queue.async { [self] in
            guard let (url, library, requestedSound) = writing, fileURL.lastPathComponent == url.lastPathComponent else { return }
            writing = nil
            releaseMicrophone()
            if leaving { closeSession() }
            Task {
                do {
                    let asset = AVURLAsset(url: url)
                    guard valid, try await !asset.loadTracks(withMediaType: .video).isEmpty,
                          try await asset.load(.duration).seconds > 0 else { throw CocoaError(.fileReadCorruptFile) }
                    let missingSound = requestedSound ? (try await asset.loadTracks(withMediaType: .audio)).isEmpty : false
                    let clip = try library.commit(url)
                    emit(.written(clip, missingSound: missingSound))
                } catch {
                    // Keep nonempty partial media recoverable after an I/O error.
                    if (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 0 {
                        try? FileManager.default.removeItem(at: url)
                    }
                    emit(.failed("这段录像没有完整写入，请检查磁盘空间。"))
                }
            }
        }
    }
}
