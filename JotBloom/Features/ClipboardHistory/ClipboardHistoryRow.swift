import AppKit
import JotBloomCore
import SwiftUI

struct ClipboardHistoryRow: View {
    let item: ClipboardItem
    let thumbnailURL: URL?
    let isImageUnavailable: Bool
    let isSelected: Bool
    let didCopyWithCommand: Bool
    let onSelect: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    var onCopyWithoutCollapse: () -> Void = {}
    var imageForDrag: (@MainActor () async throws -> Data)?
    var onSavePrompt: () -> Void = {}
    var onSaveInspiration: () -> Void = {}
    var isSaving = false
    var cardHeight: CGFloat = 96
    var compact = true
    var detailProgress: CGFloat = 0
    @Environment(\.isStudio) private var studio
    @State private var isHovering = false

    private var compactSmall: Bool { compact && cardHeight < 80 }
    private var actionSize: CGFloat { compactSmall ? 20 : 24 }

    var body: some View {
        if studio { studioClip }
        else { classic }
    }

    private var transfer: StudioHandoff {
        if item.contentType == .image {
            return StudioHandoff(text: nil, symbol: "photo", enabled: !isImageUnavailable, png: imageForDrag)
        }
        return StudioHandoff(text: item.textContent, symbol: "clipboard")
    }

    private var studioClip: some View {
        ZStack(alignment: .bottomTrailing) {
            Button { onSelect(); onCopy() } label: {
                VStack(alignment: .leading, spacing: 3) {
                    studioPreview.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    HStack(spacing: 7) {
                        if didCopyWithCommand {
                            Text("已复制").font(.system(size: 12, weight: .medium)).foregroundStyle(StudioPalette.signal)
                        } else {
                            sourceLabel
                            Text(BloomListLayout.time(item.copiedAtUTCms))
                                .font(.system(size: 11)).foregroundStyle(StudioPalette.tertiary)
                                .fixedSize()
                        }
                    }.lineLimit(1).padding(.trailing, 60).frame(height: 22)
                }
                .padding(.horizontal, 13).padding(.top, 9).padding(.bottom, 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .modifier(transfer)
            }.buttonStyle(BloomLibraryPressStyle()).disabled(isImageUnavailable)
                .overlay(BloomSecondaryClick { if !isImageUnavailable { onSelect(); onCopyWithoutCollapse() } })
                .help(primaryText + "\n" + SavedTime.text(item.copiedAtUTCms))
                .accessibilityLabel("复制，" + primaryText)
            HStack(spacing: 2) {
                StudioTool(title: "复制并保留面板", symbol: didCopyWithCommand ? "checkmark" : "doc.on.doc",
                           active: didCopyWithCommand, size: 28, action: onCopyWithoutCollapse)
                    .disabled(isImageUnavailable)
                BloomRowMenu(title: "剪贴板记录的更多操作", size: 28) {
                    Button(item.isFavoritedToPrompt ? "已保存到提示词" : "保存到提示词", action: onSavePrompt)
                        .disabled(item.contentType == .image || isSaving)
                    Button("保存到灵感", action: onSaveInspiration)
                        .disabled(item.contentType == .image || isSaving)
                    Divider()
                    Button("删除剪贴板记录", role: .destructive, action: onDelete)
                }
            }.padding(.bottom, 3).padding(.trailing, 6)
        }
        .frame(height: cardHeight)
        .modifier(BloomLibraryCard(selected: isSelected, hovered: isHovering, selectionStyle: .interaction))
        .onHover { isHovering = $0 }
        .bloomMeasure("clipboardCard.\(item.id)")
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    @ViewBuilder private var studioPreview: some View {
        if item.contentType == .image {
            preview
        } else if let swatch {
            HStack(spacing: 10) {
                Circle().fill(swatch).frame(width: 30, height: 30)
                    .overlay(Circle().strokeBorder(StudioPalette.text.opacity(0.18), lineWidth: 1))
                Text(primaryText).font(.system(size: 15, weight: .medium, design: .monospaced))
            }
        } else if item.contentType == .link, let link = URL(string: primaryText), let host = link.host {
            HStack(spacing: 9) {
                StudioGlyph("link", 14, weight: .semibold).foregroundStyle(StudioPalette.signal)
                    .frame(width: 32, height: 32).background(StudioPalette.selection, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(host).font(.system(size: 13.5, weight: .semibold))
                    Text(primaryText).font(.system(size: 11.5)).truncationMode(.middle)
                        .foregroundStyle(StudioPalette.secondary)
                }
            }.lineLimit(1)
        } else {
            Text(String(primaryText.prefix(220)))
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(StudioPalette.text)
                .lineSpacing(2).lineLimit(2).multilineTextAlignment(.leading)
        }
    }

    private var swatch: Color? {
        guard let text = item.textContent, text.first == "#", text.utf8.count == 7,
              text.dropFirst().allSatisfy(\.isHexDigit), let rgb = UInt32(text.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { onSelect(); onCopy() } label: {
                VStack(alignment: .leading, spacing: 6 * detailProgress) {
                        HStack(spacing: 5) {
                            sourceLabel
                            Spacer(minLength: 0)
                            if item.contentType != .text {
                                Text(item.contentType == .image ? "图片" : "链接")
                                    .font(BloomTypography.font(studio ? 11 : 10)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
                            }
                        }.frame(height: 14 * detailProgress).clipped().opacity(detailProgress)
                            .accessibilityHidden(detailProgress < 1)
                    preview.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }.buttonStyle(BloomLibraryPressStyle()).disabled(isImageUnavailable)
                .overlay(BloomSecondaryClick { if !isImageUnavailable { onSelect(); onCopyWithoutCollapse() } })
                .help(primaryText + "\n" + SavedTime.text(item.copiedAtUTCms))
            HStack(spacing: 2) {
                ZStack(alignment: .leading) {
                    sourceLabel.opacity(max(0, 1 - detailProgress * 2))
                        .accessibilityHidden(detailProgress >= 0.5)
                    Text(didCopyWithCommand ? "已复制" : BloomListLayout.time(item.copiedAtUTCms))
                        .font(BloomTypography.font(studio ? 11 : 10)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
                        .help(SavedTime.text(item.copiedAtUTCms))
                        .opacity(max(0, detailProgress * 2 - 1))
                        .accessibilityHidden(detailProgress < 0.5)
                }
                Spacer(minLength: 0)
                BloomIconButton(title: "复制并保留面板", symbol: didCopyWithCommand ? "checkmark" : "doc.on.doc", active: didCopyWithCommand, size: actionSize, action: onCopyWithoutCollapse)
                    .disabled(isImageUnavailable)
                BloomRowMenu(title: "剪贴板记录的更多操作", size: actionSize) {
                    Button(item.isFavoritedToPrompt ? "已保存到提示词" : "保存到提示词", action: onSavePrompt)
                        .disabled(item.contentType == .image || isSaving)
                    Button("保存到灵感", action: onSaveInspiration)
                        .disabled(item.contentType == .image || isSaving)
                    Divider()
                    Button("删除剪贴板记录", role: .destructive, action: onDelete)
                }
            }.frame(height: actionSize)
        }.padding(studio ? 10 : compactSmall ? 6 : 8).frame(height: cardHeight)
            .modifier(BloomLibraryCard(selected: isSelected, hovered: isHovering, selectionStyle: .interaction))
            .onHover { isHovering = $0 }
            .bloomMeasure("clipboardCard.\(item.id)")
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(primaryText)，来源 \(item.sourceApplication.name ?? "未知应用")")
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var sourceLabel: some View {
        HStack(spacing: 4) {
            BloomApplicationIcon(bundleIdentifier: item.sourceApplication.bundleIdentifier)
            Text(item.sourceApplication.name ?? "未知应用")
                .font(BloomTypography.font(studio ? 11 : 10)).foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted).lineLimit(1)
            if item.isFavoritedToPrompt { BloomSymbol("text.badge.star", size: 10).foregroundStyle((studio ? StudioPalette.signal : BloomTheme.blue)) }
        }.help("来源：\(item.sourceApplication.name ?? "未知应用")")
    }

    @ViewBuilder private var preview: some View {
        if item.contentType == .image {
            GeometryReader { bounds in
                if let thumbnailURL, let image = NSImage(contentsOf: thumbnailURL) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .background(BloomTheme.surface, in: RoundedRectangle(cornerRadius: 5))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                } else {
                    HStack(spacing: 6) {
                        BloomSymbol("photo", size: 18)
                        Text(isImageUnavailable ? "图片不可用" : "图片")
                            .font(BloomTypography.font(11))
                    }.foregroundStyle(studio ? StudioPalette.secondary : BloomTheme.muted)
                        .frame(width: bounds.size.width, height: bounds.size.height)
                }
            }
        } else {
            Text(primaryText).font(BloomTypography.font(studio ? 13 : compactSmall ? 11 : 12))
                .foregroundStyle(studio ? StudioPalette.text : BloomTheme.text).lineSpacing(studio ? 3 : 2)
                .lineLimit(compact ? (cardHeight >= 110 ? 3 : 2) : 5)
                .fixedSize(horizontal: false, vertical: compactSmall)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var primaryText: String {
        switch item.contentType {
        case .text, .link:
            let text = item.textContent ?? ""
            return text.allSatisfy(\.isWhitespace) ? "空白文本" : text
        case .image:
            if isImageUnavailable { return "图片不可用" }
            guard let width = item.imageWidthPixels, let height = item.imageHeightPixels else { return "图片" }
            return "图片 \(width) × \(height)"
        }
    }
}
