import SwiftUI

/// Secondary Water Pool Calendar page pushed from Tab 2 (`记账`), featuring 「天光入池」 9-mode Metal skyPool shader,
/// pure-GPS weather capsule, 7-day forecast + offline 110-city search, daily income/expense cells, and Cungen 0.8.6.1 bottom layout.
struct LedgerCalendarView: View {
    @EnvironmentObject private var model: LifeModel
    @ObservedObject private var weather = WeatherService.shared
    @Environment(\.colorScheme) private var scheme
    @State private var date = Date()
    @State private var isScrubbing = false
    @State private var showWeatherSheet = false

    private var dayKey: String { Day.key(date) }
    private var monthPrefix: String { LedgerFormat.monthPrefix(of: date) }
    private var isViewingCurrentMonth: Bool { monthPrefix == String(model.today.prefix(7)) }

    private var monthEntries: [LedgerEntry] {
        model.ledger.entries.filter { !$0.voided && $0.businessDate.hasPrefix(monthPrefix) }
    }

    private var monthTotalsResult: (totals: LedgerTotals?, overflowed: Bool) {
        do {
            return (try LedgerEngine.totals(monthEntries), false)
        } catch {
            return (nil, true)
        }
    }
    private var hasMonthExpense: Bool { monthEntries.contains { $0.type == .expense } }
    private var hasMonthIncome: Bool { monthEntries.contains { $0.type == .income } }

    private var selectedDayEntries: [LedgerEntry] {
        model.ledger.entries.filter { !$0.voided && $0.businessDate == dayKey }
    }

    /// Anchored strictly to `model.today` and shown only for the current month.
    private var upcomingExpenses: [LedgerDue] {
        guard isViewingCurrentMonth else { return [] }
        return (try? LedgerEngine.remainingExpenses(model.ledger, from: model.today)) ?? []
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
                weatherCapsuleBar

                PoolCalendar(date: $date, skyKind: weather.effectiveKind, isScrubbing: $isScrubbing)

                // Streamlined monthly summary (Cungen 0.8.6.1 layout)
                let mRes = monthTotalsResult
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("\(monthPrefix) 月度汇总")
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        Text(mRes.overflowed ? "汇总超限" : (mRes.totals.map { "\($0.count) 笔收支" } ?? "暂无收支"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        miniMetric("支出", mRes.overflowed ? "超限" : (hasMonthExpense ? LedgerFormat.money(mRes.totals?.expenseCents) : "—"), PaperPalette.accent(scheme))
                        Spacer()
                        miniMetric("收入", mRes.overflowed ? "超限" : (hasMonthIncome ? LedgerFormat.money(mRes.totals?.incomeCents) : "—"), PaperPalette.sageInk(scheme))
                        Spacer()
                        miniMetric("结余", mRes.overflowed ? "超限" : LedgerFormat.money(mRes.totals?.netCents, signed: true), Color.primary)
                    }

                    if !upcomingExpenses.isEmpty {
                        Divider().opacity(0.25)
                        let snap = model.ledger
                        let deduped = dedupedUpcomingExpenses
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("本月还要扣", systemImage: "calendar.badge.clock")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(PaperPalette.accent(scheme))
                                Spacer()
                                Text("\(upcomingExpenses.count) 期未扣")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(deduped.prefix(4)) { due in
                                HStack(spacing: 6) {
                                    Text(due.rule.title)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Text(LedgerFormat.shortDateLabel(due.date))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(LedgerFormat.money(due.rule.amountCents, currency: due.rule.currency))
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .lineLimit(1)
                                        .layoutPriority(1)
                                    Button("入账") {
                                        model.settleRecurring(due, in: snap)
                                    }
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(PaperPalette.accent(scheme), in: Capsule())
                                    .foregroundStyle(.white)
                                    .layoutPriority(1)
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
        .scrollDisabled(isScrubbing)
        .background(Desk())
        .navigationTitle("水池日历")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await weather.refreshIfNeeded()
        }
        .onChange(of: model.today) { old, _ in
            if Day.key(date) == old { date = Date() }
        }
        .sheet(isPresented: $showWeatherSheet) {
            WeatherDetailSheet().privacyCurtain()
        }
    }

    private var weatherCapsuleBar: some View {
        let icon = weather.effectiveKind?.symbol ?? "cloud.sun"
        return Button {
            showWeatherSheet = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(PaperPalette.accent(scheme))
                if let r = weather.report {
                    Text("\(r.cityName) · \(weather.previewKind?.title ?? r.kind.title) \(Int(r.temperatureC.rounded()))°")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if weather.previewKind != nil {
                        Text("预览")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(PaperPalette.accent(scheme).opacity(0.16), in: Capsule())
                            .foregroundStyle(PaperPalette.accent(scheme))
                    }
                } else {
                    Text(weather.loading ? "正在获取天光天气…" : "天光天气 · 点按定位或选城")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                Text("7 日预报")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .lens()
        }
        .buttonStyle(.plain)
    }

    private func miniMetric(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(color)
        }
    }
}

private struct WeatherDetailSheet: View {
    @ObservedObject private var weather = WeatherService.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @AppStorage("calendarWeatherEnabled") private var weatherEnabled = true
    @AppStorage("calendarWeatherFXEnabled") private var weatherFXEnabled = true
    @State private var cityQuery = ""

    var body: some View {
        NavigationStack {
            List {
                if let r = weather.report {
                    Section("实时天光（\(r.cityName) · \(r.sourceLabel)）") {
                        HStack {
                            Image(systemName: r.kind.symbol)
                                .font(.title)
                                .foregroundStyle(PaperPalette.accent(scheme))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(Int(r.temperatureC.rounded()))°C · \(r.kind.title)")
                                    .font(.title3.bold().monospacedDigit())
                                Text("体感 \(Int(r.apparentC.rounded()))° · 湿度 \(r.humidityPct)% · 风速 \(Int(r.windKmh.rounded())) km/h")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("刷新") { Task { await weather.refresh(force: true) } }
                                .font(.caption.weight(.bold))
                                .disabled(weather.loading)
                        }
                        if !weather.statusNote.isEmpty && weather.statusNote != "已更新" {
                            Text(weather.statusNote)
                                .font(.caption)
                                .foregroundStyle(PaperPalette.accent(scheme))
                        }
                        Text("更新于 \(r.updatedAt, format: .dateTime.hour().minute()) · 纯系统定位/手动选城，绝不走 IP 定位")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if !r.daily.isEmpty {
                        Section("未来 7 天温条预报") {
                            let minAll = r.daily.map(\.minTempC).min() ?? 0
                            let maxAll = r.daily.map(\.maxTempC).max() ?? 30
                            let span = max(1.0, maxAll - minAll)
                            ForEach(r.daily) { day in
                                HStack(spacing: 10) {
                                    Text(LedgerFormat.shortDateLabel(day.date))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .frame(width: 42, alignment: .leading)
                                    Image(systemName: day.kind.symbol)
                                        .foregroundStyle(PaperPalette.blueInk(scheme))
                                        .frame(width: 22)
                                    Text("\(Int(day.minTempC.rounded()))°")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 30, alignment: .trailing)
                                    GeometryReader { geo in
                                        let barWidth = min(geo.size.width, max(8, CGFloat((day.maxTempC - day.minTempC) / span) * geo.size.width))
                                        let rawLeft = CGFloat((day.minTempC - minAll) / span) * geo.size.width
                                        let clampedLeft = min(max(0, rawLeft), max(0, geo.size.width - barWidth))
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(.secondary.opacity(0.14))
                                            Capsule()
                                                .fill(LinearGradient(colors: [Ink.blue, PaperPalette.vermilion], startPoint: .leading, endPoint: .trailing))
                                                .frame(width: barWidth)
                                                .offset(x: clampedLeft)
                                        }
                                    }
                                    .frame(height: 6)
                                    Text("\(Int(day.maxTempC.rounded()))°")
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .frame(width: 30, alignment: .trailing)
                                }
                            }
                        }
                    }
                } else {
                    Section("实时天光") {
                        Text(weather.statusNote.isEmpty ? "尚未获取天气，点下方启用系统定位或直接搜索城市。" : weather.statusNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("9 种天光氛围预览（Metal 水波着色器）") {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            Button("跟随实时") { weather.previewKind = nil }
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(weather.previewKind == nil ? PaperPalette.accent(scheme).opacity(0.18) : Color.secondary.opacity(0.1), in: Capsule())
                                .foregroundStyle(weather.previewKind == nil ? PaperPalette.accent(scheme) : .primary)
                            ForEach(SkyWeatherKind.allCases) { kind in
                                Button {
                                    weather.previewKind = kind
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: kind.symbol)
                                        Text(kind.title)
                                    }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(weather.previewKind == kind ? PaperPalette.accent(scheme).opacity(0.18) : Color.secondary.opacity(0.1), in: Capsule())
                                    .foregroundStyle(weather.previewKind == kind ? PaperPalette.accent(scheme) : .primary)
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .buttonStyle(.plain)
                }

                Section("定位方式与离线 110 城搜索") {
                    Button {
                        Task { await weather.useSystemGPS() }
                    } label: {
                        Label("使用设备系统定位（GPS · 开 VPN 不漂移）", systemImage: "location.fill")
                    }
                    TextField("搜索城市中文 / 拼音 / 省份（如 杭州、cd、东京）", text: $cityQuery)
                    ForEach(CityCatalog.search(cityQuery).prefix(18)) { city in
                        Button {
                            Task { await weather.chooseManualCity(city) }
                        } label: {
                            HStack {
                                Text(city.name).font(.subheadline.weight(.medium))
                                Text(city.region).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if weather.selectedCity?.id == city.id {
                                    Image(systemName: "checkmark").foregroundStyle(PaperPalette.accent(scheme))
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }

                Section("开关") {
                    Toggle("允许日历天气联网（Open-Meteo）", isOn: $weatherEnabled)
                        .onChange(of: weatherEnabled) { _, enabled in
                            weather.handleNetworkToggle(enabled: enabled)
                        }
                    Toggle("启用「天光入池」Metal 天光着色", isOn: $weatherFXEnabled)
                }
            }
            .navigationTitle("天光入池天气")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}
