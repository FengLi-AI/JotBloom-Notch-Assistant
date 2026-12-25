import AppKit
import AVFoundation
import AVKit
import JotBloomCore
import SwiftUI

struct StudioMirror: View {
    @ObservedObject var model: StudioMirrorModel
    @ObservedObject var state: PanelViewState
    private var live: Bool { model.stage == .live }
    private var player: Bool { model.stage == .playback }
    private var history: Bool { model.stage == .history }

    var body: some View {
        ZStack {
            (live ? StudioPalette.shell : player ? Color.black : StudioPalette.well)
            content
            if !player && !live { controls }
            if let message = model.message {
                Text(message).font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white).multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.74), in: Capsule())
                    .frame(maxWidth: 258, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, player ? 50 : 14).allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
            .strokeBorder(StudioPalette.text.opacity(live ? 0 : 0.075)).allowsHitTesting(false))
        .animation(state.reducesMotion ? nil : StudioPalette.touch, value: model.message)
        .onAppear { if state.isPresented && !state.isParked && state.selectedTab == .mirror { model.enter() } }
        .onDisappear { model.leave() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            state.putMirrorAway()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in
            state.putMirrorAway()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            state.putMirrorAway()
        }
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .idle:
            Color.clear
        case .starting:
            ProgressView().controlSize(.small)
        case .explain:
            invitation("打开镜子", "摄像头用于实时取景。点录像才会保存画面。", "允许使用摄像头", model.allowCamera)
        case .denied:
            invitation("摄像头未开启", "可在隐私与安全性中允许访问，历史录像仍可查看。", "前往系统设置") { model.privacy("Camera") }
        case .offline:
            invitation("暂时看不到画面", "请检查摄像头是否已连接或正在被占用。", "重新连接", model.preview)
        case .live:
            if let recorder = model.recorder {
                viewfinder(recorder)
            }
            if model.needsAudioPermission {
                VStack(spacing: 10) {
                    Text("麦克风未开启").font(.system(size: 14, weight: .semibold))
                    HStack(spacing: 16) {
                        Button("取消") { model.needsAudioPermission = false }
                            .foregroundStyle(StudioPalette.secondary)
                        Button("录制静音视频") { model.sound = false; model.shoot() }
                        Button("前往系统设置") { model.privacy("Microphone") }
                    }.buttonStyle(.plain).foregroundStyle(StudioPalette.signal)
                }.padding(.vertical, 15).padding(.horizontal, 22).foregroundStyle(StudioPalette.text)
                    .background(StudioPalette.raised, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
            }
        case .history:
            if model.loadingHistory && model.history.isEmpty {
                ProgressView().controlSize(.small)
            } else if model.history.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "film.stack").font(.system(size: 26, weight: .light)).foregroundStyle(StudioPalette.signal)
                    Text("还没有录像").font(.system(size: 15, weight: .semibold))
                    Text("录好后会自动保存在这台 Mac 上。").font(.system(size: 12)).foregroundStyle(StudioPalette.secondary)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [.init(.adaptive(minimum: 132, maximum: 205), spacing: 10)], spacing: 10) {
                        ForEach(model.history) { clip in
                            Button { model.play(clip) } label: { MirrorThumbnail(clip: clip) }
                                .buttonStyle(StudioPress(radius: 15))
                        }
                    }.padding(.horizontal, 14).padding(.bottom, 12)
                }.padding(.top, 54)
            }
        case .playback:
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    pill("chevron.left", "历史", model.showHistory)
                    Spacer()
                    if model.removeRequested {
                        Text("移到废纸篓？").font(.system(size: 12))
                        Button("取消") { model.removeRequested = false }.buttonStyle(.plain)
                        Button("移除", role: .destructive) { model.trash() }.buttonStyle(.bordered)
                    } else {
                        pill("folder", "", model.reveal, hint: "在访达中显示")
                        pill("square.and.arrow.up", "另存", model.export)
                        pill("trash", "", { model.removeRequested = true }, hint: "移到废纸篓")
                    }
                }.padding(.horizontal, 12).frame(height: 44).foregroundStyle(.white)
                if let player = model.player { MirrorPlayer(player: player).frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
        }
    }

    private func invitation(_ title: String, _ detail: String, _ action: String,
                            _ perform: @escaping () -> Void) -> some View {
        VStack(spacing: 7) {
            Image(systemName: "camera.aperture")
                .font(.system(size: 27, weight: .medium)).foregroundStyle(StudioPalette.signal)
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(StudioPalette.secondary).multilineTextAlignment(.center)
            Button(action: perform) {
                Text(action).font(.system(size: 13, weight: .semibold)).padding(.horizontal, 19)
                    .frame(height: 32).foregroundStyle(.white).background(StudioPalette.solid, in: Capsule())
            }.buttonStyle(StudioPress(radius: 16)).padding(.top, 5)
        }.padding(.horizontal, 44).padding(.top, 13)
    }

    private var controls: some View {
        HStack {
            if history {
                pill("chevron.left", "镜子", model.preview)
            } else if model.take == .ready {
                pill("clock.arrow.circlepath", "历史", model.showHistory)
            }
            Spacer()
            if history { pill("folder", "", model.reveal, hint: "在访达中打开录像文件夹") }
        }
        .overlay { if history { Text("录像").font(.system(size: 14, weight: .semibold)) } }
        .padding(12).frame(maxHeight: .infinity, alignment: .top)
    }

    private func viewfinder(_ recorder: MirrorRecorder) -> some View {
        GeometryReader { area in
            let frame = MirrorFraming(viewport: area.size, aspect: model.aspect)
            let picture = frame.picture
            let inset = frame.controlInset
            let top = picture.minY + 33
            let upperControl = top + 11 * frame.captionVisibility
            let bottom = max(upperControl, picture.maxY - 36 - 11 * frame.captionVisibility)
            let right = area.size.width - inset
            let radius = 19 + 7 * frame.overlap
            let corner = RoundedRectangle(cornerRadius: radius, style: .continuous)
            let timing: Bool = { if case .active = model.take { return true }; return false }()
            let timerX = timing ? inset + (picture.midX - inset) * frame.overlap : picture.midX
            ZStack {
                MirrorLens(preview: recorder.preview, radius: radius)
                    .frame(width: picture.width, height: picture.height)
                    .clipShape(corner)
                    .overlay(corner.strokeBorder(.white.opacity(0.13), lineWidth: 0.5))
                    .position(x: picture.midX, y: picture.midY)
                    .accessibilityLabel("实时取景")
                    .allowsHitTesting(false)
                if model.take == .ready {
                    lensButton("clock.arrow.circlepath", "历史", "录像历史", frame) { model.showHistory() }
                        .position(x: inset, y: upperControl)
                    if model.supportsMirroring {
                        lensButton("arrow.left.and.right.righttriangle.left.righttriangle.right",
                                   model.mirrored ? "镜像" : "原方向",
                                   model.mirrored ? "镜像已开，切换为原方向" : "原方向，切换为镜像",
                                   frame, active: model.mirrored) { model.toggleMirror() }
                            .position(x: right, y: upperControl)
                    }
                    lensButton(model.sound ? "mic.fill" : "mic.slash.fill", model.sound ? "有声" : "静音",
                               model.sound ? "有声录像，点按静音" : "静音录像，点按开启声音",
                               frame, active: model.sound) {
                        model.needsAudioPermission = false
                        model.sound.toggle()
                    }.position(x: inset, y: bottom)
                }
                timer(overlap: frame.overlap).frame(width: 112, height: 46).position(x: timerX, y: top)
                    .allowsHitTesting(false)
                record(frame).position(x: right, y: bottom)
            }
            .frame(width: area.size.width, height: area.size.height)
        }
    }

    private struct LensCaption: ViewModifier {
        let title: String
        let visibility: CGFloat
        var active = false

        func body(content: Content) -> some View {
            VStack(spacing: 0) {
                content.frame(width: 52, height: 52)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(active ? StudioPalette.signal : StudioPalette.secondary)
                    .fixedSize()
                    .frame(height: 17 * visibility)
                    .opacity(visibility)
            }
            .contentShape(Rectangle())
        }
    }

    private func lensButton(_ name: String, _ caption: String, _ hint: String, _ layout: MirrorFraming, active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        let overlap = layout.overlap
        return Button(action: action) {
            ZStack {
                Circle().fill(active ? StudioPalette.selection : StudioPalette.well).opacity(1 - overlap)
                Circle().fill(.black.opacity(0.52 * overlap))
                Circle().strokeBorder(.white.opacity(0.17 * overlap), lineWidth: 0.75)
                let glyph = StudioGlyph(name, 16, weight: .semibold)
                let image = glyph.foregroundStyle(active ? StudioPalette.signal : StudioPalette.text)
                    .opacity(1 - overlap)
                    .overlay(glyph.foregroundStyle(active ? Color(red: 0.5, green: 0.8, blue: 1) : .white).opacity(overlap))
                if #available(macOS 14, *), !state.reducesMotion {
                    image.contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, options: .speed(1.5), value: active)
                } else { image }
            }
            .frame(width: 38, height: 38)
            .modifier(LensCaption(title: caption, visibility: layout.captionVisibility, active: active))
            .animation(state.reducesMotion ? nil : StudioPalette.touch, value: active)
        }
        .buttonStyle(StudioPress(radius: 22)).accessibilityLabel(hint).help(hint)
    }

    @ViewBuilder private func timer(overlap: CGFloat) -> some View {
        switch model.take {
        case .countdown(let seconds):
            Text(String(seconds)).monospacedDigit().font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(.white).frame(width: 45, height: 45).background(.black.opacity(0.55), in: Circle())
                .overlay(Circle().trim(from: 0, to: Double(seconds) / 3).stroke(.white, lineWidth: 2).rotationEffect(.degrees(-90)))
                .animation(state.reducesMotion ? nil : .linear(duration: 0.9), value: seconds)
        case .active(let start):
            TimelineView(.periodic(from: start, by: 1)) { tick in
                let time = max(0, Int(tick.date.timeIntervalSince(start)))
                HStack(spacing: 5) {
                    Circle().fill(Color.red).frame(width: 6, height: 6)
                    let digits = Text(String(format: "%02d:%02d", time / 60, time % 60))
                        .font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.75)
                    digits.foregroundStyle(StudioPalette.text)
                        .overlay(digits.foregroundStyle(.white).opacity(overlap).accessibilityHidden(true))
                }
                .frame(width: 54 + 12 * overlap, height: 29)
                .padding(.horizontal, 5)
                .background {
                    Capsule().fill(StudioPalette.well).opacity(1 - overlap)
                    Capsule().fill(.black.opacity(0.58 * overlap))
                }
            }
        case .preparing, .saving: ProgressView().controlSize(.small).colorScheme(.dark)
        case .ready: EmptyView()
        }
    }

    private func record(_ frame: MirrorFraming) -> some View {
        let overlap = frame.overlap
        let idle = model.take == .ready
        let counting: Bool = { if case .countdown = model.take { return true }; return false }()
        let label = idle ? "开始录像" : model.take == .saving ? "正在保存" : counting ? "取消倒计时" : "停止录像"
        let caption = idle ? "录像" : model.take == .saving ? "保存中" : counting ? "取消" : "停止"
        return Button { model.shoot() } label: {
            ZStack {
                Circle().fill(.black.opacity(0.28 * overlap)).frame(width: 48, height: 48)
                    .overlay(Circle().strokeBorder(StudioPalette.text.opacity(0.89 * (1 - overlap)), lineWidth: 2.4))
                    .overlay(Circle().strokeBorder(.white.opacity(overlap), lineWidth: 2.4))
                RoundedRectangle(cornerRadius: idle || counting ? 18 : 5, style: .continuous)
                    .fill(Color(red: 1, green: 0.215, blue: 0.24))
                    .frame(width: idle || counting ? 36 : 20, height: idle || counting ? 36 : 20)
                if counting { StudioGlyph("xmark", 13, weight: .bold).foregroundStyle(.white) }
            }
            .modifier(LensCaption(title: caption, visibility: frame.captionVisibility))
            .animation(state.reducesMotion ? nil : StudioPalette.motion, value: idle)
        }.buttonStyle(StudioPress(radius: 26)).disabled(model.take == .saving)
            .accessibilityLabel(label).help(label)
    }

    private func pill(_ symbol: String, _ text: String, _ action: @escaping () -> Void, hint: String? = nil) -> some View {
        let overlay = player || live
        return Button(action: action) {
            HStack(spacing: 6) {
                StudioGlyph(symbol, 14, weight: .semibold)
                if !text.isEmpty { Text(text).font(.system(size: 12.5, weight: .medium)) }
            }.padding(.horizontal, 11).frame(height: 32)
                .foregroundStyle(overlay ? Color.white : StudioPalette.text)
                .background(overlay ? Color.black.opacity(0.48) : StudioPalette.raised, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(overlay ? 0.20 : 0), lineWidth: 0.75))
        }.buttonStyle(StudioPress(radius: 16)).accessibilityLabel(hint ?? text).help(hint ?? text)
    }
}

private struct MirrorLens: NSViewRepresentable {
    let preview: AVCaptureVideoPreviewLayer
    let radius: CGFloat
    final class View: NSView {
        var preview: AVCaptureVideoPreviewLayer?
        override func layout() {
            super.layout()
            guard let preview, preview.superlayer === layer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            preview.frame = bounds
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> View {
        let view = View()
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.cornerCurve = .continuous
        return view
    }

    func updateNSView(_ view: View, context: Context) {
        if view.layer?.cornerRadius != radius { view.layer?.cornerRadius = radius }
        guard view.preview !== preview else { return }
        if view.preview?.superlayer === view.layer { view.preview?.removeFromSuperlayer() }
        view.preview = preview
        view.layer?.addSublayer(preview)
        view.needsLayout = true
    }

    static func dismantleNSView(_ view: View, coordinator: ()) {
        // SwiftUI can replace a host during a transition. Do not remove the
        // layer if it has already been reparented, or touch its capture session.
        if view.preview?.superlayer === view.layer { view.preview?.removeFromSuperlayer() }
        view.preview = nil
    }
}

private struct MirrorPlayer: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.showsSharingServiceButton = false
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { if view.player !== player { view.player = player } }
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

private struct MirrorThumbnail: View {
    let clip: MirrorLibrary.Clip
    @State private var thumbnail: CGImage?
    @State private var runtime = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.black.aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let thumbnail { Image(decorative: thumbnail, scale: 2).resizable().scaledToFill() }
                    else { Image(systemName: "film").foregroundStyle(.gray) }
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(runtime).monospacedDigit().font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3).background(.black.opacity(0.5), in: Capsule()).padding(6)
                }.clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(clip.date.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 11.5, weight: .medium)).lineLimit(1).foregroundStyle(StudioPalette.secondary)
                .padding(.horizontal, 4)
        }.task(id: clip.id) {
            let asset = AVURLAsset(url: clip.url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 410, height: 240)
            if let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0, duration < 864000 {
                let t = Int(duration.rounded(.up))
                runtime = String(format: "%d:%02d", t / 60, t % 60)
            }
            thumbnail = try? await generator.image(at: .zero).image
        }
    }
}
