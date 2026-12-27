import SwiftUI
import UIKit
import ImageIO

enum PaperPalette {
    static let canvasLight = Color(red: 0.953, green: 0.929, blue: 0.902) // #F3EDE6
    static let creamLight = Color(red: 0.984, green: 0.965, blue: 0.945)  // #FBF6F1
    static let periwinkle = Color(red: 0.839, green: 0.886, blue: 0.957)  // #D6E2F4
    static let sage = Color(red: 0.843, green: 0.906, blue: 0.808)        // #D7E7CE
    static let apricot = Color(red: 0.957, green: 0.882, blue: 0.824)     // #F4E1D2
    static let vermilion = Color(red: 0.863, green: 0.404, blue: 0.247)   // #DC673F
    static let vermilionDark = Color(red: 0.933, green: 0.506, blue: 0.349) // #EE8159
    static let espresso = Color(red: 0.149, green: 0.125, blue: 0.114)    // #26201D
    static let mutedInk = Color(red: 0.435, green: 0.396, blue: 0.369)
    static let sageInk = Color(red: 0.216, green: 0.471, blue: 0.302)
    static let sageInkDark = Color(red: 0.490, green: 0.812, blue: 0.592) // >=5.5:1 on #252321
    static let blueInk = Color(red: 0.220, green: 0.388, blue: 0.620)
    static let blueInkDark = Color(red: 0.541, green: 0.725, blue: 0.969) // >=5.5:1 on #252321

    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? vermilionDark : vermilion
    }

    static func sageInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? sageInkDark : sageInk
    }

    static func blueInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? blueInkDark : blueInk
    }

    static func cardSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.145, green: 0.137, blue: 0.129) : creamLight
    }

    static func drawerSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.118, green: 0.112, blue: 0.106) : Color(red: 0.973, green: 0.953, blue: 0.929)
    }

    static func keypadSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.175, green: 0.165, blue: 0.155) : Color(red: 0.996, green: 0.986, blue: 0.973)
    }

    static func rgb(hex: String) -> (Double, Double, Double) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return (0.149, 0.125, 0.114) }
        return (
            Double((value >> 16) & 0xFF) / 255.0,
            Double((value >> 8) & 0xFF) / 255.0,
            Double(value & 0xFF) / 255.0
        )
    }

    static func color(hex: String) -> Color {
        let (r, g, b) = rgb(hex: hex)
        return Color(red: r, green: g, blue: b)
    }

    /// Adaptive high-contrast ink derived from a brand hex (lightens dark hues in Dark Mode for >=4.5:1 WCAG AA).
    static func adaptiveTint(hex: String, scheme: ColorScheme) -> Color {
        let (r, g, b) = rgb(hex: hex)
        if scheme != .dark { return Color(red: r, green: g, blue: b) }
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        if lum >= 0.55 { return Color(red: r, green: g, blue: b) }
        let lift = 0.52
        return Color(
            red: min(1.0, r + (1.0 - r) * lift),
            green: min(1.0, g + (1.0 - g) * lift),
            blue: min(1.0, b + (1.0 - b) * lift)
        )
    }

    /// Relative luminance check so pale/white wallet cards automatically use crisp dark ink.
    static func isLight(hex: String) -> Bool {
        let (r, g, b) = rgb(hex: hex)
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.68
    }
}

/// Reusable privacy curtain overlay for every sheet & root container when `privateMode` is enabled.
private struct PrivacyCurtainModifier: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var hidden = false

    func body(content: Content) -> some View {
        content.overlay {
            if hidden && phase != .active {
                ZStack {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                    Image(systemName: "lock").font(.largeTitle)
                }
            }
        }
    }
}

extension View {
    func privacyCurtain() -> some View {
        modifier(PrivacyCurtainModifier())
    }
}

enum LedgerFormat {
    static let maxSafeInt: Int64 = 9_007_199_254_740_991

    static func safeAdd(_ a: Int64, _ b: Int64) -> Int64? {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? nil : sum
    }

    static func safeSigned(_ magnitude: Int64, negative: Bool) -> Int64? {
        guard magnitude >= 0 else { return nil }
        if !negative { return magnitude }
        let (neg, overflow) = Int64(0).subtractingReportingOverflow(magnitude)
        return overflow ? nil : neg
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

    static func name(_ code: CurrencyCode) -> String {
        switch code {
        case .CNY: "人民币 CNY"
        case .USD: "美元 USD"
        case .JPY: "日元 JPY"
        case .HKD: "港币 HKD"
        case .EUR: "欧元 EUR"
        case .GBP: "英镑 GBP"
        case .TWD: "新台币 TWD"
        case .CAD: "加元 CAD"
        case .KRW: "韩元 KRW"
        case .MYR: "林吉特 MYR"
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

    /// Plain decimal representation (e.g. "-500.00") safe for all Int64 values including Int64.min.
    static func plainDecimal(_ cents: Int64) -> String {
        let neg = cents < 0 ? "-" : ""
        let mag = cents.magnitude
        return "\(neg)\(mag / 100).\(String(format: "%02llu", mag % 100))"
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

    /// Parses up to 2 decimal places into exact minor units (cents), strictly validating thousand grouping
    /// (never blindly stripping commas like "12,34" which would amplify 100x).
    static func parseCents(_ raw: String, allowNegative: Bool = false) -> Int64? {
        let half = raw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? raw
        let trimmed = half.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 32 else { return nil }
        var body = trimmed
        var negative = false
        if body.hasPrefix("-") {
            guard allowNegative else { return nil }
            negative = true
            body.removeFirst()
        } else if body.hasPrefix("+") {
            body.removeFirst()
        }
        guard body.range(of: #"^(?:[0-9]{1,12}|[0-9]{1,3}(?:,[0-9]{3}){1,3})(?:\.[0-9]{1,2})?\z"#, options: .regularExpression) != nil else {
            return nil
        }
        let cleaned = body.replacingOccurrences(of: ",", with: "")
        let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
        guard let whole = Int64(parts[0]) else { return nil }
        let fracText = parts.count == 2 ? String(parts[1]) : ""
        let padded = (fracText + "00").prefix(2)
        guard let frac = Int64(padded) else { return nil }
        let (scaled, overflow1) = whole.multipliedReportingOverflow(by: 100)
        guard !overflow1 else { return nil }
        let (total, overflow2) = scaled.addingReportingOverflow(frac)
        guard !overflow2, total <= maxSafeInt else { return nil }
        if negative && total == 0 { return 0 }
        return negative ? -total : total
    }

    /// Evaluates simple exact-cent +/- expressions (e.g. "18.5+6-2.25") without floating-point drift.
    static func evaluateCentsExpression(_ raw: String) -> Int64? {
        let clean = raw.replacingOccurrences(of: " ", with: "")
        guard let lastChar = clean.last, lastChar != "+", lastChar != "-" else { return nil }
        var acc: Int64 = 0
        var sign: Int64 = 1
        var token = ""
        let chars = Array(clean)
        for (idx, ch) in chars.enumerated() {
            if (ch == "+" || ch == "-") && idx > 0 {
                if token.isEmpty { return nil }
                guard let part = parseCents(token), let signed = safeSigned(part, negative: sign < 0),
                      let next = safeAdd(acc, signed) else { return nil }
                acc = next
                token = ""
                sign = ch == "-" ? -1 : 1
            } else {
                token.append(ch)
            }
        }
        if !token.isEmpty {
            guard let part = parseCents(token), let signed = safeSigned(part, negative: sign < 0),
                  let next = safeAdd(acc, signed) else { return nil }
            acc = next
        }
        guard acc > 0, acc <= maxSafeInt else { return nil }
        return acc
    }

    static func formatMicros(_ micros: Int64) -> String {
        let whole = micros / 1_000_000
        let frac = micros % 1_000_000
        return "\(whole).\(String(format: "%06lld", frac))"
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: ".0", options: .regularExpression)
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

    static func daysBetween(_ startKey: String, _ endKey: String) -> Int? {
        guard let a = Day.date(startKey), let b = Day.date(endKey) else { return nil }
        return Day.calendar().dateComponents([.day], from: a, to: b).day
    }

    static func monthPrefix(of date: Date) -> String {
        String(Day.key(date).prefix(7))
    }

    static func monthEndKey(for date: Date) -> String {
        let cal = Day.calendar()
        guard let interval = cal.dateInterval(of: .month, for: date),
              let last = cal.date(byAdding: .day, value: -1, to: interval.end) else {
            return Day.key(date)
        }
        return Day.key(last)
    }

    static func shortDateLabel(_ key: String) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 3 else { return key }
        return "\(parts[1])/\(parts[2])"
    }
}

struct BrandPreset: Identifiable, Hashable, Sendable {
    let key: String
    let name: String
    let monogram: String
    let symbol: String
    let colorHex: String
    let defaultKind: AccountKind
    let keywords: [String]
    var id: String { key }
}

enum BrandCatalog {
    static let bankPresets: [BrandPreset] = [
        BrandPreset(key: "wechat", name: "微信钱包", monogram: "微", symbol: "message.fill", colorHex: "#2B7A4B", defaultKind: .ewallet, keywords: ["微信", "零钱", "wechat", "wx"]),
        BrandPreset(key: "alipay", name: "支付宝", monogram: "支", symbol: "qrcode", colorHex: "#1E66C8", defaultKind: .ewallet, keywords: ["支付宝", "花呗", "余额宝", "alipay", "zfb"]),
        BrandPreset(key: "qq", name: "QQ 钱包", monogram: "Q", symbol: "bubble.left.fill", colorHex: "#2682C7", defaultKind: .ewallet, keywords: ["qq", "企鹅"]),
        BrandPreset(key: "cmb", name: "招商银行", monogram: "招", symbol: "creditcard.fill", colorHex: "#B5382A", defaultKind: .debit, keywords: ["招行", "招商", "cmb"]),
        BrandPreset(key: "icbc", name: "工商银行", monogram: "工", symbol: "building.columns.fill", colorHex: "#A62828", defaultKind: .debit, keywords: ["工行", "工商", "icbc"]),
        BrandPreset(key: "ccb", name: "建设银行", monogram: "建", symbol: "building.columns.fill", colorHex: "#1F4B8E", defaultKind: .debit, keywords: ["建行", "建设", "ccb"]),
        BrandPreset(key: "boc", name: "中国银行", monogram: "中", symbol: "building.columns.fill", colorHex: "#8F2026", defaultKind: .debit, keywords: ["中行", "中国银行", "boc"]),
        BrandPreset(key: "abc", name: "农业银行", monogram: "农", symbol: "building.columns.fill", colorHex: "#1F6D5A", defaultKind: .debit, keywords: ["农行", "农业", "abc"]),
        BrandPreset(key: "bocom", name: "交通银行", monogram: "交", symbol: "creditcard.fill", colorHex: "#223D73", defaultKind: .credit, keywords: ["交行", "交通", "bocom"]),
        BrandPreset(key: "spdb", name: "浦发银行", monogram: "浦", symbol: "creditcard.fill", colorHex: "#274E82", defaultKind: .credit, keywords: ["浦发", "spdb"]),
        BrandPreset(key: "citic", name: "中信银行", monogram: "信", symbol: "creditcard.fill", colorHex: "#9F2B2B", defaultKind: .credit, keywords: ["中信", "citic"]),
        BrandPreset(key: "cib", name: "兴业银行", monogram: "兴", symbol: "creditcard.fill", colorHex: "#26538D", defaultKind: .debit, keywords: ["兴业", "cib"]),
        BrandPreset(key: "pingan", name: "平安银行", monogram: "平", symbol: "flame.fill", colorHex: "#C95528", defaultKind: .credit, keywords: ["平安", "pingan"]),
        BrandPreset(key: "psbc", name: "邮储银行", monogram: "邮", symbol: "envelope.fill", colorHex: "#2A6A46", defaultKind: .debit, keywords: ["邮政", "邮储", "psbc"]),
        BrandPreset(key: "applepay", name: "Apple Pay", monogram: "A", symbol: "apple.logo", colorHex: "#2A2623", defaultKind: .credit, keywords: ["apple", "钱包", "交通卡"]),
        BrandPreset(key: "cash", name: "现金钱包", monogram: "现", symbol: "banknote.fill", colorHex: "#7A5B3E", defaultKind: .cash, keywords: ["现金", "零花", "cash"]),
        BrandPreset(key: "white", name: "白卡账户", monogram: "白", symbol: "creditcard", colorHex: "#EAE4DC", defaultKind: .debit, keywords: ["白卡", "极简", "white"]),
        BrandPreset(key: "invest", name: "证券账户", monogram: "投", symbol: "chart.line.uptrend.xyaxis", colorHex: "#4B4453", defaultKind: .investment, keywords: ["证券", "基金", "股票", "理财", "invest"])
    ]

    static let merchantPresets: [BrandPreset] = [
        BrandPreset(key: "jddelivery", name: "京东外卖", monogram: "京", symbol: "bicycle", colorHex: "#C1272D", defaultKind: .ewallet, keywords: ["京东外卖", "京东秒送", "秒送", "达达"]),
        BrandPreset(key: "luckin", name: "瑞幸咖啡", monogram: "瑞", symbol: "cup.and.saucer.fill", colorHex: "#22397A", defaultKind: .ewallet, keywords: ["瑞幸", "luckin"]),
        BrandPreset(key: "chagee", name: "霸王茶姬", monogram: "茶", symbol: "leaf.fill", colorHex: "#A6342A", defaultKind: .ewallet, keywords: ["霸王茶姬", "茶姬", "chagee"]),
        BrandPreset(key: "starbucks", name: "星巴克", monogram: "星", symbol: "cup.and.saucer.fill", colorHex: "#1E5B3E", defaultKind: .ewallet, keywords: ["星巴克", "starbucks"]),
        BrandPreset(key: "meituan", name: "美团", monogram: "美", symbol: "bag.fill", colorHex: "#C78D1A", defaultKind: .ewallet, keywords: ["美团", "meituan"]),
        BrandPreset(key: "eleme", name: "饿了么", monogram: "饿", symbol: "takeoutbag.and.cup.and.straw.fill", colorHex: "#1F74C9", defaultKind: .ewallet, keywords: ["饿了么", "淘宝闪购", "eleme"]),
        BrandPreset(key: "jd", name: "京东", monogram: "京", symbol: "shippingbox.fill", colorHex: "#B82925", defaultKind: .ewallet, keywords: ["京东", "jd.com", "jd"]),
        BrandPreset(key: "taobao", name: "淘宝", monogram: "淘", symbol: "cart.fill", colorHex: "#D45724", defaultKind: .ewallet, keywords: ["淘宝", "天猫", "taobao", "tmall"]),
        BrandPreset(key: "lawson", name: "罗森", monogram: "罗", symbol: "storefront.fill", colorHex: "#2464A6", defaultKind: .ewallet, keywords: ["罗森", "lawson"]),
        BrandPreset(key: "seven", name: "7-Eleven", monogram: "7", symbol: "storefront.fill", colorHex: "#C54524", defaultKind: .ewallet, keywords: ["7-eleven", "7-11", "711", "赛文"]),
        BrandPreset(key: "mcd", name: "麦当劳", monogram: "麦", symbol: "fork.knife", colorHex: "#B83424", defaultKind: .ewallet, keywords: ["麦当劳", "金拱门", "mcdonald", "mcd"]),
        BrandPreset(key: "didi", name: "滴滴出行", monogram: "滴", symbol: "car.fill", colorHex: "#CE6423", defaultKind: .ewallet, keywords: ["滴滴", "didi"]),
        BrandPreset(key: "steam", name: "Steam", monogram: "S", symbol: "gamecontroller.fill", colorHex: "#2A3E59", defaultKind: .ewallet, keywords: ["steam", "valve"]),
        BrandPreset(key: "apple", name: "Apple", monogram: "A", symbol: "apple.logo", colorHex: "#363330", defaultKind: .ewallet, keywords: ["apple", "icloud", "app store"])
    ]

    static let expenseCategories: [(name: String, icon: String)] = [
        ("餐饮", "fork.knife"), ("外卖", "takeoutbag.and.cup.and.straw"), ("饮品", "cup.and.saucer"),
        ("日用", "basket"), ("交通", "tram.fill"), ("娱乐", "gamecontroller"),
        ("房租水电", "house"), ("数码", "laptopcomputer"), ("烟酒", "flame"),
        ("人情", "gift"), ("其他", "ellipsis.circle")
    ]

    static let incomeCategories: [(name: String, icon: String)] = [
        ("工资", "briefcase"), ("提成", "sparkles"), ("副业", "hammer"),
        ("报销", "doc.text"), ("理财", "chart.line.uptrend.xyaxis"), ("红包", "envelope"),
        ("其他", "ellipsis.circle")
    ]

    static let cardSwatches: [String] = [
        "#2B7A4B", "#1E66C8", "#B5382A", "#383532", "#7A5B3E",
        "#4A5D7A", "#6B4E71", "#2A6A46", "#C95528", "#EAE4DC"
    ]

    static func categoryIcon(for name: String) -> String {
        expenseCategories.first { $0.name == name }?.icon
            ?? incomeCategories.first { $0.name == name }?.icon
            ?? "tag.fill"
    }

    static func searchBanks(_ query: String) -> [BrandPreset] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return bankPresets }
        return bankPresets.filter { preset in
            preset.name.lowercased().contains(q)
                || preset.key.lowercased().contains(q)
                || preset.keywords.contains { $0.lowercased().contains(q) }
        }
    }

    /// Strict forward-only merchant matching: requires input text to contain full brand name or keyword
    /// (with word-boundary checks for short ASCII tokens so 1-char OCR noise like "7"/"A"/"茶" never false-matches).
    static func matchMerchant(_ text: String) -> BrandPreset? {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard q.count >= 2 else { return nil }
        return merchantPresets.first { preset in
            if q.contains(preset.name.lowercased()) { return true }
            return preset.keywords.contains { kw in
                let token = kw.lowercased()
                let isShortASCII = token.count <= 3 && token.allSatisfy(\.isASCII)
                if isShortASCII {
                    let pattern = "(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: token) + "(?![a-z0-9])"
                    return q.range(of: pattern, options: .regularExpression) != nil
                }
                return q.contains(token)
            }
        }
    }

    static func find(key: String?) -> BrandPreset? {
        guard let key, !key.isEmpty else { return nil }
        return bankPresets.first { $0.key == key } ?? merchantPresets.first { $0.key == key }
    }
}

/// Local-only photo storage for account card avatars (downscaled <=256px, NSCache-backed, never uploaded or backed up to iCloud).
enum AccountPhotoStore {
    private final class CacheHolder: @unchecked Sendable {
        let cache = NSCache<NSString, UIImage>()
        init() { cache.countLimit = 48 }
    }
    private static let holder = CacheHolder()

    static func directory() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        var dir = appSupport.appendingPathComponent("LifeOS/AccountPhotos", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    private static func downscaleUIImage(_ image: UIImage, maxPixels: CGFloat = 256) -> UIImage {
        let size = image.size
        let maxSide = max(size.width, size.height)
        guard maxSide > maxPixels, maxSide > 0 else { return image }
        let ratio = maxPixels / maxSide
        let target = CGSize(width: max(1, (size.width * ratio).rounded()), height: max(1, (size.height * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    static func saveDownscaled(_ data: Data, accountId: String) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let dir = try directory()
            let filename = "\(accountId)-\(UUID().uuidString.prefix(8)).jpg"
            var url = dir.appendingPathComponent(filename, isDirectory: false)
            let output: Data
            let cached: UIImage
            if let src = CGImageSourceCreateWithData(data as CFData, nil),
               let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256
               ] as CFDictionary) {
                let uiThumb = UIImage(cgImage: thumb)
                guard let jpeg = uiThumb.jpegData(compressionQuality: 0.82) else { throw JournalError.invalid }
                output = jpeg
                cached = uiThumb
            } else if let rawImg = UIImage(data: data) {
                let shrunk = downscaleUIImage(rawImg, maxPixels: 256)
                guard let jpeg = shrunk.jpegData(compressionQuality: 0.78) else { throw JournalError.invalid }
                output = jpeg
                cached = shrunk
            } else {
                throw JournalError.invalid
            }
            try output.write(to: url, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            holder.cache.setObject(cached, forKey: filename as NSString)
            return filename
        }.value
    }

    static func cachedImage(named filename: String?) -> UIImage? {
        guard let filename, !filename.isEmpty else { return nil }
        return holder.cache.object(forKey: filename as NSString)
    }

    static func loadImageAsync(named filename: String?) async -> UIImage? {
        guard let filename, !filename.isEmpty else { return nil }
        if let hit = holder.cache.object(forKey: filename as NSString) { return hit }
        return await Task.detached(priority: .utility) {
            guard let dir = try? directory() else { return nil }
            let url = dir.appendingPathComponent(filename, isDirectory: false)
            guard let data = try? Data(contentsOf: url) else { return nil }
            let img: UIImage?
            if let src = CGImageSourceCreateWithData(data as CFData, nil),
               let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256
               ] as CFDictionary) {
                img = UIImage(cgImage: thumb)
            } else if let raw = UIImage(data: data) {
                img = downscaleUIImage(raw, maxPixels: 256)
            } else {
                img = nil
            }
            if let img { holder.cache.setObject(img, forKey: filename as NSString) }
            return img
        }.value
    }

    static func remove(named filename: String?) {
        guard let filename, !filename.isEmpty else { return }
        holder.cache.removeObject(forKey: filename as NSString)
        guard let dir = try? directory() else { return }
        let url = dir.appendingPathComponent(filename, isDirectory: false)
        try? FileManager.default.removeItem(at: url)
    }
}

/// Horizontal receipt stub shape with semicircular notches aligned with the footer tear perforation.
struct StubCardShape: Shape {
    var cornerRadius: CGFloat = 16
    var notchRadius: CGFloat = 6.5

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let r = min(cornerRadius, min(w, h) * 0.25)
        let midY = max(r + notchRadius, h - 30)
        let nr = min(notchRadius, h * 0.14)
        var p = Path()
        p.move(to: CGPoint(x: r, y: 0))
        p.addLine(to: CGPoint(x: w - r, y: 0))
        p.addQuadCurve(to: CGPoint(x: w, y: r), control: CGPoint(x: w, y: 0))
        p.addLine(to: CGPoint(x: w, y: midY - nr))
        p.addArc(center: CGPoint(x: w, y: midY), radius: nr,
                 startAngle: .degrees(-90), endAngle: .degrees(-270), clockwise: true)
        p.addLine(to: CGPoint(x: w, y: h - r))
        p.addQuadCurve(to: CGPoint(x: w - r, y: h), control: CGPoint(x: w, y: h))
        p.addLine(to: CGPoint(x: r, y: h))
        p.addQuadCurve(to: CGPoint(x: 0, y: h - r), control: CGPoint(x: 0, y: h))
        p.addLine(to: CGPoint(x: 0, y: midY + nr))
        p.addArc(center: CGPoint(x: 0, y: midY), radius: nr,
                 startAngle: .degrees(90), endAngle: .degrees(-90), clockwise: true)
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
        p.closeSubpath()
        return p
    }
}

/// Tactile notched receipt stub for a single `LedgerEntry`, including dark-mode contrast and cross-currency display.
struct ReceiptStubCard: View {
    let entry: LedgerEntry
    let accountName: String
    let targetAccountName: String?
    var targetCurrency: CurrencyCode? = nil
    @Environment(\.colorScheme) private var scheme

    private var brand: BrandPreset? {
        BrandCatalog.find(key: entry.brandKey) ?? BrandCatalog.matchMerchant(entry.merchant)
    }

    private var sealColor: Color {
        switch entry.type {
        case .expense: PaperPalette.accent(scheme)
        case .income: PaperPalette.sageInk(scheme)
        case .transfer, .repayment: PaperPalette.blueInk(scheme)
        }
    }

    private var headline: String {
        if !entry.merchant.isEmpty { return entry.merchant }
        if !entry.category.isEmpty { return entry.category }
        return LedgerFormat.entryTypeLabel(entry.type)
    }

    private var subtitle: String {
        switch entry.type {
        case .transfer, .repayment:
            return "\(accountName) → \(targetAccountName ?? "目标账户")"
        case .expense, .income:
            let parts = [entry.category.isEmpty ? nil : entry.category, accountName]
                .compactMap { $0 }
            return parts.joined(separator: " · ")
        }
    }

    private var signedAmount: String {
        if entry.type == .transfer || entry.type == .repayment {
            return LedgerFormat.money(entry.amountCents, currency: entry.currency, signed: false)
        }
        let val = entry.type == .income ? entry.amountCents : (LedgerFormat.safeSigned(entry.amountCents, negative: true) ?? -entry.amountCents)
        return LedgerFormat.money(val, currency: entry.currency, signed: true)
    }

    var body: some View {
        ZStack {
            StubCardShape()
                .fill(PaperPalette.cardSurface(scheme))
                .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.07), radius: 7, y: 3)
                .overlay(StubCardShape().stroke(.white.opacity(scheme == .dark ? 0.08 : 0.7), lineWidth: 1))

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ZStack {
                        if let brand {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(PaperPalette.color(hex: brand.colorHex))
                                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(.black.opacity(0.08), lineWidth: 0.7))
                                .frame(width: 40, height: 40)
                            Text(brand.monogram)
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                                .foregroundStyle(PaperPalette.isLight(hex: brand.colorHex) ? PaperPalette.espresso : .white)
                        } else {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(sealColor.opacity(0.16))
                                .frame(width: 40, height: 40)
                            Image(systemName: entry.type == .transfer ? "arrow.left.arrow.right" : (entry.type == .repayment ? "creditcard.and.123" : BrandCatalog.categoryIcon(for: entry.category)))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(sealColor)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(headline)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if entry.recurringRuleId != nil {
                                Image(systemName: "repeat")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            if entry.source == "vision" {
                                Text("OCR")
                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(PaperPalette.blueInk(scheme).opacity(0.16), in: Capsule())
                                    .foregroundStyle(PaperPalette.blueInk(scheme))
                            }
                        }
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 3) {
                        Text(signedAmount)
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(entry.type == .income ? PaperPalette.sageInk(scheme) : (entry.type == .expense ? Color.primary : PaperPalette.blueInk(scheme)))
                        if let targetCents = entry.targetCents, let tCur = targetCurrency, tCur != entry.currency {
                            Text("→ \(LedgerFormat.money(targetCents, currency: tCur))")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .lineLimit(1)
                                .foregroundStyle(PaperPalette.blueInk(scheme))
                        } else if entry.currency != .CNY {
                            Text("≈ \(LedgerFormat.money(entry.baseCents, currency: .CNY))")
                                .font(.caption2.monospacedDigit())
                                .lineLimit(1)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .layoutPriority(1)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 10)

                GeometryReader { geo in
                    Path { line in
                        line.move(to: CGPoint(x: 14, y: 0.5))
                        line.addLine(to: CGPoint(x: geo.size.width - 14, y: 0.5))
                    }
                    .stroke(.secondary.opacity(0.24), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                }
                .frame(height: 1)

                HStack {
                    Text(entry.note.isEmpty ? (entry.type == .transfer || entry.type == .repayment ? "账户内部流转 · 不计入收支" : LedgerFormat.shortDateLabel(entry.businessDate)) : entry.note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text(LedgerFormat.entryTypeLabel(entry.type))
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(sealColor.opacity(0.82), lineWidth: 1))
                        .foregroundStyle(sealColor)
                        .rotationEffect(.degrees(-6))
                }
                .padding(.horizontal, 16)
                .frame(height: 29)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Step-wise future balance chart rendered via SwiftUI Canvas from `LedgerEngine.projection`.
struct BalanceProjectionChart: View {
    let steps: [BalanceStep]
    let accountId: String
    let currency: CurrencyCode
    @Environment(\.colorScheme) private var scheme

    private var series: [Int64] {
        steps.map { $0.balances[accountId] ?? 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let first = series.first, let last = series.last {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("今日期末").font(.caption2).foregroundStyle(.secondary)
                        Text(LedgerFormat.money(first, currency: currency))
                            .font(.subheadline.weight(.bold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("第 \(steps.count) 天期末").font(.caption2).foregroundStyle(.secondary)
                        Text(LedgerFormat.money(last, currency: currency))
                            .font(.subheadline.weight(.bold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .foregroundStyle(last < 0 ? PaperPalette.accent(scheme) : PaperPalette.sageInk(scheme))
                    }
                }
            }

            Canvas { ctx, size in
                guard series.count >= 2 else { return }
                let lo = Double(series.min() ?? 0)
                let hi = Double(series.max() ?? 0)
                let span = max(100.0, hi - lo)
                let padY: CGFloat = 10
                let usableH = max(1, size.height - padY * 2)
                let stepX = size.width / CGFloat(series.count - 1)

                func pt(_ idx: Int) -> CGPoint {
                    let yNorm = CGFloat((Double(series[idx]) - lo) / span)
                    return CGPoint(x: CGFloat(idx) * stepX, y: size.height - padY - yNorm * usableH)
                }

                if lo < 0 && hi > 0 {
                    let zeroY = size.height - padY - CGFloat((0 - lo) / span) * usableH
                    var zeroLine = Path()
                    zeroLine.move(to: CGPoint(x: 0, y: zeroY))
                    zeroLine.addLine(to: CGPoint(x: size.width, y: zeroY))
                    ctx.stroke(zeroLine, with: .color(PaperPalette.vermilion.opacity(0.45)),
                               style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }

                var strokePath = Path()
                var fillPath = Path()
                let p0 = pt(0)
                strokePath.move(to: p0)
                fillPath.move(to: CGPoint(x: p0.x, y: size.height))
                fillPath.addLine(to: p0)
                for idx in 1..<series.count {
                    let prev = pt(idx - 1)
                    let cur = pt(idx)
                    let corner = CGPoint(x: cur.x, y: prev.y)
                    strokePath.addLine(to: corner)
                    strokePath.addLine(to: cur)
                    fillPath.addLine(to: corner)
                    fillPath.addLine(to: cur)
                }
                if let last = series.indices.last {
                    fillPath.addLine(to: CGPoint(x: pt(last).x, y: size.height))
                }
                fillPath.closeSubpath()

                ctx.fill(fillPath, with: .linearGradient(
                    Gradient(colors: [PaperPalette.vermilion.opacity(0.18), PaperPalette.vermilion.opacity(0.02)]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)
                ))
                ctx.stroke(strokePath, with: .color(PaperPalette.vermilion), lineWidth: 2)
            }
            .frame(height: 112)
            .accessibilityHidden(true)

            HStack {
                Text(steps.first.map { LedgerFormat.shortDateLabel($0.date) } ?? "")
                Spacer()
                Text(steps.last.map { LedgerFormat.shortDateLabel($0.date) } ?? "")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}
