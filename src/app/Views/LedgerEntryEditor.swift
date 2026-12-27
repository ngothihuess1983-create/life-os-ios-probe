import SwiftUI

struct LedgerEntryRoute: Identifiable {
    let id = UUID()
    let entry: LedgerEntry?
    let defaultAccountId: String?
    let defaultDate: Date
}

/// Full 4-type (expense / income / transfer / repayment) double-entry ledger editor backed by `LedgerEngine.priced`.
struct LedgerEntryEditor: View {
    let route: LedgerEntryRoute
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss

    @State private var type: LedgerType
    @State private var amountText: String
    @State private var accountId: String
    @State private var targetAccountId: String
    @State private var category: String
    @State private var merchant: String
    @State private var note: String
    @State private var date: Date
    @State private var errorMessage: String?
    @State private var confirmVoid = false
    @FocusState private var amountFocused: Bool

    init(route: LedgerEntryRoute) {
        self.route = route
        let e = route.entry
        _type = State(initialValue: e?.type ?? .expense)
        if let cents = e?.amountCents {
            _amountText = State(initialValue: "\(cents / 100).\(String(format: "%02lld", cents % 100))")
        } else {
            _amountText = State(initialValue: "")
        }
        _accountId = State(initialValue: e?.accountId ?? route.defaultAccountId ?? "")
        _targetAccountId = State(initialValue: e?.targetAccountId ?? "")
        _category = State(initialValue: e?.category ?? "")
        _merchant = State(initialValue: e?.merchant ?? "")
        _note = State(initialValue: e?.note ?? "")
        _date = State(initialValue: route.defaultDate)
    }

    private var activeAccounts: [LedgerAccount] {
        model.ledger.accounts.filter { !$0.archived }
    }

    private var sourceAccount: LedgerAccount? {
        activeAccounts.first { $0.id == accountId } ?? model.ledger.accounts.first { $0.id == accountId } ?? activeAccounts.first
    }

    private var targetCandidates: [LedgerAccount] {
        activeAccounts.filter { $0.id != sourceAccount?.id }
    }

    private var needsTarget: Bool {
        type == .transfer || type == .repayment
    }

    private var categories: [String] {
        type == .income ? BrandCatalog.incomeCategories : BrandCatalog.expenseCategories
    }

    private func saveEntry() {
        guard let source = sourceAccount else {
            errorMessage = "请先在钱包里创建至少一个账户"
            return
        }
        guard let cents = LedgerFormat.parseCents(amountText), cents > 0 else {
            errorMessage = "请输入大于 0 的有效金额"
            return
        }
        var targetId: String? = nil
        if needsTarget {
            let resolved = targetCandidates.first { $0.id == targetAccountId }?.id ?? targetCandidates.first?.id
            guard let resolved else {
                errorMessage = "转账或还款需要至少两个账户"
                return
            }
            targetId = resolved
        }

        let matchedBrand = BrandCatalog.matchMerchant(merchant)?.key
        let draft = LedgerEntry(
            id: route.entry?.id ?? "ent-\(UUID().uuidString.lowercased())",
            type: type,
            amountCents: cents,
            currency: source.currency,
            fxRateMicros: LedgerEngine.scale,
            baseCents: cents,
            accountId: source.id,
            targetAccountId: targetId,
            category: needsTarget ? "" : category.trimmingCharacters(in: .whitespacesAndNewlines),
            merchant: merchant.trimmingCharacters(in: .whitespacesAndNewlines),
            brandKey: matchedBrand ?? route.entry?.brandKey,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            businessDate: Day.key(date),
            recurringRuleId: route.entry?.recurringRuleId,
            source: route.entry?.source ?? "manual",
            voided: false
        )
        do {
            let priced = try LedgerEngine.priced(draft, in: model.ledger)
            model.saveLedgerEntry(priced, isNew: route.entry == nil)
            dismiss()
        } catch LedgerError.missingRate {
            errorMessage = "缺少 \(source.currency.rawValue) 汇率，暂无法折算人民币口径"
        } catch {
            errorMessage = "校验失败：\(error.localizedDescription)"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if activeAccounts.isEmpty {
                    Section {
                        Text("你还没有创建账户。点下方按钮一键建好常用钱包即可记账。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("一键建好常用钱包（微信/支付宝/储蓄卡/信用卡）") {
                            model.seedDefaultAccounts()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    Section {
                        Picker("类型", selection: $type) {
                            Text("支出").tag(LedgerType.expense)
                            Text("收入").tag(LedgerType.income)
                            Text("转账").tag(LedgerType.transfer)
                            Text("还款").tag(LedgerType.repayment)
                        }
                        .pickerStyle(.segmented)

                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(LedgerFormat.symbol(sourceAccount?.currency ?? .CNY))
                                .font(.title2.bold())
                                .foregroundStyle(PaperPalette.vermilion)
                            TextField("0.00", text: $amountText)
                                .keyboardType(.decimalPad)
                                .font(.system(size: 32, weight: .heavy, design: .rounded))
                                .monospacedDigit()
                                .focused($amountFocused)
                        }
                        .padding(.vertical, 4)
                    } footer: {
                        if needsTarget {
                            Text("转账与还款仅在账户间划转余额，严格不计入收支总额与支出去向。")
                        }
                    }

                    Section("账户") {
                        Picker(needsTarget ? "转出账户" : "账户", selection: $accountId) {
                            ForEach(activeAccounts) { acc in
                                Text("\(acc.name)（\(acc.currency.rawValue)）").tag(acc.id)
                            }
                        }
                        if needsTarget {
                            Picker(type == .repayment ? "还款信用卡 / 目标账户" : "转入账户", selection: $targetAccountId) {
                                ForEach(targetCandidates) { acc in
                                    Text("\(acc.name)（\(acc.currency.rawValue)）").tag(acc.id)
                                }
                            }
                        }
                    }

                    if !needsTarget {
                        Section("分类与商户") {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(categories, id: \.self) { item in
                                        Button {
                                            category = item
                                        } label: {
                                            Text(item)
                                                .font(.caption.weight(.semibold))
                                                .padding(.horizontal, 11).padding(.vertical, 6)
                                                .background(
                                                    category == item ? PaperPalette.vermilion.opacity(0.18) : Color.secondary.opacity(0.1),
                                                    in: Capsule()
                                                )
                                                .foregroundStyle(category == item ? PaperPalette.vermilion : .primary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            TextField("商户 / 品牌（如 瑞幸咖啡、美团）", text: $merchant)
                        }
                    }

                    Section("日期与备注") {
                        DatePicker("归属日期", selection: $date, in: ...Date(), displayedComponents: .date)
                        if Day.allowsYesterday(Date()) {
                            HStack {
                                Button("记在昨天") { date = Day.offset(-1, from: Date()) }
                                Spacer()
                                Button("记在今天") { date = Date() }
                            }
                            .buttonStyle(.borderless)
                        }
                        TextField("备注（选填）", text: $note)
                    }
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.caption)
                }

                if let existing = route.entry, !existing.voided {
                    Section {
                        Button("作废这条账单", role: .destructive) { confirmVoid = true }
                    }
                }
            }
            .navigationTitle(route.entry == nil ? "记一笔" : "编辑账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { saveEntry() }.disabled(activeAccounts.isEmpty)
                }
            }
            .confirmationDialog("作废后余额立即回退，历史版本仍保留可查。", isPresented: $confirmVoid) {
                Button("确认作废", role: .destructive) {
                    if let id = route.entry?.id {
                        model.voidLedgerEntry(id)
                        dismiss()
                    }
                }
            }
            .onAppear {
                if accountId.isEmpty, let first = activeAccounts.first { accountId = first.id }
                if targetAccountId.isEmpty, let second = targetCandidates.first { targetAccountId = second.id }
                if route.entry == nil { amountFocused = true }
            }
            .onChange(of: accountId) { _, _ in
                if targetAccountId == accountId || targetAccountId.isEmpty {
                    targetAccountId = targetCandidates.first?.id ?? ""
                }
            }
        }
    }
}

/// Quick manager sheet for Recurring Expense & Income rules (pause/resume with skipped dates + create).
struct RecurringManagerSheet: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss
    @State private var showCreator = false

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
                    Section("全部周期规则") {
                        ForEach(model.ledger.rules) { rule in
                            HStack(spacing: 12) {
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
                                Spacer()
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text(LedgerFormat.money(rule.amountCents, currency: rule.currency))
                                        .font(.subheadline.weight(.bold)).monospacedDigit()
                                    Button(rule.paused ? "恢复" : "暂停") {
                                        model.setRecurringPaused(!rule.paused, ruleId: rule.id, on: model.today)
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
                    Button("新增", systemImage: "plus") { showCreator = true }
                        .disabled(model.ledger.accounts.filter { !$0.archived }.isEmpty)
                }
            }
            .sheet(isPresented: $showCreator) {
                RecurringCreatorSheet()
            }
        }
    }
}

private struct RecurringCreatorSheet: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss

    @State private var direction: BillDirection = .expense
    @State private var title = ""
    @State private var amountText = ""
    @State private var accountId = ""
    @State private var cadenceChoice = "monthly"
    @State private var intervalDays = 7
    @State private var nextDate = Date()
    @State private var remindDays = 1
    @State private var errorMessage: String?

    private var activeAccounts: [LedgerAccount] {
        model.ledger.accounts.filter { !$0.archived }
    }

    private func save() {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { errorMessage = "请填写名称（如 房租 / iCloud / 工资）"; return }
        guard let cents = LedgerFormat.parseCents(amountText), cents > 0 else { errorMessage = "请输入有效金额"; return }
        guard let acc = activeAccounts.first(where: { $0.id == accountId }) ?? activeAccounts.first else {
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
        let rule = RecurringRule(
            id: "rec-\(UUID().uuidString.lowercased())",
            direction: direction,
            title: clean,
            amountCents: cents,
            currency: acc.currency,
            accountId: acc.id,
            category: direction == .income ? "工资" : "固定支出",
            merchant: clean,
            brandKey: BrandCatalog.matchMerchant(clean)?.key,
            cadence: cadence,
            nextDueDate: Day.key(nextDate),
            anchorDay: (cadence == .monthly || cadence == .yearly) ? Day.calendar().component(.day, from: nextDate) : nil,
            paused: false,
            pausedSince: nil,
            remindDaysBefore: max(0, remindDays)
        )
        model.saveRecurringRule(rule, isNew: true)
        dismiss()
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
                        ForEach(activeAccounts) { acc in
                            Text("\(acc.name)（\(acc.currency.rawValue)）").tag(acc.id)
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
            .navigationTitle("新增周期账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
            }
            .onAppear {
                if accountId.isEmpty, let first = activeAccounts.first { accountId = first.id }
            }
        }
    }
}
