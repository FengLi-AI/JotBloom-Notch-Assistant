import AppKit
import SwiftUI
import JotBloomCore

private struct ActivitySilhouette: Shape {
    var attached: Bool
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }
    func path(in rect: CGRect) -> Path {
        let curve = PanelContour.path(in: rect, attached: attached, radius: radius, shoulder: 8.3)
        return Path(curve).applying(.init(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.midY * 2))
    }
}

/// Deliberately a playback indicator. No audio samples are collected.
struct PlayingBars: View {
    var still: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1/24, paused: still)) { clock in
            let time = still ? 0.0 : clock.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 1.65) {
                ForEach(0..<5, id: \.self) { index in
                    Capsule()
                        .fill(LinearGradient(colors: [.init(red: 0.39, green: 0.84, blue: 1),
                                                        .init(red: 0.07, green: 0.43, blue: 1)],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(width: 2.1, height: height(index, time))
                }
            }.frame(width: 22, height: 22)
        }.accessibilityHidden(true)
    }
    private func height(_ index: Int, _ time: Double) -> CGFloat {
        let peaks = [7.0, 13.0, 15.5, 12.5, 7.0]
        if still { return peaks[index] }
        let a = time * (5.8 + 0.42 * Double(index)) + Double(index) * 1.75
        let f = 0.55 + 0.32 * sin(a) + 0.13 * cos(a * 2.36)
        return 3 + (peaks[index] - 3) * f
    }
}

struct ActivityView: View {
    @ObservedObject var surface: ActivitySurface
    @ObservedObject var center: StudioActivityCenter

    private var motion: Animation? {
        surface.reduced ? nil : .spring(response: surface.revealed ? 0.36 : 0.26, dampingFraction: 0.81)
    }
    private var cross: AnyTransition {
        surface.reduced ? .identity : .opacity.combined(with: .scale(scale: 0.58))
    }

    var body: some View {
        if let layout = surface.geometry, let signal = surface.signal {
            let full = surface.expanded && surface.revealed
            let box = full ? layout.expanded : layout.compact
            let width = surface.revealed ? box.width : (layout.usesCamera ? layout.camera.width : 48)
            let height = surface.revealed ? box.height : (layout.usesCamera ? layout.camera.height : 19)
            let padding = full ? 0 : (box.height - layout.compactSilhouette.height) / 2
            let mask = ActivitySilhouette(attached: layout.attached, radius: full ? 32 : 26.5)
            ZStack(alignment: .top) {
                mask.fill(StudioPalette.shell)
                    .overlay(mask.stroke(StudioPalette.text.opacity(0.16), lineWidth: 0.6))
                    .frame(width: width, height: height - 2 * padding)
                    .shadow(color: .black.opacity(full ? 0.34 : 0.25), radius: full ? 12 : 8, y: full ? 5 : 2)
                    .offset(y: padding)
                    .opacity(layout.attached || surface.revealed ? 1 : 0)
                VStack(spacing: 0) {
                    // The transparent camera spacer takes the full height.
                    // Anchor both buttons to the topmost menu bar pixel.
                    HStack(alignment: .top, spacing: 0) {
                        wing(right: false, signal: signal, layout: layout)
                        Color.clear.frame(width: layout.right.minX - layout.left.maxX).allowsHitTesting(false)
                        if let item = signal.item, let file = center.file(for: item), signal.count == 1 {
                            wing(right: true, signal: signal, layout: layout)
                                .onDrag {
                                    guard center.draggable(item.id) == file else { return NSItemProvider() }
                                    return NSItemProvider(object: file as NSURL)
                                }
                                .help("拖出文件，或点按展开详情")
                        } else { wing(right: true, signal: signal, layout: layout) }
                    }
                    .frame(height: layout.compact.height, alignment: .top)
                    .scaleEffect(surface.revealed ? 1.0 : 0.84)
                    .opacity(surface.revealed ? 1 : 0)
                    if let item = signal.item {
                        expanded(item, count: signal.count)
                            .frame(width: layout.expanded.width, height: 94)
                            .opacity(full ? 1 : 0)
                            .offset(y: full || surface.reduced ? 0 : -13)
                            .allowsHitTesting(full).accessibilityHidden(!full)
                    }
                }
                .frame(width: width, height: height, alignment: .top)
                .clipShape(mask)
            }
            .frame(width: layout.canvas.width, height: layout.canvas.height, alignment: .top)
            .offset(y: layout.topGap)
            .animation(motion, value: surface.revealed)
            .animation(motion, value: full)
            .animation(motion, value: signal)
            .animation(surface.reduced ? nil : StudioPalette.touch, value: surface.zone)
            .environment(\.colorScheme, surface.light ? .light : .dark)
            .environment(\.bloomReduceMotion, surface.reduced)
            .environment(\.isStudio, true)
        }
    }

    private func wing(right: Bool, signal: NotchFeed.Signal, layout: ActivityGeometry) -> some View {
        let target = right ? layout.right : layout.left
        let pointing = surface.zone == (right ? .right : .left)
        let description = right ? (signal.playing.map { "返回" + $0.name } ?? (signal.count > 1 ? "展开最近动态" : "展开提醒详情"))
                                : "收起这条动态"
        return Button { surface.tap(right: right) } label: {
            ZStack {
                if right {
                    if let player = signal.playing {
                        if pointing, let app = NSRunningApplication(processIdentifier: player.pid),
                           app.bundleIdentifier == player.identifier, let icon = app.icon {
                            Image(nsImage: icon).resizable().frame(width: 20, height: 20).transition(cross)
                        } else if pointing {
                            Image(systemName: "play.circle.fill").font(.system(size: 15))
                                .foregroundStyle(StudioPalette.signal).transition(cross)
                        } else {
                            PlayingBars(still: surface.reduced).transition(cross)
                        }
                    } else if let event = signal.item {
                        if signal.count > 1 {
                            Text("\(signal.count)").font(.system(size: 11, weight: .bold, design: .rounded))
                                .monospacedDigit().foregroundStyle(.white).frame(width: 18, height: 18)
                                .background(StudioPalette.solid, in: Circle()).transition(cross)
                        } else {
                            NoticeSymbol(item: event, animate: true).id(event.time).transition(cross)
                                .scaleEffect(surface.reduced ? 1 : pointing ? 1.06 : signal.steady ? 0.9 : 1)
                                .opacity(signal.steady && !pointing ? 0.78 : 1)
                        }
                    }
                } else if pointing {
                    Image(systemName: "minus.circle.fill").font(.system(size: 15))
                        .foregroundStyle(StudioPalette.secondary).transition(cross)
                } else {
                    StudioMark(side: 18).transition(cross)
                }
            }
            .offset(y: layout.glyphOffsetY)
            .frame(width: target.width, height: target.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(description)
        .disabled(center.busy != nil)
    }

    @ViewBuilder private func expanded(_ item: NotchNotice, count: Int) -> some View {
        let multiple = count > 1
        let title = multiple ? "有 \(count) 条新动态" : (center.privateDisplay ? item.source + " 有新动态" : item.title)
        VStack(spacing: 10) {
            Text(center.problem ?? title).lineLimit(1).truncationMode(.tail)
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(StudioPalette.text)
                .padding(.horizontal, 19)
            HStack(spacing: 8) {
                if let other = item.secondary, !multiple {
                    action(other, primary: false) { center.perform(item, secondary: true) }
                }
                action(multiple ? "逐条查看" : item.primary, primary: true) {
                    if multiple { center.openInbox() } else { center.perform(item) }
                }
            }.disabled(center.busy != nil).padding(.horizontal, 24)
        }.padding(.bottom, 12)
    }

    private func action(_ title: String, primary: Bool, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .frame(minWidth: 104, maxWidth: 154).frame(height: 33)
                .foregroundStyle(primary ? Color.white : StudioPalette.text)
                .background(primary ? StudioPalette.solid : StudioPalette.raised, in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(StudioPress(radius: 18))
    }
}
