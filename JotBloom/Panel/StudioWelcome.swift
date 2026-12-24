import SwiftUI
import JotBloomCore

/// The guide is available on demand. Show gestures only for the chosen display.
struct StudioWelcome: View {
    @ObservedObject var model: SettingsViewModel
    let anchor: PanelAnchor
    let start: () -> Void

    private var entry: String {
        switch anchor {
        case .notch: return "轻点刘海打开。按住下拉，移到工具上松手就能直达。"
        case .island: return "轻点菜单栏图标打开，也可以按住下拉选择工具。点底部短线切换大小。"
        case .floating: return "按住菜单栏图标下拉选择工具。拖动顶部短线移动窗口，双击短线复位。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        StudioMark(side: 27)
                        Text("使用萌生").font(.system(size: 19, weight: .semibold))
                        Spacer()
                        StudioKeycap(text: model.value.shortcut.label)
                        Text("也可以唤起").font(.system(size: 12)).foregroundStyle(StudioPalette.secondary)
                    }.padding(.bottom, 4)
                    action("rectangle.on.rectangle", "随时打开", entry)
                    action("plus", "引用与替换", "点「插入」复用剪贴板、提示词或灵感。选中文字后可直接替换，或点「问助手」引用到对话草稿。")
                    action("chevron.up", "暂时停靠", "点右上角收起，点左边继续。速记写到一半，也能在停靠时点勾保存。")
                    action("tray.and.arrow.down", "拖入收录", "拖到菜单栏的萌生图标或面板顶部，松手存灵感。也能选「追加速记」。文件只存引用。")
                    action("hand.draw", "拖出使用", "拖动速记字数或素材正文到其他应用，剪贴板保持不变。点字数打开系统共享。")
                    action("eye", "快速查看", "在「文件」中选中一项或多项，点「快速查看」逐份翻阅。")
                    action("magnifyingglass", "快速找到", "点放大镜，输入内容、工具或设置名称。试试搜「外观」。")
                    Rectangle().fill(StudioPalette.hairline).frame(height: 1)
                    Text(BloomInstall.isPreview
                         ? "体验数据与正式版分开保存。模型密钥在退出时清除。"
                         : "记录保存在本机。使用助手时，消息和必要上下文会发送给配置的模型服务。")
                        .font(.system(size: 12)).foregroundStyle(StudioPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
            }
            HStack {
                Button("查看设置") { model.finishOnboarding() }.buttonStyle(BloomButtonStyle())
                Spacer()
                Button("回到速记") {
                    model.finishOnboarding()
                    start()
                }.buttonStyle(BloomButtonStyle(primary: true))
            }
        }
        .padding(.horizontal, 26).padding(.vertical, 20)
    }

    private func action(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StudioGlyph(symbol, 14).frame(width: 20).foregroundStyle(StudioPalette.signal)
            Text(title).font(.system(size: 13.5, weight: .semibold)).fixedSize()
            Text(text).font(.system(size: 13)).lineSpacing(3).foregroundStyle(StudioPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
