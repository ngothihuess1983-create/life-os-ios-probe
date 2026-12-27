import SwiftUI

struct LedgerEntryRoute: Identifiable {
    let id = UUID()
    let entry: LedgerEntry?
    /// Captured at sheet open time to enforce optimistic locking on Save and Void.
    let expectedVersion: String?
    let defaultAccountId: String?
    let defaultDate: Date
    var prefillAmountCents: Int64? = nil
    var prefillCategory: String? = nil
    var prefillMerchant: String? = nil
    var prefillBrandKey: String? = nil
    var prefillSource: String? = nil
    var prefillNotice: String? = nil
    var prefillCaptureDraft: CaptureDraft? = nil
    var prefillEntryId: String? = nil
    var restrictToCNY: Bool = false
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
    @State private var didSeedInitialAccounts = false
    @FocusState private var textInputFocused: Bool

    init(route: LedgerEntryRoute) {
        self.route = route
        let e = route.entry
        _type = State(initialValue: e?.type ?? .expense)
        if let cents = e?.amountCents ?? route.prefillAmountCents, cents > 0 {
            _exprText = State(initialValue: LedgerFormat.plainDecimal(cents))
        } else {
            _exprText = State(initialValue: "")
        }
        _accountId = State(initialValue: e?.accountId ?? route.defaultAccountId ?? "")
        _targetAccountId = State(initialValue: e?.targetAccountId ?? "")
        _category = State(initialValue: e?.category ?? route.prefillCategory ?? (e == nil ? "餐饮" : ""))
        _merchant = State(initialValue: e?.merchant ?? route.prefillMerchant ?? "")
        _note = State(initialValue: e?.note ?? "")
        _date = State(initialValue: route.defaultDate)
    }

    /// Real-time account balances strictly as of `model.today` to stay consistent with `WalletStackView`.
    private var asOfTodayLedger: LedgerSnapshot {
        var copy = model.ledger
        copy.entries = model.ledger.entries.filter { $0.businessDate <= model.today }
        return copy
    }

    private var balanceResult: (values: [String: Int64]?, failed: Bool) {
        do {
            return (try LedgerEngine.balances(asOfTodayLedger), false)
        } catch {
            return (nil, true)
        }
    }

    private var activeAccounts: [LedgerAccount] {
        model.ledger.accounts.filter { !$0.archived }
    }

    /// Always retains an existing entry's source account even if archived later, preventing silent reassignment.
    /// When `route.restrictToCNY` is set (OCR receipts), restricts choices strictly to active CNY wallets.
    private var selectableSources: [LedgerAccount] {
        var list = route.restrictToCNY ? activeAccounts.filter { $0.currency == .CNY } : activeAccounts
        if let existingId = route.entry?.accountId,
           !list.contains(where: { $0.id == existingId }),
           let archived = model.ledger.accounts.first(where: { $0.id == existingId }) {
            list.insert(archived, at: 0)
        }
        return list
    }

    /// Never silently fall back to another account when a chosen `accountId` disappeared or was archived.
    private var sourceAccount: LedgerAccount? {
        selectableSources.first { $0.id == accountId }
    }

    private var sourceAccountInvalidated: Bool {
        !accountId.isEmpty && sourceAccount == nil
    }

    /// Always retains an existing entry's target account even if archived later.
    private var selectableTargets: [LedgerAccount] {
        let excludeId = sourceAccount?.id ?? accountId
        var list = activeAccounts.filter { $0.id != excludeId }
        if let existingTarget = route.entry?.targetAccountId,
           existingTarget != excludeId,
           !list.contains(where: { $0.id == existingTarget }),
           let archived = model.ledger.accounts.first(where: { $0.id == existingTarget }) {
            list.insert(archived, at: 0)
        }
        return list
    }

    private var targetAccount: LedgerAccount? {
        selectableTargets.first { $0.id == targetAccountId }
    }

    private var targetAccountInvalidated: Bool {
        needsTarget && !targetAccountId.isEmpty && targetAccount == nil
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
        return old.currency != .CNY || old.targetCents != nil || sourceAccount?.currency != .CNY || targetAccount?.currency != .CNY
    }

    private func resolvedBrandKey(for cleanMerchant: String) -> String? {
        if let matched = BrandCatalog.matchMerchant(cleanMerchant)?.key {
            return matched
        }
        if let old = route.entry, old.merchant == cleanMerchant {
            return old.brandKey
        }
        if route.entry == nil, route.prefillMerchant == cleanMerchant {
            return route.prefillBrandKey
        }
        return nil
    }

    /// Detach `recurringRuleId` cleanly if the user changes a recurring entry's type/direction (prevents LedgerWire mismatch).
    private var effectiveRecurringRuleId: String? {
        guard let old = route.entry, let ruleId = old.recurringRuleId else { return nil }
        return old.type == type ? ruleId : nil
    }

    /// Builds a validated `LedgerEntry`, preserving source & target historical FX independently unless currency changed or user opted in.
    private func buildEntry(amountCents: Int64) throws -> LedgerEntry {
        guard let source = sourceAccount else { throw LedgerError.invalid }
        var resolvedTarget: LedgerAccount? = nil
        if needsTarget {
            guard let target = targetAccount, target.id != source.id else {
                throw LedgerError.invalid
            }
            resolvedTarget = target
        }

        let cleanCategory = needsTarget ? "" : category.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let brandKey = resolvedBrandKey(for: cleanMerchant)
        let entryId = route.entry?.id ?? route.prefillEntryId ?? "ent-\(UUID().uuidString.lowercased())"

        if let old = route.entry, !refreshFXToToday {
            let sourceRate: Int64
            if source.currency == .CNY {
                sourceRate = LedgerEngine.scale
            } else if old.currency == source.currency {
                sourceRate = old.fxRateMicros
            } else {
                sourceRate = try LedgerEngine.quote(source.currency, in: model.ledger)
            }
            let base = try LedgerEngine.convert(amountCents, from: sourceRate)

            var targetRate: Int64? = nil
            var targetCents: Int64? = nil
            if let target = resolvedTarget, target.currency != source.currency {
                let oldTargetCurrency = old.targetAccountId.flatMap { id in
                    model.ledger.accounts.first { $0.id == id }?.currency
                }
                let resolvedTargetRate: Int64
                if target.currency == .CNY {
                    resolvedTargetRate = LedgerEngine.scale
                } else if oldTargetCurrency == target.currency {
                    // Preserve locked target FX, or inherit old source FX when converting a same-currency foreign transfer.
                    resolvedTargetRate = old.targetRateMicros ?? (old.currency == target.currency ? old.fxRateMicros : try LedgerEngine.quote(target.currency, in: model.ledger))
                } else {
                    resolvedTargetRate = try LedgerEngine.quote(target.currency, in: model.ledger)
                }
                targetRate = resolvedTargetRate
                targetCents = try LedgerEngine.convert(amountCents, from: sourceRate, to: resolvedTargetRate)
            }

            let preserved = LedgerEntry(
                id: entryId,
                type: type,
                amountCents: amountCents,
                currency: source.currency,
                fxRateMicros: sourceRate,
                baseCents: base,
                accountId: source.id,
                targetAccountId: resolvedTarget?.id,
                targetCents: targetCents,
                targetRateMicros: targetRate,
                category: cleanCategory,
                merchant: cleanMerchant,
                brandKey: brandKey,
                note: cleanNote,
                businessDate: Day.key(date),
                recurringRuleId: effectiveRecurringRuleId,
                source: old.source,
                voided: false
            )
            try LedgerEngine.validate(preserved, accounts: model.ledger.accounts)
            return preserved
        }

        let draft = LedgerEntry(
            id: entryId,
            type: type,
            amountCents: amountCents,
            currency: source.currency,
            fxRateMicros: LedgerEngine.scale,
            baseCents: amountCents,
            accountId: source.id,
            targetAccountId: resolvedTarget?.id,
            category: cleanCategory,
            merchant: cleanMerchant,
            brandKey: brandKey,
            note: cleanNote,
            businessDate: Day.key(date),
            recurringRuleId: effectiveRecurringRuleId,
            source: route.entry?.source ?? route.prefillSource ?? "manual",
            voided: false
        )
        return try LedgerEngine.priced(draft, in: model.ledger)
    }

    private enum PreviewOutcome {
        case empty
        case valid(LedgerEntry)
        case missingRate
        case overflow
        case invalid
    }

    private var previewOutcome: PreviewOutcome {
        guard let cents = evaluatedCents, cents > 0 else { return .empty }
        do {
            return .valid(try buildEntry(amountCents: cents))
        } catch LedgerError.missingRate {
            return .missingRate
        } catch LedgerError.overflow {
            return .overflow
        } catch {
            return .invalid
        }
    }

    /// Names any missing currency quote accurately for cross-currency transfers/repayments.
    private func missingCurrencies(source: LedgerAccount, target: LedgerAccount?) -> [CurrencyCode] {
        var missing: [CurrencyCode] = []
        let lockedSource = (route.entry != nil && !refreshFXToToday && route.entry?.currency == source.currency)
        if !lockedSource && source.currency != .CNY, (try? LedgerEngine.quote(source.currency, in: model.ledger)) == nil {
            missing.append(source.currency)
        }
        if let target, target.currency != .CNY, target.currency != source.currency {
            let oldTargetCur = route.entry?.targetAccountId.flatMap { id in
                model.ledger.accounts.first { $0.id == id }?.currency
            }
            let lockedTarget = (route.entry != nil && !refreshFXToToday && oldTargetCur == target.currency && (route.entry?.targetRateMicros != nil || route.entry?.currency == target.currency))
            if !lockedTarget, (try? LedgerEngine.quote(target.currency, in: model.ledger)) == nil {
                missing.append(target.currency)
            }
        }
        return missing
    }

    private func saveEntry() {
        guard !sourceAccountInvalidated else {
            errorMessage = "原选账户已归档或不可用，请重新选择账户后再保存"
            return
        }
        guard sourceAccount != nil else {
            errorMessage = route.restrictToCNY ? "请先选择一个活跃人民币账户" : "请先选择一个账户"
            return
        }
        if needsTarget {
            guard !targetAccountInvalidated, targetAccount != nil else {
                errorMessage = "请选择有效的转入/还款目标账户"
                return
            }
        }
        guard let cents = evaluatedCents, cents > 0 else {
            errorMessage = "请输入大于 0 的有效金额"
            return
        }
        do {
            let entry = try buildEntry(amountCents: cents)
            let err: String?
            if let draft = route.prefillCaptureDraft, route.entry == nil {
                err = model.saveCapturedLedgerEntry(entry, draft: draft)
            } else {
                err = model.saveLedgerEntry(entry, replacing: route.expectedVersion)
            }
            if let err {
                errorMessage = err
            } else {
                dismiss()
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
            // Keep trailing empty subsequence after '+' / '-' so decimals after an operator work cleanly.
            let lastSegment = exprText.split(omittingEmptySubsequences: false) { $0 == "+" || $0 == "-" }.last.map(String.init) ?? ""
            if lastSegment.contains(".") { return }
            if exprText.isEmpty || exprText.last == "+" || exprText.last == "-" {
                exprText.append("0.")
            } else {
                exprText.append(".")
            }
        default:
            let lastSegment = exprText.split(omittingEmptySubsequences: false) { $0 == "+" || $0 == "-" }.last.map(String.init) ?? ""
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
                            if let prefillNotice = route.prefillNotice {
                                HStack(spacing: 8) {
                                    Image(systemName: "info.circle.fill")
                                        .foregroundStyle(PaperPalette.accent(scheme))
                                    Text(prefillNotice)
                                        .font(.caption)
                                }
                                .padding(11)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(PaperPalette.accent(scheme).opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                            }

                            if case .valid(let previewEntry) = previewOutcome {
                                ReceiptStubCard(
                                    entry: previewEntry,
                                    accountName: sourceAccount?.name ?? "请选择账户",
                                    targetAccountName: targetAccount?.name,
                                    targetCurrency: targetAccount?.currency
                                )
                            } else {
                                previewPlaceholderCard
                            }

                            if sourceAccountInvalidated {
                                Label("原选账户已归档或变更，请在下方重新选择账户后再保存。", systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.red)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                            }
                            if targetAccountInvalidated {
                                Label("原选目标账户已归档或变更，请重新选择目标账户。", systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.red)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                            }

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
                                            .background(type == item ? PaperPalette.accent(scheme) : PaperPalette.cardSurface(scheme), in: Capsule())
                                            .foregroundStyle(type == item ? .white : .primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(LedgerFormat.symbol(sourceAccount?.currency ?? .CNY))
                                        .font(.title2.bold())
                                        .foregroundStyle(PaperPalette.accent(scheme))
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
                                            .foregroundStyle(PaperPalette.accent(scheme))
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .onTapGesture { textInputFocused = false }

                                if let source = sourceAccount {
                                    let missing = missingCurrencies(source: source, target: needsTarget ? targetAccount : nil)
                                    if !missing.isEmpty && evaluatedCents != nil {
                                        let codes = missing.map(\.rawValue).joined(separator: "、")
                                        Text("尚未配置 \(codes) 汇率，请先在「钱包 → 右上角汇率」设置后再保存")
                                            .font(.caption2)
                                            .foregroundStyle(PaperPalette.accent(scheme))
                                            .padding(.horizontal, 4)
                                    } else if case .valid(let pricedPreview) = previewOutcome,
                                              let target = targetAccount, needsTarget, target.currency != source.currency,
                                              let previewCents = pricedPreview.targetCents {
                                        let rateNote: String = {
                                            if target.currency == .CNY {
                                                return "源汇率 1 \(source.currency.rawValue) = \(LedgerFormat.formatMicros(pricedPreview.fxRateMicros)) CNY"
                                            }
                                            if let tRate = pricedPreview.targetRateMicros {
                                                return "目标汇率 1 \(target.currency.rawValue) = \(LedgerFormat.formatMicros(tRate)) CNY"
                                            }
                                            return ""
                                        }()
                                        Text("跨币种快照：\(LedgerFormat.money(pricedPreview.amountCents, currency: source.currency)) → \(LedgerFormat.money(previewCents, currency: target.currency))（\(rateNote)）")
                                            .font(.caption2)
                                            .foregroundStyle(PaperPalette.blueInk(scheme))
                                            .padding(.horizontal, 4)
                                    } else if case .overflow = previewOutcome {
                                        Text("金额超出安全折算上限，请调小数值。")
                                            .font(.caption2)
                                            .foregroundStyle(.red)
                                            .padding(.horizontal, 4)
                                    }
                                }

                                if isHistoricalForeignEdit {
                                    Toggle("按今日最新汇率重新折算（默认锁定历史快照）", isOn: $refreshFXToToday)
                                        .font(.caption)
                                        .tint(PaperPalette.accent(scheme))
                                        .padding(.horizontal, 4)
                                }
                            }

                            accountChipStrip(
                                title: needsTarget ? "转出账户" : "账户",
                                accounts: selectableSources,
                                selectedId: $accountId
                            )

                            if needsTarget {
                                accountChipStrip(
                                    title: type == .repayment ? "还款目标账户" : "转入账户",
                                    accounts: selectableTargets,
                                    selectedId: $targetAccountId
                                )
                            } else {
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
                                                    selected ? PaperPalette.accent(scheme).opacity(0.18) : PaperPalette.cardSurface(scheme),
                                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                )
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                        .stroke(selected ? PaperPalette.accent(scheme) : .clear, lineWidth: 1.2)
                                                )
                                                .foregroundStyle(selected ? PaperPalette.accent(scheme) : .primary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }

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
                                        let isYesterday = Day.calendar().isDateInYesterday(date)
                                        Button(isYesterday ? "已归属昨天 · 切回今天" : "凌晨归属昨天") {
                                            date = isYesterday ? Date() : Day.offset(-1, from: Date())
                                        }
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10).padding(.vertical, 7)
                                        .background(
                                            isYesterday ? PaperPalette.accent(scheme) : PaperPalette.accent(scheme).opacity(0.14),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(isYesterday ? .white : PaperPalette.accent(scheme))
                                    }
                                    Spacer()
                                    if let existing = route.entry, !existing.voided {
                                        Button("作废", role: .destructive) { confirmVoid = true }
                                            .font(.caption.weight(.semibold))
                                    }
                                }

                                if showDatePicker {
                                    DatePicker("归属日期", selection: $date, in: ...max(Date(), date), displayedComponents: .date)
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
                        if let err = model.voidLedgerEntry(existing, replacing: route.expectedVersion) {
                            errorMessage = err
                        } else {
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                if !didSeedInitialAccounts {
                    didSeedInitialAccounts = true
                    if accountId.isEmpty, !route.restrictToCNY, let first = selectableSources.first {
                        accountId = first.id
                    } else if accountId.isEmpty, route.restrictToCNY, selectableSources.count == 1, let only = selectableSources.first {
                        accountId = only.id
                    }
                    if targetAccountId.isEmpty, route.entry == nil, let second = selectableTargets.first {
                        targetAccountId = second.id
                    }
                }
            }
            .onChange(of: model.ledger.accounts) { _, _ in
                if accountId.isEmpty, !route.restrictToCNY, let first = selectableSources.first {
                    accountId = first.id
                }
                if targetAccountId.isEmpty, route.entry == nil, let second = selectableTargets.first {
                    targetAccountId = second.id
                }
            }
            .onChange(of: accountId) { _, _ in
                if targetAccountId == accountId {
                    targetAccountId = ""
                }
            }
        }
    }

    private var previewPlaceholderCard: some View {
        let message: String = {
            switch previewOutcome {
            case .empty: return "输入金额并选定账户后实时预览票根"
            case .missingRate: return "缺少对应外币汇率，暂无法折算人民币快照（绝不按 1:1 估算）"
            case .overflow: return "金额超出安全计算上限"
            case .invalid: return sourceAccount == nil ? "请在下方选定入账账户" : "请补全有效转入账户或金额"
            case .valid: return ""
            }
        }()
        return HStack(spacing: 10) {
            Image(systemName: "ticket")
                .foregroundStyle(PaperPalette.accent(scheme))
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(14)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var emptyAccountPrompt: some View {
        let hasArchived = model.ledger.accounts.contains(where: \.archived)
        return VStack(spacing: 14) {
            Spacer()
            Image(systemName: "wallet.bifold")
                .font(.system(size: 40))
                .foregroundStyle(PaperPalette.accent(scheme))
            Text(route.restrictToCNY ? "还没有活跃人民币账户" : "还没有可用账户")
                .font(.headline)
            Text(route.restrictToCNY
                 ? "人民币截图识图不能误记进外币钱包，请先一键建好常用人民币钱包后再入账。"
                 : (hasArchived
                    ? "已有账户全部处于归档状态。可直接一键新建常用钱包，或返回「钱包」取消归档。"
                    : "先一键建好常用钱包，就能立即开始复式记账与余额推演。"))
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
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
        let br = balanceResult
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.bold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(accounts) { acc in
                        let selected = selectedId.wrappedValue == acc.id
                        let preset = BrandCatalog.find(key: acc.iconKey)
                        let balText: String = br.failed
                            ? "待校验"
                            : LedgerFormat.money(br.values?[acc.id], currency: acc.currency)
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
                                    Text(balText)
                                        .font(.system(size: 10, weight: .medium, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(selected ? PaperPalette.accent(scheme).opacity(0.14) : PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? PaperPalette.accent(scheme) : .clear, lineWidth: 1.3))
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
                                    isSubmit ? PaperPalette.accent(scheme) : PaperPalette.keypadSurface(scheme),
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

/// Manager sheet for Recurring Expense & Income rules: create, edit (preserving month-end anchorDay), and pause/resume.
struct RecurringManagerSheet: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var editRoute: RecurringEditRoute?
    @State private var inlineError: String?

    private var accountNames: [String: String] {
        Dictionary(uniqueKeysWithValues: model.ledger.accounts.map { ($0.id, $0.name) })
    }

    /// Computes each active rule's real next unposted due date from `LedgerEngine.due` instead of raw `rule.nextDueDate`.
    private var nextUnpostedDueByRule: [String: String] {
        let start = Day.date(model.today) ?? Date()
        let end = Day.offset(366, from: start)
        let dueItems = (try? LedgerEngine.due(model.ledger, from: model.today, through: Day.key(end))) ?? []
        var map: [String: String] = [:]
        for item in dueItems where map[item.rule.id] == nil {
            map[item.rule.id] = item.date
        }
        return map
    }

    var body: some View {
        let nextDueMap = nextUnpostedDueByRule
        NavigationStack {
            List {
                if let inlineError {
                    Section {
                        Text(inlineError).font(.caption).foregroundStyle(.red)
                    }
                }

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
                            let nextDueOpt: String? = rule.paused ? rule.nextDueDate : nextDueMap[rule.id]
                            let daysUntil = nextDueOpt.flatMap { LedgerFormat.daysBetween(model.today, $0) }
                            let inReminderWindow = !rule.paused && (daysUntil.map { $0 >= 0 && $0 <= rule.remindDaysBefore } ?? false)
                            let dueSummary = rule.paused
                                ? "已暂停（计划 \(rule.nextDueDate)）"
                                : (nextDueOpt.map { "下次未结算 \($0)" } ?? "一年内无未结算期")
                            HStack(spacing: 12) {
                                Button {
                                    editRoute = RecurringEditRoute(rule: rule, expectedVersion: expectedVer)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(rule.title).font(.subheadline.weight(.bold)).lineLimit(1)
                                            Text(rule.direction == .income ? "周期收入" : "周期支出")
                                                .font(.caption2.weight(.bold))
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(
                                                    (rule.direction == .income ? PaperPalette.sageInk(scheme) : PaperPalette.accent(scheme)).opacity(0.14),
                                                    in: Capsule()
                                                )
                                                .foregroundStyle(rule.direction == .income ? PaperPalette.sageInk(scheme) : PaperPalette.accent(scheme))
                                            if rule.paused {
                                                Text("已暂停")
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundStyle(.secondary)
                                            } else if inReminderWindow {
                                                Text(daysUntil == 0 ? "今日提醒" : "提前提醒中")
                                                    .font(.caption2.weight(.bold))
                                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                                    .background(PaperPalette.accent(scheme), in: Capsule())
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                        Text("\(LedgerFormat.cadenceLabel(rule.cadence)) · \(dueSummary) · \(accountNames[rule.accountId] ?? "账户")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                VStack(alignment: .trailing, spacing: 4) {
                                    Text(LedgerFormat.money(rule.amountCents, currency: rule.currency))
                                        .font(.subheadline.weight(.bold)).monospacedDigit()
                                        .lineLimit(1)
                                    Button(rule.paused ? "恢复" : "暂停") {
                                        inlineError = model.setRecurringPaused(!rule.paused, ruleId: rule.id, on: model.today, in: snap)
                                    }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                                .layoutPriority(1)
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
                RecurringRuleEditorSheet(route: route).privacyCurtain()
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
        guard let acc = selectableAccounts.first(where: { $0.id == accountId }) else {
            errorMessage = accountId.isEmpty ? "请先选择一个账户" : "原选账户已归档或不可用，请重新选择账户后再保存"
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
        let nextKey = Day.key(nextDate)
        // Preserve month-end anchorDay (e.g. 31st clamped to Feb 28) when cadence and nextDueDate are unchanged.
        let resolvedAnchor: Int?
        if cadence == .monthly || cadence == .yearly {
            if let existing, existing.cadence == cadence, existing.nextDueDate == nextKey, let oldAnchor = existing.anchorDay {
                resolvedAnchor = oldAnchor
            } else {
                resolvedAnchor = Day.calendar().component(.day, from: nextDate)
            }
        } else {
            resolvedAnchor = nil
        }
        let brandKey = BrandCatalog.matchMerchant(clean)?.key
            ?? (existing?.title == clean ? existing?.brandKey : nil)

        let rule = RecurringRule(
            id: existing?.id ?? "rec-\(UUID().uuidString.lowercased())",
            direction: direction,
            title: clean,
            amountCents: cents,
            currency: acc.currency,
            accountId: acc.id,
            category: existing?.category.isEmpty == false ? (existing?.category ?? "") : (direction == .income ? "工资" : "固定支出"),
            merchant: clean,
            brandKey: brandKey,
            cadence: cadence,
            nextDueDate: nextKey,
            anchorDay: resolvedAnchor,
            paused: existing?.paused ?? false,
            pausedSince: existing?.pausedSince,
            remindDaysBefore: max(0, remindDays)
        )
        if let err = model.saveRecurringRule(rule, replacing: route.expectedVersion) {
            errorMessage = err
        } else {
            dismiss()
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
                    Stepper("提前 \(remindDays) 天在待办抽屉标红提醒", value: $remindDays, in: 0...30)
                }

                if !accountId.isEmpty && !selectableAccounts.contains(where: { $0.id == accountId }) {
                    Text("原选账户已归档或变更，请在上方重新选择账户后再保存。")
                        .foregroundStyle(.red)
                        .font(.caption)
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
