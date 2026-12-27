import SwiftUI

enum DestinationDimension: String, CaseIterable, Identifiable {
    case category = "按分类"
    case merchant = "按商户"
    var id: String { rawValue }
}

enum ReportTrendWindow: String, CaseIterable, Identifiable {
    case month = "当月"
    case week = "7 日"
    case month30 = "30 日"
    var id: String { rawValue }
}

struct DestinationBucket: Identifiable {
    let key: String
    let title: String
    let brandKey: String?
    let totalCents: Int64?
    let count: Int
    let share: Double
    let entries: [LedgerEntry]
    var id: String { key }
}

private enum TrendDayValue: Equatable {
    case none
    case amount(Int64)
    case overflow
}

/// Cungen 0.8.6.2-grade Monthly Report: 「支出去向」 (categories + merchants drill-down), honest elapsed-day accounting,
/// gap-breaking trend scrub, and isolated transfers/repayments strictly excluded from income/expense totals.
struct MonthlyReportView: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme
    @State private var anchorMonth = Date()
    @State private var dimension: DestinationDimension = .category
    @State private var trendWindow: ReportTrendWindow = .month
    @State private var selectedDayIndex: Int? = nil

    private var calendar: Calendar { Day.calendar() }
    private var monthPrefix: String { LedgerFormat.monthPrefix(of: anchorMonth) }

    private func totalsOutcome(_ entries: [LedgerEntry]) -> (totals: LedgerTotals?, overflowed: Bool) {
        do {
            return (try LedgerEngine.totals(entries), false)
        } catch {
            return (nil, true)
        }
    }

    private var elapsedCap: String {
        calendar.isDate(anchorMonth, equalTo: Date(), toGranularity: .month) ? model.today : "\(monthPrefix)-31"
    }

    private var monthEntries: [LedgerEntry] {
        model.ledger.entries.filter { !$0.voided && $0.businessDate.hasPrefix(monthPrefix) }
    }

    private var monthExpenses: [LedgerEntry] { LedgerEngine.spending(monthEntries) }
    private var elapsedMonthExpenses: [LedgerEntry] { monthExpenses.filter { $0.businessDate <= elapsedCap } }
    private var futureMonthExpenseCount: Int { monthExpenses.filter { $0.businessDate > elapsedCap }.count }
    private var monthIncomes: [LedgerEntry] { monthEntries.filter { $0.type == .income } }
    private var monthTotalsResult: (totals: LedgerTotals?, overflowed: Bool) { totalsOutcome(monthEntries) }
    private var expenseTotalsResult: (totals: LedgerTotals?, overflowed: Bool) { totalsOutcome(monthExpenses) }
    private var elapsedExpenseTotalsResult: (totals: LedgerTotals?, overflowed: Bool) { totalsOutcome(elapsedMonthExpenses) }
    private var incomeTotalsResult: (totals: LedgerTotals?, overflowed: Bool) { totalsOutcome(monthIncomes) }

    private var internalMoves: [LedgerEntry] {
        monthEntries.filter { $0.type == .transfer || $0.type == .repayment }
    }

    private var internalTotalCents: Int64? {
        var acc: Int64 = 0
        for e in internalMoves {
            guard let next = LedgerFormat.safeAdd(acc, e.baseCents) else { return nil }
            acc = next
        }
        return acc
    }

    private var monthDayCount: Int {
        calendar.range(of: .day, in: .month, for: anchorMonth)?.count ?? 30
    }

    /// Elapsed days in the displayed month (clamped to today for current month so future days are NEVER counted as empty).
    private var elapsedDayCount: Int {
        let now = Date()
        if calendar.isDate(anchorMonth, equalTo: now, toGranularity: .month) {
            return min(monthDayCount, max(1, calendar.component(.day, from: now)))
        }
        return monthDayCount
    }

    private var loggedExpenseDayCount: Int {
        Set(elapsedMonthExpenses.map(\.businessDate)).count
    }

    /// Daily average strictly across elapsed logged expense days (numerator & denominator match 1:1, excluding future-dated entries).
    private var loggedDailyAverage: (cents: Int64?, overflowed: Bool) {
        let elapsedRes = elapsedExpenseTotalsResult
        if elapsedRes.overflowed { return (nil, true) }
        let count = loggedExpenseDayCount
        guard count > 0, let total = elapsedRes.totals?.expenseCents, total > 0 else { return (nil, false) }
        return (total / Int64(count), false)
    }

    private var buckets: [DestinationBucket] {
        let expenses = monthExpenses
        guard !expenses.isEmpty else { return [] }
        let grouped = Dictionary(grouping: expenses) { entry -> String in
            switch dimension {
            case .category:
                return entry.category.isEmpty ? "未分类" : entry.category
            case .merchant:
                if !entry.merchant.isEmpty { return entry.merchant }
                if !entry.category.isEmpty { return "\(entry.category)（未填商户）" }
                return "未填商户"
            }
        }
        let grandRes = expenseTotalsResult
        let grandTotal = (!grandRes.overflowed ? grandRes.totals?.expenseCents : nil).map { Double(max(1, $0)) }
        return grouped.map { title, items -> DestinationBucket in
            var sum: Int64? = 0
            for e in items {
                if let current = sum, let next = LedgerFormat.safeAdd(current, e.baseCents) {
                    sum = next
                } else {
                    sum = nil
                }
            }
            let brand: String? = dimension == .merchant
                ? (items.compactMap(\.brandKey).first ?? BrandCatalog.matchMerchant(title)?.key)
                : nil
            let share: Double = {
                guard let total = sum, let grandTotal else { return 0 }
                return min(1.0, Double(total) / grandTotal)
            }()
            return DestinationBucket(
                key: "\(dimension.rawValue):\(title)",
                title: title,
                brandKey: brand,
                totalCents: sum,
                count: items.count,
                share: share,
                entries: items.sorted { ($0.businessDate, $0.id) > ($1.businessDate, $1.id) }
            )
        }
        .sorted { (($0.totalCents ?? Int64.max), $0.count, $0.title) > (($1.totalCents ?? Int64.max), $1.count, $1.title) }
    }

    private var trendDays: [String] {
        switch trendWindow {
        case .month:
            guard let start = calendar.dateInterval(of: .month, for: anchorMonth)?.start else { return [] }
            return (0..<elapsedDayCount).map { Day.key(Day.offset($0, from: start)) }
        case .week:
            return (-6...0).map { Day.key(Day.offset($0, from: Date())) }
        case .month30:
            return (-29...0).map { Day.key(Day.offset($0, from: Date())) }
        }
    }

    private var trendValues: [TrendDayValue] {
        let grouped = Dictionary(grouping: LedgerEngine.spending(model.ledger.entries), by: \.businessDate)
        return trendDays.map { key in
            guard let items = grouped[key], !items.isEmpty else { return .none }
            var sum: Int64 = 0
            for e in items {
                guard let next = LedgerFormat.safeAdd(sum, e.baseCents) else { return .overflow }
                sum = next
            }
            return .amount(sum)
        }
    }

    private func shiftMonth(_ delta: Int) {
        guard let next = calendar.date(byAdding: .month, value: delta, to: anchorMonth) else { return }
        if delta > 0 && next > Date() {
            anchorMonth = Date()
        } else {
            anchorMonth = next
        }
        selectedDayIndex = nil
    }

    var body: some View {
        let accountById = Dictionary(uniqueKeysWithValues: model.ledger.accounts.map { ($0.id, $0) })
        ScrollView {
            VStack(spacing: 18) {
                monthHeader
                summaryTicket
                trendSection
                destinationsSection
                internalMovesSection(accountById: accountById)
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
        .background(Desk())
        .navigationTitle("月报 · 支出去向")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: trendWindow) { _, _ in selectedDayIndex = nil }
    }

    private var monthHeader: some View {
        let isCurrentMonth = calendar.isDate(anchorMonth, equalTo: Date(), toGranularity: .month)
        return HStack {
            Button { shiftMonth(-1) } label: {
                Image(systemName: "chevron.left").frame(width: 40, height: 40)
            }
            .accessibilityLabel("上个月")
            Spacer()
            Button { anchorMonth = Date(); selectedDayIndex = nil } label: {
                Text(anchorMonth, format: .dateTime.year().month(.wide))
                    .font(.title3.bold())
            }
            .buttonStyle(.plain)
            Spacer()
            Button { shiftMonth(1) } label: {
                Image(systemName: "chevron.right").frame(width: 40, height: 40)
            }
            .disabled(isCurrentMonth)
            .accessibilityLabel("下个月")
        }
        .padding(.horizontal, 8)
        .lens()
    }

    private var summaryTicket: some View {
        let unloggedDays = max(0, elapsedDayCount - loggedExpenseDayCount)
        let expRes = expenseTotalsResult
        let incRes = incomeTotalsResult
        let monthRes = monthTotalsResult
        let avgRes = loggedDailyAverage
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("\(monthPrefix) 收支口径（人民币）")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text("已剔除转账/还款")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(PaperPalette.blueInk(scheme).opacity(0.14), in: Capsule())
                    .foregroundStyle(PaperPalette.blueInk(scheme))
                    .layoutPriority(1)
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("本月支出").font(.caption).foregroundStyle(.secondary)
                    Text(expRes.overflowed ? "超范围" : (monthExpenses.isEmpty ? "—" : LedgerFormat.money(expRes.totals?.expenseCents)))
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.58)
                        .foregroundStyle(PaperPalette.accent(scheme))
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("本月收入").font(.caption).foregroundStyle(.secondary)
                    Text(incRes.overflowed ? "超范围" : (monthIncomes.isEmpty ? "—" : LedgerFormat.money(incRes.totals?.incomeCents)))
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(PaperPalette.sageInk(scheme))
                }
            }

            Divider().opacity(0.28)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本月结余").font(.caption2).foregroundStyle(.secondary)
                    Text(monthRes.overflowed ? "超范围" : LedgerFormat.money(monthRes.totals?.netCents, signed: true))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
                Spacer()
                VStack(alignment: .center, spacing: 2) {
                    Text("已记日均").font(.caption2).foregroundStyle(.secondary)
                    Text(avgRes.overflowed ? "超范围" : LedgerFormat.money(avgRes.cents))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("有消费 / 空日").font(.caption2).foregroundStyle(.secondary)
                    Text("\(loggedExpenseDayCount) / \(unloggedDays) 天")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                }
            }

            if futureMonthExpenseCount > 0 {
                Text("已记日均与趋势按截至今日口径计算；本月另含 \(futureMonthExpenseCount) 笔未来提前入账支出。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.white.opacity(scheme == .dark ? 0.08 : 0.72), lineWidth: 1))
        .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.06), radius: 10, y: 4)
    }

    private func indexForChartX(_ x: CGFloat, width: CGFloat, count: Int) -> Int {
        guard count > 1 else { return 0 }
        let padX: CGFloat = 8
        let usable = max(1, width - padX * 2)
        let ratio = max(0, min(1, (x - padX) / usable))
        return Int((ratio * CGFloat(count - 1)).rounded())
    }

    private var trendSection: some View {
        let days = trendDays
        let vals = trendValues
        let activeIdx = selectedDayIndex.flatMap { (0..<days.count).contains($0) ? $0 : nil }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label("消费趋势", systemImage: "chart.xyaxis.line")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                Spacer()
                Picker("窗口", selection: $trendWindow) {
                    ForEach(ReportTrendWindow.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 156)
            }

            if let idx = activeIdx {
                let dayVal = vals[idx]
                HStack {
                    Text(days[idx])
                        .font(.caption.weight(.bold).monospacedDigit())
                    Spacer()
                    switch dayVal {
                    case .amount(let cents):
                        Text(LedgerFormat.money(cents))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(PaperPalette.accent(scheme))
                    case .overflow:
                        Text("当日汇总超限")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.red)
                    case .none:
                        Text("当日无支出记录")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(PaperPalette.drawerSurface(scheme), in: RoundedRectangle(cornerRadius: 10))
            } else {
                Text("横向轻滑或点按曲线查看单日支出，空白日诚实断线不补零。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                LedgerHonestTrendCanvas(values: vals, selectedIndex: activeIdx)
                    .contentShape(Rectangle())
                    .onTapGesture { loc in
                        guard !days.isEmpty else { return }
                        selectedDayIndex = indexForChartX(loc.x, width: geo.size.width, count: days.count)
                    }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 10)
                            .onChanged { value in
                                let dx = abs(value.translation.width)
                                let dy = abs(value.translation.height)
                                guard dx > dy * 1.4, !days.isEmpty else { return }
                                selectedDayIndex = indexForChartX(value.location.x, width: geo.size.width, count: days.count)
                            }
                    )
            }
            .frame(height: 132)

            HStack {
                Text(days.first.map(LedgerFormat.shortDateLabel) ?? "")
                Spacer()
                Text(days.last.map(LedgerFormat.shortDateLabel) ?? "")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var destinationsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("支出去向", systemImage: "chart.pie.fill")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Picker("维度", selection: $dimension) {
                    ForEach(DestinationDimension.allCases) { d in
                        Text(d.rawValue).tag(d)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }

            if buckets.isEmpty {
                Text("\(monthPrefix) 还没有支出记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
            } else {
                VStack(spacing: 10) {
                    ForEach(buckets) { bucket in
                        NavigationLink {
                            DestinationDrilldownView(
                                monthPrefix: monthPrefix,
                                dimension: dimension,
                                bucketTitle: bucket.title
                            )
                        } label: {
                            destinationRow(bucket)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .background(PaperPalette.drawerSurface(scheme), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func destinationRow(_ bucket: DestinationBucket) -> some View {
        let brand = dimension == .merchant ? BrandCatalog.find(key: bucket.brandKey) : nil
        let accent = brand.map { PaperPalette.adaptiveTint(hex: $0.colorHex, scheme: scheme) } ?? PaperPalette.accent(scheme)
        let pct = (bucket.totalCents == nil || expenseTotalsResult.overflowed) ? "超范围" : String(format: "%.1f%%", bucket.share * 100)
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                ZStack {
                    if let brand {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(PaperPalette.color(hex: brand.colorHex))
                            .frame(width: 34, height: 34)
                        Text(brand.monogram)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(PaperPalette.isLight(hex: brand.colorHex) ? PaperPalette.espresso : .white)
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(accent.opacity(0.16))
                            .frame(width: 34, height: 34)
                        Image(systemName: dimension == .category ? BrandCatalog.categoryIcon(for: bucket.title) : "storefront.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(accent)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(bucket.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("\(bucket.count) 笔 · 占 \(pct)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(bucket.totalCents.map { LedgerFormat.money($0) } ?? "超范围")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .lineLimit(1)
                    .layoutPriority(1)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.secondary.opacity(0.12))
                    Capsule()
                        .fill(accent.opacity(0.78))
                        .frame(width: max(6, geo.size.width * CGFloat(min(1, bucket.share))))
                }
            }
            .frame(height: 5)
        }
        .padding(12)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func internalMovesSection(accountById: [String: LedgerAccount]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("转账与还款（单独列出）", systemImage: "arrow.left.arrow.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(PaperPalette.blueInk(scheme))
                Spacer()
                Text(internalMoves.isEmpty ? "0 笔" : "\(internalMoves.count) 笔 · \(LedgerFormat.money(internalTotalCents))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if internalMoves.isEmpty {
                Text("本月无账户间转账或信用卡还款。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(internalMoves) { entry in
                    let ver = model.ledger.versions[LedgerChange.entry(entry).entityId]
                    let source = accountById[entry.accountId]
                    let target = entry.targetAccountId.flatMap { accountById[$0] }
                    Button {
                        model.ledgerEditor = LedgerEntryRoute(
                            entry: entry,
                            expectedVersion: ver,
                            defaultAccountId: entry.accountId,
                            defaultDate: Day.date(entry.businessDate) ?? Date()
                        )
                    } label: {
                        ReceiptStubCard(
                            entry: entry,
                            accountName: source?.name ?? "账户",
                            targetAccountName: target?.name,
                            targetCurrency: target?.currency
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

private struct DestinationDrilldownView: View {
    let monthPrefix: String
    let dimension: DestinationDimension
    let bucketTitle: String
    @EnvironmentObject private var model: LifeModel

    private var accountById: [String: LedgerAccount] {
        Dictionary(uniqueKeysWithValues: model.ledger.accounts.map { ($0.id, $0) })
    }

    private var matchingEntries: [LedgerEntry] {
        LedgerEngine.spending(model.ledger.entries)
            .filter { entry in
                guard entry.businessDate.hasPrefix(monthPrefix) else { return false }
                switch dimension {
                case .category:
                    return (entry.category.isEmpty ? "未分类" : entry.category) == bucketTitle
                case .merchant:
                    let key = !entry.merchant.isEmpty
                        ? entry.merchant
                        : (entry.category.isEmpty ? "未填商户" : "\(entry.category)（未填商户）")
                    return key == bucketTitle
                }
            }
            .sorted { ($0.businessDate, $0.id) > ($1.businessDate, $1.id) }
    }

    private var totalCents: Int64? {
        var acc: Int64 = 0
        for e in matchingEntries {
            guard let next = LedgerFormat.safeAdd(acc, e.baseCents) else { return nil }
            acc = next
        }
        return acc
    }

    var body: some View {
        let items = matchingEntries
        let names = accountById
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(monthPrefix) · 共 \(items.count) 笔 · \(LedgerFormat.money(totalCents))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                if items.isEmpty {
                    Text("该去向下已无有效支出票根。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                } else {
                    ForEach(items) { entry in
                        let ver = model.ledger.versions[LedgerChange.entry(entry).entityId]
                        let source = names[entry.accountId]
                        let target = entry.targetAccountId.flatMap { names[$0] }
                        Button {
                            model.ledgerEditor = LedgerEntryRoute(
                                entry: entry,
                                expectedVersion: ver,
                                defaultAccountId: entry.accountId,
                                defaultDate: Day.date(entry.businessDate) ?? Date()
                            )
                        } label: {
                            ReceiptStubCard(
                                entry: entry,
                                accountName: source?.name ?? "账户",
                                targetAccountName: target?.name,
                                targetCurrency: target?.currency
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: 480)
            .padding(18)
            .frame(maxWidth: .infinity)
        }
        .background(Desk())
        .navigationTitle(bucketTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LedgerHonestTrendCanvas: View {
    let values: [TrendDayValue]
    let selectedIndex: Int?

    var body: some View {
        Canvas { ctx, size in
            let present = values.compactMap { v -> Int64? in
                if case .amount(let c) = v { return c }
                return nil
            }
            let maxVal = Double(max(100, present.max() ?? 100))
            let padX: CGFloat = 8
            let padY: CGFloat = 12
            let stride = (size.width - padX * 2) / CGFloat(max(1, values.count - 1))
            var prev: CGPoint?

            for (idx, val) in values.enumerated() {
                let x = padX + CGFloat(idx) * stride
                if selectedIndex == idx {
                    var guide = Path()
                    guide.move(to: CGPoint(x: x, y: 0))
                    guide.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(guide, with: .color(PaperPalette.vermilion.opacity(0.35)),
                               style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                switch val {
                case .none:
                    prev = nil
                    let tick = CGRect(x: x - 1, y: size.height - 5, width: 2, height: 3.5)
                    ctx.fill(Path(tick), with: .color(.secondary.opacity(0.32)))
                case .overflow:
                    prev = nil
                    let r: CGFloat = selectedIndex == idx ? 5.0 : 3.5
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: padY - r, width: r * 2, height: r * 2)),
                             with: .color(.red))
                case .amount(let cents):
                    let norm = CGFloat(Double(cents) / maxVal)
                    let pt = CGPoint(x: x, y: size.height - padY - (size.height - padY * 2) * norm)
                    if let prev {
                        var seg = Path()
                        seg.move(to: prev)
                        seg.addLine(to: pt)
                        ctx.stroke(seg, with: .color(PaperPalette.vermilion), lineWidth: 2.2)
                    }
                    let r: CGFloat = selectedIndex == idx ? 4.8 : 2.8
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: pt.y - r, width: r * 2, height: r * 2)),
                             with: .color(PaperPalette.vermilion))
                    prev = pt
                }
            }
        }
        .accessibilityHidden(true)
    }
}
