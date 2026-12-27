import SwiftUI
import PhotosUI

struct StatusHome: View {
    var body: some View {
        StatusHomeView()
    }
}

struct LedgerHome: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var date = Date()
    @State private var focus: OverviewFocus = .dayExpense
    @State private var showRecurring = false
    @State private var showAI = false
    @State private var showImportBackup = false

    private var activeAccountCount: Int {
        model.ledger.accounts.filter { !$0.archived }.count
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                DateRuler(date: $date)

                if Day.allowsYesterday(Date()) {
                    midnightBanner
                }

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
                    todayKey: model.today,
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
                        model.setRecurringPaused(!rule.paused, ruleId: rule.id, on: model.today, in: snap, surfaceRootAlert: true)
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
            ToolbarItemGroup(placement: .topBarTrailing) {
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
                Menu {
                    Button("周期账单", systemImage: "calendar.badge.clock") { showRecurring = true }
                    Button("AI 记账助手", systemImage: "sparkles") { showAI = true }
                    Button("导入 CSV 与本地备份", systemImage: "externaldrive.badge.checkmark") { showImportBackup = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .accessibilityLabel("更多账本工具")
                }
            }
        }
        .navigationDestination(isPresented: $showAI) {
            AIAssistantView()
        }
        .navigationDestination(isPresented: $showImportBackup) {
            ImportBackupView()
        }
        .sheet(isPresented: $showRecurring) {
            RecurringManagerSheet().privacyCurtain()
        }
        .onChange(of: model.today) { old, _ in if Day.key(date) == old { date = Date() } }
    }

    private var midnightBanner: some View {
        let cal = Day.calendar()
        let isToday = cal.isDateInToday(date)
        let isYesterday = cal.isDateInYesterday(date)
        let text = isToday ? "凌晨时段 · 当前记账默认归属今天" : (isYesterday ? "凌晨时段 · 当前记账归属昨天" : "凌晨时段 · 当前查看 \(Day.key(date))")
        return HStack(spacing: 8) {
            Image(systemName: "moon.zzz")
                .font(.caption.weight(.bold))
                .foregroundStyle(PaperPalette.accent(scheme))
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer()
            Button(isToday ? "改算昨天" : "切回今天") {
                withAnimation(reduce ? nil : .snappy) {
                    date = isToday ? Day.offset(-1, from: Date()) : Date()
                }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(PaperPalette.accent(scheme))
            .layoutPriority(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
