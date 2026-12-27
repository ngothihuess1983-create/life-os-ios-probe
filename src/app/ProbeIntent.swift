import AppIntents
import Foundation
import UniformTypeIdentifiers

extension Notification.Name {
    static let journalChanged = Notification.Name("LifeOSJournalChanged")
}

private func notifySaved() {
    #if LIFEOS_FULL_TARGET && canImport(WidgetKit)
    _ = try? ProbeStore.shared.publishWidgetSnapshot()
    #endif
    NotificationCenter.default.post(name: .journalChanged, object: nil)
}

private func attributedDate(_ yesterday: Bool) -> Date {
    let now = Date()
    return yesterday && Day.allowsYesterday(now) ? Day.offset(-1, from: now) : now
}

struct LogSmokeProbeIntent: AppIntent {
    static let title: LocalizedStringResource = "记录抽烟 +1"
    static let openAppWhenRun = false
    @Parameter(title: "支数", default: 1) var count: Int
    @Parameter(title: "凌晨四点前记在昨天", default: false) var yesterday: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard (1...999).contains(count) else { throw JournalError.invalid }
        try ProbeStore.shared.record(.smoke, day: Day.key(attributedDate(yesterday)), fields: [
            "count": .number(count), "source": .string("app_intent")
        ])
        notifySaved()
        return .result(dialog: "已记录抽烟 \(count) 支")
    }
}

struct LogSleepFromShortcutIntent: AppIntent {
    static let title: LocalizedStringResource = "导入睡眠时长"
    static let openAppWhenRun = false
    @Parameter(title: "睡眠分钟数") var minutes: Int
    @Parameter(title: "凌晨四点前记在昨天", default: false) var yesterday: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard (1...1440).contains(minutes) else { throw JournalError.invalid }
        try ProbeStore.shared.record(.sleep, day: Day.key(attributedDate(yesterday)), fields: [
            "minutes": .number(minutes), "source": .string("shortcut_fallback")
        ], daily: true)
        notifySaved()
        return .result(dialog: "已记录睡眠 \(minutes) 分钟")
    }
}

struct ImportScreenshotIntent: AppIntent {
    static let title: LocalizedStringResource = "一步识图记账或屏幕时间"
    static let openAppWhenRun = false
    @Parameter(title: "截图", supportedContentTypes: [.image]) var screenshot: IntentFile
    @Parameter(title: "识别屏幕时间（关闭时识别消费）", default: false) var screen: Bool
    @Parameter(title: "凌晨四点前记在昨天", default: false) var yesterday: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            let message = try await Capture.run(
                screenshot.data,
                fact: screen ? .screen : .expense,
                date: attributedDate(yesterday)
            )
            notifySaved()
            return .result(dialog: "\(message)")
        } catch JournalError.duplicate {
            return .result(dialog: "这张截图已经导入过了")
        }
    }
}

struct QuickLedgerExpenseIntent: AppIntent {
    static let title: LocalizedStringResource = "快捷记一笔支出"
    static let openAppWhenRun = false
    @Parameter(title: "金额（元）") var amountYuan: Double
    @Parameter(title: "商户或用途", default: "") var merchant: String
    @Parameter(title: "分类（留空自动识别）", default: "") var category: String
    @Parameter(title: "账户名称（留空选默认账户）", default: "") var accountName: String
    @Parameter(title: "备注", default: "") var note: String
    @Parameter(title: "凌晨四点前记在昨天", default: false) var yesterday: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard amountYuan.isFinite, amountYuan > 0 else { throw JournalError.invalid }
        let formatted = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), amountYuan)
        guard let cents = LedgerFormat.parseCents(formatted), cents > 0 else {
            throw JournalError.invalid
        }

        let snapshot = try ProbeStore.shared.ledgerSnapshot()
        let activeCNY = snapshot.accounts.filter { !$0.archived && $0.currency == .CNY }
        let trimmedAccount = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetAccount: LedgerAccount?
        if trimmedAccount.isEmpty {
            targetAccount = activeCNY.first
        } else {
            let query = trimmedAccount.lowercased()
            targetAccount = activeCNY.first(where: {
                $0.name.lowercased().contains(query) || $0.iconKey.lowercased() == query
            }) ?? activeCNY.first
        }

        guard let account = targetAccount else {
            return .result(dialog: "还没有可用的记账账户，请先打开 Life OS 初始化钱包")
        }

        let trimmedMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let inferred = ReceiptParser.inferMerchantAndCategory(trimmedMerchant)
        let trimmedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalCategory = trimmedCategory.isEmpty ? inferred.category : trimmedCategory
        let finalMerchant = trimmedMerchant.isEmpty ? inferred.merchant : trimmedMerchant
        let dayKey = Day.key(attributedDate(yesterday))

        let rawEntry = LedgerEntry(
            id: "sc-" + UUID().uuidString.lowercased(),
            type: .expense,
            amountCents: cents,
            currency: .CNY,
            fxRateMicros: LedgerEngine.scale,
            baseCents: cents,
            accountId: account.id,
            targetAccountId: nil,
            targetCents: nil,
            targetRateMicros: nil,
            category: finalCategory,
            merchant: finalMerchant,
            brandKey: inferred.brandKey,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            businessDate: dayKey,
            recurringRuleId: nil,
            source: "app_intent",
            voided: false
        )
        let priced = try LedgerEngine.priced(rawEntry, in: snapshot)
        _ = try ProbeStore.shared.save(.entry(priced), replacing: nil)
        notifySaved()

        let amountText = LedgerFormat.money(cents)
        let displayLabel = finalMerchant.isEmpty ? finalCategory : finalMerchant
        return .result(dialog: "已记入 \(account.name) · \(displayLabel) \(amountText)")
    }
}

struct LifeOSProbeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LogSmokeProbeIntent(),
            phrases: ["用 \(.applicationName) 记一根烟", "在 \(.applicationName) 记录抽烟"],
            shortTitle: "记一根烟",
            systemImageName: "flame"
        )
        AppShortcut(
            intent: QuickLedgerExpenseIntent(),
            phrases: ["用 \(.applicationName) 记一笔", "用 \(.applicationName) 快捷记账"],
            shortTitle: "快捷记一笔",
            systemImageName: "yensign.circle"
        )
        AppShortcut(
            intent: ImportScreenshotIntent(),
            phrases: ["用 \(.applicationName) 识别截图", "用 \(.applicationName) 识图记账"],
            shortTitle: "一步识图",
            systemImageName: "text.viewfinder"
        )
        AppShortcut(
            intent: LogSleepFromShortcutIntent(),
            phrases: ["用 \(.applicationName) 导入睡眠"],
            shortTitle: "导入睡眠",
            systemImageName: "bed.double"
        )
    }
}
