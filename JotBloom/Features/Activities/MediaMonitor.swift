import AppKit
import CoreAudio
import JotBloomCore

/// Public audio process properties only. The monitor never creates a tap,
/// starts an audio unit, reads samples, or requests microphone access.
private struct OutputSnapshot: Sendable {
    var outputs: [MediaPresence.Output] = []
    var wireless: String?
    var readable = true

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var key = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &key, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func text(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var key = address(selector)
        var raw: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: raw))
        guard AudioObjectGetPropertyData(id, &key, 0, nil, &size, &raw) == noErr, let raw else { return nil }
        return raw.takeRetainedValue() as String
    }

    static func read(audio: Bool, devices: Bool) -> Self {
        var result = Self()
        let system = AudioObjectID(kAudioObjectSystemObject)
        if devices, let output = number(system, kAudioHardwarePropertyDefaultOutputDevice),
           let transport = number(output, kAudioDevicePropertyTransportType),
           [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport) {
            result.wireless = text(output, kAudioObjectPropertyName)
        }
        guard audio else { return result }
        guard #available(macOS 14.2, *) else { result.readable = false; return result }
        var size: UInt32 = 0
        var key = address(kAudioHardwarePropertyProcessObjectList)
        guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &size) == noErr,
              size < 262_144 else { result.readable = false; return result }
        if size == 0 { return result }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let status = ids.withUnsafeMutableBytes { data in
            AudioObjectGetPropertyData(system, &key, 0, nil, &size, data.baseAddress!)
        }
        guard status == noErr else { result.readable = false; return result }
        for id in ids where id != 0 {
            guard number(id, kAudioProcessPropertyIsRunningOutput) == 1,
                  let pid = number(id, kAudioProcessPropertyPID), pid > 0, pid <= Int32.max else { continue }
            result.outputs.append(.init(Int32(pid), text(id, kAudioProcessPropertyBundleID)))
        }
        return result
    }
}

@MainActor
final class MediaMonitor {
    private var loop: Task<Void, Never>?
    var changed: (MediaIndicator?) -> Void = { _ in }
    var connected: (String) -> Void = { _ in }
    var warning: (Bool) -> Void = { _ in }

    func start(media: Bool, wireless: Bool, extra: Set<String>) {
        stop()
        guard media || wireless else { return }
        loop = Task { [weak self] in
            var state = MediaPresence()
            var previous: String?
            var baseline = false
            var lastWarning = false
            while !Task.isCancelled {
                let snapshot = await Task.detached(priority: .utility) {
                    OutputSnapshot.read(audio: media, devices: wireless)
                }.value
                guard !Task.isCancelled, self != nil else { return }
                if lastWarning == snapshot.readable {
                    lastWarning = !snapshot.readable
                    self?.warning(lastWarning)
                }
                if baseline, let output = snapshot.wireless, output != previous {
                    self?.connected(output)
                }
                previous = snapshot.wireless
                baseline = true
                if media {
                    let candidates = snapshot.outputs.isEmpty ? [] : NSWorkspace.shared.runningApplications.compactMap { application -> MediaIndicator? in
                        guard let id = application.bundleIdentifier, application.activationPolicy == .regular,
                              id != Bundle.main.bundleIdentifier, MediaPresence.eligible(id, additional: extra),
                              let name = application.localizedName, !application.isTerminated else { return nil }
                        return .init(identifier: id, name: name, pid: application.processIdentifier)
                    }
                    let active = MediaPresence.match(outputs: snapshot.outputs, apps: candidates, additional: extra)
                    let prior = state.current
                    let new = state.sample(active, at: ProcessInfo.processInfo.systemUptime)
                    if prior != new { self?.changed(new) }
                }
                do { try await Task.sleep(nanoseconds: media ? 900_000_000 : 2_500_000_000) }
                catch { return }
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        changed(nil)
        warning(false)
    }
}
