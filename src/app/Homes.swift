import SwiftUI
import PhotosUI

struct StatusHome: View {
    var body: some View {
        StatusHomeView()
    }
}

struct LedgerHome: View {
    @EnvironmentObject private var model: LifeModel
    @State private var date = Date()
    @State private var focus: OverviewFocus = .dayExpense
    @State private var showRecurring = false

    private var activeAccountCount: Int {
        model.ledger.accounts.filter { !$0.archived }.count
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                DateRuler(date: $date)

                OverviewTicketFan(date: date, snapshot: model.ledger, focus: $focus)

                HStack(spacing: 12) {
                    Button {
                        model.ledgerEditor = LedgerEntryRoute(
                            entry: nil,
                            expectedVersion: nil,
                            defaultAccountId: nil,
                            defaultDate: date
                        )
                    } label: {
                        Label("记一笔", systemImage: "plus")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)

                    LedgerScreenshotButton(date: date)
                }

                OverviewDrawerView(
                    date: date,
                    snapshot: model.ledger,
                    onEditEntry: { entry, expectedVersion in
                        model.ledgerEditor = LedgerEntryRoute(
                            entry: entry,
                            expectedVersion: expectedVersion,
                            defaultAccountId: entry.accountId,
                            defaultDate: Day.date(entry.businessDate) ?? date
                        )
                    },
                    onAddEntry: {
                        model.ledgerEditor = LedgerEntryRoute(
                            entry: nil,
                            expectedVersion: nil,
                            defaultAccountId: nil,
                            defaultDate: date
                        )
                    },
                    onOpenRecurring: { showRecurring = true },
                    onSettleDue: { due, snap in model.settleRecurring(due, in: snap) },
                    onTogglePause: { rule, snap in
                        model.setRecurringPaused(!rule.paused, ruleId: rule.id, on: model.today, in: snap)
                    }
                )
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
        .background(Desk())
        .navigationTitle("记账")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink {
                    WalletStackView()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "wallet.bifold")
                        Text(activeAccountCount > 0 ? "钱包 · \(activeAccountCount)" : "钱包")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 14) {
                    NavigationLink {
                        LedgerCalendarView()
                    } label: {
                        Image(systemName: "calendar")
                            .accessibilityLabel("水池日历")
                    }
                    NavigationLink {
                        MonthlyReportView()
                    } label: {
                        Image(systemName: "chart.pie")
                            .accessibilityLabel("月报与支出去向")
                    }
                    Button {
                        showRecurring = true
                    } label: {
                        Image(systemName: "calendar.badge.clock")
                            .accessibilityLabel("周期账单")
                    }
                }
            }
        }
        .sheet(isPresented: $showRecurring) {
            RecurringManagerSheet()
        }
        .onChange(of: model.today) { old, _ in if Day.key(date) == old { date = Date() } }
    }
}

struct ScreenshotButton: View {
    let fact: Fact
    let date: Date
    @EnvironmentObject private var model: LifeModel
    @State private var item: PhotosPickerItem?
    @State private var busy = false

    var body: some View {
        let isBusy = busy
        PhotosPicker(selection: $item, matching: .images, preferredItemEncoding: .current) {
            Label(isBusy ? "正在识别…" : "读取截图", systemImage: "text.viewfinder")
                .padding(.horizontal, 19).frame(height: 44)
        }
        .lens()
        .disabled(busy)
        .onChange(of: item) { _, selected in
            guard let selected else { return }
            busy = true
            Task {
                defer { busy = false; item = nil }
                do {
                    guard let data = try await selected.loadTransferable(type: Data.self) else {
                        throw JournalError.invalid
                    }
                    model.notice = try await Capture.run(data, fact: fact, date: date)
                    model.reload(sync: true)
                } catch { model.notice = error.localizedDescription }
            }
        }
    }
}

struct ArchiveHome: View {
    var body: some View {
        ArchiveView()
    }
}
