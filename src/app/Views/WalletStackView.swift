import SwiftUI
import PhotosUI

/// Interactive layered physical card stack wallet backed by `LedgerRepository` and `LedgerEngine`.
struct WalletStackView: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var activeAccountId: String?
    @State private var editingAccount: AccountEditRoute?
    @State private var fxRoute: FXRateRoute?
    @State private var projectionDays = 30
    @State private var showArchived = false

    private var activeAccounts: [LedgerAccount] {
        model.ledger.accounts.filter { !$0.archived }
    }

    private var archivedAccounts: [LedgerAccount] {
        model.ledger.accounts.filter(\.archived)
    }

    /// Real-time balances strictly as of `model.today` so future-dated entries align with `LedgerEngine.projection`.
    private var asOfTodayLedger: LedgerSnapshot {
        var copy = model.ledger
        copy.entries = model.ledger.entries.filter { $0.businessDate <= model.today }
        return copy
    }

    private var futureDatedEntryCount: Int {
        model.ledger.entries.filter { !$0.voided && $0.businessDate > model.today }.count
    }

    private var balanceResult: (values: [String: Int64]?, failed: Bool) {
        do {
            return (try LedgerEngine.balances(asOfTodayLedger), false)
        } catch {
            return (nil, true)
        }
    }

    private var frontAccount: LedgerAccount? {
        if let id = activeAccountId, let found = activeAccounts.first(where: { $0.id == id }) {
            return found
        }
        return activeAccounts.first
    }

    /// Overflow-safe CNY net worth computation; returns `nil` (`—`) when zero accounts have CNY/FX quotes.
    private var netWorthSummary: (netCents: Int64?, unquotedCount: Int, overflowed: Bool, balanceError: Bool) {
        guard !activeAccounts.isEmpty else { return (nil, 0, false, false) }
        let br = balanceResult
        guard let map = br.values else { return (nil, 0, false, true) }
        var total: Int64 = 0
        var quotedCount = 0
        var missing = 0
        for acc in activeAccounts {
            let bal = map[acc.id] ?? acc.initialCents
            if acc.currency == .CNY {
                guard let next = LedgerFormat.safeAdd(total, bal) else { return (nil, missing, true, false) }
                total = next
                quotedCount += 1
            } else {
                do {
                    let rate = try LedgerEngine.quote(acc.currency, in: model.ledger)
                    guard let mag = Int64(exactly: bal.magnitude),
                          let cny = try? LedgerEngine.convert(mag, from: rate),
                          let signed = LedgerFormat.safeSigned(cny, negative: bal < 0),
                          let next = LedgerFormat.safeAdd(total, signed) else {
                        return (nil, missing, true, false)
                    }
                    total = next
                    quotedCount += 1
                } catch {
                    missing += 1
                }
            }
        }
        return (quotedCount > 0 ? total : nil, missing, false, false)
    }

    private var orderedStack: [LedgerAccount] {
        guard let front = frontAccount else { return activeAccounts }
        let rest = activeAccounts.filter { $0.id != front.id }
        return rest + [front]
    }

    private var frontEntries: [LedgerEntry] {
        guard let front = frontAccount else { return [] }
        return model.ledger.entries.filter {
            !$0.voided && ($0.accountId == front.id || $0.targetAccountId == front.id)
        }
    }

    private func monthlyFlow(for acc: LedgerAccount) -> (inflow: Int64?, outflow: Int64?, overflowed: Bool, futureCount: Int) {
        let prefix = String(model.today.prefix(7))
        var inflow: Int64 = 0
        var outflow: Int64 = 0
        var hasInflow = false
        var hasOutflow = false
        var futureCount = 0
        for entry in frontEntries where entry.businessDate.hasPrefix(prefix) {
            if entry.businessDate > model.today {
                futureCount += 1
                continue
            }
            if entry.accountId == acc.id {
                if entry.type == .income {
                    guard let next = LedgerFormat.safeAdd(inflow, entry.amountCents) else { return (nil, nil, true, futureCount) }
                    inflow = next
                    hasInflow = true
                } else {
                    guard let next = LedgerFormat.safeAdd(outflow, entry.amountCents) else { return (nil, nil, true, futureCount) }
                    outflow = next
                    hasOutflow = true
                }
            }
            if entry.targetAccountId == acc.id {
                let leg = entry.targetCents ?? entry.amountCents
                guard let next = LedgerFormat.safeAdd(inflow, leg) else { return (nil, nil, true, futureCount) }
                inflow = next
                hasInflow = true
            }
        }
        return (hasInflow ? inflow : nil, hasOutflow ? outflow : nil, false, futureCount)
    }

    private var projectionSteps: [BalanceStep] {
        (try? LedgerEngine.projection(model.ledger, from: model.today, days: projectionDays)) ?? []
    }

    private func cycleToNextAccount() {
        guard activeAccounts.count > 1, let front = frontAccount,
              let idx = activeAccounts.firstIndex(where: { $0.id == front.id }) else { return }
        let next = activeAccounts[(idx + 1) % activeAccounts.count]
        withAnimation(reduce ? nil : .spring(duration: 0.42, bounce: 0.2)) {
            activeAccountId = next.id
        }
    }

    var body: some View {
        let br = balanceResult
        ScrollView {
            VStack(spacing: 20) {
                netWorthHeader

                if activeAccounts.isEmpty {
                    emptyWalletCard
                } else {
                    cardStackArea(balanceMap: br.values)
                    if let front = frontAccount {
                        selectedAccountPanel(front)
                        projectionSection(front)
                        accountLedgerSection(front)
                    }
                }

                if !archivedAccounts.isEmpty {
                    DisclosureGroup("已归档账户（\(archivedAccounts.count)）", isExpanded: $showArchived) {
                        VStack(spacing: 8) {
                            ForEach(archivedAccounts) { acc in
                                let ver = model.ledger.versions[LedgerChange.account(acc).entityId]
                                HStack {
                                    Text(acc.name).font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text(LedgerFormat.money(br.values?[acc.id], currency: acc.currency))
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Button("编辑") {
                                        editingAccount = AccountEditRoute(account: acc, expectedVersion: ver)
                                    }
                                    .font(.caption.weight(.semibold))
                                }
                                .padding(12)
                                .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                        .padding(.top, 6)
                    }
                    .padding(.horizontal, 4)
                }
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .background(Desk())
        .navigationTitle("钱包")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    fxRoute = FXRateRoute(initialRates: model.ledger.rates, initialVersions: model.ledger.versions)
                } label: {
                    Image(systemName: "dollarsign.circle")
                        .accessibilityLabel("多币种汇率")
                }
                Button {
                    editingAccount = AccountEditRoute(account: nil, expectedVersion: nil)
                } label: {
                    Image(systemName: "plus").accessibilityLabel("新建账户")
                }
            }
        }
        .sheet(item: $editingAccount) { route in
            AccountEditorSheet(route: route).privacyCurtain()
        }
        .sheet(item: $fxRoute) { route in
            FXRateManagerSheet(route: route).privacyCurtain()
        }
    }

    private var netWorthHeader: some View {
        let summary = netWorthSummary
        return HStack(alignment: .bottom, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("净资产（人民币口径）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(summary.balanceError ? "余额待校验" : (summary.overflowed ? "超出显示上限" : LedgerFormat.money(summary.netCents)))
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .contentTransition(.numericText())
                if summary.unquotedCount > 0 {
                    Text("另有 \(summary.unquotedCount) 个外币账户未配置汇率，未折算进合计")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if futureDatedEntryCount > 0 {
                    Text("实时余额截至今日，另有 \(futureDatedEntryCount) 笔未来提前入账计入下方余额推演")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { cycleToNextAccount() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.up")
                    Text("\(activeAccounts.count) 张卡")
                }
                .font(.caption.weight(.bold))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .lens()
            .layoutPriority(1)
        }
        .padding(.horizontal, 4)
    }

    private var emptyWalletCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "creditcard.and.123")
                .font(.system(size: 36))
                .foregroundStyle(PaperPalette.accent(scheme))
            Text(archivedAccounts.isEmpty ? "还没有实体账户卡片" : "当前没有活跃账户")
                .font(.headline)
            Text(archivedAccounts.isEmpty
                 ? "创建常用账户后，所有收支、转账、还款与周期余额预测都会实时联动。"
                 : "所有已有账户都已归档，可展开下方「已归档账户」恢复，或新建卡片。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if archivedAccounts.isEmpty {
                Button("一键建好常用钱包（微信/支付宝/储蓄卡/信用卡）") {
                    model.seedDefaultAccounts()
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
            } else {
                Button("查看已归档账户（\(archivedAccounts.count)）") {
                    withAnimation { showArchived = true }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
            }
            Button("手动新建一张卡片") {
                editingAccount = AccountEditRoute(account: nil, expectedVersion: nil)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func cardStackArea(balanceMap: [String: Int64]?) -> some View {
        let stack = orderedStack
        let cardHeight: CGFloat = 200
        let stepOffset: CGFloat = 34
        let totalHeight = cardHeight + CGFloat(max(0, stack.count - 1)) * stepOffset
        return ZStack(alignment: .top) {
            ForEach(Array(stack.enumerated()), id: \.element.id) { idx, acc in
                let isFront = idx == stack.count - 1
                let bal = balanceMap?[acc.id]
                let expectedVer = model.ledger.versions[LedgerChange.account(acc).entityId]
                PhysicalWalletCard(
                    account: acc,
                    balanceCents: bal,
                    isFront: isFront,
                    onPeelFilm: {
                        var updated = acc
                        updated.filmPeeled = true
                        return model.saveAccount(updated, replacing: expectedVer) == nil
                    }
                )
                .offset(y: CGFloat(idx) * stepOffset)
                .scaleEffect(isFront ? 1.0 : max(0.92, 1.0 - CGFloat(stack.count - 1 - idx) * 0.024))
                .zIndex(Double(idx))
                .onTapGesture {
                    if isFront {
                        cycleToNextAccount()
                    } else {
                        withAnimation(reduce ? nil : .spring(duration: 0.42, bounce: 0.2)) {
                            activeAccountId = acc.id
                        }
                    }
                }
            }
        }
        .frame(height: totalHeight)
        .sensoryFeedback(.selection, trigger: frontAccount?.id)
    }

    private func selectedAccountPanel(_ acc: LedgerAccount) -> some View {
        let flow = monthlyFlow(for: acc)
        let expectedVer = model.ledger.versions[LedgerChange.account(acc).entityId]
        return VStack(spacing: 12) {
            VStack(spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本月流入（截至今日）").font(.caption2).foregroundStyle(.secondary)
                        Text(flow.overflowed ? "超出上限" : LedgerFormat.money(flow.inflow, currency: acc.currency))
                            .font(.subheadline.weight(.bold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .foregroundStyle(PaperPalette.sageInk(scheme))
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("本月流出（截至今日）").font(.caption2).foregroundStyle(.secondary)
                        Text(flow.overflowed ? "超出上限" : LedgerFormat.money(flow.outflow, currency: acc.currency))
                            .font(.subheadline.weight(.bold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .foregroundStyle(PaperPalette.accent(scheme))
                    }
                }
                if flow.futureCount > 0 {
                    HStack {
                        Text("含 \(flow.futureCount) 笔本月未来提前入账（未计入今日实时余额）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            HStack(spacing: 10) {
                Button {
                    model.ledgerEditor = LedgerEntryRoute(
                        entry: nil,
                        expectedVersion: nil,
                        defaultAccountId: acc.id,
                        defaultDate: Date()
                    )
                } label: {
                    Label("用这张记一笔", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)

                Button {
                    editingAccount = AccountEditRoute(account: acc, expectedVersion: expectedVer)
                } label: {
                    Label("编辑卡片", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                }
                .lens()
            }
        }
    }

    private func projectionSection(_ acc: LedgerAccount) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("未来余额推演", systemImage: "chart.xyaxis.line")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Picker("推演天数", selection: $projectionDays) {
                    Text("30 天").tag(30)
                    Text("90 天").tag(90)
                }
                .pickerStyle(.segmented)
                .frame(width: 132)
            }

            if projectionSteps.isEmpty {
                Text("暂无推演数据").font(.caption).foregroundStyle(.secondary)
            } else {
                BalanceProjectionChart(steps: projectionSteps, accountId: acc.id, currency: acc.currency)
            }
        }
        .padding(16)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func accountLedgerSection(_ acc: LedgerAccount) -> some View {
        let accountById = Dictionary(uniqueKeysWithValues: model.ledger.accounts.map { ($0.id, $0) })
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("\(acc.name) · 流水明细", systemImage: "list.bullet.rectangle")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text("\(frontEntries.count) 笔")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if frontEntries.isEmpty {
                Text("这张卡还没有流水记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
                    .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 16))
            } else {
                ForEach(frontEntries.prefix(20)) { entry in
                    let expectedVer = model.ledger.versions[LedgerChange.entry(entry).entityId]
                    let source = accountById[entry.accountId]
                    let target = entry.targetAccountId.flatMap { accountById[$0] }
                    Button {
                        model.ledgerEditor = LedgerEntryRoute(
                            entry: entry,
                            expectedVersion: expectedVer,
                            defaultAccountId: acc.id,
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
    }
}

/// Physical bank/wallet card with metallic chip, async cached avatar, auto-contrast ink, and smooth right-middle diagonal peelable film.
private struct PhysicalWalletCard: View {
    let account: LedgerAccount
    let balanceCents: Int64?
    let isFront: Bool
    let onPeelFilm: () -> Bool
    @State private var committedPeel: CGFloat = 0
    @GestureState private var dragPeel: CGFloat = 0
    @State private var peeling = false
    @State private var loadedAvatar: UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var baseColor: Color { PaperPalette.color(hex: account.colorHex) }
    private var lightCard: Bool { PaperPalette.isLight(hex: account.colorHex) }
    private var primaryInk: Color { lightCard ? PaperPalette.espresso : .white }
    private var secondaryInk: Color { lightCard ? PaperPalette.mutedInk : .white.opacity(0.76) }
    private var preset: BrandPreset? { BrandCatalog.find(key: account.iconKey) }

    private func completePeel() {
        guard !peeling else { return }
        peeling = true
        withAnimation(reduce ? nil : .spring(duration: 0.36, bounce: 0.12)) {
            committedPeel = 1.0
        }
        Task { @MainActor in
            if !reduce { try? await Task.sleep(for: .milliseconds(340)) }
            let ok = onPeelFilm()
            if !ok {
                withAnimation(reduce ? nil : .snappy) { committedPeel = 0 }
            }
            peeling = false
        }
    }

    var body: some View {
        let displayAvatar = loadedAvatar ?? AccountPhotoStore.cachedImage(named: account.customPhotoPath)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(
                    colors: lightCard
                        ? [baseColor, Color(red: 0.96, green: 0.94, blue: 0.91), baseColor.opacity(0.9)]
                        : [baseColor, baseColor.opacity(0.84), Color.black.opacity(0.7)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .overlay(alignment: .bottomTrailing) {
                    if let preset {
                        Text(preset.monogram)
                            .font(.system(size: 108, weight: .black, design: .rounded))
                            .foregroundStyle(primaryInk.opacity(0.06))
                            .offset(x: 10, y: 22)
                            .allowsHitTesting(false)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(lightCard ? Color.black.opacity(0.1) : .white.opacity(0.28), lineWidth: 1)
                )
                .shadow(color: .black.opacity(isFront ? 0.22 : 0.12), radius: isFront ? 16 : 8, y: isFront ? 10 : 4)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    ZStack {
                        if let displayAvatar {
                            Image(uiImage: displayAvatar)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 40, height: 40)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(primaryInk.opacity(0.5), lineWidth: 1.5))
                        } else {
                            Circle()
                                .fill(primaryInk.opacity(0.15))
                                .frame(width: 40, height: 40)
                            if let preset {
                                Text(preset.monogram)
                                    .font(.system(size: 17, weight: .bold, design: .rounded))
                                    .foregroundStyle(primaryInk)
                            } else {
                                Image(systemName: "creditcard.fill")
                                    .foregroundStyle(primaryInk)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.name)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(primaryInk)
                            .lineLimit(1)
                        Text("\(LedgerFormat.accountKindLabel(account.kind)) · \(account.currency.rawValue)")
                            .font(.caption)
                            .foregroundStyle(secondaryInk)
                    }
                    Spacer()

                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.90, green: 0.80, blue: 0.56).opacity(0.8), Color(red: 0.72, green: 0.60, blue: 0.38).opacity(0.6)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ))
                        .frame(width: 28, height: 20)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(primaryInk.opacity(0.2), lineWidth: 0.7))
                }

                Spacer()

                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("实时余额")
                            .font(.caption2)
                            .foregroundStyle(secondaryInk)
                        Text(LedgerFormat.money(balanceCents, currency: account.currency))
                            .font(.system(size: 32, weight: .heavy, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(primaryInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                            .contentTransition(.numericText())
                    }
                    Spacer()
                    if account.kind == .credit {
                        Text("信用账户")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(primaryInk.opacity(0.14), in: Capsule())
                            .foregroundStyle(primaryInk)
                    }
                }
            }
            .padding(20)

            if !account.filmPeeled {
                rightMiddlePeelableFilm
            }
        }
        .frame(height: 200)
        .coordinateSpace(name: "peelCard")
        .task(id: account.customPhotoPath) {
            loadedAvatar = await AccountPhotoStore.loadImageAsync(named: account.customPhotoPath)
        }
    }

    private var rightMiddlePeelableFilm: some View {
        let progress = max(committedPeel, dragPeel)
        return GeometryReader { geo in
            ZStack(alignment: .trailing) {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LinearGradient(
                        colors: [baseColor.opacity(0.22), .white.opacity(0.24), baseColor.opacity(0.18)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                    .overlay(
                        DiagonalFilmSheen()
                            .fill(.white.opacity(0.24))
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    )
                    .mask(DiagonalPeelMask(progress: progress))
                    .opacity(max(0, 1.0 - progress * 0.85))
                    .allowsHitTesting(false)

                if progress > 0.02 && progress < 0.98 {
                    DiagonalPeelCrease(progress: progress)
                        .fill(LinearGradient(
                            colors: [.white.opacity(0.62), .white.opacity(0.18)],
                            startPoint: .leading, endPoint: .trailing
                        ))
                        .shadow(color: .black.opacity(0.22), radius: 5, x: -3, y: 2)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .allowsHitTesting(false)
                }

                if isFront {
                    Button { completePeel() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left.2")
                                .font(.caption2.bold())
                            Text("斜撕膜")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.55), lineWidth: 1))
                        .foregroundStyle(primaryInk)
                    }
                    .padding(.trailing, 12)
                    .offset(x: -progress * geo.size.width * 0.45)
                    .opacity(max(0, 1.0 - progress * 1.15))
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12, coordinateSpace: .named("peelCard"))
                            .updating($dragPeel) { value, state, _ in
                                guard !peeling else { return }
                                let dx = -value.translation.width
                                let dy = abs(value.translation.height)
                                guard dx > dy * 1.2, dx > 0 else { return }
                                state = min(1.0, dx / max(110, geo.size.width * 0.55))
                            }
                            .onEnded { value in
                                guard !peeling else { return }
                                let dx = -value.translation.width
                                let dy = abs(value.translation.height)
                                if dx > dy * 1.1 && dx > geo.size.width * 0.24 {
                                    completePeel()
                                }
                            }
                    )
                }
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: account.filmPeeled)
    }
}

private struct DiagonalPeelMask: Shape {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let cutTop = rect.width * (1.0 - progress * 1.15)
        let cutBottom = rect.width * (1.18 - progress * 1.35)
        var p = Path()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: max(0, cutTop), y: 0))
        p.addLine(to: CGPoint(x: max(0, cutBottom), y: rect.height))
        p.addLine(to: CGPoint(x: 0, y: rect.height))
        p.closeSubpath()
        return p
    }
}

private struct DiagonalPeelCrease: Shape {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let cutTop = rect.width * (1.0 - progress * 1.15)
        let cutBottom = rect.width * (1.18 - progress * 1.35)
        let flapW = min(34, 14 + progress * 24)
        var p = Path()
        p.move(to: CGPoint(x: cutTop, y: 0))
        p.addLine(to: CGPoint(x: cutTop - flapW, y: 0))
        p.addLine(to: CGPoint(x: cutBottom - flapW * 1.1, y: rect.height))
        p.addLine(to: CGPoint(x: cutBottom, y: rect.height))
        p.closeSubpath()
        return p
    }
}

private struct DiagonalFilmSheen: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.width * 0.24, y: 0))
        p.addLine(to: CGPoint(x: rect.width * 0.46, y: 0))
        p.addLine(to: CGPoint(x: rect.width * 0.16, y: rect.height))
        p.addLine(to: CGPoint(x: -rect.width * 0.06, y: rect.height))
        p.closeSubpath()
        return p
    }
}

struct AccountEditRoute: Identifiable {
    let id = UUID()
    let account: LedgerAccount?
    let expectedVersion: String?
}

struct AccountEditorSheet: View {
    let route: AccountEditRoute
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss

    @State private var draftAccountId: String
    @State private var name: String
    @State private var kind: AccountKind
    @State private var currency: CurrencyCode
    @State private var initialText: String
    @State private var iconKey: String
    @State private var colorHex: String
    @State private var customPhotoPath: String?
    @State private var newlySavedPhotos: [String] = []
    @State private var photoLoadGen: UInt64 = 0
    @State private var photoLoading = false
    @State private var didCommit = false
    @State private var archived: Bool
    @State private var bankQuery = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var errorMessage: String?

    init(route: AccountEditRoute) {
        self.route = route
        let existing = route.account
        _draftAccountId = State(initialValue: existing?.id ?? "acc-\(UUID().uuidString.lowercased())")
        _name = State(initialValue: existing?.name ?? "")
        _kind = State(initialValue: existing?.kind ?? .ewallet)
        _currency = State(initialValue: existing?.currency ?? .CNY)
        _initialText = State(initialValue: existing.map { LedgerFormat.plainDecimal($0.initialCents) } ?? "0.00")
        _iconKey = State(initialValue: existing?.iconKey ?? "wechat")
        _colorHex = State(initialValue: existing?.colorHex ?? "#2B7A4B")
        _customPhotoPath = State(initialValue: existing?.customPhotoPath)
        _archived = State(initialValue: existing?.archived ?? false)
    }

    private func cleanupPhotos(keeping kept: String?) {
        for file in newlySavedPhotos where file != kept {
            AccountPhotoStore.remove(named: file)
        }
        if let original = route.account?.customPhotoPath, original != kept {
            AccountPhotoStore.remove(named: original)
        }
    }

    private func save() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            errorMessage = "请填写账户名称"
            return
        }
        guard let initialCents = LedgerFormat.parseCents(initialText.isEmpty ? "0" : initialText, allowNegative: true) else {
            errorMessage = "初始余额格式无效（支持负数，如信用卡欠款 -500.00）"
            return
        }
        let existing = route.account
        let account = LedgerAccount(
            id: draftAccountId,
            name: cleanName,
            kind: kind,
            currency: existing?.currency ?? currency,
            initialCents: initialCents,
            iconKey: iconKey,
            customPhotoPath: customPhotoPath,
            colorHex: colorHex,
            filmPeeled: existing?.filmPeeled ?? false,
            archived: archived,
            sortOrder: existing?.sortOrder ?? model.ledger.accounts.count
        )
        if let err = model.saveAccount(account, replacing: route.expectedVersion) {
            errorMessage = err
        } else {
            didCommit = true
            cleanupPhotos(keeping: customPhotoPath)
            dismiss()
        }
    }

    var body: some View {
        let existing = route.account
        let currentPhoto = customPhotoPath
        NavigationStack {
            Form {
                Section("搜索银行 / 钱包预设") {
                    TextField("搜招商、微信、支付宝、工行、白卡…", text: $bankQuery)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(BrandCatalog.searchBanks(bankQuery)) { preset in
                                Button {
                                    if name.isEmpty { name = preset.name }
                                    iconKey = preset.key
                                    colorHex = preset.colorHex
                                    if existing == nil { kind = preset.defaultKind }
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(preset.monogram)
                                            .font(.caption.bold())
                                            .frame(width: 22, height: 22)
                                            .background(PaperPalette.color(hex: preset.colorHex), in: Circle())
                                            .foregroundStyle(PaperPalette.isLight(hex: preset.colorHex) ? PaperPalette.espresso : .white)
                                        Text(preset.name).font(.caption.weight(.medium))
                                    }
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(iconKey == preset.key ? PaperPalette.vermilion.opacity(0.16) : Color.secondary.opacity(0.1), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Section("基本信息") {
                    TextField("账户名称", text: $name)
                    Picker("类型", selection: $kind) {
                        Text("电子钱包").tag(AccountKind.ewallet)
                        Text("储蓄卡").tag(AccountKind.debit)
                        Text("信用卡").tag(AccountKind.credit)
                        Text("现金").tag(AccountKind.cash)
                        Text("投资账户").tag(AccountKind.investment)
                    }
                    if existing == nil {
                        Picker("币种", selection: $currency) {
                            ForEach(CurrencyCode.allCases, id: \.self) { code in
                                Text(LedgerFormat.name(code)).tag(code)
                            }
                        }
                    } else {
                        LabeledContent("币种", value: LedgerFormat.name(currency))
                    }
                    TextField("初始余额（信用卡欠款可填负数）", text: $initialText)
                        .keyboardType(.numbersAndPunctuation)
                        .monospacedDigit()
                }

                Section("卡片颜色与自定义头像") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(BrandCatalog.cardSwatches, id: \.self) { hex in
                                Button { colorHex = hex } label: {
                                    Circle()
                                        .fill(PaperPalette.color(hex: hex))
                                        .frame(width: 30, height: 30)
                                        .overlay(Circle().stroke(.black.opacity(0.12), lineWidth: 1))
                                        .overlay(
                                            Circle().stroke(PaperPalette.vermilion, lineWidth: colorHex == hex ? 2.5 : 0)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    HStack {
                        PhotosPicker(selection: $photoItem, matching: .images, preferredItemEncoding: .current) {
                            Label(currentPhoto == nil ? "选择自定义头像照片" : "更换自定义头像照片", systemImage: "photo.circle")
                        }
                        Spacer()
                        if currentPhoto != nil {
                            Button("清除", role: .destructive) { customPhotoPath = nil }
                                .font(.caption)
                        }
                    }
                }

                if existing != nil {
                    Section {
                        Toggle("归档此账户（保留历史流水，不在卡堆展示）", isOn: $archived)
                    }
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.caption)
                }
            }
            .navigationTitle(existing == nil ? "新建账户" : "编辑账户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(photoLoading)
                }
            }
            .onDisappear {
                photoLoadGen &+= 1
                if !didCommit {
                    for file in newlySavedPhotos { AccountPhotoStore.remove(named: file) }
                }
            }
            .onChange(of: photoItem) { _, selected in
                guard let selected else { return }
                let targetId = draftAccountId
                photoLoadGen &+= 1
                let gen = photoLoadGen
                photoLoading = true
                Task {
                    defer {
                        if photoLoadGen == gen { photoLoading = false }
                        photoItem = nil
                    }
                    do {
                        guard let data = try await selected.loadTransferable(type: Data.self) else {
                            throw JournalError.invalid
                        }
                        let stored = try await AccountPhotoStore.saveDownscaled(data, accountId: targetId)
                        if photoLoadGen != gen || didCommit {
                            AccountPhotoStore.remove(named: stored)
                            return
                        }
                        newlySavedPhotos.append(stored)
                        customPhotoPath = stored
                    } catch {
                        if photoLoadGen == gen {
                            errorMessage = "头像保存失败：\(error.localizedDescription)"
                        }
                    }
                }
            }
        }
    }
}

struct FXRateRoute: Identifiable {
    let id = UUID()
    let initialRates: [FXRate]
    let initialVersions: [String: String]
}

/// Manages local FX quotes (micros to CNY) for all 9 non-CNY currencies with retry-safe optimistic lock version tracking.
struct FXRateManagerSheet: View {
    let route: FXRateRoute
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss
    @State private var inputs: [CurrencyCode: String] = [:]
    @State private var liveRates: [FXRate]
    @State private var liveVersions: [String: String]
    @State private var errorMessage: String?

    init(route: FXRateRoute) {
        self.route = route
        _liveRates = State(initialValue: route.initialRates)
        _liveVersions = State(initialValue: route.initialVersions)
    }

    private static let foreignCodes: [CurrencyCode] = CurrencyCode.allCases.filter { $0 != .CNY }
    private static let referenceMicros: [CurrencyCode: Int64] = [
        .USD: 7_200_000, .JPY: 47_000, .HKD: 920_000, .EUR: 7_600_000,
        .GBP: 9_100_000, .TWD: 220_000, .CAD: 5_100_000, .KRW: 5_000, .MYR: 1_600_000
    ]

    private func parseMicros(_ raw: String) -> Int64? {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.range(of: #"^[0-9]{1,6}([.][0-9]{1,6})?\z"#, options: .regularExpression) != nil else { return nil }
        let parts = clean.split(separator: ".", omittingEmptySubsequences: false)
        guard let whole = Int64(parts[0]) else { return nil }
        let fracStr = parts.count == 2 ? String(parts[1]) : ""
        let padded = (fracStr + "000000").prefix(6)
        guard let frac = Int64(padded) else { return nil }
        let total = whole * 1_000_000 + frac
        return total > 0 ? total : nil
    }

    private func saveAll() {
        let now = SyncDateCodec.nowUTCISO8601()
        var pending: [(FXRate, String?)] = []
        for code in Self.foreignCodes {
            let text = (inputs[code] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard let micros = parseMicros(text) else {
                errorMessage = "\(code.rawValue) 汇率格式无效（需为大于 0 的数字，最多 6 位小数）"
                return
            }
            let existing = liveRates.first { $0.currency == code }
            if existing?.rateToCnyMicros != micros {
                let fx = FXRate(currency: code, rateToCnyMicros: micros, updatedAt: now, source: "manual")
                let expectedVer = liveVersions[LedgerChange.rate(fx).entityId]
                pending.append((fx, expectedVer))
            }
        }
        let outcome = model.saveFXRates(pending)
        for (entityId, newVer, savedFX) in outcome.committed {
            liveVersions[entityId] = newVer
            liveRates.removeAll { $0.currency == savedFX.currency }
            liveRates.append(savedFX)
        }
        if let err = outcome.error {
            errorMessage = err
        } else {
            dismiss()
        }
    }

    private func fillReferenceDefaults() {
        for code in Self.foreignCodes {
            if let ref = Self.referenceMicros[code] {
                inputs[code] = LedgerFormat.formatMicros(ref)
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("一键填入参考汇率（保存后生效）") { fillReferenceDefaults() }
                } footer: {
                    Text("汇率定义为「1 单位外币 = 多少人民币」。历史已入账票根已锁定记账当时汇率快照，改今天汇率不会篡改旧账。")
                }

                Section("外币对人民币汇率（1 外币 = ? CNY）") {
                    ForEach(Self.foreignCodes, id: \.self) { code in
                        HStack {
                            Text(LedgerFormat.name(code)).font(.subheadline)
                            Spacer()
                            TextField("未设置", text: Binding(
                                get: { inputs[code] ?? "" },
                                set: { inputs[code] = $0 }
                            ))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 110)
                        }
                    }
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.caption)
                }
            }
            .navigationTitle("多币种汇率")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { saveAll() } }
            }
            .onAppear {
                for rate in liveRates where rate.currency != .CNY {
                    inputs[rate.currency] = LedgerFormat.formatMicros(rate.rateToCnyMicros)
                }
            }
        }
    }
}
