import SwiftUI

enum OverviewFocus: String, CaseIterable, Identifiable {
    case dayExpense = "当日支出"
    case monthExpense = "本月支出"
    case monthIncome = "本月收入"
    case monthNet = "本月结余"
    var id: String { rawValue }
}

/// Interactive 3-ticket tactile fan with live peeking back cards, `@GestureState` horizontal swipe, and honest `—` unlogged days.
struct OverviewTicketFan: View {
    let date: Date
    let snapshot: LedgerSnapshot
    @Binding var focus: OverviewFocus
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var fanned = false
    @GestureState private var dragX: CGFloat = 0

    private var dayKey: String { Day.key(date) }
    private var monthPrefix: String { LedgerFormat.monthPrefix(of: date) }

    private var dayEntries: [LedgerEntry] {
        snapshot.entries.filter { !$0.voided && $0.businessDate == dayKey }
    }

    private var monthEntries: [LedgerEntry] {
        snapshot.entries.filter { !$0.voided && $0.businessDate.hasPrefix(monthPrefix) }
    }

    private var dayTotals: LedgerTotals? { try? LedgerEngine.totals(dayEntries) }
    private var monthTotals: LedgerTotals? { try? LedgerEngine.totals(monthEntries) }

    private var hasDayExpense: Bool { dayEntries.contains { $0.type == .expense } }
    private var hasMonthExpense: Bool { monthEntries.contains { $0.type == .expense } }
    private var hasMonthIncome: Bool { monthEntries.contains { $0.type == .income } }

    private func metric(for mode: OverviewFocus) -> (value: String, icon: String, tint: Color, seal: String, foot: String) {
        switch mode {
        case .dayExpense:
            let val = hasDayExpense ? LedgerFormat.money(dayTotals?.expenseCents) : "—"
            let foot = dayTotals.map { "\(dayKey) · \($0.count) 笔收支" } ?? "\(dayKey) · 暂无收支"
            return (val, "yensign", Ink.peach, "日支", foot)
        case .monthExpense:
            let val = hasMonthExpense ? LedgerFormat.money(monthTotals?.expenseCents) : "—"
            let foot = monthTotals.map { "\(monthPrefix) · 共 \($0.count) 笔收支" } ?? "\(monthPrefix) · 暂无收支"
            return (val, "yensign", Ink.peach, "月支", foot)
        case .monthIncome:
            let val = hasMonthIncome ? LedgerFormat.money(monthTotals?.incomeCents) : "—"
            let foot = monthTotals.map { "\(monthPrefix) · 共 \($0.count) 笔收支" } ?? "\(monthPrefix) · 暂无收支"
            return (val, "arrow.down.left", Ink.leaf, "收入", foot)
        case .monthNet:
            let foot = monthTotals.map { "\(monthPrefix) · 净流入流出" } ?? "\(monthPrefix) · 暂无收支"
            return (LedgerFormat.money(monthTotals?.netCents, signed: true), "scale.3d", Ink.blue, "结余", foot)
        }
    }

    private func neighbor(_ delta: Int) -> OverviewFocus {
        let all = OverviewFocus.allCases
        let idx = all.firstIndex(of: focus) ?? 0
        return all[(idx + delta + all.count) % all.count]
    }

    private func shiftFocus(_ delta: Int) {
        withAnimation(reduce ? nil : .spring(duration: 0.36, bounce: 0.2)) {
            focus = neighbor(delta)
        }
    }

    var body: some View {
        let leftFocus = neighbor(-1)
        let rightFocus = neighbor(1)
        let leftData = metric(for: leftFocus)
        let rightData = metric(for: rightFocus)
        let frontData = metric(for: focus)

        VStack(spacing: 14) {
            GeometryReader { geo in
                let fanShift = min(18, max(10, geo.size.width * 0.045))
                let sideInset = max(34, geo.size.width * 0.095)
                let cardWidth = max(204, geo.size.width - sideInset * 2)

                ZStack {
                    BackFanTicket(title: leftFocus.rawValue, value: leftData.value, tint: leftData.tint)
                        .frame(width: cardWidth, height: 242)
                        .rotationEffect(.degrees(fanned ? -7 : 0), anchor: .bottom)
                        .offset(x: (fanned ? -fanShift : 0) + dragX * 0.22, y: 10)
                        .onTapGesture { shiftFocus(-1) }

                    BackFanTicket(title: rightFocus.rawValue, value: rightData.value, tint: rightData.tint)
                        .frame(width: cardWidth, height: 242)
                        .rotationEffect(.degrees(fanned ? 7 : 0), anchor: .bottom)
                        .offset(x: (fanned ? fanShift : 0) + dragX * 0.22, y: 10)
                        .onTapGesture { shiftFocus(1) }

                    TicketFace(
                        title: focus.rawValue,
                        icon: frontData.icon,
                        value: frontData.value,
                        foot: frontData.foot,
                        tint: frontData.tint
                    )
                    .frame(width: cardWidth, height: 256)
                    .overlay(alignment: .topTrailing) {
                        Text(frontData.seal)
                            .font(.caption2.bold()).tracking(1.2)
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1.4))
                            .foregroundStyle(focus == .monthIncome ? PaperPalette.sageInk(scheme) : PaperPalette.accent(scheme))
                            .rotationEffect(.degrees(11))
                            .padding(18)
                            .accessibilityHidden(true)
                    }
                    .offset(x: dragX)
                    .rotationEffect(.degrees(Double(dragX) * 0.03), anchor: .bottom)
                    .onTapGesture { shiftFocus(1) }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 22)
                            .updating($dragX) { value, state, _ in
                                if abs(value.translation.width) > abs(value.translation.height) * 1.4 {
                                    state = max(-68, min(68, value.translation.width * 0.65))
                                }
                            }
                            .onEnded { value in
                                if abs(value.translation.width) > abs(value.translation.height) * 1.2 {
                                    if value.translation.width < -42 {
                                        shiftFocus(1)
                                    } else if value.translation.width > 42 {
                                        shiftFocus(-1)
                                    }
                                }
                            }
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 278)
            .onAppear {
                withAnimation(reduce ? nil : .spring(duration: 0.48, bounce: 0.18)) { fanned = true }
            }
            .sensoryFeedback(.selection, trigger: focus)

            HStack(spacing: 4) {
                ForEach(OverviewFocus.allCases) { item in
                    Button {
                        withAnimation(reduce ? nil : .spring(duration: 0.32, bounce: 0.18)) { focus = item }
                    } label: {
                        Text(item.rawValue)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(item == focus ? PaperPalette.accent(scheme).opacity(0.16) : .clear, in: Capsule())
                            .foregroundStyle(item == focus ? PaperPalette.accent(scheme) : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .lens()
        }
    }
}

private struct BackFanTicket: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        ZStack(alignment: .top) {
            TicketStock(tint: tint)
            HStack {
                Text(title)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(value)
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
        }
    }
}

enum DrawerFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case expense = "支出"
    case income = "收入"
    case internalMove = "转账/还款"
    var id: String { rawValue }
}

private struct DayEntryGroup: Identifiable {
    let dayKey: String
    let entries: [LedgerEntry]
    let totals: LedgerTotals?
    var id: String { dayKey }
}

/// Expandable physical paper drawer: day-grouped notched receipt stubs + deduplicated upcoming recurring expenses & income.
struct OverviewDrawerView: View {
    let date: Date
    let todayKey: String
    let snapshot: LedgerSnapshot
    let onEditEntry: (LedgerEntry, String?) -> Void
    let onAddEntry: () -> Void
    let onOpenRecurring: () -> Void
    let onSettleDue: (LedgerDue, LedgerSnapshot) -> Void
    let onTogglePause: (RecurringRule, LedgerSnapshot) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var expanded = true
    @State private var filter: DrawerFilter = .all

    private var dayKey: String { Day.key(date) }
    private var accountById: [String: LedgerAccount] {
        Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, $0) })
    }

    private var filteredEntries: [LedgerEntry] {
        snapshot.entries.filter { entry in
            guard !entry.voided else { return false }
            switch filter {
            case .all: return true
            case .expense: return entry.type == .expense
            case .income: return entry.type == .income
            case .internalMove: return entry.type == .transfer || entry.type == .repayment
            }
        }
    }

    private var selectedDayEntries: [LedgerEntry] {
        filteredEntries.filter { $0.businessDate == dayKey }
    }

    /// When viewing today, also surface settled future-due bills in the same month so they never vanish after 1-tap settle.
    private var visibleEntries: [LedgerEntry] {
        let base: [LedgerEntry]
        if selectedDayEntries.isEmpty {
            base = filteredEntries
        } else if dayKey == todayKey {
            let monthPref = String(todayKey.prefix(7))
            let futureSameMonth = filteredEntries.filter { $0.businessDate > todayKey && $0.businessDate.hasPrefix(monthPref) }
            base = futureSameMonth + selectedDayEntries
        } else {
            base = selectedDayEntries
        }
        return Array(base.prefix(expanded ? 24 : 4))
    }

    private var groupedEntries: [DayEntryGroup] {
        let byDay = Dictionary(grouping: visibleEntries, by: \.businessDate)
        return byDay.keys.sorted(by: >).map { key in
            let list = byDay[key] ?? []
            return DayEntryGroup(dayKey: key, entries: list, totals: try? LedgerEngine.totals(list))
        }
    }

    /// Always anchor 「本月待办周期」 to `todayKey` so past-date browsing never mislabels old bills as upcoming.
    private var currentMonthEndKey: String {
        LedgerFormat.monthEndKey(for: Day.date(todayKey) ?? Date())
    }

    private var monthDueAll: [LedgerDue] {
        let end = currentMonthEndKey
        guard todayKey <= end else { return [] }
        return (try? LedgerEngine.due(snapshot, from: todayKey, through: end)) ?? []
    }

    private var dedupedDue: [LedgerDue] {
        var seen = Set<String>()
        var out: [LedgerDue] = []
        for item in monthDueAll {
            if seen.insert(item.rule.id).inserted { out.append(item) }
        }
        return out
    }

    private var remainingExpenseSummary: (cnyCents: Int64?, quotedCount: Int, unquotedCount: Int, overflowed: Bool) {
        var total: Int64 = 0
        var quoted = 0
        var missing = 0
        var overflowed = false
        for item in monthDueAll where item.rule.direction == .expense {
            if item.rule.currency == .CNY {
                quoted += 1
                if let next = LedgerFormat.safeAdd(total, item.rule.amountCents) { total = next }
                else { overflowed = true }
            } else {
                do {
                    let rate = try LedgerEngine.quote(item.rule.currency, in: snapshot)
                    do {
                        let cny = try LedgerEngine.convert(item.rule.amountCents, from: rate)
                        quoted += 1
                        if let next = LedgerFormat.safeAdd(total, cny) { total = next }
                        else { overflowed = true }
                    } catch {
                        overflowed = true
                    }
                } catch {
                    missing += 1
                }
            }
        }
        if overflowed { return (nil, quoted, missing, true) }
        if quoted == 0 { return (nil, 0, missing, false) }
        return (total, quoted, missing, false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                withAnimation(reduce ? nil : .spring(duration: 0.36, bounce: 0.16)) { expanded.toggle() }
            } label: {
                VStack(spacing: 8) {
                    Capsule()
                        .fill(.secondary.opacity(0.35))
                        .frame(width: 40, height: 4)
                    HStack {
                        Label(selectedDayEntries.isEmpty ? "近期票根" : "\(LedgerFormat.shortDateLabel(dayKey)) 票根", systemImage: "doc.text")
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        Text(expanded ? "收起抽屉" : "展开全部")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Image(systemName: expanded ? "chevron.down" : "chevron.up")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DrawerFilter.allCases) { item in
                        Button {
                            withAnimation(reduce ? nil : .snappy) { filter = item }
                        } label: {
                            Text(item.rawValue)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    item == filter
                                        ? PaperPalette.accent(scheme).opacity(0.16)
                                        : PaperPalette.cardSurface(scheme),
                                    in: Capsule()
                                )
                                .foregroundStyle(item == filter ? PaperPalette.accent(scheme) : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if groupedEntries.isEmpty {
                VStack(spacing: 10) {
                    Text(snapshot.accounts.filter { !$0.archived }.isEmpty ? "先去钱包建个账户，就能开始出票根啦" : "这一筛选下还没有票根")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("记第一笔", systemImage: "plus") { onAddEntry() }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    if selectedDayEntries.isEmpty {
                        let scopeLabel = filter == .all ? "记账" : "「\(filter.rawValue)」"
                        HStack {
                            Text("\(LedgerFormat.shortDateLabel(dayKey)) 暂无\(scopeLabel) · 以下展示近期票根")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer()
                            Button("补记当天") { onAddEntry() }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PaperPalette.accent(scheme))
                                .layoutPriority(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    ForEach(groupedEntries) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(group.dayKey > todayKey ? "\(group.dayKey) · 提前入账" : group.dayKey)
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if let t = group.totals {
                                    HStack(spacing: 10) {
                                        if t.expenseCents > 0 {
                                            Text("支 \(LedgerFormat.money(t.expenseCents))")
                                                .foregroundStyle(PaperPalette.accent(scheme))
                                        }
                                        if t.incomeCents > 0 {
                                            Text("收 \(LedgerFormat.money(t.incomeCents))")
                                                .foregroundStyle(PaperPalette.sageInk(scheme))
                                        }
                                    }
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                }
                            }
                            .padding(.horizontal, 4)

                            ForEach(group.entries) { entry in
                                let version = snapshot.versions[LedgerChange.entry(entry).entityId]
                                let sourceAcc = accountById[entry.accountId]
                                let targetAcc = entry.targetAccountId.flatMap { accountById[$0] }
                                Button { onEditEntry(entry, version) } label: {
                                    ReceiptStubCard(
                                        entry: entry,
                                        accountName: sourceAcc?.name ?? "账户",
                                        targetAccountName: targetAcc?.name,
                                        targetCurrency: targetAcc?.currency
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            // Upcoming recurring bills & income section (anchored to today, deduplicated per rule)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("本月待办周期", systemImage: "calendar.badge.clock")
                        .font(.subheadline.weight(.bold))
                    let summary = remainingExpenseSummary
                    if monthDueAll.contains(where: { $0.rule.direction == .expense }) {
                        if summary.overflowed {
                            Text("待扣超范围")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PaperPalette.accent(scheme))
                        } else if let cny = summary.cnyCents {
                            Text(summary.unquotedCount > 0 ? "待扣约 \(LedgerFormat.money(cny))+" : "待扣 \(LedgerFormat.money(cny))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundStyle(PaperPalette.accent(scheme))
                        } else {
                            Text("待设汇率")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PaperPalette.accent(scheme))
                        }
                    }
                    Spacer()
                    Button("管理周期") { onOpenRecurring() }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PaperPalette.accent(scheme))
                        .layoutPriority(1)
                }

                if dedupedDue.isEmpty {
                    HStack {
                        Text(snapshot.rules.isEmpty ? "暂无周期账单，可添加房租 / 订阅 / 固定工资" : "本月余下无待扣或待入周期账单")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(12)
                    .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    ForEach(dedupedDue.prefix(expanded ? 8 : 2)) { due in
                        let offset = LedgerFormat.daysBetween(todayKey, due.date) ?? 0
                        let isIncome = due.rule.direction == .income
                        let badgeColor = isIncome ? PaperPalette.sageInk(scheme) : PaperPalette.accent(scheme)
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(due.rule.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(isIncome ? "待入" : (offset == 0 ? "今天到期" : "\(offset) 天后"))
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(badgeColor.opacity(0.14), in: Capsule())
                                        .foregroundStyle(badgeColor)
                                        .layoutPriority(1)
                                }
                                Text("\(LedgerFormat.shortDateLabel(due.date)) · \(accountById[due.rule.accountId]?.name ?? "账户") · \(LedgerFormat.cadenceLabel(due.rule.cadence))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 5) {
                                Text(LedgerFormat.money(due.rule.amountCents, currency: due.rule.currency))
                                    .font(.subheadline.weight(.bold)).monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                    .foregroundStyle(isIncome ? PaperPalette.sageInk(scheme) : Color.primary)
                                HStack(spacing: 8) {
                                    Button("入账") { onSettleDue(due, snapshot) }
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 9).padding(.vertical, 4)
                                        .background(badgeColor, in: Capsule())
                                        .foregroundStyle(.white)
                                    Button("暂停") { onTogglePause(due.rule, snapshot) }
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .layoutPriority(1)
                        }
                        .padding(12)
                        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
            }
            .padding(.top, 6)
        }
        .padding(16)
        .background(
            PaperPalette.drawerSurface(scheme),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(.white.opacity(scheme == .dark ? 0.08 : 0.72), lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.08), radius: 14, y: 5)
    }
}
