import SwiftUI

struct LedgerEntryRoute: Identifiable {
    let id = UUID()
    let entry: LedgerEntry?
    /// Captured at sheet open time to enforce optimistic locking on Save and Void.
    let expectedVersion: String?
    let defaultAccountId: String?
    let defaultDate: Date
    var prefillAmountCents: Int64? = nil
    var prefillMerchant: String? = nil
    var prefillBrandKey: String? = nil
    var prefillSource: String? = nil
}

/// Tactile Cungen-style receipt entry studio with live notched stub preview, custom rounded calculator keypad,
/// archived-account preservation, historical FX immutability, and strict optimistic locking.
struct LedgerEntryEditor: View {
    let route: LedgerEntryRoute
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @State private var type: LedgerType
    @State private var exprText: String
    @State private var accountId: String
    @State private var targetAccountId: String
    @State private var category: String
    @State private var merchant: String
    @State private var note: String
    @State private var date: Date
    @State private var refreshFXToToday = false
    @State private var showDatePicker = false
    @State private var errorMessage: String?
    @State private var confirmVoid = false
    @State private var keypadTick = 0
    @FocusState private var textInputFocused: Bool

    init(route: LedgerEntryRoute) {
        self.route = route
        let e = route.entry
        _type = State(initialValue: e?.type ?? .expense)
        if let cents = e?.amountCents ?? route.prefillAmountCents {
            _exprText = State(initialValue: LedgerFormat.plainDecimal(cents))
        } else {
            _exprText = State(initialValue: "")
        }
        _accountId = State(initialValue: e?.accountId ?? route.defaultAccountId ?? "")
        _targetAccountId = State(initialValue: e?.targetAccountId ?? "")
        _category = State(initialValue: e?.category ?? (e == nil ? "餐饮" : ""))
        _merchant = State(initialValue: e?.merchant ?? route.prefillMerchant ?? "")
        _note = State(initialValue: e?.note ?? "")
        _date = State(initialValue: route.defaultDate)
    }

    private var balances: [String: Int64] {
        (try? LedgerEngine.balances(model.ledger)) ?? [:]
    }

    private var activeAccounts: [LedgerAccount] {
        model.ledger.accounts.filter { !$0.archived }
    }

    /// Always retains an existing entry's source account even if archived later, preventing silent reassignment.
    private var selectableSources: [LedgerAccount] {
        var list = activeAccounts
        if let existingId = route.entry?.accountId,
           !list.contains(where: { $0.id == existingId }),
           let archived = model.ledger.accounts.first(where: { $0.id == existingId }) {
            list.insert(archived, at: 0)
        }
        return list
    }

    private var sourceAccount: LedgerAccount? {
        selectableSources.first { $0.id == accountId } ?? selectableSources.first
    }

    /// Always retains an existing entry's target account even if archived later.
    private var selectableTargets: [LedgerAccount] {
        var list = activeAccounts.filter { $0.id != sourceAccount?.id }
        if let existingTarget = route.entry?.targetAccountId,
           existingTarget != sourceAccount?.id,
           !list.contains(where: { $0.id == existingTarget }),
           let archived = model.ledger.accounts.first(where: { $0.id == existingTarget }) {
            list.insert(archived, at: 0)
        }
        return list
    }

    private var targetAccount: LedgerAccount? {
        selectableTargets.first { $0.id == targetAccountId } ?? (route.entry == nil ? selectableTargets.first : nil)
    }

    private var needsTarget: Bool {
        type == .transfer || type == .repayment
    }

    private var evaluatedCents: Int64? {
        LedgerFormat.evaluateCentsExpression(exprText)
    }

    private var categories: [(name: String, icon: String)] {
        type == .income ? BrandCatalog.incomeCategories : BrandCatalog.expenseCategories
    }

    private var isHistoricalForeignEdit: Bool {
        guard let old = route.entry else { return false }
        return old.currency != .CNY || old.targetCents != nil
    }

    /// Builds a validated `LedgerEntry`, preserving historical FX snapshots on edits unless monetary legs changed or user opted in.
    private func buildEntry(amountCents: Int64) throws -> LedgerEntry {
        guard let source = sourceAccount else { throw LedgerError.invalid }
        var resolvedTarget: LedgerAccount? = nil
        if needsTarget {
            guard let target = selectableTargets.first(where: { $0.id == targetAccountId })
                    ?? (route.entry == nil ? selectableTargets.first : nil),
                  target.id != source.id else {
                throw LedgerError.invalid
            }
            resolvedTarget = target
        }

        let matchedBrand = BrandCatalog.matchMerchant(merchant)?.key
        let cleanCategory = needsTarget ? "" : category.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)

        if let old = route.entry, !refreshFXToToday {
            let oldTargetCurrency = old.targetAccountId.flatMap { id in model.ledger.accounts.first { $0.id == id }?.currency }
            let sameCurrencyShape = (old.currency == source.currency)
                && (oldTargetCurrency == resolvedTarget?.currency)
                && ((old.targetAccountId != nil) == (resolvedTarget != nil))

            if sameCurrencyShape {
                let fxRate = old.fxRateMicros
                let base = try LedgerEngine.convert(amountCents, from: fxRate)
                var targetRate: Int64? = nil
                var targetCents: Int64? = nil
                if let target = resolvedTarget, target.currency != source.currency {
                    guard let lockedRate = old.targetRateMicros else { throw LedgerError.missingRate }
                    targetRate = lockedRate
                    targetCents = try LedgerEngine.convert(amountCents, from: fxRate, to: lockedRate)
                }
                let preserved = LedgerEntry(
                    id: old.id,
                    type: type,
                    amountCents: amountCents,
                    currency: source.currency,
                    fxRateMicros: fxRate,
                    baseCents: base,
                    accountId: source.id,
                    targetAccountId: resolvedTarget?.id,
                    targetCents: targetCents,
                    targetRateMicros: targetRate,
                    category: cleanCategory,
                    merchant: cleanMerchant,
                    brandKey: matchedBrand ?? old.brandKey,
                    note: cleanNote,
                    businessDate: Day.key(date),
                    recurringRuleId: old.recurringRuleId,
                    source: old.source,
                    voided: false
                )
                try LedgerEngine.validate(preserved, accounts: model.ledger.accounts)
                return preserved
            }
        }

        let draft = LedgerEntry(
            id: route.entry?.id ?? "ent-\(UUID().uuidString.lowercased())",
            type: type,
            amountCents: amountCents,
            currency: source.currency,
            fxRateMicros: LedgerEngine.scale,
            baseCents: amountCents,
            accountId: source.id,
            targetAccountId: resolvedTarget?.id,
            category: cleanCategory,
            merchant: cleanMerchant,
            brandKey: matchedBrand ?? route.entry?.brandKey ?? route.prefillBrandKey,
            note: cleanNote,
            businessDate: Day.key(date),
            recurringRuleId: route.entry?.recurringRuleId,
            source: route.entry?.source ?? route.prefillSource ?? "manual",
            voided: false
        )
        return try LedgerEngine.priced(draft, in: model.ledger)
    }

    private var livePreviewEntry: LedgerEntry {
        let cents = evaluatedCents ?? 0
        if cents > 0, let valid = try? buildEntry(amountCents: cents) {
            return valid
        }
        return LedgerEntry(
            id: route.entry?.id ?? "preview",
            type: type,
            amountCents: cents,
            currency: sourceAccount?.currency ?? .CNY,
            fxRateMicros: LedgerEngine.scale,
            baseCents: cents,
            accountId: sourceAccount?.id ?? "",
            targetAccountId: needsTarget ? targetAccount?.id : nil,
            category: needsTarget ? "" : category,
            merchant: merchant,
            brandKey: BrandCatalog.matchMerchant(merchant)?.key ?? route.prefillBrandKey,
            note: note,
            businessDate: Day.key(date),
            source: route.entry?.source ?? route.prefillSource ?? "manual"
        )
    }

    private func saveEntry() {
        guard let cents = evaluatedCents, cents > 0 else {
            errorMessage = "请输入大于 0 的有效金额"
            return
        }
        do {
            let entry = try buildEntry(amountCents: cents)
            if model.saveLedgerEntry(entry, replacing: route.expectedVersion) {
                dismiss()
            } else {
                errorMessage = model.notice ?? "保存失败，记录版本可能已变更"
            }
        } catch LedgerError.missingRate {
            errorMessage = "缺少外币汇率，请先在「钱包 → 右上角汇率」中配置对应汇率"
        } catch LedgerError.overflow {
            errorMessage = "金额超出安全计算上限，请检查数值"
        } catch LedgerError.invalid {
            errorMessage = "账单校验未通过，请确认转出/转入账户与金额均有效"
        } catch {
            errorMessage = "保存校验失败：\(error.localizedDescription)"
        }
    }

    private func tapKey(_ key: String) {
        keypadTick += 1
        errorMessage = nil
        switch key {
        case "C":
            exprText = ""
        case "⌫":
            if !exprText.isEmpty { exprText.removeLast() }
        case "+", "-":
            guard !exprText.isEmpty else { return }
            if let last = exprText.last, last == "+" || last == "-" || last == "." {
                exprText.removeLast()
            }
            exprText.append(key)
        case ".":
            let lastSegment = exprText.split { $0 == "+" || $0 == "-" }.last.map(String.init) ?? ""
            if lastSegment.contains(".") { return }
            if exprText.isEmpty || exprText.last == "+" || exprText.last == "-" {
                exprText.append("0.")
            } else {
                exprText.append(".")
            }
        default:
            let lastSegment = exprText.split { $0 == "+" || $0 == "-" }.last.map(String.init) ?? ""
            if let dot = lastSegment.firstIndex(of: ".") {
                let decimals = lastSegment.distance(from: dot, to: lastSegment.endIndex) - 1
                if decimals >= 2 { return }
            }
            if exprText.count < 24 {
                exprText.append(key)
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if selectableSources.isEmpty {
                    emptyAccountPrompt
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            // Live notched receipt preview
                            ReceiptStubCard(
                                entry: livePreviewEntry,
                                accountName: sourceAccount?.name ?? "账户",
                                targetAccountName: targetAccount?.name,
                                targetCurrency: targetAccount?.currency
                            )

                            // 4-type switcher
                            HStack(spacing: 6) {
                                ForEach([LedgerType.expense, .income, .transfer, .repayment], id: \.self) { item in
                                    Button {
                                        type = item
                                        if item == .income && !BrandCatalog.incomeCategories.contains(where: { $0.name == category }) {
                                            category = "工资"
                                        } else if item == .expense && !BrandCatalog.expenseCategories.contains(where: { $0.name == category }) {
                                            category = "餐饮"
                                        }
                                    } label: {
                                        Text(LedgerFormat.entryTypeLabel(item))
                                            .font(.subheadline.weight(.bold))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 8)
                                            .background(type == item ? PaperPalette.vermilion : PaperPalette.cardSurface(scheme), in: Capsule())
                                            .foregroundStyle(type == item ? .white : .primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            // Expression readout + cross-currency banner
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(LedgerFormat.symbol(sourceAccount?.currency ?? .CNY))
                                        .font(.title2.bold())
                                        .foregroundStyle(PaperPalette.vermilion)
                                    Text(exprText.isEmpty ? "0.00" : exprText)
                                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(exprText.isEmpty ? .secondary : .primary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.5)
                                    Spacer()
                                    if exprText.contains("+") || exprText.contains("-"), let val = evaluatedCents {
                                        Text("= \(LedgerFormat.money(val, currency: sourceAccount?.currency ?? .CNY))")
                                            .font(.caption.weight(.bold).monospacedDigit())
                                            .foregroundStyle(PaperPalette.vermilion)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .onTapGesture { textInputFocused = false }

                                if let target = targetAccount, needsTarget, let source = sourceAccount, target.currency != source.currency {
                                    if let previewCents = livePreviewEntry.targetCents, let tRate = livePreviewEntry.targetRateMicros {
                                        Text("跨币种快照：\(LedgerFormat.money(livePreviewEntry.amountCents, currency: source.currency)) → \(LedgerFormat.money(previewCents, currency: target.currency))（目标汇率 \(LedgerFormat.formatMicros(tRate))）")
                                            .font(.caption2)
                                            .foregroundStyle(PaperPalette.blueInk)
                                            .padding(.horizontal, 4)
                                    } else if evaluatedCents != nil {
                                        Text("尚未配置 \(source.currency == .CNY ? target.currency.rawValue : source.currency.rawValue) 汇率，请先在「钱包 → 右上角汇率」设置后再保存")
                                            .font(.caption2)
                                            .foregroundStyle(PaperPalette.vermilion)
                                            .padding(.horizontal, 4)
                                    }
                                }

                                if isHistoricalForeignEdit {
                                    Toggle("按今日最新汇率重新折算（默认锁定历史快照）", isOn: $refreshFXToToday)
                                        .font(.caption)
                                        .tint(PaperPalette.vermilion)
                                        .padding(.horizontal, 4)
                                }
                            }

                            // Source account horizontal chips
                            accountChipStrip(
                                title: needsTarget ? "转出账户" : "账户",
                                accounts: selectableSources,
                                selectedId: $accountId
                            )

                            // Target account horizontal chips for transfer/repayment
                            if needsTarget {
                                accountChipStrip(
                                    title: type == .repayment ? "还款目标账户" : "转入账户",
                                    accounts: selectableTargets,
                                    selectedId: $targetAccountId
                                )
                            } else {
                                // Category chip grid
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("分类").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 8)], spacing: 8) {
                                        ForEach(categories, id: \.name) { item in
                                            let selected = category == item.name
                                            Button {
                                                category = item.name
                                                textInputFocused = false
                                            } label: {
                                                HStack(spacing: 4) {
                                                    Image(systemName: item.icon).font(.caption2)
                                                    Text(item.name).font(.caption.weight(.semibold))
                                                }
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 8)
                                                .background(
                                                    selected ? PaperPalette.vermilion.opacity(0.18) : PaperPalette.cardSurface(scheme),
                                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                )
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                        .stroke(selected ? PaperPalette.vermilion : .clear, lineWidth: 1.2)
                                                )
                                                .foregroundStyle(selected ? PaperPalette.vermilion : .primary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }

                            // Compact merchant + note + date bar
                            VStack(spacing: 10) {
                                if !needsTarget {
                                    HStack(spacing: 8) {
                                        Image(systemName: "storefront").foregroundStyle(.secondary).frame(width: 20)
                                        TextField("商户 / 品牌（如 瑞幸、美团、罗森）", text: $merchant)
                                            .focused($textInputFocused)
                                    }
                                    .padding(11)
                                    .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 14))
                                }

                                HStack(spacing: 8) {
                                    Image(systemName: "pencil.line").foregroundStyle(.secondary).frame(width: 20)
                                    TextField("备注（选填）", text: $note)
                                        .focused($textInputFocused)
                                }
                                .padding(11)
                                .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 14))

                                HStack(spacing: 8) {
                                    Button {
                                        textInputFocused = false
                                        showDatePicker.toggle()
                                    } label: {
                                        Label(Day.key(date), systemImage: "calendar")
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .padding(.horizontal, 12).padding(.vertical, 7)
                                            .background(PaperPalette.cardSurface(scheme), in: Capsule())
                                    }
                                    .buttonStyle(.plain)

                                    if Day.allowsYesterday(Date()) {
                                        Button("记在昨天") { date = Day.offset(-1, from: Date()) }
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 10).padding(.vertical, 7)
                                            .background(PaperPalette.vermilion.opacity(0.14), in: Capsule())
                                            .foregroundStyle(PaperPalette.vermilion)
                                    }
                                    Spacer()
                                    if let existing = route.entry, !existing.voided {
                                        Button("作废", role: .destructive) { confirmVoid = true }
                                            .font(.caption.weight(.semibold))
                                    }
                                }

                                if showDatePicker {
                                    DatePicker("归属日期", selection: $date, in: ...Date(), displayedComponents: .date)
                                        .datePickerStyle(.graphical)
                                        .padding(10)
                                        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 16))
                                }
                            }

                            if let errorMessage {
                                Text(errorMessage)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.red)
                                    .padding(.horizontal, 4)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }

                    // Custom tactile rounded calculator keypad (collapses while editing text fields)
                    if !textInputFocused {
                        tactileKeypad
                    }
                }
            }
            .background(Desk())
            .navigationTitle(route.entry == nil ? "记一笔" : "编辑票根")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if textInputFocused {
                        Button("完成输入") { textInputFocused = false }
                    } else {
                        Button("保存") { saveEntry() }.disabled(selectableSources.isEmpty)
                    }
                }
            }
            .confirmationDialog("作废后余额立即回退，历史版本仍保留可查。", isPresented: $confirmVoid) {
                Button("确认作废", role: .destructive) {
                    if let existing = route.entry {
                        if model.voidLedgerEntry(existing, replacing: route.expectedVersion) {
                            dismiss()
                        } else {
                            errorMessage = model.notice ?? "作废失败，记录版本可能已变更"
                        }
                    }
                }
            }
            .onAppear {
                if accountId.isEmpty, let first = selectableSources.first { accountId = first.id }
                if targetAccountId.isEmpty, let second = selectableTargets.first { targetAccountId = second.id }
            }
            .onChange(of: model.ledger.accounts) { _, _ in
                if accountId.isEmpty, let first = selectableSources.first { accountId = first.id }
                if targetAccountId.isEmpty, let second = selectableTargets.first { targetAccountId = second.id }
            }
            .onChange(of: accountId) { _, _ in
                if targetAccountId == accountId || (route.entry == nil && targetAccountId.isEmpty) {
                    targetAccountId = selectableTargets.first?.id ?? ""
                }
            }
        }
    }

    private var emptyAccountPrompt: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "wallet.bifold")
                .font(.system(size: 40))
                .foregroundStyle(PaperPalette.vermilion)
            Text("还没有可用账户")
                .font(.headline)
            Text("先一键建好常用钱包，就能立即开始复式记账与余额推演。")
                .font(.caption).foregroundStyle(.secondary)
            Button("一键建好常用钱包（微信/支付宝/储蓄卡/信用卡）") {
                model.seedDefaultAccounts()
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            Spacer()
        }
        .padding(24)
    }

    private func accountChipStrip(title: String, accounts: [LedgerAccount], selectedId: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.bold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(accounts) { acc in
                        let selected = selectedId.wrappedValue == acc.id
                        let preset = BrandCatalog.find(key: acc.iconKey)
                        let bal = balances[acc.id] ?? acc.initialCents
                        Button {
                            selectedId.wrappedValue = acc.id
                            textInputFocused = false
                        } label: {
                            HStack(spacing: 7) {
                                Text(preset?.monogram ?? "卡")
                                    .font(.caption2.bold())
                                    .frame(width: 22, height: 22)
                                    .background(PaperPalette.color(hex: acc.colorHex), in: Circle())
                                    .foregroundStyle(PaperPalette.isLight(hex: acc.colorHex) ? PaperPalette.espresso : .white)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(acc.archived ? "\(acc.name)（已归档）" : acc.name)
                                        .font(.caption.weight(.semibold))
                                    Text(LedgerFormat.money(bal, currency: acc.currency))
                                        .font(.system(size: 10, weight: .medium, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(selected ? PaperPalette.vermilion.opacity(0.14) : PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? PaperPalette.vermilion : .clear, lineWidth: 1.3))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var tactileKeypad: some View {
        let rows: [[String]] = [
            ["1", "2", "3", "⌫"],
            ["4", "5", "6", "+"],
            ["7", "8", "9", "-"],
            ["C", "0", ".", "✓"]
        ]
        return VStack(spacing: 8) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { key in
                        let isSubmit = key == "✓"
                        Button {
                            if isSubmit { saveEntry() } else { tapKey(key) }
                        } label: {
                            Text(isSubmit ? "入账" : key)
                                .font(.system(size: isSubmit ? 17 : 21, weight: .bold, design: .rounded))
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(
                                    isSubmit ? PaperPalette.vermilion : PaperPalette.keypadSurface(scheme),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                )
                                .foregroundStyle(isSubmit ? .white : Color.primary)
                                .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.06), radius: 2, y: 1)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(PaperPalette.drawerSurface(scheme))
        .sensoryFeedback(.impact(weight: .light), trigger: keypadTick)
    }
}

struct RecurringEditRoute: Identifiable {
    let id = UUID()
    let rule: RecurringRule?
    let expectedVersion: String?
}

/// Manager sheet for Recurring Expense & Income rules: supports create, full edit (with optimistic lock), and pause/resume.
struct RecurringManagerSheet: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss
    @State private var editRoute: RecurringEditRoute?

    private var accountNames: [String: String] {
        Dictionary(uniqueKeysWithValues: model.ledger.accounts.map { ($0.id, $0.name) })
    }

    var body: some View {
        NavigationStack {
            List {
                if model.ledger.rules.isEmpty {
                    Section {
                        Text("还没有周期账单。你可以把房租、水电、会员订阅或固定工资加进来，系统会自动推演未来 30/90 天余额。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("全部周期规则（点按可编辑）") {
                        ForEach(model.ledger.rules) { rule in
                            let snap = model.ledger
                            let expectedVer = snap.versions[LedgerChange.recurring(rule).entityId]
                            HStack(spacing: 12) {
                                Button {
                                    editRoute = RecurringEditRoute(rule: rule, expectedVersion: expectedVer)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(rule.title).font(.subheadline.weight(.bold))
                                            Text(rule.direction == .income ? "周期收入" : "周期支出")
                                                .font(.caption2.weight(.bold))
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(
                                                    (rule.direction == .income ? PaperPalette.sageInk : PaperPalette.vermilion).opacity(0.14),
                                                    in: Capsule()
                                                )
                                                .foregroundStyle(rule.direction == .income ? PaperPalette.sageInk : PaperPalette.vermilion)
                                            if rule.paused {
                                                Text("已暂停")
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Text("\(LedgerFormat.cadenceLabel(rule.cadence)) · 下次 \(rule.nextDueDate) · \(accountNames[rule.accountId] ?? "账户")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                VStack(alignment: .trailing, spacing: 4) {
                                    Text(LedgerFormat.money(rule.amountCents, currency: rule.currency))
                                        .font(.subheadline.weight(.bold)).monospacedDigit()
                                    Button(rule.paused ? "恢复" : "暂停") {
                                        model.setRecurringPaused(!rule.paused, ruleId: rule.id, on: model.today, in: snap)
                                    }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("周期账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("新增", systemImage: "plus") {
                        editRoute = RecurringEditRoute(rule: nil, expectedVersion: nil)
                    }
                    .disabled(model.ledger.accounts.filter { !$0.archived }.isEmpty)
                }
            }
            .sheet(item: $editRoute) { route in
                RecurringRuleEditorSheet(route: route)
            }
        }
    }
}

private struct RecurringRuleEditorSheet: View {
    let route: RecurringEditRoute
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss

    @State private var direction: BillDirection
    @State private var title: String
    @State private var amountText: String
    @State private var accountId: String
    @State private var cadenceChoice: String
    @State private var intervalDays: Int
    @State private var nextDate: Date
    @State private var remindDays: Int
    @State private var errorMessage: String?

    init(route: RecurringEditRoute) {
        self.route = route
        let r = route.rule
        _direction = State(initialValue: r?.direction ?? .expense)
        _title = State(initialValue: r?.title ?? "")
        _amountText = State(initialValue: r.map { LedgerFormat.plainDecimal($0.amountCents) } ?? "")
        _accountId = State(initialValue: r?.accountId ?? "")
        if let cadence = r?.cadence {
            switch cadence {
            case .everyNDays(let n):
                _cadenceChoice = State(initialValue: "everyNDays")
                _intervalDays = State(initialValue: max(1, n))
            case .weekly:
                _cadenceChoice = State(initialValue: "weekly")
                _intervalDays = State(initialValue: 7)
            case .monthly:
                _cadenceChoice = State(initialValue: "monthly")
                _intervalDays = State(initialValue: 7)
            case .yearly:
                _cadenceChoice = State(initialValue: "yearly")
                _intervalDays = State(initialValue: 7)
            }
        } else {
            _cadenceChoice = State(initialValue: "monthly")
            _intervalDays = State(initialValue: 7)
        }
        _nextDate = State(initialValue: r.flatMap { Day.date($0.nextDueDate) } ?? Date())
        _remindDays = State(initialValue: r?.remindDaysBefore ?? 1)
    }

    private var selectableAccounts: [LedgerAccount] {
        var list = model.ledger.accounts.filter { !$0.archived }
        if let existingAcc = route.rule?.accountId,
           !list.contains(where: { $0.id == existingAcc }),
           let archived = model.ledger.accounts.first(where: { $0.id == existingAcc }) {
            list.insert(archived, at: 0)
        }
        return list
    }

    private func save() {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { errorMessage = "请填写名称（如 房租 / iCloud / 工资）"; return }
        guard let cents = LedgerFormat.parseCents(amountText), cents > 0 else { errorMessage = "请输入有效金额"; return }
        guard let acc = selectableAccounts.first(where: { $0.id == accountId }) ?? selectableAccounts.first else {
            errorMessage = "请先创建账户"
            return
        }
        let cadence: BillCadence
        switch cadenceChoice {
        case "everyNDays": cadence = .everyNDays(max(1, intervalDays))
        case "weekly": cadence = .weekly
        case "yearly": cadence = .yearly
        default: cadence = .monthly
        }
        let existing = route.rule
        let rule = RecurringRule(
            id: existing?.id ?? "rec-\(UUID().uuidString.lowercased())",
            direction: direction,
            title: clean,
            amountCents: cents,
            currency: acc.currency,
            accountId: acc.id,
            category: existing?.category.isEmpty == false ? (existing?.category ?? "") : (direction == .income ? "工资" : "固定支出"),
            merchant: clean,
            brandKey: BrandCatalog.matchMerchant(clean)?.key ?? existing?.brandKey,
            cadence: cadence,
            nextDueDate: Day.key(nextDate),
            anchorDay: (cadence == .monthly || cadence == .yearly) ? Day.calendar().component(.day, from: nextDate) : nil,
            paused: existing?.paused ?? false,
            pausedSince: existing?.pausedSince,
            remindDaysBefore: max(0, remindDays)
        )
        if model.saveRecurringRule(rule, replacing: route.expectedVersion) {
            dismiss()
        } else {
            errorMessage = model.notice ?? "周期账单保存失败，请重试"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("方向", selection: $direction) {
                        Text("周期支出").tag(BillDirection.expense)
                        Text("周期收入").tag(BillDirection.income)
                    }
                    .pickerStyle(.segmented)
                    TextField("名称（房租 / 订阅 / 工资）", text: $title)
                    TextField("金额", text: $amountText)
                        .keyboardType(.decimalPad)
                        .monospacedDigit()
                }

                Section("扣款 / 入账计划") {
                    Picker("账户", selection: $accountId) {
                        ForEach(selectableAccounts) { acc in
                            Text(acc.archived ? "\(acc.name)（已归档）" : "\(acc.name)（\(acc.currency.rawValue)）").tag(acc.id)
                        }
                    }
                    Picker("周期", selection: $cadenceChoice) {
                        Text("每月").tag("monthly")
                        Text("每周").tag("weekly")
                        Text("每年").tag("yearly")
                        Text("每 N 天").tag("everyNDays")
                    }
                    if cadenceChoice == "everyNDays" {
                        Stepper("间隔：每 \(intervalDays) 天", value: $intervalDays, in: 1...365)
                    }
                    DatePicker("下次日期", selection: $nextDate, displayedComponents: .date)
                    Stepper("提前 \(remindDays) 天提醒", value: $remindDays, in: 0...30)
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.caption)
                }
            }
            .navigationTitle(route.rule == nil ? "新增周期账单" : "编辑周期账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
            }
            .onAppear {
                if accountId.isEmpty, let first = selectableAccounts.first { accountId = first.id }
            }
            .onChange(of: model.ledger.accounts) { _, _ in
                if accountId.isEmpty, let first = selectableAccounts.first { accountId = first.id }
            }
        }
    }
}
