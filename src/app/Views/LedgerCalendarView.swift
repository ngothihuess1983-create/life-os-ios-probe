import SwiftUI

/// Secondary Water Pool Calendar page pushed from Tab 2 (`记账`), matching Cungen 0.8.6.1's streamlined bottom layout:
/// monthly summary (count / expense / income / net) + upcoming recurring + selected day receipt stubs.
struct LedgerCalendarView: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme
    @State private var date = Date()

    private var dayKey: String { Day.key(date) }
    private var monthPrefix: String { LedgerFormat.monthPrefix(of: date) }

    private var monthTotals: LedgerTotals? {
        let items = model.ledger.entries.filter { !$0.voided && $0.businessDate.hasPrefix(monthPrefix) }
        return try? LedgerEngine.totals(items)
    }

    private var selectedDayEntries: [LedgerEntry] {
        model.ledger.entries.filter { !$0.voided && $0.businessDate == dayKey }
    }

    private var upcomingExpenses: [LedgerDue] {
        (try? LedgerEngine.remainingExpenses(model.ledger, from: dayKey)) ?? []
    }

    private var dedupedUpcomingExpenses: [LedgerDue] {
        var seen = Set<String>()
        var out: [LedgerDue] = []
        for item in upcomingExpenses {
            if seen.insert(item.rule.id).inserted { out.append(item) }
        }
        return out
    }

    var body: some View {
        let accountById = Dictionary(uniqueKeysWithValues: model.ledger.accounts.map { ($0.id, $0) })
        ScrollView {
            VStack(spacing: 18) {
                PoolCalendar(date: $date)

                // Streamlined monthly summary (Cungen 0.8.6.1 layout)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("\(monthPrefix) 月度汇总")
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        Text(monthTotals.map { "\($0.count) 笔收支" } ?? "暂无收支")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        miniMetric("支出", LedgerFormat.money(monthTotals?.expenseCents), PaperPalette.vermilion)
                        Spacer()
                        miniMetric("收入", LedgerFormat.money(monthTotals?.incomeCents), PaperPalette.sageInk)
                        Spacer()
                        miniMetric("结余", LedgerFormat.money(monthTotals?.netCents, signed: true), Color.primary)
                    }

                    if !upcomingExpenses.isEmpty {
                        Divider().opacity(0.25)
                        let snap = model.ledger
                        let deduped = dedupedUpcomingExpenses
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("本月还要扣", systemImage: "calendar.badge.clock")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(PaperPalette.vermilion)
                                Spacer()
                                Text("\(upcomingExpenses.count) 期未扣")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(deduped.prefix(4)) { due in
                                HStack {
                                    Text(due.rule.title).font(.caption.weight(.semibold))
                                    Text(LedgerFormat.shortDateLabel(due.date))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(LedgerFormat.money(due.rule.amountCents, currency: due.rule.currency))
                                        .font(.caption.weight(.bold).monospacedDigit())
                                    Button("入账") {
                                        model.settleRecurring(due, in: snap)
                                    }
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(PaperPalette.vermilion, in: Capsule())
                                    .foregroundStyle(.white)
                                }
                            }
                        }
                    }
                }
                .padding(16)
                .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                // Selected day stubs only
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("\(dayKey) 票根")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                        Spacer()
                        Button {
                            model.ledgerEditor = LedgerEntryRoute(
                                entry: nil,
                                expectedVersion: nil,
                                defaultAccountId: nil,
                                defaultDate: date
                            )
                        } label: {
                            Label("补记一笔", systemImage: "plus")
                                .font(.caption.weight(.bold))
                        }
                    }

                    if selectedDayEntries.isEmpty {
                        Text("这一天没有记账票根。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                            .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 16))
                    } else {
                        ForEach(selectedDayEntries) { entry in
                            let ver = model.ledger.versions[LedgerChange.entry(entry).entityId]
                            let source = accountById[entry.accountId]
                            let target = entry.targetAccountId.flatMap { accountById[$0] }
                            Button {
                                model.ledgerEditor = LedgerEntryRoute(
                                    entry: entry,
                                    expectedVersion: ver,
                                    defaultAccountId: entry.accountId,
                                    defaultDate: date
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
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
        .background(Desk())
        .navigationTitle("水池日历")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func miniMetric(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(color)
        }
    }
}
