import AppKit
import JotBloomCore
import SwiftUI

struct GlobalSearchRow: View {
    let result: GlobalSearchResult
    let isSelected: Bool
    let isCopied: Bool
    let onActivate: () -> Void

    @Environment(\.bloomExpanded) private var expanded
    @Environment(\.isStudio) private var studio
    @State private var isHovering = false

    var body: some View {
        Button(action: onActivate) {
            HStack(spacing: 8) {
                BloomSymbol(symbolName)
                    .font(BloomTypography.font(16))
                    .foregroundColor(studio ? StudioPalette.signal : primaryColor)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                Text(attributedText)
                    .modifier(BloomType(size: expanded ? 14 : studio ? 13 : 12))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(isCopied ? "已复制" : studio && isHovering ? actionName : relativeTime)
                    .font(BloomTypography.font(11))
                    .foregroundColor(studio && isHovering ? StudioPalette.signal : secondaryColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity).frame(height: studio ? 39 : expanded ? 58 : 48)
        .background {
            RoundedRectangle(cornerRadius: studio ? 11 : expanded ? 20 : 14, style: .continuous)
                .fill(backgroundColor)
                .padding(.horizontal, 1)
        }
        .contentShape(Rectangle())
        .help(result.displayText)
        .accessibilityLabel(result.accessibilityContext)
        .accessibilityHint(actionHint)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .onHover { isHovering = $0 }
    }

    private var attributedText: AttributedString {
        var output = AttributedString()
        for segment in result.segments {
            var part = AttributedString(segment.text)
            part.foregroundColor = primaryColor
            if studio && segment.isHighlighted {
                part.backgroundColor = StudioPalette.signal.opacity(0.16)
                part.foregroundColor = StudioPalette.signal
            } else if segment.isHighlighted {
                part.backgroundColor = isSelected
                    ? BloomTheme.primary
                    : BloomTheme.blue.opacity(0.2)
                if isSelected {
                    part.foregroundColor = BloomTheme.text
                }
            }
            output.append(part)
        }
        return output
    }

    private var symbolName: String {
        if studio {
            switch result.source {
            case .inspiration: return "lightbulb"
            case .clipboard: return "clipboard"
            case .prompt: return "text.quote"
            }
        }
        switch result.leadingKind {
        case .text:
            return "text.alignleft"
        case .link:
            return "link"
        case .inspiration:
            return "tray.full"
        }
    }

    private var backgroundColor: Color {
        if isSelected {
            return studio ? StudioPalette.selection : BloomTheme.selected
        }
        if isHovering {
            return studio ? StudioPalette.well : BloomTheme.well
        }
        return .clear
    }

    private var primaryColor: Color {
        studio ? StudioPalette.text : BloomTheme.text
    }

    private var secondaryColor: Color {
        studio ? StudioPalette.secondary : isSelected ? BloomTheme.text : BloomTheme.muted
    }

    private var actionName: String {
        switch result.source {
        case .inspiration: return "打开灵感"
        case .clipboard: return "复制"
        case .prompt: return "打开提示词"
        }
    }

    private var actionHint: String {
        switch result.source {
        case .clipboard:
            return "复制并收起面板"
        case .inspiration:
            return "打开灵感详情"
        case .prompt:
            return "打开提示词"
        }
    }

    private var relativeTime: String {
        SavedTime.text(result.timestampUTCms)
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()
}
