import Foundation

// All currencies use hundredths, including JPY/KRW. Quotes are CNY per unit × 1,000,000.
enum CurrencyCode: String, CaseIterable, Codable, Sendable {
    case CNY, USD, JPY, HKD, EUR, GBP, TWD, CAD, KRW, MYR
}

enum AccountKind: String, Codable, Sendable { case cash, debit, credit, ewallet, investment }
enum LedgerType: String, Codable, Sendable { case income, expense, transfer, repayment }
enum BillDirection: String, Codable, Sendable { case income, expense }
enum BillCadence: Codable, Equatable, Sendable {
    case everyNDays(Int), weekly, monthly, yearly
}

struct LedgerAccount: Codable, Identifiable, Equatable, Sendable {
    var id = UUID().uuidString
    var name: String
    var kind: AccountKind
    var currency: CurrencyCode = .CNY
    var initialCents: Int64 = 0
    var iconKey = "wallet"
    var customPhotoPath: String? // local only
    var colorHex = "#383532"
    var filmPeeled = false
    var archived = false
    var sortOrder = 0
}

struct LedgerEntry: Codable, Identifiable, Equatable, Sendable {
    var id = UUID().uuidString
    var type: LedgerType
    var amountCents: Int64
    var currency: CurrencyCode = .CNY
    var fxRateMicros: Int64 = 1_000_000
    var baseCents: Int64
    var accountId: String
    var targetAccountId: String?
    // Snapshot both legs so editing today's quote never changes posted balances.
    var targetCents: Int64?
    var targetRateMicros: Int64?
    var category = ""
    var merchant = ""
    var brandKey: String?
    var note = ""
    var businessDate: String
    var recurringRuleId: String?
    var source = "manual"
    var voided = false
}

struct RecurringRule: Codable, Identifiable, Equatable, Sendable {
    var id = UUID().uuidString
    var direction: BillDirection
    var title: String
    var amountCents: Int64
    var currency: CurrencyCode = .CNY
    var accountId: String
    var category = ""
    var merchant = ""
    var brandKey: String?
    var cadence: BillCadence
    var nextDueDate: String
    var anchorDay: Int?
    var paused = false
    var pausedSince: String?
    var remindDaysBefore = 0
}

struct FXRate: Codable, Identifiable, Equatable, Sendable {
    var id: String { currency.rawValue }
    var currency: CurrencyCode
    var rateToCnyMicros: Int64
    var updatedAt: String
    var source: String
}

struct LedgerSnapshot: Equatable, Sendable {
    var accounts: [LedgerAccount] = []
    var entries: [LedgerEntry] = []
    var rules: [RecurringRule] = []
    var rates: [FXRate] = []
    // Pass the version for the corresponding entity back when editing. nil means create.
    var versions: [String: String] = [:]
}

enum LedgerChange: Sendable {
    case account(LedgerAccount), entry(LedgerEntry), recurring(RecurringRule), rate(FXRate)

    var entityId: String {
        switch self {
        case .account(let a): "account:" + a.id
        case .entry(let e): "entry:" + e.id
        case .recurring(let r): "recurring:" + r.id
        case .rate(let f): "fx:" + f.id
        }
    }
}

protocol LedgerRepository: Sendable {
    func ledgerSnapshot() throws -> LedgerSnapshot
    @discardableResult func save(_ change: LedgerChange, replacing version: String?) throws -> String
}

extension LedgerRepository {
    // Apply the transition to the version the UI saw. A concurrent edit must not be overwritten.
    @discardableResult
    func setPaused(_ paused: Bool, ruleId: String, on day: String, in snapshot: LedgerSnapshot) throws -> String {
        guard let rule = snapshot.rules.first(where: { $0.id == ruleId }),
              let version = snapshot.versions[LedgerChange.recurring(rule).entityId] else { throw JournalError.stale }
        let changed = try LedgerEngine.setPaused(paused, on: day, rule: rule)
        return try save(.recurring(changed), replacing: version)
    }

    @discardableResult
    func voidEntry(_ id: String, in snapshot: LedgerSnapshot) throws -> String {
        guard var entry = snapshot.entries.first(where: { $0.id == id }),
              let version = snapshot.versions[LedgerChange.entry(entry).entityId] else { throw JournalError.stale }
        entry.voided = true
        return try save(.entry(entry), replacing: version)
    }
}

struct LedgerTotals: Equatable, Sendable {
    var incomeCents: Int64 = 0
    var expenseCents: Int64 = 0
    var count = 0
    var netCents: Int64 { incomeCents - expenseCents }
}

struct LedgerDue: Identifiable, Sendable {
    let date: String
    let rule: RecurringRule
    var id: String { rule.id + ":" + date }
}

struct BalanceStep: Identifiable, Sendable {
    let date: String
    let balances: [String: Int64]
    var id: String { date }
}

enum LedgerFixtures {
    static let sample = LedgerSnapshot(
        accounts: [
            LedgerAccount(id: "wx", name: "微信钱包", kind: .ewallet, initialCents: 86000, iconKey: "wechat"),
            LedgerAccount(id: "bank", name: "工资卡", kind: .debit, initialCents: 320000, sortOrder: 1),
            LedgerAccount(id: "card", name: "信用卡", kind: .credit, initialCents: -45000, sortOrder: 2),
            LedgerAccount(id: "usd", name: "美元现金", kind: .cash, currency: .USD, initialCents: 5400, sortOrder: 3)
        ],
        entries: [
            LedgerEntry(id: "tea", type: .expense, amountCents: 1650, baseCents: 1650, accountId: "wx",
                        category: "饮品", merchant: "瑞幸咖啡", brandKey: "luckin", businessDate: "2026-12-28"),
            LedgerEntry(id: "pay", type: .income, amountCents: 720000, baseCents: 720000, accountId: "bank",
                        category: "工资", businessDate: "2026-12-25"),
            LedgerEntry(id: "move", type: .transfer, amountCents: 20000, baseCents: 20000, accountId: "bank",
                        targetAccountId: "wx", businessDate: "2026-12-24"),
            LedgerEntry(id: "repay", type: .repayment, amountCents: 15000, baseCents: 15000, accountId: "bank",
                        targetAccountId: "card", businessDate: "2026-12-23")
        ],
        rules: [
            RecurringRule(id: "rent", direction: .expense, title: "房租", amountCents: 180000,
                          accountId: "bank", cadence: .monthly, nextDueDate: "2026-12-31"),
            RecurringRule(id: "salary", direction: .income, title: "工资", amountCents: 720000,
                          accountId: "bank", cadence: .monthly, nextDueDate: "2027-01-25")
        ],
        rates: [FXRate(currency: .USD, rateToCnyMicros: 7200000, updatedAt: "2026-12-28T00:00:00Z", source: "mock")]
    )
}
