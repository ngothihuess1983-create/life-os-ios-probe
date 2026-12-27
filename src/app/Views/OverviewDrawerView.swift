import SwiftUI

enum OverviewFocus: String, CaseIterable, Identifiable {
    case dayExpense = "当日支出"
    case monthExpense = "本月支出"
    case monthIncome = "本月收入"
    case monthNet = "本月结余"
    var id: String { rawValue }
}

/// Interactive 3-ticket tactile fan synced to real `LedgerEngine.totals` for the chosen date & month.
struct OverviewTicketFan: View {
    let date: Date
    let snapshot: LedgerSnapshot
    @Binding var focus: OverviewFocus
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var fanned = false

    private var dayKey: String { Day.key(date) }
    private var monthPrefix: String { LedgerFormat.monthPrefix(of: date) }

    private var dayTotals: LedgerTotals? {
        let items = snapshot.entries.filter { !$0.voided && $0.businessDate == dayKey }
        return try? LedgerEngine.totals(items)
    }

    private var monthTotals: LedgerTotals? {
        let items = snapshot.entries.filter { !$0.voided && $0.businessDate.hasPrefix(monthPrefix) }
        return try? LedgerEngine.totals(items)
    }

    private var heroValue: String {
        switch focus {
        case .dayExpense:
            return LedgerFormat.money(dayTotals?.expenseCents)
        case .monthExpense:
            return LedgerFormat.money(monthTotals?.expenseCents)
        case .monthIncome:
            return LedgerFormat.money(monthTotals?.incomeCents)
        case .monthNet:
            return LedgerFormat.money(monthTotals?.netCents, signed: true)
        }
    }

    private var heroIcon: String {
        switch focus {
        case .dayExpense, .monthExpense: "yensign"
        case .monthIncome: "arrow.down.left"
        case .monthNet: "scale.3d"
        }
    }

    private var heroTint: Color {
        switch focus {
        case .dayExpense: Ink.peach
        case .monthExpense: Ink.peach
        case .monthIncome: Ink.leaf
        case .monthNet: Ink.blue
        }
    }

    private var heroSeal: String {
        switch focus {
        case .dayExpense: "日支"
        case .monthExpense: "月支"
        case .monthIncome: "收入"
        case .monthNet: "结余"
        }
    }

    private var heroFoot: String {
        switch focus {
        case .dayExpense:
            if let c = dayTotals?.count { return "\(dayKey) · \(c) 笔收支" }
            return "\(dayKey) · 暂无收支"
        case .monthExpense, .monthIncome, .monthNet:
            if let c = monthTotals?.count { return "\(monthPrefix) · 共 \(c) 笔收支" }
            return "\(monthPrefix) · 暂无收支"
        }
    }

    private func cycleFocus() {
        let all = OverviewFocus.allCases
        guard let idx = all.firstIndex(of: focus) else { return }
        withAnimation(reduce ? nil : .spring(duration: 0.36, bounce: 0.2)) {
            focus = all[(idx + 1) % all.count]
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                TicketStock(tint: Ink.blue)
                    .rotationEffect(.degrees(fanned ? -11 : 0), anchor: .bottom)
                    .offset(x: fanned ? -22 : 0, y: 8)
                    .onTapGesture {
                        withAnimation(reduce ? nil : .spring(duration: 0.35, bounce: 0.2)) { focus = .monthNet }
                    }

                TicketStock(tint: Ink.leaf)
                    .rotationEffect(.degrees(fanned ? 11 : 0), anchor: .bottom)
                    .offset(x: fanned ? 22 : 0, y: 8)
                    .onTapGesture {
                        withAnimation(reduce ? nil : .spring(duration: 0.35, bounce: 0.2)) { focus = .monthIncome }
                    }

                TicketFace(
                    title: focus.rawValue,
                    icon: heroIcon,
                    value: heroValue,
                    foot: heroFoot,
                    tint: heroTint
                )
                .overlay(alignment: .topTrailing) {
                    Text(heroSeal)
                        .font(.caption2.bold()).tracking(1.2)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1.4))
                        .foregroundStyle(focus == .monthIncome ? PaperPalette.sageInk : Ink.seal)
                        .rotationEffect(.degrees(11))
                        .padding(18)
                        .accessibilityHidden(true)
                }
                .onTapGesture { cycleFocus() }
            }
            .frame(height: 256)
            .padding(.horizontal, 36)
            .padding(.vertical, 12)
            .onAppear {
                withAnimation(reduce ? nil : .spring(duration: 0.48, bounce: 0.18)) { fanned = true }
            }
            .sensoryFeedback(.selection, trigger: focus)

            HStack(spacing: 6) {
                ForEach(OverviewFocus.allCases) { item in
                    Button {
                        withAnimation(reduce ? nil : .spring(duration: 0.32, bounce: 0.18)) { focus = item }
                    } label: {
                        Text(item.rawValue)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(item == focus ? PaperPalette.vermilion.opacity(0.16) : .clear, in: Capsule())
                            .foregroundStyle(item == focus ? PaperPalette.vermilion : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .lens()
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

/// Expandable physical paper drawer underneath the ticket fan: recent notched stubs + upcoming recurring expenses.
struct OverviewDrawerView: View {
    let date: Date
    let snapshot: LedgerSnapshot
    let onEditEntry: (LedgerEntry) -> Void
    let onAddEntry: () -> Void
    let onOpenRecurring: () -> Void
    let onSettleDue: (LedgerDue) -> Void
    let onTogglePause: (RecurringRule) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var expanded = true
    @State private var filter: DrawerFilter = .all

    private var dayKey: String { Day.key(date) }
    private var accountNames: [String: String] {
        Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, $0.name) })
    }

    private var activeEntries: [LedgerEntry] {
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
        activeEntries.filter { $0.businessDate == dayKey }
    }

    private var visibleEntries: [LedgerEntry] {
        let base = selectedDayEntries.isEmpty ? activeEntries : selectedDayEntries
        return Array(base.prefix(expanded ? 12 : 3))
    }

    private var upcomingExpenses: [LedgerDue] {
        (try? LedgerEngine.remainingExpenses(snapshot, from: dayKey)) ?? []
    }

    private var upcomingSummary: (cnyCents: Int64, unquotedCount: Int) {
        var total: Int64 = 0
        var missing = 0
        for item in upcomingExpenses {
            if item.rule.currency == .CNY {
                total += item.rule.amountCents
            } else if let rate = try? LedgerEngine.quote(item.rule.currency, in: snapshot),
                      let cny = try? LedgerEngine.convert(item.rule.amountCents, from: rate) {
                total += cny
            } else {
                missing += 1
            }
        }
        return (total, missing)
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

            // Type filter chips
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
                                        ? PaperPalette.vermilion.opacity(0.16)
                                        : PaperPalette.cardSurface(scheme),
                                    in: Capsule()
                                )
                                .foregroundStyle(item == filter ? PaperPalette.vermilion : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if visibleEntries.isEmpty {
                VStack(spacing: 10) {
                    Text(snapshot.accounts.isEmpty ? "先去钱包建个账户，就能开始出票根啦" : "这一页还没有票根")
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
                VStack(spacing: 10) {
                    ForEach(visibleEntries) { entry in
                        Button { onEditEntry(entry) } label: {
                            ReceiptStubCard(
                                entry: entry,
                                accountName: accountNames[entry.accountId] ?? "账户",
                                targetAccountName: entry.targetAccountId.flatMap { accountNames[$0] }
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Upcoming recurring bills section
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("本月待扣", systemImage: "calendar.badge.clock")
                        .font(.subheadline.weight(.bold))
                    if !upcomingExpenses.isEmpty {
                        let summary = upcomingSummary
                        Text(summary.unquotedCount > 0 ? "约 \(LedgerFormat.money(summary.cnyCents)) +" : "共 \(LedgerFormat.money(summary.cnyCents))")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(PaperPalette.vermilion)
                    }
                    Spacer()
                    Button("管理周期") { onOpenRecurring() }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PaperPalette.vermilion)
                }

                if upcomingExpenses.isEmpty {
                    HStack {
                        Text(snapshot.rules.isEmpty ? "暂无周期账单，可添加房租/订阅/工资" : "本月余下无待扣周期支出")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(12)
                    .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    ForEach(upcomingExpenses.prefix(expanded ? 8 : 2)) { due in
                        let offset = LedgerFormat.daysBetween(dayKey, due.date) ?? 0
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(due.rule.title).font(.subheadline.weight(.semibold))
                                    Text(offset == 0 ? "今天到期" : "\(offset) 天后")
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(PaperPalette.vermilion.opacity(0.14), in: Capsule())
                                        .foregroundStyle(PaperPalette.vermilion)
                                }
                                Text("\(LedgerFormat.shortDateLabel(due.date)) · \(accountNames[due.rule.accountId] ?? "账户") · \(LedgerFormat.cadenceLabel(due.rule.cadence))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 5) {
                                Text(LedgerFormat.money(due.rule.amountCents, currency: due.rule.currency))
                                    .font(.subheadline.weight(.bold)).monospacedDigit()
                                HStack(spacing: 8) {
                                    Button("入账") { onSettleDue(due) }
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 9).padding(.vertical, 4)
                                        .background(PaperPalette.vermilion, in: Capsule())
                                        .foregroundStyle(.white)
                                    Button("暂停") { onTogglePause(due.rule) }
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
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
