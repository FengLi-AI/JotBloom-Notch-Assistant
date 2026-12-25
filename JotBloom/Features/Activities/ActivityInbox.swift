import SwiftUI
import JotBloomCore

struct WaitForResultButton: View {
    @ObservedObject var center: StudioActivityCenter
    let taskID: String
    var body: some View {
        let waiting = center.awaiting.contains(taskID)
        Button {
            if waiting { center.awaiting.remove(taskID) }
            else { center.awaiting.insert(taskID) }
        } label: {
            Label(waiting ? "正在等这次 · 取消" : "只等这次", systemImage: waiting ? "bell.badge.fill" : "bell")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(StudioPalette.signal).padding(.horizontal, 10).frame(height: 29)
                .background(waiting ? StudioPalette.selection : StudioPalette.well, in: Capsule())
        }.buttonStyle(StudioPress(radius: 15))
            .help("结束时多留 2 秒，只对本次任务生效")
    }
}

struct ActivityDot: View {
    @ObservedObject var center: StudioActivityCenter
    var body: some View {
        Circle().fill(StudioPalette.signal).frame(width: 6, height: 6)
            .opacity(center.unread ? 1 : 0).accessibilityHidden(true)
    }
}

struct ActivityListLink: View {
    @ObservedObject var center: StudioActivityCenter
    var body: some View {
        if !center.inbox.isEmpty {
            Button { center.openInbox() } label: {
                HStack(spacing: 8) {
                    StudioGlyph("bell", 13).foregroundStyle(StudioPalette.signal)
                    Text("最近动态").font(.system(size: 13, weight: .semibold))
                    ActivityDot(center: center)
                    Spacer()
                    Text("\(center.inbox.count)").monospacedDigit()
                    StudioGlyph("chevron.right", 11)
                }.foregroundStyle(StudioPalette.secondary).padding(.horizontal, 12)
                    .frame(height: 36).contentShape(Rectangle())
            }.buttonStyle(StudioPress(radius: 12))
        }
    }
}

struct ActivityInbox: View {
    @ObservedObject var center: StudioActivityCenter
    var capHeight: CGFloat
    @Environment(\.bloomReduceMotion) private var reduce

    var body: some View {
        ZStack {
            if center.inboxOpen {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Button { center.closeInbox() } label: {
                            HStack(spacing: 7) {
                                StudioGlyph("chevron.left", 13, weight: .semibold)
                                Text("最近动态").font(.system(size: 14, weight: .semibold))
                            }.padding(.horizontal, 11).frame(height: 32)
                        }.buttonStyle(StudioPress(radius: 16))
                        Spacer()
                        Button("清理记录") { center.clearSeen() }
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(StudioPalette.secondary)
                            .buttonStyle(StudioPress(radius: 14))
                            .help("保留提醒、待确认事项和更新")
                    }.padding(.leading, 12).padding(.trailing, 22).frame(height: capHeight)
                    if let problem = center.problem {
                        Text(problem).foregroundStyle(StudioPalette.attention).padding(.horizontal, 24)
                    }
                    if center.inbox.isEmpty {
                        VStack(spacing: 10) {
                            StudioGlyph("bell", 23).foregroundStyle(StudioPalette.signal)
                            Text("还没有新动态").font(.system(size: 15, weight: .semibold))
                            Text("错过的提醒和回复会留在这里，退出萌生后清空动态记录。")
                                .font(.system(size: 12)).foregroundStyle(StudioPalette.secondary)
                        }.padding(.bottom, 26).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        StudioScroll {
                            LazyVStack(spacing: 8) {
                                ForEach(center.inbox) { item in row(item) }
                            }.padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 22)
                        }
                    }
                }.foregroundStyle(StudioPalette.text)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(StudioPalette.shell)
                    .contentShape(Rectangle())
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(center.inboxOpen)
        .animation(reduce ? nil : .easeOut(duration: 0.15), value: center.inboxOpen)
    }

    private func row(_ item: NotchNotice) -> some View {
        HStack(spacing: 12) {
            NoticeSymbol(item: item).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.source)
                    Text(item.time, style: .time).monospacedDigit()
                }.font(.system(size: 11, weight: .medium)).foregroundStyle(StudioPalette.tertiary)
                Text(center.privateDisplay ? "有新动态" : item.title)
                    .font(.system(size: 14, weight: .medium)).lineLimit(2)
                if !item.detail.isEmpty && !center.privateDisplay {
                    Text(item.detail).lineLimit(1).font(.system(size: 11.5)).foregroundStyle(StudioPalette.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let secondary = item.secondary { button(secondary, item: item, secondary: true) }
            button(item.primary, item: item, secondary: false)
        }
        .padding(.vertical, 11).padding(.horizontal, 14)
        .background(StudioPalette.well, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .disabled(center.busy != nil)
    }

    private func button(_ label: String, item: NotchNotice, secondary: Bool) -> some View {
        Button { center.perform(item, secondary: secondary) } label: {
            Text(label).lineLimit(1).font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 11).frame(height: 30)
                .foregroundStyle(secondary ? StudioPalette.secondary : StudioPalette.signal)
                .background(secondary ? .clear : StudioPalette.selection, in: Capsule())
        }.buttonStyle(StudioPress(radius: 15)).fixedSize()
    }
}
