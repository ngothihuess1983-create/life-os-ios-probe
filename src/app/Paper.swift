import SwiftUI

enum Ink {
    static let seal = Color(red: 0.83, green: 0.28, blue: 0.15)
    static let blue = Color(red: 0.48, green: 0.66, blue: 0.86)
    static let leaf = Color(red: 0.63, green: 0.77, blue: 0.47)
    static let peach = Color(red: 0.95, green: 0.61, blue: 0.41)
}

struct Desk: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        LinearGradient(colors: scheme == .dark
                       ? [Color(white: 0.095), Color(white: 0.06)]
                       : [Color(red: 0.95, green: 0.935, blue: 0.91), Color(red: 0.9, green: 0.87, blue: 0.83)],
                       startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}

private struct DieCut: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, tear = h * 0.69
        let r = min(21, min(h, w) * 0.1), notch = r * 0.52
        var edge = Path()
        edge.move(to: CGPoint(x: r, y: 0))
        edge.addLine(to: CGPoint(x: w - r, y: 0))
        edge.addQuadCurve(to: CGPoint(x: w, y: r), control: CGPoint(x: w, y: 0))
        edge.addLine(to: CGPoint(x: w, y: tear - notch))
        edge.addArc(center: CGPoint(x: w, y: tear), radius: notch,
                    startAngle: .degrees(-90), endAngle: .degrees(-270), clockwise: true)
        edge.addLine(to: CGPoint(x: w, y: h - r))
        edge.addQuadCurve(to: CGPoint(x: w - r, y: h), control: CGPoint(x: w, y: h))
        let pitch = (w - 2 * r) / 24
        for i in 0..<24 {
            let x = w - r - CGFloat(i) * pitch
            edge.addLine(to: CGPoint(x: x - pitch / 2, y: h - 2.2))
            edge.addLine(to: CGPoint(x: x - pitch, y: h))
        }
        edge.addQuadCurve(to: CGPoint(x: 0, y: h - r), control: CGPoint(x: 0, y: h))
        edge.addLine(to: CGPoint(x: 0, y: tear + notch))
        edge.addArc(center: CGPoint(x: 0, y: tear), radius: notch,
                    startAngle: .degrees(90), endAngle: .degrees(-90), clockwise: true)
        edge.addLine(to: CGPoint(x: 0, y: r))
        edge.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
        edge.closeSubpath()
        return edge
    }
}

struct TicketStock: View {
    let tint: Color
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let base = scheme == .dark ? Color(white: 0.15) : Color(red: 1, green: 0.989, blue: 0.969)
        ZStack {
            RoundedRectangle(cornerRadius: 24).fill(.black.opacity(0.14)).padding(4)
                .blur(radius: 8).offset(y: 9)
            DieCut().fill(base)
                .overlay(DieCut().fill(LinearGradient(colors: [tint.opacity(0.04), tint.opacity(0.22)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing)))
                .colorEffect(ShaderLibrary.stock())
                .overlay(DieCut().stroke(.white.opacity(0.35), lineWidth: 1))
            GeometryReader { geo in
                Path { line in
                    let y = geo.size.height * 0.69
                    line.move(to: CGPoint(x: 20, y: y))
                    line.addLine(to: CGPoint(x: geo.size.width - 20, y: y))
                }.stroke(.secondary.opacity(0.38), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 5]))
            }
        }.accessibilityHidden(true)
    }
}

struct TicketFace: View {
    let title: String
    let icon: String
    let value: String
    let foot: String
    let tint: Color

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                HStack(spacing: 7) {
                    Image(systemName: icon)
                    Text(title)
                }.font(.headline).foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 48, weight: .heavy, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.38)
                    .contentTransition(.numericText())
            }.padding(.horizontal, 21).frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Text(foot)
                Spacer()
                Image(systemName: "arrow.up.right")
            }.font(.subheadline.weight(.medium)).padding(.horizontal, 26)
                .frame(height: 79)
        }
        .frame(height: 256).background(TicketStock(tint: tint))
        .contentShape(Rectangle())
    }
}

extension View {
    @ViewBuilder func lens() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            self.background(.regularMaterial, in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.42), lineWidth: 1))
        }
    }
}

struct DateRuler: View {
    @Binding var date: Date
    @State private var anchor: Date?
    @State private var drag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduce
    private let pitch: CGFloat = 54

    private func shift(_ n: Int) {
        date = min(Day.offset(n, from: date), Date())
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button { shift(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("前一天")
                Spacer()
                Button { date = Date() } label: {
                    Text(Day.calendar().isDateInToday(date) ? "今天" : Day.key(date)).font(.headline)
                }.accessibilityHint("回到今天")
                Spacer()
                Button { shift(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel("后一天").disabled(Day.calendar().isDateInToday(date))
            }
            ZStack(alignment: .top) {
                Canvas { context, size in
                    for step in -6...6 {
                        let day = Day.offset(step, from: date)
                        let center = size.width / 2 + CGFloat(step) * pitch + drag
                        let label = Text("\(Day.calendar().component(.day, from: day))")
                            .font(.caption.weight(.semibold).monospacedDigit())
                        context.opacity = day > Date() ? 0.18 : 0.82
                        context.draw(label, at: CGPoint(x: center, y: 37))
                        for i in -2...2 {
                            let x = center + CGFloat(i) * pitch / 5
                            let tick = CGRect(x: x - 0.75, y: 3, width: 1.5, height: i == 0 ? 20 : 9)
                            context.fill(Path(tick), with: .foreground)
                        }
                    }
                }.mask(LinearGradient(colors: [.clear, .black, .black, .clear],
                                       startPoint: .leading, endPoint: .trailing))
                Capsule().fill(Ink.seal).frame(width: 3, height: 26)
                    .overlay(alignment: .top) { Circle().fill(Ink.seal).frame(width: 8, height: 8) }
            }
            .frame(height: 48).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 6).onChanged { gesture in
                let start = anchor ?? date
                anchor = start
                let delta = gesture.translation.width
                let steps = Int((delta / pitch).rounded())
                let target = Day.offset(-steps, from: start)
                date = min(target, Date())
                drag = target > Date() ? 0 : delta - CGFloat(steps) * pitch
            }.onEnded { _ in
                anchor = nil
                withAnimation(reduce ? nil : .snappy) { drag = 0 }
            })
        }
        .buttonStyle(.plain).sensoryFeedback(.selection, trigger: Day.key(date))
    }
}
