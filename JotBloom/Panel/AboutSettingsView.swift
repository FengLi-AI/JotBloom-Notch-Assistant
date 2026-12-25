import JotBloomCore
import SwiftUI

struct AboutSettingsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.isStudio) private var studio
    @ObservedObject private var updater = StudioUpdater.shared
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            card {
                if studio {
                    HStack(spacing: 11) {
                        StudioMark(side: 29)
                        Text("萌生").font(.system(size: 24, weight: .semibold))
                        Text("JotBloom").font(.system(size: 17, weight: .medium)).foregroundStyle(StudioPalette.secondary)
                    }.padding(.bottom, 7)
                } else {
                    BloomActionLabel(title: "萌生 · JotBloom", symbol: "leaf").font(BloomTypography.font(22, role: .label))
                        .foregroundStyle(BloomTheme.text)
                }
                HStack(spacing: 8) {
#if JOTBLOOM_POLISH
                    Text(BloomInstall.workspace == .lab ? "联动体验版" : "2.0 精修版")
                        .font(.system(size: 12.5, weight: .semibold)).bloomLinkTone()
#endif
                    Text("版本 \(version) · 构建号 \(build)").font(BloomTypography.font(11.5)).foregroundStyle(BloomTheme.muted)
                    Spacer()
                    Button("产品官网 ↗") { visit("https://fengli-ai.github.io/JotBloom-Notch-Assistant/") }
                        .font(.system(size: 12)).buttonStyle(.plain).bloomLinkTone()
                }
                Divider()
                Toggle("每天检查更新", isOn: Binding(get: { updater.daily }, set: updater.setDaily))
                    .font(BloomTypography.font(13, role: .label)).toggleStyle(.switch).controlSize(.small)
                Text("仅检查 GitHub 正式发布页。确认下载后，校验通过会自动打开安装包。")
                    .font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(updater.checking ? "正在检查…" : "检查最新版本") { updater.check() }
                        .disabled(updater.checking).buttonStyle(BloomButtonStyle())
                    if updater.latest != nil {
                        Button("查看更新") { updater.present() }.buttonStyle(BloomButtonStyle())
                    }
                    Button("发布页 ↗") { openURL(ReleaseChecker.releasesURL) }.buttonStyle(BloomButtonStyle())
                }
                if !updater.message.isEmpty {
                    Text(updater.message).font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
#if JOTBLOOM_POLISH
            Text("独立资料库。首次提供的剪贴板、文件和对话都是本地示例，清空后不会自动补回。")
                .font(BloomTypography.font(12)).foregroundStyle(BloomTheme.muted)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
#endif
            card {
                Text("作者").font(BloomTypography.font(13, role: .label))
                Text("李烽立｜Li Fengli").font(BloomTypography.font(13))
                contact("邮箱", "qq204407676@gmail.com", url: "mailto:qq204407676@gmail.com")
                contact("微信", "feNgL1999_")
                contact("小红书", "FengLiAi · 个人主页 ↗", url: "https://www.xiaohongshu.com/user/profile/69b6dd97000000003303a64d")
                Text("遇到 Bug 或有功能建议，欢迎通过以上方式联系作者。谢谢你帮助萌生变得更好。")
                    .font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func visit(_ address: String) { if let url = URL(string: address) { openURL(url) } }
    private func contact(_ label: String, _ value: String, url: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
            if let url {
                Button { visit(url) } label: {
                    Text(value).font(BloomTypography.font(12)).bloomLinkTone()
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }.buttonStyle(.plain)
            } else {
                Text(value).font(BloomTypography.font(12)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(BloomSurface(color: BloomTheme.well))
    }
}
