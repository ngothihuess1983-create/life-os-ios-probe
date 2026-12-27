import SwiftUI

/// 「天光入池」 Water Pool Calendar powered by `Stock.metal`'s 9-mode `skyPool` Metal shader:
/// - Adaptive frame pacing (30fps calm weather, native 120Hz active rain/snow/ripple, 0% GPU halt off-screen or Reduce Motion).
/// - Displays daily expense/income directly in cells, blue dot for transfer/repayment-only days (zero Tab 1 journal leak).
/// - Automatic high-contrast light ink on dark night/thunderstorm skies.
/// - 0.2s long-press drag scrub cooperates with parent `ScrollView` via `isScrubbing` binding.
struct PoolCalendar: View {
    @Binding var date: Date
    var skyKind: SkyWeatherKind? = nil
    @Binding var isScrubbing: Bool
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("calendarWeatherFXEnabled") private var weatherFXEnabled = true

    @State private var point = CGPoint.zero
    @State private var rippleOriginTime: TimeInterval = -10
    @State private var rippleAnimating = false
    @State private var rippleStopTask: Task<Void, Never>?
    @State private var shaderOrigin = Date()
    @State private var isOnScreen = true

    init(date: Binding<Date>, skyKind: SkyWeatherKind? = nil, isScrubbing: Binding<Bool> = .constant(false)) {
        _date = date
        self.skyKind = skyKind
        _isScrubbing = isScrubbing
    }

    private let row: CGFloat = 54
    private var calendar: Calendar { Day.calendar() }
    private var first: Date { calendar.dateInterval(of: .month, for: date)?.start ?? date }
    private var monthPrefix: String { LedgerFormat.monthPrefix(of: date) }
    private var leading: Int { (calendar.component(.weekday, from: first) + 5) % 7 }
    private var length: Int { calendar.range(of: .day, in: .month, for: date)?.count ?? 0 }

    private var activeSky: SkyWeatherKind? {
        weatherFXEnabled ? skyKind : nil
    }

    private var usesDarkCellBackdrop: Bool {
        scheme == .dark || (activeSky?.isDarkSky == true)
    }

    /// Month-scoped daily income/expense totals and transfer/repayment-only markers (zero Tab 1 leak).
    private var monthCellIndex: (totals: [String: LedgerTotals], internalOnlyDays: Set<String>) {
        let prefix = monthPrefix
        let monthItems = model.ledger.entries.filter { !$0.voided && $0.businessDate.hasPrefix(prefix) }
        let grouped = Dictionary(grouping: monthItems, by: \.businessDate)
        var totalsMap: [String: LedgerTotals] = [:]
        var internalDays = Set<String>()
        for (k, items) in grouped {
            if let t = try? LedgerEngine.totals(items) {
                totalsMap[k] = t
            } else if !items.isEmpty {
                internalDays.insert(k)
            }
        }
        return (totalsMap, internalDays)
    }

    private func compactYuan(_ cents: Int64) -> String {
        let roundedYuan = (cents + 50) / 100
        if roundedYuan >= 10_000 {
            return String(format: "%.1fw", Double(roundedYuan) / 10_000.0)
        }
        if roundedYuan == 0 && cents > 0 {
            return String(format: ".%02lld", cents % 100)
        }
        return "\(roundedYuan)"
    }

    private func changeMonth(_ n: Int) {
        guard let next = calendar.date(byAdding: .month, value: n, to: first) else { return }
        date = min(next, Date())
    }

    private func select(_ index: Int, at location: CGPoint) {
        let offset = index - leading
        guard (0..<length).contains(offset) else { return }
        let day = Day.offset(offset, from: first)
        guard calendar.startOfDay(for: day) <= calendar.startOfDay(for: Date()) else { return }
        date = day
        if !reduce {
            point = location
            rippleOriginTime = Date().timeIntervalSince(shaderOrigin)
            rippleAnimating = true
            rippleStopTask?.cancel()
            rippleStopTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1180))
                if !Task.isCancelled { rippleAnimating = false }
            }
        }
    }

    private func scrub(_ width: CGFloat) -> some Gesture {
        LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                switch value {
                case .second(true, let drag):
                    if !isScrubbing { isScrubbing = true }
                    guard let drag, width > 0 else { return }
                    let p = drag.location
                    guard p.x >= 0, p.x < width, p.y >= 0, p.y < row * 6 else { return }
                    let index = Int(p.x / width * 7) + Int(p.y / row) * 7
                    if index - leading + 1 != calendar.component(.day, from: date) {
                        select(index, at: p)
                    }
                default:
                    break
                }
            }
            .onEnded { _ in
                isScrubbing = false
            }
    }

    @ViewBuilder
    private func cell(_ index: Int, width: CGFloat, totalsMap: [String: LedgerTotals], internalDays: Set<String>) -> some View {
        let day = Day.offset(index - leading, from: first)
        let key = Day.key(day)
        let isFuture = calendar.startOfDay(for: day) > calendar.startOfDay(for: Date())
        let selected = calendar.isDate(day, inSameDayAs: date)
        let ledgerDay = totalsMap[key]
        let hasInternal = internalDays.contains(key)
        let darkBg = usesDarkCellBackdrop
        let textInk: Color = selected ? .white : (darkBg ? Color(white: 0.95) : PaperPalette.espresso)
        let expenseInk: Color = darkBg ? Color(red: 1.0, green: 0.62, blue: 0.48) : PaperPalette.vermilion
        let incomeInk: Color = darkBg ? PaperPalette.sageInkDark : PaperPalette.sageInk
        let transferDot: Color = darkBg ? PaperPalette.blueInkDark : PaperPalette.blueInk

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
                        .foregroundStyle(textInk)

                    if let ledgerDay {
                        if ledgerDay.expenseCents > 0 {
                            Text("-\(compactYuan(ledgerDay.expenseCents))")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .foregroundStyle(expenseInk)
                        }
                        if ledgerDay.incomeCents > 0 {
                            Text("+\(compactYuan(ledgerDay.incomeCents))")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .foregroundStyle(incomeInk)
                        }
                    } else if hasInternal {
                        Circle().fill(transferDot).frame(width: 4, height: 4)
                            .padding(.top, 4)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity).frame(height: row)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isFuture)
            .opacity(isFuture ? 0.28 : 1)
            .accessibilityLabel(key)
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            Color.clear.frame(height: row)
        }
    }

    var body: some View {
        let cellIndex = monthCellIndex
        let sky = activeSky
        let darkBg = usesDarkCellBackdrop
        let poolColors = sky?.skyColors(dark: scheme == .dark)
            ?? [Ink.blue.opacity(0.05), Ink.blue.opacity(0.20)]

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
                let origin = shaderOrigin
                let rippleStart = rippleOriginTime
                let code: Float = sky?.shaderCode ?? -1.0
                let darkFlag: Float = darkBg ? 1.0 : 0.0
                let gridSize = geo.size
                let shouldPauseTimeline = reduced || !isOnScreen || scenePhase != .active
                    || (sky == nil && !rippleAnimating)
                let frameInterval: TimeInterval? = (rippleAnimating || sky?.isHighMotion == true) ? nil : (1.0 / 30.0)

                TimelineView(.animation(minimumInterval: frameInterval, paused: shouldPauseTimeline)) { timeline in
                    let elapsed = max(0.0, timeline.date.timeIntervalSince(origin))
                    let rippleAge = elapsed - rippleStart
                    let rippleT: Float = (rippleAge >= 0 && rippleAge < 1.12) ? Float(rippleAge) : 2.0
                    let shaderActive = !reduced && isOnScreen && (code >= -0.5 || rippleT < 1.12)

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                        ForEach(0..<42, id: \.self) { index in
                            cell(index, width: gridSize.width, totalsMap: cellIndex.totals, internalDays: cellIndex.internalOnlyDays)
                        }
                    }
                    .background(LinearGradient(colors: poolColors,
                                               startPoint: .topLeading, endPoint: .bottomTrailing))
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .layerEffect(
                        ShaderLibrary.skyPool(
                            .float2(gridSize),
                            .float2(touch),
                            .float(rippleT),
                            .float(Float(elapsed)),
                            .float(code),
                            .float(darkFlag)
                        ),
                        maxSampleOffset: CGSize(width: 4, height: 4),
                        isEnabled: shaderActive
                    )
                }
                .simultaneousGesture(scrub(gridSize.width))
            }
            .frame(height: row * 6)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 30))
        .background((sky?.skyColors(dark: scheme == .dark).first ?? Ink.blue).opacity(0.18), in: RoundedRectangle(cornerRadius: 30))
        .overlay(RoundedRectangle(cornerRadius: 30).stroke(.white.opacity(0.44), lineWidth: 1))
        .sensoryFeedback(.selection, trigger: Day.key(date))
        .onAppear { isOnScreen = true }
        .onDisappear {
            isOnScreen = false
            isScrubbing = false
            rippleStopTask?.cancel()
            rippleAnimating = false
        }
    }
}
