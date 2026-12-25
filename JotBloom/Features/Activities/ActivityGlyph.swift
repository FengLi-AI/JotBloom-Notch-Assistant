import JotBloomCore
import SwiftUI

extension NotchNotice {
    var isCodex: Bool { kind == .reply && source == "Codex" }

    var symbol: String {
        switch kind {
        case .reminder: return "bell.fill"
        case .decision: return "hand.raised.fill"
        case .completed: return "checkmark.circle"
        case .failed: return "exclamationmark.circle.fill"
        case .reply: return "ellipsis.bubble.fill"
        case .mail: return "envelope.fill"
        case .update: return "arrow.down.circle.fill"
        case .document: return "doc.text.fill"
        case .stack: return "square.stack.3d.up.fill"
        case .color: return "drop.fill"
        case .device: return "headphones"
        case .recording: return "video.fill"
        case .drive: return "externaldrive.fill"
        case .artwork: return "photo.fill"
        }
    }

    var tint: Color {
        if let color {
            return Color(.sRGB, red: Double((color >> 16) & 255) / 255,
                         green: Double((color >> 8) & 255) / 255, blue: Double(color & 255) / 255)
        }
        switch kind {
        case .decision, .failed: return StudioPalette.attention
        case .completed, .recording, .artwork, .device:
            return BloomTheme.adaptive(dark: (71, 220, 181), light: (0, 128, 105))
        default: return StudioPalette.signal
        }
    }
}

/// The same symbol has a different visual mass at 15 pt depending on how
/// much of its bounding box is ink. Corrections only affect the artwork.
struct NoticeSymbol: View {
    let item: NotchNotice
    var size: CGFloat = 15
    var animate = false
    @Environment(\.bloomReduceMotion) private var reduce
    @State private var arrived = false

    private var settled: Bool { !animate || reduce || arrived }
    private var metrics: (points: CGFloat, x: CGFloat, y: CGFloat) {
        switch item.kind {
        case .mail: return (13, 0, 0)
        case .document: return (14, 0, -0.25)
        case .device: return (14, 0, 0)
        case .decision: return (14, -0.5, -0.75)
        case .color: return (15, 0, -0.75)
        case .stack: return (14, 0, -0.25)
        case .artwork, .drive: return (13, 0, -0.5)
        case .reminder: return (14, 0, -0.5)
        case .recording: return (13, 0.5, 0)
        case .reply: return (13.5, 0, 0.5)
        default: return (14.5, 0, 0)
        }
    }

    var body: some View {
        Group {
            if item.isCodex {
                CodexSignalMark(side: size + 2, settled: settled)
            } else {
                artwork
                    .font(.system(size: metrics.points * size / 15, weight: .semibold))
                    .foregroundStyle(item.tint)
                    .offset(x: metrics.x, y: metrics.y)
            }
        }
        .frame(width: size + 7, height: size + 7)
        .accessibilityHidden(true)
        .task(id: reduce) {
            guard animate, !arrived else { return }
            guard !reduce else { arrived = true; return }
            // The first frames of the reveal are hidden behind the camera.
            // A one-shot effect should play after the symbol clears the edge.
            do { try await Task.sleep(nanoseconds: item.kind == .mail ? 235_000_000 : 110_000_000) }
            catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.28)) { arrived = true }
        }
    }

    @ViewBuilder private var artwork: some View {
        if item.kind == .color {
            let drop = Image(systemName: "drop.fill")
            drop.foregroundStyle(StudioPalette.text.opacity(0.22))
                .overlay {
                    drop.foregroundStyle(item.tint)
                        .mask(alignment: .bottom) {
                            Rectangle().scaleEffect(x: 1, y: settled ? 1 : 0, anchor: .bottom)
                        }
                }
                .overlay {
                    Image(systemName: "drop").fontWeight(.regular)
                        .foregroundStyle(StudioPalette.text.opacity(0.46))
                }
        } else if !animate || reduce {
            Image(systemName: item.symbol)
        } else if #available(macOS 14, *) {
            animated
        } else {
            Image(systemName: item.symbol)
                .offset(y: settled ? 0 : -2)
                .rotationEffect(.degrees(settled || item.kind != .reminder ? 0 : -16))
        }
    }

    @available(macOS 14, *)
    @ViewBuilder private var animated: some View {
        let symbol = Image(systemName: item.symbol)
        switch item.kind {
        case .reminder, .decision, .failed:
            if #available(macOS 15, *) {
                symbol.symbolEffect(.wiggle.byLayer, options: .nonRepeating.speed(1.45), value: arrived)
            } else {
                symbol.symbolEffect(.bounce, options: .speed(1.35), value: arrived)
            }
        case .mail:
            let envelope = Image(systemName: arrived ? "envelope.fill" : "envelope.open.fill")
            if #available(macOS 15, *) {
                envelope.contentTransition(.symbolEffect(.replace.magic(fallback: .downUp)))
            } else { envelope.contentTransition(.symbolEffect(.replace)) }
        case .stack, .reply:
            symbol.symbolEffect(.variableColor.cumulative.dimInactiveLayers,
                                options: .nonRepeating.speed(2), value: arrived)
                .background { symbol.opacity(0.42) }
        case .completed:
#if compiler(>=6.2)
            if #available(macOS 26, *) {
                symbol.symbolEffect(.drawOn.byLayer, options: .speed(1.45), isActive: !arrived)
                    .background { Image(systemName: "circle").opacity(0.35) }
            } else {
                symbol.symbolEffect(.bounce.up.byLayer, options: .speed(1.35), value: arrived)
            }
#else
            symbol.symbolEffect(.bounce.up.byLayer, options: .speed(1.35), value: arrived)
#endif
        case .artwork:
            symbol.symbolEffect(.bounce.up.byLayer, options: .speed(1.35), value: arrived)
        case .document:
            // Keep the silhouette visible while the lines develop.
            let image = Image(systemName: arrived ? item.symbol : "doc.fill")
            if #available(macOS 15, *) {
                image.contentTransition(.symbolEffect(.replace.magic(fallback: .offUp)))
            } else { image.contentTransition(.symbolEffect(.replace)) }
        case .update, .device:
            symbol.symbolEffect(.bounce.down.byLayer, options: .speed(1.32), value: arrived)
        case .drive, .recording, .color:
            symbol.symbolEffect(.pulse.byLayer, options: .nonRepeating.speed(2), value: arrived)
                .background { symbol.opacity(0.28) }
        }
    }
}

/// A small vector rendering of the Codex terminal mark. Keep its prompt
/// legible without an outer app tile. Only the prompt moves on arrival.
struct CodexSignalMark: View {
    var side: CGFloat
    var settled = true

    var body: some View {
        ZStack {
            Path { path in
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: x * side, y: y * side) }
                path.move(to: point(0.19, 0.19))
                path.addCurve(to: point(0.61, 0.065), control1: point(0.255, -0.006), control2: point(0.46, -0.06))
                path.addCurve(to: point(0.932, 0.39), control1: point(0.811, 0.018), control2: point(0.984, 0.197))
                path.addCurve(to: point(0.81, 0.81), control1: point(1.06, 0.54), control2: point(1.006, 0.745))
                path.addCurve(to: point(0.39, 0.935), control1: point(0.745, 1.006), control2: point(0.54, 1.06))
                path.addCurve(to: point(0.068, 0.61), control1: point(0.189, 0.982), control2: point(0.016, 0.803))
                path.addCurve(to: point(0.19, 0.19), control1: point(-0.06, 0.46), control2: point(-0.006, 0.255))
                path.closeSubpath()
            }.fill(LinearGradient(colors: [Color(red: 0.72, green: 0.66, blue: 1),
                                            Color(red: 0.33, green: 0.53, blue: 1),
                                            Color(red: 0.21, green: 0.23, blue: 0.98)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
            Path { path in
                path.move(to: .init(x: side * 0.275, y: side * 0.365))
                path.addLine(to: .init(x: side * 0.36, y: side * 0.505))
                path.addLine(to: .init(x: side * 0.275, y: side * 0.645))
                path.move(to: .init(x: side * 0.495, y: side * 0.645))
                path.addLine(to: .init(x: side * 0.735, y: side * 0.645))
            }.trim(from: 0, to: settled ? 1 : 0.02)
                .stroke(.white, style: StrokeStyle(lineWidth: side * 0.092, lineCap: .round, lineJoin: .round))
        }
        .frame(width: side, height: side)
    }
}
