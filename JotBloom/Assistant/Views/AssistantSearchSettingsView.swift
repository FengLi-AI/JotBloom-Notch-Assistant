import JotBloomCore
import SwiftUI

struct AssistantSearchSettingsView: View {
    let coordinator: AssistantCoordinator
    @ObservedObject var settings: AssistantAgentSettings
    var pinned: AssistantSearchEngine?
    var interaction: ((Bool) -> Void)?
    var onKeyEditing: ((Bool) -> Void)?
    @FocusState private var keyFocused: Bool
    @State private var draft = ""
    @State private var status = ""
    @State private var preview: [AssistantSearchHit] = []
    @State private var busy = false
    private var engine: AssistantSearchEngine { pinned ?? settings.searchEngine }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("联网搜索").font(BloomTypography.font(16, role: .label))
            if let pinned {
                Text("本任务使用" + pinned.title)
            } else {
                Picker("搜索服务", selection: $settings.searchEngine) {
                    ForEach(AssistantSearchEngine.allCases, id: \.self) { Text($0.title).tag($0) }
                }.disabled(busy)
            }
            SecureField("搜索服务的 API Key", text: $draft).textFieldStyle(.roundedBorder).disabled(busy)
                .focused($keyFocused)
                .onChange(of: keyFocused) { if $0 { onKeyEditing?(true) } }
                .onChange(of: draft.isEmpty) { if !$0 { onKeyEditing?(true) } }
            HStack {
                Button("保存 Key") {
                    let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    perform { store in
                        guard !key.isEmpty, key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { throw SettingsError.missingKey }
                        try await store.write(key, slot: .main)
                        return BloomInstall.isPreview ? "搜索密钥仅本次运行有效。" : "搜索 Key 已保存到本机钥匙串。"
                    }
                }.disabled(draft.isEmpty)
                if !BloomInstall.isPreview {
                    Button("重新授权") {
                        perform { store in try await store.authorize(.main) == nil ? "尚未配置搜索 Key。" : "钥匙串已授权。" }
                    }
                }
                Button("移除 Key") {
                    perform { store in try await store.remove(.main); return "已移除搜索 Key。" }
                }
            }.buttonStyle(BloomButtonStyle()).disabled(busy)
            if pinned == nil {
                Button("测试搜索服务") {
                    let selected = engine
                    perform { store in
                        let results = try await AssistantWebSearch(engine: selected, credentials: store).search("小云雀 官网")
                        preview = Array(results.prefix(3))
                        return results.isEmpty ? "\(selected.title)已响应，这次没有返回可用链接。" : "\(selected.title)返回了 \(results.count) 条结果。"
                    }
                }.buttonStyle(BloomButtonStyle()).disabled(busy || !draft.isEmpty)
                Text("测试使用已保存的 Key 查询“小云雀 官网”，会使用一次搜索额度。")
                    .font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
            }
            Text(status).font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
            ForEach(preview, id: \.url) { hit in
                if let url = URL(string: hit.url) {
                    VStack(alignment: .leading, spacing: 3) {
                        Link(hit.title, destination: url)
                        Text(url.host ?? hit.url).font(.caption)
                        if !hit.snippet.isEmpty { Text(hit.snippet).lineLimit(2) }
                    }.font(BloomTypography.font(11))
                }
            }
            Text("允许联网的任务可以将关键词发给所选服务。搜索额度和费用由该服务账户承担。")
                .font(BloomTypography.font(11)).foregroundStyle(BloomTheme.muted)
        }.padding(16).modifier(BloomSurface(color: BloomTheme.well))
        .task(id: engine) {
            let selected = engine
            draft = ""; status = ""; preview = []
            onKeyEditing?(keyFocused)
            guard let store = coordinator.searchCredentials[selected] else { status = "当前环境未连接搜索设置。"; return }
            do {
                let saved = try await store.readWithoutInteraction(.main) != nil
                if !Task.isCancelled { status = saved ? "已配置\(selected.title)的搜索 Key。" : "尚未配置\(selected.title)的搜索 Key。" }
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }

    private func perform(_ operation: @escaping (any CredentialStoring) async throws -> String) {
        guard !busy, let store = coordinator.searchCredentials[engine] else { return }
        preview = []; status = "正在处理…"
        busy = true
        interaction?(true)
        Task {
            defer { busy = false; interaction?(false) }
            do { status = try await operation(store); draft = ""; onKeyEditing?(false) }
            catch { status = error.localizedDescription }
        }
    }
}
