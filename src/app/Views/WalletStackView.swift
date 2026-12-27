import SwiftUI
import PhotosUI

/// Interactive layered physical card stack wallet backed by `LedgerRepository` and `LedgerEngine`.
struct WalletStackView: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var activeAccountId: String?
    @State private var editingAccount: AccountEditRoute?
    @State private var showFXRates = false
    @State private var projectionDays = 30
    @State private var showArchived = false

    private var activeAccounts: [LedgerAccount] {
        model.ledger.accounts.filter { !$0.archived }
    }

    private var archivedAccounts: [LedgerAccount] {
        model.ledger.accounts.filter(\.archived)
    }

    private var balances: [String: Int64] {
        (try? LedgerEngine.balances(model.ledger)) ?? [:]
    }

    private var frontAccount: LedgerAccount? {
        if let id = activeAccountId, let found = activeAccounts.first(where: { $0.id == id }) {
            return found
        }
        return activeAccounts.first
    }

    /// Computes CNY net worth across accounts with available FX quotes; reports count of unquoted foreign accounts honestly.
    private var netWorthSummary: (netCents: Int64?, unquotedCount: Int) {
        guard !activeAccounts.isEmpty else { return (nil, 0) }
        var total: Int64 = 0
        var missing = 0
        for acc in activeAccounts {
            let bal = balances[acc.id] ?? acc.initialCents
            if acc.currency == .CNY {
                total += bal
            } else if let rate = try? LedgerEngine.quote(acc.currency, in: model.ledger) {
                let sign: Int64 = bal < 0 ? -1 : 1
                let absVal = bal == Int64.min ? Int64.max : abs(bal)
                if let cny = try? LedgerEngine.convert(absVal, from: rate) {
                    total += cny * sign
                }
            } else {
                missing += 1
            }
        }
        return (total, missing)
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

    private var projectionSteps: [BalanceStep] {
        (try? LedgerEngine.projection(model.ledger, from: model.today, days: projectionDays)) ?? []
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                netWorthHeader

                if activeAccounts.isEmpty {
                    emptyWalletCard
                } else {
                    cardStackArea
                    if let front = frontAccount {
                        selectedAccountActions(front)
                        projectionSection(front)
                        accountLedgerSection(front)
                    }
                }

                if !archivedAccounts.isEmpty {
                    DisclosureGroup("已归档账户（\(archivedAccounts.count)）", isExpanded: $showArchived) {
                        VStack(spacing: 8) {
                            ForEach(archivedAccounts) { acc in
                                HStack {
                                    Text(acc.name).font(.subheadline.weight(.medium))
                                    Spacer()
                                    Text(LedgerFormat.money(balances[acc.id] ?? acc.initialCents, currency: acc.currency))
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Button("编辑") { editingAccount = AccountEditRoute(account: acc) }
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
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 14) {
                    Button {
                        showFXRates = true
                    } label: {
                        Image(systemName: "dollarsign.circle")
                            .accessibilityLabel("多币种汇率")
                    }
                    Button {
                        editingAccount = AccountEditRoute(account: nil)
                    } label: {
                        Image(systemName: "plus").accessibilityLabel("新建账户")
                    }
                }
            }
        }
        .sheet(item: $editingAccount) { route in
            AccountEditorSheet(existing: route.account)
        }
        .sheet(isPresented: $showFXRates) {
            FXRateManagerSheet()
        }
    }

    private var netWorthHeader: some View {
        let summary = netWorthSummary
        return HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("净资产（人民币口径）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(LedgerFormat.money(summary.netCents))
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if summary.unquotedCount > 0 {
                    Text("另有 \(summary.unquotedCount) 个外币账户未配置汇率，未折算进合计")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text("\(activeAccounts.count) 张卡")
                .font(.caption.weight(.bold))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .lens()
        }
        .padding(.horizontal, 4)
    }

    private var emptyWalletCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "creditcard.and.123")
                .font(.system(size: 36))
                .foregroundStyle(PaperPalette.vermilion)
            Text("还没有实体账户卡片")
                .font(.headline)
            Text("创建常用账户后，所有收支、转账、还款与周期余额预测都会实时联动。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("一键建好常用钱包（微信/支付宝/储蓄卡/信用卡）") {
                model.seedDefaultAccounts()
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            Button("手动新建一张卡片") {
                editingAccount = AccountEditRoute(account: nil)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var cardStackArea: some View {
        let stack = orderedStack
        let cardHeight: CGFloat = 196
        let stepOffset: CGFloat = 34
        let totalHeight = cardHeight + CGFloat(max(0, stack.count - 1)) * stepOffset
        return ZStack(alignment: .top) {
            ForEach(Array(stack.enumerated()), id: \.element.id) { idx, acc in
                let isFront = idx == stack.count - 1
                let bal = balances[acc.id] ?? acc.initialCents
                PhysicalWalletCard(
                    account: acc,
                    balanceCents: bal,
                    isFront: isFront,
                    onPeelFilm: {
                        var updated = acc
                        updated.filmPeeled = true
                        model.saveAccount(updated, isNew: false)
                    }
                )
                .offset(y: CGFloat(idx) * stepOffset)
                .scaleEffect(isFront ? 1.0 : max(0.92, 1.0 - CGFloat(stack.count - 1 - idx) * 0.025))
                .zIndex(Double(idx))
                .onTapGesture {
                    withAnimation(reduce ? nil : .spring(duration: 0.42, bounce: 0.2)) {
                        activeAccountId = acc.id
                    }
                }
            }
        }
        .frame(height: totalHeight)
        .sensoryFeedback(.selection, trigger: frontAccount?.id)
    }

    private func selectedAccountActions(_ acc: LedgerAccount) -> some View {
        HStack(spacing: 10) {
            Button {
                model.ledgerEditor = LedgerEntryRoute(entry: nil, defaultAccountId: acc.id, defaultDate: Date())
            } label: {
                Label("用这张记一笔", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)

            Button {
                editingAccount = AccountEditRoute(account: acc)
            } label: {
                Label("编辑卡片", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 44)
            }
            .lens()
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
        let names = Dictionary(uniqueKeysWithValues: model.ledger.accounts.map { ($0.id, $0.name) })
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
                    Button {
                        model.ledgerEditor = LedgerEntryRoute(entry: entry, defaultAccountId: acc.id, defaultDate: Day.date(entry.businessDate) ?? Date())
                    } label: {
                        ReceiptStubCard(
                            entry: entry,
                            accountName: names[entry.accountId] ?? "账户",
                            targetAccountName: entry.targetAccountId.flatMap { names[$0] }
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct PhysicalWalletCard: View {
    let account: LedgerAccount
    let balanceCents: Int64
    let isFront: Bool
    let onPeelFilm: () -> Void
    @State private var peelProgress: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var baseColor: Color { PaperPalette.color(hex: account.colorHex) }
    private var preset: BrandPreset? { BrandCatalog.find(key: account.iconKey) }

    var body: some View {
        let localAvatar = AccountPhotoStore.loadImage(named: account.customPhotoPath)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(
                    colors: [baseColor, baseColor.opacity(0.78), Color.black.opacity(0.68)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(.white.opacity(0.28), lineWidth: 1)
                )
                .shadow(color: .black.opacity(isFront ? 0.24 : 0.14), radius: isFront ? 16 : 8, y: isFront ? 10 : 4)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    ZStack {
                        if let localAvatar {
                            Image(uiImage: localAvatar)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 40, height: 40)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(.white.opacity(0.6), lineWidth: 1.5))
                        } else {
                            Circle()
                                .fill(.white.opacity(0.2))
                                .frame(width: 40, height: 40)
                            if let preset {
                                Text(preset.monogram)
                                    .font(.system(size: 17, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                            } else {
                                Image(systemName: "creditcard.fill")
                                    .foregroundStyle(.white)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.name)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                        Text("\(LedgerFormat.accountKindLabel(account.kind)) · \(account.currency.rawValue)")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.78))
                    }
                    Spacer()
                    if account.kind == .credit {
                        Text("信用")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.white.opacity(0.18), in: Capsule())
                            .foregroundStyle(.white)
                    }
                }

                Spacer()

                VStack(alignment: .leading, spacing: 3) {
                    Text("实时余额")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.72))
                    Text(LedgerFormat.money(balanceCents, currency: account.currency))
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .contentTransition(.numericText())
                }
            }
            .padding(20)

            // Peelable diagonal protective film overlay for new cards
            if !account.filmPeeled {
                peelableFilmOverlay
            }
        }
        .frame(height: 196)
    }

    private var peelableFilmOverlay: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [.white.opacity(0.26), .white.opacity(0.06), .white.opacity(0.2)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    DiagonalFilmSheen()
                        .fill(.white.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                )
                .opacity(max(0, 1.0 - peelProgress))

            if isFront {
                Button {
                    withAnimation(reduce ? nil : .spring(duration: 0.45, bounce: 0.15)) {
                        peelProgress = 1.0
                    }
                    onPeelFilm()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "hand.draw")
                        Text("撕开保护膜")
                    }
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .foregroundStyle(.white)
                }
                .padding(14)
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            let dist = hypot(value.translation.width, value.translation.height)
                            peelProgress = min(1.0, dist / 120.0)
                        }
                        .onEnded { value in
                            let dist = hypot(value.translation.width, value.translation.height)
                            if dist > 48 {
                                withAnimation(reduce ? nil : .spring(duration: 0.35)) { peelProgress = 1.0 }
                                onPeelFilm()
                            } else {
                                withAnimation(reduce ? nil : .snappy) { peelProgress = 0 }
                            }
                        }
                )
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: account.filmPeeled)
    }
}

private struct DiagonalFilmSheen: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.width * 0.22, y: 0))
        p.addLine(to: CGPoint(x: rect.width * 0.48, y: 0))
        p.addLine(to: CGPoint(x: rect.width * 0.16, y: rect.height))
        p.addLine(to: CGPoint(x: -rect.width * 0.08, y: rect.height))
        p.closeSubpath()
        return p
    }
}

struct AccountEditRoute: Identifiable {
    let id = UUID()
    let account: LedgerAccount?
}

struct AccountEditorSheet: View {
    let existing: LedgerAccount?
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var kind: AccountKind
    @State private var currency: CurrencyCode
    @State private var initialText: String
    @State private var iconKey: String
    @State private var colorHex: String
    @State private var customPhotoPath: String?
    @State private var archived: Bool
    @State private var bankQuery = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var errorMessage: String?

    init(existing: LedgerAccount?) {
        self.existing = existing
        _name = State(initialValue: existing?.name ?? "")
        _kind = State(initialValue: existing?.kind ?? .ewallet)
        _currency = State(initialValue: existing?.currency ?? .CNY)
        if let cents = existing?.initialCents {
            let neg = cents < 0 ? "-" : ""
            let mag = abs(cents)
            _initialText = State(initialValue: "\(neg)\(mag / 100).\(String(format: "%02lld", mag % 100))")
        } else {
            _initialText = State(initialValue: "0.00")
        }
        _iconKey = State(initialValue: existing?.iconKey ?? "wechat")
        _colorHex = State(initialValue: existing?.colorHex ?? "#2B7A4B")
        _customPhotoPath = State(initialValue: existing?.customPhotoPath)
        _archived = State(initialValue: existing?.archived ?? false)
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
        let account = LedgerAccount(
            id: existing?.id ?? "acc-\(UUID().uuidString.lowercased())",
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
        model.saveAccount(account, isNew: existing == nil)
        dismiss()
    }

    var body: some View {
        let currentPhoto = customPhotoPath
        NavigationStack {
            Form {
                Section("搜索银行 / 钱包预设") {
                    TextField("搜招商、微信、支付宝、工行…", text: $bankQuery)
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
                                            .foregroundStyle(.white)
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
                                        .overlay(
                                            Circle().stroke(.white, lineWidth: colorHex == hex ? 3 : 0)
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
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
            }
            .onChange(of: photoItem) { _, selected in
                guard let selected else { return }
                let targetId = existing?.id ?? "acc-draft"
                Task {
                    defer { photoItem = nil }
                    if let data = try? await selected.loadTransferable(type: Data.self),
                       let stored = try? AccountPhotoStore.save(data, accountId: targetId) {
                        customPhotoPath = stored
                    }
                }
            }
        }
    }
}

/// Manages local FX quotes (micros to CNY) for all 9 non-CNY supported currencies.
struct FXRateManagerSheet: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss
    @State private var inputs: [CurrencyCode: String] = [:]
    @State private var errorMessage: String?

    private static let foreignCodes: [CurrencyCode] = CurrencyCode.allCases.filter { $0 != .CNY }
    private static let referenceMicros: [CurrencyCode: Int64] = [
        .USD: 7_200_000, .JPY: 47_000, .HKD: 920_000, .EUR: 7_600_000,
        .GBP: 9_100_000, .TWD: 220_000, .CAD: 5_100_000, .KRW: 5_000, .MYR: 1_600_000
    ]

    private func formatMicros(_ micros: Int64) -> String {
        let whole = micros / 1_000_000
        let frac = micros % 1_000_000
        return "\(whole).\(String(format: "%06lld", frac))"
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: ".0", options: .regularExpression)
    }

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
        var pending: [FXRate] = []
        for code in Self.foreignCodes {
            let text = (inputs[code] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard let micros = parseMicros(text) else {
                errorMessage = "\(code.rawValue) 汇率格式无效（需为大于 0 的数字，最多 6 位小数）"
                return
            }
            let existing = model.ledger.rates.first { $0.currency == code }
            if existing?.rateToCnyMicros != micros {
                pending.append(FXRate(currency: code, rateToCnyMicros: micros, updatedAt: now, source: "manual"))
            }
        }
        model.saveFXRates(pending)
        dismiss()
    }

    private func fillReferenceDefaults() {
        for code in Self.foreignCodes {
            if let ref = Self.referenceMicros[code] {
                inputs[code] = formatMicros(ref)
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("一键填入参考汇率（保存后生效）") { fillReferenceDefaults() }
                } footer: {
                    Text("汇率定义为「1 单位外币 = 多少人民币」，历史已入账票根会锁定记账当时汇率快照。")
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
                for rate in model.ledger.rates where rate.currency != .CNY {
                    inputs[rate.currency] = formatMicros(rate.rateToCnyMicros)
                }
            }
        }
    }
}
