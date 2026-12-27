import Foundation

// Positive, exact minor units. Validate grouping before removing separators.
enum LedgerText {
    static func parseCents(_ text: String) -> Int64? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.utf8.count <= 32,
              raw.range(of: #"^(?:[0-9]{1,14}|[0-9]{1,3}(?:,[0-9]{3}){1,4})(?:\.[0-9]{1,2})?\z"#,
                        options: .regularExpression) != nil else { return nil }
        let parts = raw.replacingOccurrences(of: ",", with: "").split(separator: ".")
        guard let units = Int64(parts[0]) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard let minor = Int64((fraction + "00").prefix(2)) else { return nil }
        // Even 15 digits times 100 fit. The wire format has a smaller limit.
        let cents = units * 100 + minor
        return (1...9_007_199_254_740_991).contains(cents) ? cents : nil
    }

    static func symbol(_ code: CurrencyCode) -> String {
        switch code {
        case .CNY: "¥"
        case .USD: "$"
        case .JPY: "JP¥"
        case .HKD: "HK$"
        case .EUR: "€"
        case .GBP: "£"
        case .TWD: "NT$"
        case .CAD: "CA$"
        case .KRW: "₩"
        case .MYR: "RM"
        }
    }
    /// Exact integer-cent formatting with grouping commas; never traps on Int64.min and never uses floats.
    static func money(_ cents: Int64?, currency: CurrencyCode = .CNY, signed: Bool = false) -> String {
        guard let cents else { return "—" }
        let neg = cents < 0
        let mag: UInt64 = cents.magnitude
        let whole = mag / 100
        let frac = mag % 100
        let grouped = groupDigits(whole)
        let prefix: String
        if neg {
            prefix = "-"
        } else if signed && cents > 0 {
            prefix = "+"
        } else {
            prefix = ""
        }
        return "\(prefix)\(symbol(currency))\(grouped).\(String(format: "%02llu", frac))"
    }

    private static func groupDigits(_ value: UInt64) -> String {
        let raw = String(value)
        guard raw.count > 3 else { return raw }
        var out = ""
        let chars = Array(raw)
        for idx in chars.indices {
            if idx > 0 && (chars.count - idx) % 3 == 0 { out.append(",") }
            out.append(chars[idx])
        }
        return out
    }
    static func accountKindLabel(_ kind: AccountKind) -> String {
        switch kind {
        case .ewallet: "电子钱包"
        case .debit: "储蓄卡"
        case .credit: "信用卡"
        case .cash: "现金"
        case .investment: "投资账户"
        }
    }

    static func entryTypeLabel(_ type: LedgerType) -> String {
        switch type {
        case .expense: "支出"
        case .income: "收入"
        case .transfer: "转账"
        case .repayment: "还款"
        }
    }

    static func cadenceLabel(_ cadence: BillCadence) -> String {
        switch cadence {
        case .everyNDays(let n): n == 1 ? "每天" : "每 \(n) 天"
        case .weekly: "每周"
        case .monthly: "每月"
        case .yearly: "每年"
        }
    }
}
