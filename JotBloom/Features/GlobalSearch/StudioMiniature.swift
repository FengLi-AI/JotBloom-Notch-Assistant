import JotBloomCore
import SwiftUI

/// Tiny objects for the six-place launcher. Each movement is driven by
/// selection, without an idle animation or a separate timer.
struct StudioMiniature: View {
    let slot: PanelSlot
    let active: Bool

    private let ice = Color(red: 0.79, green: 0.95, blue: 1)
    private let sky = Color(red: 0.22, green: 0.78, blue: 1)
    private let ocean = Color(red: 0.025, green: 0.37, blue: 0.99)
    private let iris = Color(red: 0.31, green: 0.25, blue: 0.97)
    private let edge = Color.white.opacity(0.55)

    var body: some View {
        Group {
            switch slot {
            case .clipboard: clipboard
            case .prompts: prompts
            case .fileShelf: tray
            case .chat: assistant
            default: EmptyView()
            }
        }
        .frame(width: 34, height: 30)
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1.5)
    }

    private func enamel(_ colors: Color...) -> LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private func sheet(_ width: CGFloat, _ height: CGFloat, _ radius: CGFloat, _ paint: LinearGradient) -> some View {
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return outline.fill(paint)
            .overlay(outline.strokeBorder(edge, lineWidth: 0.65))
            .frame(width: width, height: height)
    }

    private var clipboard: some View {
        ZStack {
            sheet(22, 25, 5, enamel(sky, ocean, iris))
            sheet(17.5, 20, 3, enamel(.white, ice))
                .overlay {
                    VStack(alignment: .leading, spacing: 2.2) {
                        ForEach(0..<3, id: \.self) { line in
                            Capsule().fill(ocean.opacity(line == 0 ? 0.84 : 0.45))
                                .frame(width: line == 2 ? 7 : 11, height: 1.5)
                        }
                    }.offset(y: 1)
                }
                .shadow(color: iris.opacity(0.35), radius: 1, y: 1)
                .rotationEffect(.degrees(active ? 11 : 0), anchor: .bottom)
                .offset(x: active ? 2 : 0, y: active ? -2 : 0.5)
            ZStack {
                Circle().fill(enamel(.white, ice, sky)).frame(width: 6, height: 6)
                    .overlay(Circle().fill(ocean).frame(width: 2.5, height: 2.5))
                    .offset(y: -2.5)
                sheet(12, 4.5, 1.75, enamel(.white, ice, sky))
            }.shadow(color: ocean.opacity(0.58), radius: 0.7, y: 0.9)
                .offset(y: active ? -12 : -10)
        }
        .rotationEffect(.degrees(active ? -8 : -3))
        .offset(y: 1)
    }

    private var prompts: some View {
        ZStack {
            sheet(22, 19, 6, enamel(ice, sky, ocean))
                .rotationEffect(.degrees(active ? 18 : 9))
                .offset(x: active ? 6.5 : 4, y: active ? -4 : -2.5)
            ZStack {
                PromptBubble().fill(enamel(Color(red: 0.69, green: 0.73, blue: 1), iris, ocean))
                    .overlay(PromptBubble().stroke(edge, lineWidth: 0.6))
                    .frame(width: 25, height: 24)
                HStack(spacing: 1.5) {
                    ForEach(0..<2, id: \.self) { index in
                        Path { p in
                            p.move(to: .init(x: 5, y: 0))
                            p.addQuadCurve(to: .init(x: 0, y: 6), control: .init(x: 0, y: 1))
                            p.addCurve(to: .init(x: 2.8, y: 9), control1: .init(x: 0, y: 8), control2: .init(x: 1, y: 9))
                            p.addCurve(to: .init(x: 3, y: 3.8), control1: .init(x: 6.6, y: 9), control2: .init(x: 6.4, y: 3.8))
                            p.addQuadCurve(to: .init(x: 5.8, y: 1.5), control: .init(x: 3.5, y: 2.5))
                            p.closeSubpath()
                        }.fill(enamel(.white, ice)).frame(width: 6, height: 9)
                            .offset(y: active ? (index == 0 ? -1.4 : 0.7) : 0)
                    }
                }.offset(y: -2)
            }
            .shadow(color: iris.opacity(0.3), radius: 1.5, y: 1)
            .rotationEffect(.degrees(active ? -9 : -3))
            .offset(x: active ? -4 : -2, y: 2.5)
        }
    }

    private struct PromptBubble: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: .init(x: 6, y: 0))
            p.addLine(to: .init(x: 19, y: 0))
            p.addQuadCurve(to: .init(x: 25, y: 6), control: .init(x: 25, y: 0))
            p.addLine(to: .init(x: 25, y: 14))
            p.addQuadCurve(to: .init(x: 19, y: 20), control: .init(x: 25, y: 20))
            p.addLine(to: .init(x: 12, y: 20))
            p.addQuadCurve(to: .init(x: 5, y: 24), control: .init(x: 7, y: 24.4))
            p.addQuadCurve(to: .init(x: 6, y: 20), control: .init(x: 6, y: 22))
            p.addQuadCurve(to: .init(x: 0, y: 14), control: .init(x: 0, y: 20))
            p.addLine(to: .init(x: 0, y: 6))
            p.addQuadCurve(to: .init(x: 6, y: 0), control: .zero)
            return p
        }
    }

    private var tray: some View {
        ZStack {
            sheet(25, 18, 4.5, enamel(ocean, iris)).offset(y: -0.5)
            sheet(19, 15, 3, enamel(Color(red: 0.72, green: 0.81, blue: 1), iris))
                .rotationEffect(.degrees(active ? -21 : -9), anchor: .bottom)
                .offset(y: active ? -8 : -5)
            sheet(20, 14, 3, enamel(.white, ice, sky))
                .rotationEffect(.degrees(active ? 14 : 5), anchor: .bottom)
                .offset(y: active ? -5 : -2)
            let lip = Path { p in
                p.move(to: .init(x: 2, y: 0))
                p.addLine(to: .init(x: 8, y: 0))
                p.addCurve(to: .init(x: 14, y: 4), control1: .init(x: 11, y: 0), control2: .init(x: 9, y: 4))
                p.addCurve(to: .init(x: 20, y: 0), control1: .init(x: 19, y: 4), control2: .init(x: 17, y: 0))
                p.addLine(to: .init(x: 26, y: 0))
                p.addQuadCurve(to: .init(x: 28, y: 2), control: .init(x: 28, y: 0))
                p.addLine(to: .init(x: 27, y: 9))
                p.addQuadCurve(to: .init(x: 22, y: 13), control: .init(x: 26.5, y: 13))
                p.addLine(to: .init(x: 6, y: 13))
                p.addQuadCurve(to: .init(x: 1, y: 9), control: .init(x: 1.5, y: 13))
                p.addLine(to: .init(x: 0, y: 2))
                p.addQuadCurve(to: .init(x: 2, y: 0), control: .zero)
            }
            lip.fill(enamel(sky, ocean, iris))
                .overlay(lip.stroke(edge, lineWidth: 0.6))
                .frame(width: 28, height: 13)
                .shadow(color: ocean.opacity(0.32), radius: 1, y: -0.6)
                .rotation3DEffect(.degrees(active ? -26 : 0), axis: (1, 0, 0), anchor: .bottom)
                .offset(y: 5)
        }.offset(y: 1)
    }

    private var assistant: some View {
        ZStack {
            let diamond = Glint()
            ZStack {
                diamond.fill(enamel(ice, sky, ocean, iris))
                Path { p in
                    p.move(to: .init(x: 0, y: 13))
                    p.addLine(to: .init(x: 13, y: 13))
                    p.addLine(to: .init(x: 13, y: 0))
                    p.closeSubpath()
                    p.move(to: .init(x: 13, y: 26))
                    p.addLine(to: .init(x: 13, y: 13))
                    p.addLine(to: .init(x: 26, y: 13))
                    p.closeSubpath()
                }.fill(enamel(.white, ice, Color(red: 0.46, green: 0.49, blue: 1)))
                    .clipShape(diamond)
                diamond.stroke(edge, lineWidth: 0.6)
            }
            .frame(width: 26, height: 26)
            .rotationEffect(.degrees(active ? 19 : 0))
            .offset(x: 2.5, y: 2)
            diamond.fill(enamel(ice, sky, ocean))
                .frame(width: 10, height: 10)
                .rotationEffect(.degrees(active ? -28 : 0))
                .offset(x: active ? -9 : -10, y: active ? -11 : -7)
            diamond.fill(enamel(ice, Color(red: 0.52, green: 0.6, blue: 1), iris))
                .frame(width: 6, height: 6)
                .scaleEffect(active ? 1.4 : 1)
                .offset(x: active ? 12 : 10, y: active ? -9 : -11)
        }
    }

    private struct Glint: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: .init(x: r.midX, y: 0))
            p.addQuadCurve(to: .init(x: r.maxX, y: r.midY), control: .init(x: r.width * 0.59, y: r.height * 0.41))
            p.addQuadCurve(to: .init(x: r.midX, y: r.maxY), control: .init(x: r.width * 0.59, y: r.height * 0.59))
            p.addQuadCurve(to: .init(x: 0, y: r.midY), control: .init(x: r.width * 0.41, y: r.height * 0.59))
            p.addQuadCurve(to: .init(x: r.midX, y: 0), control: .init(x: r.width * 0.41, y: r.height * 0.41))
            return p
        }
    }
}
