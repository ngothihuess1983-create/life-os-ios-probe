import SwiftUI

struct PoolCalendar: View {
    @Binding var date: Date
    var skyKind: SkyWeatherKind? = nil
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("calendarWeatherFXEnabled") private var weatherFXEnabled = true
    @State private var point = CGPoint.zero
    @State private var pulse = 0
    private let row: CGFloat = 54
    private var calendar: Calendar { Day.calendar() }
    private var first: Date { calendar.dateInterval(of: .month, for: date)?.start ?? date }
    private var leading: Int { (calendar.component(.weekday, from: first) + 5) % 7 }
    private var length: Int { calendar.range(of: .day, in: .month, for: date)?.count ?? 0 }

    private var dailyLedgerSummary: [String: LedgerTotals] {
        let grouped = Dictionary(grouping: model.ledger.entries.filter { !$0.voided }, by: \.businessDate)
        var out: [String: LedgerTotals] = [:]
        for (k, items) in grouped {
            if let t = try? LedgerEngine.totals(items) { out[k] = t }
        }
        return out
    }

    private func compactYuan(_ cents: Int64) -> String {
        let yuan = cents / 100
        if yuan >= 10_000 {
            return String(format: "%.1fw", Double(yuan) / 10_000.0)
        }
        if yuan == 0 && cents > 0 {
            return String(format: ".%02lld", cents % 100)
        }
        return "\(yuan)"
    }

    private func changeMonth(_ n: Int) {
        guard let next = calendar.date(byAdding: .month, value: n, to: first) else { return }
        date = min(next, Date())
    }

    private func select(_ index: Int, at location: CGPoint) {
        let offset = index - leading
        guard (0..<length).contains(offset) else { return }
        let day = Day.offset(offset, from: first)
        guard day <= Date() else { return }
        date = day
        if !reduce { point = location; pulse += 1 }
    }

    private func scrub(_ width: CGFloat) -> some Gesture {
        LongPressGesture(minimumDuration: 0.2).sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                guard case .second(true, let drag?) = value, width > 0 else { return }
                let p = drag.location
                guard p.x >= 0, p.x < width, p.y >= 0, p.y < row * 6 else { return }
                let index = Int(p.x / width * 7) + Int(p.y / row) * 7
                if index - leading + 1 != calendar.component(.day, from: date) { select(index, at: p) }
            }
    }

    @ViewBuilder private func cell(_ index: Int, width: CGFloat, summary: [String: LedgerTotals]) -> some View {
        let day = Day.offset(index - leading, from: first)
        let key = Day.key(day)
        let selected = calendar.isDate(day, inSameDayAs: date)
        let ledgerDay = summary[key]
        if (0..<length).contains(index - leading) {
            Button {
                let x = (CGFloat(index % 7) + 0.5) * width / 7
                let y = (CGFloat(index / 7) + 0.5) * row
                select(index, at: CGPoint(x: x, y: y))
            } label: {
                VStack(spacing: 1) {
                    Text("\(index - leading + 1)")
                        .font(.subheadline.weight(selected ? .bold : .medium)).monospacedDigit()
                        .frame(width: 28, height: 26)
                        .background {
                            if selected { Circle().fill(Ink.seal) }
                        }
                        .foregroundStyle(selected ? Color.white : Color.primary)

                    if let ledgerDay {
                        if ledgerDay.expenseCents > 0 {
                            Text("-\(compactYuan(ledgerDay.expenseCents))")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(PaperPalette.vermilion)
                                .lineLimit(1)
                        }
                        if ledgerDay.incomeCents > 0 {
                            Text("+\(compactYuan(ledgerDay.incomeCents))")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(PaperPalette.sageInk)
                                .lineLimit(1)
                        }
                    } else if model.journal.byDay[key] != nil {
                        Circle().fill(Color.primary.opacity(0.45)).frame(width: 3, height: 3)
                            .padding(.top, 3)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity).frame(height: row)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(day > Date()).opacity(day > Date() ? 0.28 : 1)
            .accessibilityLabel(key).accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            Color.clear.frame(height: row)
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button { changeMonth(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("上个月")
                Spacer()
                Button { date = Date() } label: {
                    Text(date, format: .dateTime.year().month(.wide)).font(.title3.bold())
                }.buttonStyle(.plain).accessibilityHint("回到今天")
                Spacer()
                Button { changeMonth(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .disabled(calendar.isDate(date, equalTo: Date(), toGranularity: .month))
                    .accessibilityLabel("下个月")
            }
            HStack(spacing: 0) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
                    Text(name).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            GeometryReader { geo in
                let touch = point
                let reduced = reduce
                let summary = dailyLedgerSummary
                let poolColors = (weatherFXEnabled ? skyKind : nil)?.skyColors(dark: scheme == .dark)
                    ?? [Ink.blue.opacity(0.04), Ink.blue.opacity(0.18)]
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                    ForEach(0..<42, id: \.self) { index in cell(index, width: geo.size.width, summary: summary) }
                }
                .background(LinearGradient(colors: poolColors,
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .simultaneousGesture(scrub(geo.size.width))
                .keyframeAnimator(initialValue: 1.12, trigger: pulse) { content, t in
                    content.layerEffect(ShaderLibrary.pool(.float2(touch), .float(Float(t))),
                                        maxSampleOffset: CGSize(width: 4, height: 4),
                                        isEnabled: !reduced && t < 1.12)
                } keyframes: { _ in
                    MoveKeyframe(0.0)
                    LinearKeyframe(1.12, duration: 1.12)
                }
            }.frame(height: row * 6)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 30))
        .background(Ink.blue.opacity(0.16), in: RoundedRectangle(cornerRadius: 30))
        .overlay(RoundedRectangle(cornerRadius: 30).stroke(.white.opacity(0.44), lineWidth: 1))
        .sensoryFeedback(.selection, trigger: Day.key(date))
    }
}
