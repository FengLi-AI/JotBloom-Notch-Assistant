import JotBloomCore
import SwiftUI

/// Shared by the search launcher and the quick note controls. Nothing
/// animates at rest, and the caller controls the timing and reduced motion.
struct StudioMiniature: View {
    private enum Subject {
        case tool(PanelSlot)
        case insertion(replacing: Bool)
    }
    private let subject: Subject
    let active: Bool
    /// The launcher always renders fully opened objects. The note toolbar
    /// drives their silhouettes and materials directly from its layout.
    private let detail: CGFloat

    init(slot: PanelSlot, active: Bool, detail: CGFloat = 1) {
        subject = .tool(slot)
        self.active = active
        self.detail = detail
    }

    init(insertReplacing: Bool, active: Bool, detail: CGFloat) {
        subject = .insertion(replacing: insertReplacing)
        self.active = active
        self.detail = detail
    }

    private let ice = Color(red: 0.79, green: 0.95, blue: 1)
    private let sky = Color(red: 0.22, green: 0.78, blue: 1)
    private let ocean = Color(red: 0.025, green: 0.37, blue: 0.99)
    private let iris = Color(red: 0.31, green: 0.25, blue: 0.97)
    private let edge = Color.white.opacity(0.55)
    private let ink = StudioPalette.text.opacity(0.94)
    // Establish the solid body first, then reveal its contents.
    private var surface: CGFloat { detail * (2 - detail) }

    var body: some View {
        Group {
            switch subject {
            case .tool(.clipboard): clipboard
            case .tool(.prompts): prompts
            case .tool(.fileShelf): tray
            case .tool(.chat): assistant
            case .insertion(let replacing): insertion(replacing: replacing)
            default: EmptyView()
            }
        }
        .frame(width: 34, height: 30)
        .shadow(color: .black.opacity(0.18 * detail), radius: 2, y: 1.5)
        .accessibilityHidden(true)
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

    private func insertion(replacing: Bool) -> some View {
        ZStack {
            ZStack {
                Circle().fill(enamel(ice, sky, ocean, iris))
                    .overlay(Circle().strokeBorder(edge, lineWidth: 0.7))
                    .frame(width: 26, height: 26)
                Circle().fill(enamel(sky, ocean, iris))
                    .overlay(Circle().strokeBorder(.white.opacity(0.32), lineWidth: 0.6))
                    .frame(width: 22, height: 22)
                    .offset(y: active ? -1.4 : -0.5)
            }
            .scaleEffect(0.48 + 0.52 * detail)
            .opacity(detail)
            let symbol = Image(systemName: replacing ? "arrow.left.arrow.right" : "plus")
                .font(.system(size: replacing ? 16 : 18, weight: .semibold, design: .rounded))
            symbol.foregroundStyle(ink)
                .overlay(symbol.foregroundStyle(.white).opacity(detail))
                .scaleEffect(1 - (replacing ? 0.22 : 0.17) * detail)
                .shadow(color: iris.opacity(0.48 * detail), radius: 0.8, y: 0.8)
                .rotationEffect(.degrees(-40 * detail * (1 - detail)))
                .offset(y: (active ? -1.4 : -0.5) * detail)
        }
    }

    private var clipboard: some View {
        ZStack {
            let board = RoundedRectangle(cornerRadius: 3.4 + 1.6 * detail, style: .continuous)
            board.fill(enamel(sky, ocean, iris))
                .overlay(board.strokeBorder(edge, lineWidth: 0.65))
                .opacity(surface)
                .overlay(board.strokeBorder(ink.opacity(1 - surface), lineWidth: 2 - detail))
                .frame(width: 17 + 5 * detail, height: 21 + 4 * detail)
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
                .scaleEffect(0.7 + 0.3 * detail, anchor: .bottom)
                .opacity(detail * detail)
                .rotationEffect(.degrees(active ? 11 * detail : 0), anchor: .bottom)
                .offset(x: active ? 2 * detail : 0, y: 0.5 - (active ? 2.5 * detail : 0))
            ZStack {
                Circle().fill(enamel(.white, ice, sky))
                    .overlay(Circle().fill(ocean).frame(width: 2.5, height: 2.5)).opacity(detail)
                    .overlay(Circle().strokeBorder(ink.opacity(1 - detail), lineWidth: 1.6))
                    .frame(width: 5 + detail, height: 5 + detail)
                    .offset(y: -2.5)
                sheet(12, 4.5, 1.75, enamel(.white, ice, sky))
                    .opacity(detail)
                    .background(ink.opacity(1 - detail), in: RoundedRectangle(cornerRadius: 1.5))
                    .scaleEffect(x: 0.75 + 0.25 * detail, y: 0.78 + 0.22 * detail)
            }.shadow(color: ocean.opacity(0.58 * detail), radius: 0.7, y: 0.9)
                .offset(y: -9 - (active ? 3 : 1) * detail)
        }
        .rotationEffect(.degrees((active ? -8 : -3) * detail))
        .offset(y: 1.7 - 0.7 * detail)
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
            // The top corners straighten out as the two files rise. The
            // front edge below remains a single path throughout the motion.
            Path { p in
                let inset = 6 - 4 * detail
                p.move(to: CGPoint(x: 0, y: 10))
                p.addLine(to: CGPoint(x: inset - 1, y: 1.8))
                p.addQuadCurve(to: CGPoint(x: inset + 2, y: 0), control: CGPoint(x: inset, y: 0))
                p.addLine(to: CGPoint(x: 26 - inset, y: 0))
                p.addQuadCurve(to: CGPoint(x: 29 - inset, y: 1.8), control: CGPoint(x: 28 - inset, y: 0))
                p.addLine(to: CGPoint(x: 28, y: 10))
            }
            .stroke(ink.opacity(1 - surface), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .frame(width: 28, height: 10).offset(y: -4.5)
            sheet(25, 18, 4.5, enamel(ocean, iris)).offset(y: -0.5).opacity(surface)
            sheet(19, 15, 3, enamel(Color(red: 0.72, green: 0.81, blue: 1), iris))
                .rotationEffect(.degrees((active ? -21 : -9) * detail), anchor: .bottom)
                .offset(y: (active ? -8 : -5) * detail)
                .opacity(detail)
            sheet(20, 14, 3, enamel(.white, ice, sky))
                .rotationEffect(.degrees((active ? 14 : 5) * detail), anchor: .bottom)
                .offset(y: (active ? -5 : -2) * detail)
                .opacity(detail)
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
                .opacity(surface)
                .overlay(lip.stroke(ink.opacity(1 - surface), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round)))
                .frame(width: 28, height: 13)
                .shadow(color: ocean.opacity(0.32 * detail), radius: 1, y: -0.6)
                .scaleEffect(x: 1, y: active ? 1 - 0.1 * detail : 1, anchor: .bottom)
                .offset(y: 5)
        }
        .scaleEffect(0.74 + 0.26 * detail)
        .offset(y: -0.9 + 1.9 * detail)
    }

    private var assistant: some View {
        ZStack {
            let diamond = Glint()
            ZStack {
                diamond.fill(ink)
                    .overlay(diamond.fill(enamel(ice, sky, ocean, iris)).opacity(detail))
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
                    .clipShape(diamond).opacity(detail)
                diamond.stroke(edge.opacity(detail), lineWidth: 0.6)
            }
            .frame(width: 26, height: 26)
            .rotationEffect(.degrees(active ? 19 * detail : 0))
            .offset(x: 2.5, y: 2)
            diamond.fill(ink)
                .overlay(diamond.fill(enamel(ice, sky, ocean)).opacity(detail))
                .frame(width: 10, height: 10)
                .rotationEffect(.degrees(active ? -28 * detail : 0))
                .offset(x: -10 + (active ? detail : 0), y: -6 - (active ? 5 : 1) * detail)
            diamond.fill(ink)
                .overlay(diamond.fill(enamel(ice, Color(red: 0.52, green: 0.6, blue: 1), iris)).opacity(detail))
                .frame(width: 6, height: 6)
                .scaleEffect(active ? 1 + 0.4 * detail : 1)
                .offset(x: -2 + (active ? 14 : 12) * detail, y: -13 + (active ? 4 : 2) * detail)
        }
        .scaleEffect(0.75 + 0.25 * detail)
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
