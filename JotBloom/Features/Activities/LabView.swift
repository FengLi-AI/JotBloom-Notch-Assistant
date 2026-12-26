#if JOTBLOOM_LAB || (DEBUG && JOTBLOOM_LOCAL_DEVELOPMENT)
import AppKit
import SwiftUI
import JotBloomCore

struct LabView: View {
    @ObservedObject var lab: InteractionLab
    @Environment(\.accessibilityReduceMotion) private var systemReduce
    @Namespace private var tabs
    private var reduce: Bool { systemReduce || lab.reduced }
    private let accent = Color(red: 0.38, green: 0.74, blue: 1)
    private let secondary = Color.white.opacity(0.63)

    var body: some View {
        VStack(spacing: 13) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    StudioMark(side: 20)
#if JOTBLOOM_LAB
                    Text("萌生").font(.system(size: 14, weight: .semibold)).fixedSize()
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "体验版")
                        .font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(secondary)
                        .fixedSize()
#else
                    Text("联动体验").font(.system(size: 14, weight: .semibold)).fixedSize()
#endif
                    Spacer(minLength: 0)
                }.frame(height: 33).overlay(LabDragArea())
                HStack(spacing: 0) {
                    ForEach(InteractionLab.Page.allCases, id: \.rawValue) { item in
                        Button { lab.page = item } label: {
                            Text(item.rawValue).font(.system(size: 12, weight: .medium))
                                .foregroundStyle(lab.page == item ? .white : secondary)
                                .frame(width: 58, height: 26)
                                .background {
                                    if lab.page == item {
                                        Capsule().fill(.white.opacity(0.14)).matchedGeometryEffect(id: "selection", in: tabs)
                                    }
                                }
                                .contentShape(Capsule())
                        }.buttonStyle(.plain)
                    }
                }.padding(3).background(.white.opacity(0.055), in: Capsule())
                LabDragArea().frame(minWidth: 6, maxWidth: 22)
                tool(lab.pinned ? "pin.fill" : "pin", label: lab.pinned ? "取消置顶" : "置于最前",
                     selected: lab.pinned, action: lab.togglePin)
                tool("arrow.counterclockwise", label: "重置模拟事件", action: lab.reset)
                tool("xmark", label: "隐藏体验台，可从萌生菜单栏右键重新打开", action: lab.hide)
            }.frame(height: 33)
#if JOTBLOOM_LAB
            screenControls
#endif
            VStack(spacing: 8) {
                switch lab.page {
                case .daily:
                    HStack(spacing: 9) {
                        Button { lab.ring() } label: {
                            HStack(spacing: 11) {
                                Image(systemName: lab.later ? "forward.fill" : "bell.fill")
                                    .font(.system(size: 18, weight: .medium))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(lab.later ? "快进到下次" : "现在提醒我").font(.system(size: 15, weight: .semibold))
                                    Text(lab.later ? "跳过 10 分钟的等待" : "给工作室回邮件").font(.system(size: 11.5))
                                        .foregroundStyle(.white.opacity(0.8))
                                }
                                Spacer()
                                Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold))
                            }.padding(.horizontal, 17).frame(maxWidth: .infinity).frame(height: 63)
                                .background(LinearGradient(colors: [Color(red: 0.05, green: 0.47, blue: 1),
                                                                   Color(red: 0.08, green: 0.34, blue: 0.94)],
                                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                                            in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                        }.buttonStyle(StudioPress(hoverFill: .white.opacity(0.08), radius: 17))
                        Button(action: lab.togglePlayer) {
                            HStack(spacing: 10) {
                                PlayingBars(still: reduce || !lab.player)
                                Text(lab.player ? "停止音波" : "模拟播放").font(.system(size: 13.5, weight: .medium))
                            }.frame(width: 151, height: 63)
                                .background((lab.player ? accent : Color.white).opacity(0.085),
                                            in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                        }.buttonStyle(StudioPress(radius: 17))
                    }
                    HStack(spacing: 8) {
                        tile("Codex", action: { lab.reply() }) { CodexSignalMark(side: 18) }
                        tile("envelope.fill","QQ 邮箱") { lab.mail() }
                        tile("square.stack.3d.up.fill","同时到达", .orange) { lab.collision() }
                        tile("arrow.down.circle.fill","发现更新") { lab.moment(.update,"萌生有新版本","查看更新","更新窗口已打开，仅模拟下载。") }
                    }
                case .replies:
                    HStack(spacing: 8) {
                        tile("timer", "立即提示") { lab.reply() }.help("已切走一段时间，回复马上出现")
                        tile(lab.pending ? "arrow.uturn.backward" : "arrow.right", lab.pending ? "立刻切回" : "刚刚切走", lab.pending ? .mint : accent) { lab.quick() }
                            .help("切走后满 2 秒才提示，期间切回可取消")
                        tile(lab.waiting ? "bell.badge.fill" : "bell", lab.waiting ? "取消等待" : "只等这次", lab.waiting ? .mint : accent) { lab.waitNext() }
                        tile("bubble.left.and.bubble.right.fill","两条对话") { lab.reply(two: true) }
                    }
                    HStack(spacing: 8) {
                        tile("hand.raised.fill",lab.requested ? "撤回请求" : "等我确认", .orange) { lab.decision() }
                        tile("rectangle.compress.vertical","停靠时确认") { lab.decision(park: true) }
                        tile("square.and.pencil","速记时来信") { lab.mail(writing: true) }
                        tile("checkmark.circle","助手完成",.mint) { lab.moment(.completed,"助手有了新结果","查看结果","已打开模拟结果。") }
                    }
                case .links:
                    HStack(spacing: 8) {
                        tile("drop.fill","复制色值",.cyan) { lab.moment(.color,"rgb(40, 173, 236)","复制 RGB","模拟复制 RGB，不改系统剪贴板。") }
                        tile("square.stack.3d.up.fill","文件成摞") { lab.moment(.stack,"已加入 3 个文件","打开中转站","已打开体验版中转站。") }
                        tile("doc.text.fill","新导出") { lab.moment(.document,"工作室 · 短片.mov","显示文件","已定位到模拟文件。真实联动可从右侧拖出。") }
                        tile("headphones","戴上耳机",.mint) { lab.moment(.device,"已切换到耳机","知道了","已收起。这次没有切换音频设备。") }
                    }
                    HStack(spacing: 8) {
                        tile("externaldrive.fill","接上硬盘") { lab.moment(.drive,"已连接 · 拍摄素材","打开目录","已打开模拟素材目录。") }
                        tile("arrow.triangle.2.circlepath","重复提醒") { lab.ring(repeating: true) }
                        tile("photo.fill", "作品生成",.mint) { lab.moment(.artwork,"ComfyUI 已生成作品","查看结果","已打开模拟作品。") }
                        tile("camera.fill","镜子",.white) { lab.mirror() }.help("使用真实镜头，首次打开先说明用途")
                    }
                }
            }.frame(height: 135)
            HStack(spacing: 7) {
                Circle().fill(accent).frame(width: 5, height: 5)
                Text(lab.status).lineLimit(1).minimumScaleFactor(0.88).font(.system(size: 12))
                    .foregroundStyle(secondary).id(lab.status).transition(.opacity)
                Spacer(minLength: 0)
            }.padding(.leading, 5).frame(height: 18).overlay(LabDragArea())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 17).frame(width: InteractionLab.size.width, height: InteractionLab.size.height)
        .background(Color(red: 0.067, green: 0.073, blue: 0.089).opacity(0.98),
                    in: RoundedRectangle(cornerRadius: 27, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 27, style: .continuous).strokeBorder(.white.opacity(0.17), lineWidth: 0.65).allowsHitTesting(false))
        .environment(\.bloomReduceMotion, reduce)
        .animation(reduce ? nil : .easeInOut(duration: 0.18), value: lab.page)
        .animation(reduce ? nil : .easeOut(duration: 0.14), value: lab.status)
    }

#if JOTBLOOM_LAB
    private var screenControls: some View {
        HStack(spacing: 9) {
            HStack(spacing: 0) {
                ForEach(LabScreen.allCases, id: \.self) { screen in
                    let selected = lab.screen == screen
                    Button {
                        lab.switchScreen(screen)
                    } label: {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(lineWidth: 1.35)
                                .frame(width: 18, height: 13)
                                .overlay(alignment: .top) {
                                    if screen == .notch {
                                        RoundedRectangle(cornerRadius: 1).frame(width: 7, height: 3.5)
                                    } else if screen == .island {
                                        Capsule().frame(width: 6, height: 2).padding(.top, 3)
                                    }
                                }
                            Text(screen.rawValue).font(.system(size: 12.5, weight: .medium)).fixedSize()
                        }
                        .foregroundStyle(selected ? .white : secondary)
                        .frame(maxWidth: .infinity).frame(height: 33)
                        .background {
                            if selected {
                                Capsule().fill(StudioPalette.solid)
                                    .matchedGeometryEffect(id: "display", in: tabs)
                            }
                        }.contentShape(Capsule())
                    }
                    .buttonStyle(StudioPress(hoverFill: .white.opacity(0.08), radius: 17))
                    .accessibilityLabel(screen.rawValue).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3).background(.white.opacity(0.055), in: Capsule())
            .animation(reduce ? nil : StudioPalette.motion, value: lab.screen)
            Button(action: lab.openNote) {
                Label("打开速记", systemImage: "square.and.pencil")
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(accent)
                    .frame(width: 105, height: 39)
                    .background(accent.opacity(0.105), in: Capsule())
            }.buttonStyle(StudioPress(radius: 20))
        }
    }
#endif

    private func tool(_ symbol: String, label: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 26).foregroundStyle(selected ? accent : secondary)
                .background(selected ? accent.opacity(0.17) : .white.opacity(0.065), in: Circle())
                .animation(reduce ? nil : StudioPalette.touch, value: selected)
        }.buttonStyle(StudioPress(radius: 14)).help(label).accessibilityLabel(label)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func tile(_ icon: String, _ text: String, _ tone: Color? = nil, action: @escaping () -> Void) -> some View {
        tile(text, action: action) {
            let symbol = Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .foregroundStyle(tone ?? accent)
            if #available(macOS 14, *), !reduce {
                symbol.contentTransition(.symbolEffect(.replace)).animation(StudioPalette.touch, value: icon)
            } else { symbol }
        }
    }

    private func tile<Artwork: View>(_ text: String, action: @escaping () -> Void,
                                     @ViewBuilder icon: () -> Artwork) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                icon().frame(height: 21)
                Text(text).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.86)
            }
            .frame(maxWidth: .infinity).frame(height: 63)
            .background(.white.opacity(0.062), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .contentShape(Rectangle())
        }.buttonStyle(StudioPress(radius: 15))
    }
}

/// A real AppKit drag target survives SwiftUI's opaque hosting hit-test.
/// Buttons and the tab switcher are deliberately outside these regions.
private struct LabDragArea: NSViewRepresentable {
    final class Handle: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            NSCursor.closedHand.push()
            defer { NSCursor.pop() }
            window.performDrag(with: event)
        }
    }
    func makeNSView(context: Context) -> Handle {
        let handle = Handle()
        handle.toolTip = "拖动体验台"
        return handle
    }
    func updateNSView(_ view: Handle, context: Context) {}
}
#endif
