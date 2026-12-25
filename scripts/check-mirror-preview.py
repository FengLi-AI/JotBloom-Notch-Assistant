#!/usr/bin/env python3
"""Exercise native mirror teardown with empty sessions and no window or camera.

The probe compiles the actual recorder and SwiftUI host adapter together so it
can also test private queue invariants. No application, user store or movie
output is started. A timeout turns a synchronous teardown hang into a failure.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
feature = root / "JotBloom/Features/Mirror"
recorder = (feature / "MirrorRecorder.swift").read_text().replace("import JotBloomCore", "")
view = (feature / "StudioMirror.swift").read_text()
lens = view[view.index("private struct MirrorLens:"):view.index("private struct MirrorPlayer:")]
probe = r'''
// Shadow device lookup: a cancelled start must not even query permissions.
private enum AVCaptureDevice {
    static func authorizationStatus(for type: AVMediaType) -> AVAuthorizationStatus {
        fatalError("cancelled preview reached authorization")
    }
    static func `default`(for type: AVMediaType) -> AVFoundation.AVCaptureDevice? {
        fatalError("device lookup is forbidden in preview fixtures")
    }
}

private extension MirrorRecorder {
    func cancelBeforeStart() async {
        // Queue both calls from inside the serial owner. Even on a fast
        // machine, cancellation is guaranteed to precede the startup block.
        await withCheckedContinuation { done in
            queue.async { [self] in
                start(mirrored: true)
                stop(leave: true)
                done.resume()
            }
        }
    }

    func attachEmptySession() async {
        await withCheckedContinuation { done in
            queue.async { [self] in
                precondition(session.inputs.isEmpty && session.outputs.isEmpty)
                preview.session = session
                session.startRunning()
                precondition(preview.session === session)
                done.resume()
            }
        }
    }

    func checkClosed() async {
        await withCheckedContinuation { done in
            queue.async { [self] in
                precondition(closed && leaving && !session.isRunning)
                precondition(preview.session == nil && microphone == nil && writing == nil)
                precondition(session.inputs.isEmpty && session.outputs.isEmpty)
                done.resume()
            }
        }
    }
}

@main @MainActor
private enum Probe {
    static func mount(_ preview: AVCaptureVideoPreviewLayer, _ width: CGFloat) -> MirrorLens.View {
        let host = MirrorLens.View(frame: CGRect(x: 0, y: 0, width: width, height: 215))
        host.wantsLayer = true
        host.preview = preview
        host.layer!.addSublayer(preview)
        host.layoutSubtreeIfNeeded()
        return host
    }

    static func main() async {
        for i in 0..<32 {
            let missed = MirrorRecorder { _ in fatalError("late callback from cancelled visit") }
            await missed.cancelBeforeStart()
            missed.stop(leave: true)
            await missed.checkClosed()

            let active = MirrorRecorder { _ in fatalError("empty preview emitted a recording event") }
            await active.attachEmptySession()
            let first = mount(active.preview, 382)
            let next = mount(active.preview, 722)
            MirrorLens.dismantleNSView(first, coordinator: ())
            precondition(active.preview.superlayer === next.layer)
            active.setMirrored(i.isMultiple(of: 2))
            if i.isMultiple(of: 2) { active.stop(leave: true) }
            MirrorLens.dismantleNSView(next, coordinator: ())
            precondition(active.preview.superlayer == nil)
            active.stop(leave: true)
            await active.checkClosed()
        }
        print("Mirror preview passed: 32 cancelled starts and 32 empty session teardowns")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="jotbloom-mirror-") as temp:
    work = Path(temp)
    source = work / "MirrorProbe.swift"
    source.write_text("import AppKit\nimport SwiftUI\n" + recorder + "\n" + lens + "\n" + probe)
    binary = work / "Probe"
    subprocess.run([
        "xcrun", "swiftc", "-parse-as-library", "-module-cache-path", str(work / "modules"),
        str(root / "JotBloomCore/Features/MirrorLibrary.swift"), str(source), "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True, timeout=30)
