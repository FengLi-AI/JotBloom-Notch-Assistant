import SwiftUI
import JotBloomCore

@MainActor
final class IslandViewModel: ObservableObject {
    @Published var stage: IslandStage = .hidden
    @Published var geometry = IslandGeometry(width: 0, height: 0, bottomRadius: 0, shoulderRadius: 0)
    @Published var content: IslandContent?
    @Published var contentStage: IslandStage = .compact
    @Published var contentVisible = false
    @Published var contentVersion = UUID()
    @Published var surfaceVisible = false
    @Published var surfaceOpacity: Double = 0
    @Published var floating = false
    @Published var studio = false
    @Published var reduced = false
    @Published var notchSize = CGSize.zero
    @Published var glowOpacity: Double = 0
    @Published var running = false
    @Published var offsetY: CGFloat = 0
    let hitRegion = IslandHitRegion()
    var onExpand: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onAction: ((IslandAction) -> Void)?
}

struct AssistantIslandView: View {
    @ObservedObject var model: IslandViewModel
    var body: some View {
        ZStack(alignment: .top) {
            if model.surfaceVisible || !model.reduced {
                if model.reduced {
                    // A stage change cross-fades fixed shapes; there is no size spring.
                    IslandSurface(geometry: model.geometry, floating: model.floating, hitRegion: model.hitRegion)
                        .id(model.stage).transition(.opacity)
                        .animation(nil, value: model.geometry)
                        .opacity(model.surfaceOpacity)
                } else {
                    IslandSurface(geometry: model.geometry, floating: model.floating, hitRegion: model.hitRegion)
                        .opacity(model.surfaceOpacity)
                }
            }
            if model.contentVisible, let content = model.content {
                Group {
                    if model.contentStage == .expanded {
                        IslandExpandedCard(content: content, studio: model.studio, onAction: { model.onAction?($0) })
                    }
                    else { compact(content) }
                }
                .id(model.contentVersion)
                .padding(.top, model.floating || split(content) ? 0 : model.notchSize.height)
                .transition(model.reduced ? .opacity : .islandContent)
            }
            if model.stage == .glow, !model.floating {
                IslandNotchRim(width: model.notchSize.width, height: model.notchSize.height)
                    .stroke(model.studio ? IslandTheme.studioRim : IslandTheme.glow, lineWidth: 1.5)
                    .opacity(model.glowOpacity)
                    .allowsHitTesting(false)
            }
            if model.running, model.stage == .hidden, !model.floating {
                Capsule().fill(model.studio ? IslandTheme.studioRim : IslandTheme.glow).frame(width: 40, height: 1.5)
                    .offset(y: model.notchSize.height).allowsHitTesting(false)
            }
        }
        .offset(y: model.offsetY)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(IslandTheme.text)
        .environment(\.colorScheme, .dark)
        .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { value in
            if value.translation.height < -24 && abs(value.translation.width) < 80 { model.onDismiss?() }
        })
    }

    private func split(_ content: IslandContent) -> Bool {
        model.studio && !model.floating && model.contentStage == .compact && content.sourceLabel != nil
    }

    private func compact(_ content: IslandContent) -> some View {
        Button { model.onExpand?() } label: {
            if split(content), let source = content.sourceLabel {
                HStack(spacing: 0) {
                    HStack(spacing: 6) {
                        IslandStatusMark(content: content, studio: true)
                        Text(source)
                    }.padding(.leading, 6).frame(maxWidth: .infinity)
                    Color.clear.frame(width: model.notchSize.width)
                    HStack(spacing: 6) {
                        Text(content.completionCount > 1 ? "\(content.completionCount) 项完成" : "已完成")
                        StudioGlyph("chevron.down", 9.5, weight: .bold)
                    }
                    .foregroundStyle(StudioPalette.signal)
                    .padding(.trailing, 5).frame(maxWidth: .infinity)
                }.font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    .frame(width: model.geometry.width, height: model.geometry.height)
                    .contentShape(Rectangle())
            } else {
            HStack(spacing: 9) {
                IslandStatusMark(content: content, studio: model.studio)
                Text(content.compactLabel).font(IslandTheme.compactFont).lineLimit(1)
                Spacer(minLength: 4)
                BloomSymbol("chevron.right", size: 12).foregroundStyle(IslandTheme.secondaryText)
            }
            .padding(.horizontal, 18).frame(width: model.geometry.width, height: model.studio && model.floating ? 44 : 40)
            .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(content.compactText + "，展开")
    }

}

private struct IslandStatusMark: View {
    let content: IslandContent
    let studio: Bool
    var body: some View {
        if studio {
            switch content.priority {
            case .received: StudioMark(side: 16)
            case .completed: StudioGlyph("checkmark.circle.fill", 17).foregroundStyle(StudioPalette.signal)
            case .failed: StudioGlyph("exclamationmark.circle", 15).foregroundStyle(IslandTheme.statusRed)
            case .reminder: StudioGlyph("bell.fill", 14).foregroundStyle(StudioPalette.attention)
            case .blocker: StudioGlyph("questionmark.bubble", 15).foregroundStyle(StudioPalette.attention)
            }
        } else { Circle().fill(IslandTheme.color(content.tone)).frame(width: 6, height: 6) }
    }
}

/// Render and measure the same intrinsic layout, including the camera's reserved area.
/// The background must end at this card's padding, not at an estimated text height.
struct IslandExpandedCard: View {
    let content: IslandContent
    var topInset: CGFloat = 0
    var studio = false
    var onAction: (IslandAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: IslandLayout.sectionSpacing) {
            HStack(spacing: 9) {
                IslandStatusMark(content: content, studio: studio)
                Text(content.title).font(studio ? .system(size: 15, weight: .semibold) : IslandTheme.titleFont).lineLimit(1)
            }
            if let body = content.body {
                Text(body).font(studio ? .system(size: 13) : IslandTheme.bodyFont).foregroundStyle(IslandTheme.secondaryText)
                    .lineSpacing(3).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !content.actions.isEmpty {
                HStack(spacing: IslandLayout.buttonSpacing) {
                    Spacer(minLength: 0)
                    ForEach(Array(content.actions.enumerated()), id: \.element.id) { index, action in
                        Button { onAction(action) } label: {
                            Text(action.title).font(IslandTheme.compactFont)
                                .lineLimit(1).padding(.horizontal, 14)
                                .frame(minWidth: 64, minHeight: IslandLayout.buttonHeight)
                                .foregroundStyle(!studio && index == content.actions.count - 1 ? IslandTheme.background : IslandTheme.text)
                                .background(index == content.actions.count - 1 ? (studio ? StudioPalette.paper : IslandTheme.text) : IslandTheme.secondaryButton,
                                            in: Capsule(style: .continuous))
                        }
                        .buttonStyle(.plain).accessibilityLabel(action.title)
                    }
                }
            }
        }
        .padding(IslandLayout.cardInset)
        .padding(.horizontal, studio ? 9 : 0)
        .padding(.top, topInset)
        .frame(width: IslandLayout.cardWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(IslandTheme.text)
        .environment(\.colorScheme, .dark)
    }
}
