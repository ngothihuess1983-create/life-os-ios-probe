import Foundation

struct ReceiptV2Result: Equatable, Sendable {
    let amountCents: Int64?
    let merchant: String
    let brandKey: String?
    let category: String
    let paymentChannel: String?
    let accountHintKey: String?
    let businessDate: String
    let confidence: Float
    let needsReview: Bool
    let reviewReason: String?
    let isRefundOrIncome: Bool
}

struct ScreenTimeAppUsage: Codable, Equatable, Sendable, Identifiable {
    let name: String
    let minutes: Int
    var id: String { name }
}

struct ScreenTimeV2Result: Equatable, Sendable {
    let totalMinutes: Int?
    let topApps: [ScreenTimeAppUsage]
    let dateKey: String
    let confidence: Float
    let needsReview: Bool
}

private struct ReceiptBrandRule: Sendable {
    let brandKey: String?
    let displayName: String
    let category: String
    let keywords: [String]
}

private struct ReceiptChannelRule: Sendable {
    let label: String
    let accountHintKey: String?
    let keywords: [String]
}

private struct ReceiptMoneyCandidate: Sendable {
    let cents: Int64
    let confidence: Float
    let priority: Int // 3 = explicit paid, 2 = hero signed total, 1 = generic currency amount
    let lineIndex: Int
}

private struct ReceiptScreenCandidate: Sendable {
    let minutes: Int
    let confidence: Float
    let explicitTotal: Bool
    let lineIndex: Int
}

enum ReceiptParser {
    // Kept 100% Foundation-only (compiled inside standalone macOS journal-checks without UIKit/SwiftUI).
    // brandKey and category values align with the app's merchant and category catalog.
    private static let merchantBrandRules: [ReceiptBrandRule] = [
        ReceiptBrandRule(brandKey: "jddelivery", displayName: "京东外卖", category: "外卖", keywords: ["京东外卖", "京东秒送", "秒送", "达达"]),
        ReceiptBrandRule(brandKey: "luckin", displayName: "瑞幸咖啡", category: "饮品", keywords: ["瑞幸", "luckin"]),
        ReceiptBrandRule(brandKey: "chagee", displayName: "霸王茶姬", category: "饮品", keywords: ["霸王茶姬", "茶姬", "chagee"]),
        ReceiptBrandRule(brandKey: "starbucks", displayName: "星巴克", category: "饮品", keywords: ["星巴克", "starbucks"]),
        ReceiptBrandRule(brandKey: "meituan", displayName: "美团", category: "外卖", keywords: ["美团", "美团外卖", "meituan"]),
        ReceiptBrandRule(brandKey: "eleme", displayName: "饿了么", category: "外卖", keywords: ["饿了么", "淘宝闪购", "eleme"]),
        ReceiptBrandRule(brandKey: "jd", displayName: "京东", category: "日用", keywords: ["京东", "jd.com"]),
        ReceiptBrandRule(brandKey: "taobao", displayName: "淘宝", category: "日用", keywords: ["淘宝", "天猫", "taobao", "tmall"]),
        ReceiptBrandRule(brandKey: "lawson", displayName: "罗森", category: "日用", keywords: ["罗森", "lawson"]),
        ReceiptBrandRule(brandKey: "seven", displayName: "7-Eleven", category: "日用", keywords: ["7-11", "7-eleven", "711", "seven"]),
        ReceiptBrandRule(brandKey: "mcd", displayName: "麦当劳", category: "餐饮", keywords: ["麦当劳", "金拱门", "mcdonald"]),
        ReceiptBrandRule(brandKey: "didi", displayName: "滴滴出行", category: "交通", keywords: ["滴滴", "滴滴出行", "didi"]),
        ReceiptBrandRule(brandKey: "steam", displayName: "Steam", category: "娱乐", keywords: ["steam"]),
        ReceiptBrandRule(brandKey: "apple", displayName: "Apple", category: "数码", keywords: ["apple.com", "app store", "icloud", "apple services", "apple store"])
    ]

    private static let categoryKeywordRules: [(category: String, keywords: [String])] = [
        ("饮品", ["喜茶", "奈雪", "蜜雪冰城", "茶百道", "古茗", "沪上阿姨", "一点点", "库迪", "manner", "coffee", "咖啡", "奶茶", "茶饮", "果汁", "饮品"]),
        ("外卖", ["外卖", "配送费", "跑腿", "闪送", "蜂鸟", "美团跑腿"]),
        ("餐饮", ["肯德基", "kfc", "汉堡王", "必胜客", "塔斯汀", "华莱士", "海底捞", "沙县", "兰州拉面", "拉面", "烧烤", "火锅", "麻辣烫", "餐厅", "饭店", "小吃", "面馆", "食堂", "餐饮", "饺子", "米线", "早餐", "快餐", "便当", "烘焙", "面包", "蛋糕"]),
        ("交通", ["打车", "高德打车", "曹操出行", "t3出行", "地铁", "公交", "铁路", "12306", "火车票", "机票", "加油", "中石化", "中石油", "停车", "高速", "etc", "哈啰", "青桔", "美团单车", "共享单车", "出行"]),
        ("日用", ["盒马", "山姆", "永辉", "沃尔玛", "大润发", "物美", "全家", "familymart", "美宜佳", "便利店", "屈臣氏", "拼多多", "超市", "百货", "菜市场", "生鲜", "药房", "药店", "日用"]),
        ("娱乐", ["腾讯游戏", "英雄联盟", "网易游戏", "米哈游", "哔哩哔哩", "bilibili", "b站", "爱奇艺", "腾讯视频", "优酷", "网易云音乐", "qq音乐", "电影", "影城", "网吧", "网咖", "ktv", "剧本杀", "游戏"]),
        ("房租水电", ["房租", "租金", "物业", "电费", "水费", "燃气", "暖气", "宽带", "话费", "中国移动", "中国联通", "中国电信", "国家电网"]),
        ("数码", ["华为", "小米", "数码", "电子", "电脑", "手机", "耳机", "键盘", "鼠标", "云存储", "chatgpt", "openai", "claude", "github"]),
        ("烟酒", ["烟草", "香烟", "名烟", "烟酒", "酒业", "啤酒", "白酒", "红酒", "茅台"]),
        ("人情", ["红包", "礼金", "份子", "礼物", "鲜花"])
    ]

    private static let paymentChannelRules: [ReceiptChannelRule] = [
        ReceiptChannelRule(label: "微信支付", accountHintKey: "wechat", keywords: ["微信支付", "微信零钱", "零钱通", "零钱", "财付通"]),
        ReceiptChannelRule(label: "支付宝", accountHintKey: "alipay", keywords: ["支付宝", "蚂蚁花呗", "花呗", "余额宝", "支付宝余额"]),
        ReceiptChannelRule(label: "Apple Pay", accountHintKey: "applepay", keywords: ["apple pay", "applepay", "apple 钱包"]),
        ReceiptChannelRule(label: "招商银行", accountHintKey: "cmb", keywords: ["招商银行", "招行"]),
        ReceiptChannelRule(label: "工商银行", accountHintKey: "icbc", keywords: ["工商银行", "工行"]),
        ReceiptChannelRule(label: "建设银行", accountHintKey: "ccb", keywords: ["建设银行", "建行"]),
        ReceiptChannelRule(label: "中国银行", accountHintKey: "boc", keywords: ["中国银行", "中行"]),
        ReceiptChannelRule(label: "农业银行", accountHintKey: "abc", keywords: ["农业银行", "农行"]),
        ReceiptChannelRule(label: "交通银行", accountHintKey: "bocom", keywords: ["交通银行", "交行"]),
        ReceiptChannelRule(label: "浦发银行", accountHintKey: "spdb", keywords: ["浦发银行", "浦发"]),
        ReceiptChannelRule(label: "中信银行", accountHintKey: "citic", keywords: ["中信银行", "中信"]),
        ReceiptChannelRule(label: "兴业银行", accountHintKey: "cib", keywords: ["兴业银行", "兴业"]),
        ReceiptChannelRule(label: "平安银行", accountHintKey: "pingan", keywords: ["平安银行", "平安信用卡"]),
        ReceiptChannelRule(label: "邮储银行", accountHintKey: "psbc", keywords: ["邮储银行", "邮政储蓄"]),
        ReceiptChannelRule(label: "银行卡", accountHintKey: nil, keywords: ["储蓄卡", "借记卡", "信用卡", "银行卡", "银联"])
    ]

    private static let discountExclusions: [String] = [
        "原价", "门市价", "划线价", "优惠", "已省", "立减", "满减", "抵扣",
        "红包", "代金券", "折扣", "积分抵", "立省", "共减", "减免", "卡券", "免配送", "已优惠"
    ]

    private static let explicitPaidLabels: [String] = [
        "实付金额", "实际支付", "实付款", "实付", "支付金额", "付款金额",
        "消费金额", "本次支付", "合计", "总计", "应付金额", "总价"
    ]

    private static let merchantHeaderLabels: [String] = [
        "商户全称", "收款方", "收款商户", "商户名称", "商品说明", "门店名称", "商家名称", "商品", "商户", "门店"
    ]

    private static let merchantNoiseTokens: Set<String> = [
        "支付成功", "付款成功", "交易成功", "支付完成", "完成", "全部账单", "账单详情",
        "订单详情", "订单信息", "收款方", "商户全称", "当前状态", "支付时间", "支付方式",
        "交易单号", "商户单号", "订单编号", "对此订单有疑惑", "申请退款", "查看账单",
        "微信支付", "支付宝", "零钱", "花呗", "余额宝", "返回", "关闭", "分享", "客服",
        "已支付", "实付款", "实付", "合计", "总计", "优惠", "元", "人民币"
    ]

    private static let screenNoiseTokens: Set<String> = [
        "屏幕使用时间", "所有活动", "查看所有活动", "最常使用", "显示类别", "显示app",
        "显示网站", "今天", "本周", "每天", "日均", "拿起次数", "通知", "类别",
        "社交", "娱乐", "效率与财务", "信息与阅读", "工具", "游戏", "创意", "其他",
        "限额", "停用时间", "内容和隐私", "平均", "较上周", "总计", "合计"
    ]

    // Shared helper used by Capture, ProbeIntent, BillCSVImporter, and AILedgerEngine.
    static func inferMerchantAndCategory(_ text: String) -> (merchant: String, brandKey: String?, category: String) {
        let normalized = normalizeText(text)
        let lower = normalized.lowercased()
        if let brand = merchantBrandRules.first(where: { rule in
            rule.keywords.contains { lower.contains($0.lowercased()) }
                || lower.contains(rule.displayName.lowercased())
        }) {
            return (brand.displayName, brand.brandKey, brand.category)
        }
        for rule in categoryKeywordRules {
            if rule.keywords.contains(where: { lower.contains($0.lowercased()) }) {
                return (normalized, nil, rule.category)
            }
        }
        return (normalized, nil, "其他")
    }

    static func inferPaymentChannel(_ text: String) -> (channel: String, accountHintKey: String?)? {
        let lower = normalizeText(text).lowercased()
        for rule in paymentChannelRules {
            if rule.keywords.contains(where: { lower.contains($0.lowercased()) }) {
                return (rule.label, rule.accountHintKey)
            }
        }
        return nil
    }

    private static func normalizeText(_ raw: String) -> String {
        let half = raw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? raw
        return half.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func containsAny(_ text: String, _ keywords: [String]) -> Bool {
        let lower = text.lowercased()
        return keywords.contains { lower.contains($0.lowercased()) }
    }

    private static func detectRefundOrIncome(_ lines: [String]) -> Bool {
        for raw in lines {
            let line = raw
            // Strip safe receipt labels that mention "收款方" (payee) or UI button "申请退款".
            let sanitized = line
                .replacingOccurrences(of: "收款方", with: "")
                .replacingOccurrences(of: "收款商户", with: "")
                .replacingOccurrences(of: "收款人", with: "")
                .replacingOccurrences(of: "申请退款", with: "")
                .replacingOccurrences(of: "退款说明", with: "")
                .replacingOccurrences(of: "退款政策", with: "")
                .replacingOccurrences(of: "联系收款", with: "")
            if sanitized.range(
                of: "退款成功|已退款|全额退款|部分退款|退款金额|退款到账|退还|收到付款|收款成功|已收钱|已收款|收到转账|转入成功|退款|收款|收入",
                options: .regularExpression
            ) != nil {
                return true
            }
        }
        return false
    }

    private static func parseMatchedCents(unitsText: String, fracText: String) -> Int64? {
        let cleanUnits = unitsText.replacingOccurrences(of: ",", with: "")
        guard let units = Int64(cleanUnits), units >= 0, units <= 99_999_999 else { return nil }
        let paddedFrac = String((fracText + "00").prefix(2))
        guard let frac = Int64(paddedFrac) else { return nil }
        let total = units * 100 + frac
        return total > 0 ? total : nil
    }

    private static func extractMoneyCandidates(
        from normalizedLines: [(text: String, confidence: Float)]
    ) -> [ReceiptMoneyCandidate] {
        let currencyPattern = "(?:¥|￥|RMB|CNY|人民币|实付金额|实际支付|实付款|实付|支付金额|付款金额|消费金额|本次支付|合计|总计|应付金额)\\s*[:：]?\\s*[-−]?\\s*(?:¥|￥)?\\s*([0-9]+(?:,[0-9]{3})*)(?:[.]([0-9]{1,2}))?(?![0-9.,])"
        let heroPattern = "^[-−]\\s*([0-9]{1,7}(?:,[0-9]{3})*)[.]([0-9]{2})$"
        guard let currencyRegex = try? NSRegularExpression(pattern: currencyPattern, options: .caseInsensitive),
              let heroRegex = try? NSRegularExpression(pattern: heroPattern, options: []) else {
            return []
        }

        let hasPaymentContext = normalizedLines.contains { item in
            item.text.range(
                of: "支付成功|付款成功|交易成功|账单详情|支付方式|当前状态|微信支付|支付宝|商户全称|收款方",
                options: .regularExpression
            ) != nil
        }

        var results: [ReceiptMoneyCandidate] = []
        for (idx, item) in normalizedLines.enumerated() {
            let line = item.text
            let nsRange = NSRange(line.startIndex..., in: line)
            let lineHasExplicitPaid = containsAny(line, explicitPaidLabels)
            let lineHasDiscount = containsAny(line, discountExclusions)
            let prevLineText = idx > 0 ? normalizedLines[idx - 1].text : ""
            let prevLineIsPaidLabel = containsAny(prevLineText, explicitPaidLabels)
                && !containsAny(prevLineText, discountExclusions)
            let prevLineIsDiscountLabel = containsAny(prevLineText, discountExclusions)
                && !containsAny(prevLineText, explicitPaidLabels)

            let matches = currencyRegex.matches(in: line, range: nsRange)
            if !matches.isEmpty {
                var prevMatchEnd = line.startIndex
                for match in matches {
                    guard let fullRange = Range(match.range(at: 0), in: line),
                          let unitsRange = Range(match.range(at: 1), in: line) else { continue }
                    let fracText: String
                    if let fRange = Range(match.range(at: 2), in: line) {
                        fracText = String(line[fRange])
                    } else {
                        fracText = ""
                    }
                    let sliceStart = prevMatchEnd <= fullRange.lowerBound ? prevMatchEnd : line.startIndex
                    prevMatchEnd = fullRange.upperBound
                    guard let cents = parseMatchedCents(unitsText: String(line[unitsRange]), fracText: fracText) else {
                        continue
                    }

                    let matchedSnippet = String(line[fullRange])
                    let maxLookback = line.index(
                        fullRange.lowerBound,
                        offsetBy: -min(12, line.distance(from: sliceStart, to: fullRange.lowerBound))
                    )
                    let prefixStart = max(sliceStart, maxLookback)
                    let localContext = String(line[prefixStart..<fullRange.lowerBound]) + matchedSnippet
                    let isExplicitHere = containsAny(localContext, explicitPaidLabels) || prevLineIsPaidLabel
                    let isDiscountHere = containsAny(localContext, discountExclusions)
                        || (lineHasDiscount && !lineHasExplicitPaid)
                        || (prevLineIsDiscountLabel && !isExplicitHere)

                    if isDiscountHere && !isExplicitHere {
                        continue
                    }
                    let priority = isExplicitHere ? 3 : (lineHasExplicitPaid && !lineHasDiscount ? 3 : 1)
                    results.append(ReceiptMoneyCandidate(
                        cents: cents,
                        confidence: item.confidence,
                        priority: priority,
                        lineIndex: idx
                    ))
                }
                continue
            }

            if hasPaymentContext && !lineHasDiscount && !prevLineIsDiscountLabel {
                if let heroMatch = heroRegex.firstMatch(in: line, range: nsRange),
                   let unitsRange = Range(heroMatch.range(at: 1), in: line),
                   let fracRange = Range(heroMatch.range(at: 2), in: line),
                   let cents = parseMatchedCents(unitsText: String(line[unitsRange]), fracText: String(line[fracRange])) {
                    results.append(ReceiptMoneyCandidate(
                        cents: cents,
                        confidence: item.confidence,
                        priority: prevLineIsPaidLabel ? 3 : 2,
                        lineIndex: idx
                    ))
                }
            }
        }
        return results
    }

    private static func cleanMerchantName(_ raw: String) -> String {
        var text = normalizeText(raw)
        while let first = text.first, first == ":" || first == "：" || first == "-" || first == "·" || first == " " {
            text.removeFirst()
        }
        if text.count > 32 {
            text = String(text.prefix(32))
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isPlausibleMerchantLine(_ line: String) -> Bool {
        let cleaned = cleanMerchantName(line)
        guard cleaned.count >= 2, cleaned.count <= 32 else { return false }
        if merchantNoiseTokens.contains(cleaned) { return false }
        if cleaned.range(of: "^[-−+¥￥0-9.,:\\s/%]+$", options: .regularExpression) != nil { return false }
        if cleaned.range(of: "^[0-9]{4}[-/年][0-9]{1,2}", options: .regularExpression) != nil { return false }
        if cleaned.range(of: "^[0-9]{1,2}:[0-9]{2}", options: .regularExpression) != nil { return false }
        if cleaned.range(of: "^[0-9]{10,}$", options: .regularExpression) != nil { return false }
        if containsAny(cleaned, discountExclusions) { return false }
        return true
    }

    private static func extractMerchant(
        from normalizedLines: [(text: String, confidence: Float)]
    ) -> (merchant: String, brandKey: String?, category: String) {
        let texts = normalizedLines.map(\.text)

        // 1. Check known brands across all lines first so brand badges always match.
        for line in texts {
            let inferred = inferMerchantAndCategory(line)
            if inferred.brandKey != nil {
                return inferred
            }
        }

        // 2. Look for labeled merchant lines (e.g. "收款方: XXX" or "商户全称" + next line).
        for (idx, line) in texts.enumerated() {
            for label in merchantHeaderLabels {
                if line.hasPrefix(label) {
                    let remainder = cleanMerchantName(String(line.dropFirst(label.count)))
                    if isPlausibleMerchantLine(remainder) {
                        let inferred = inferMerchantAndCategory(remainder)
                        return (remainder, inferred.brandKey, inferred.category)
                    }
                    if idx + 1 < texts.count {
                        let next = cleanMerchantName(texts[idx + 1])
                        if isPlausibleMerchantLine(next) {
                            let inferred = inferMerchantAndCategory(next)
                            return (next, inferred.brandKey, inferred.category)
                        }
                    }
                }
            }
        }

        // 3. Look immediately after payment success headers ("支付成功" / "付款成功").
        for (idx, line) in texts.enumerated() {
            if line.range(of: "支付成功|付款成功|交易成功|账单详情", options: .regularExpression) != nil {
                let upper = min(texts.count, idx + 4)
                for nextIdx in (idx + 1)..<upper {
                    let candidate = cleanMerchantName(texts[nextIdx])
                    if isPlausibleMerchantLine(candidate) {
                        let inferred = inferMerchantAndCategory(candidate)
                        return (candidate, inferred.brandKey, inferred.category)
                    }
                }
            }
        }

        // 4. Category keyword fallback from any line.
        for line in texts {
            let inferred = inferMerchantAndCategory(line)
            if inferred.category != "其他" {
                let candidate = isPlausibleMerchantLine(line) ? cleanMerchantName(line) : ""
                return (candidate, nil, inferred.category)
            }
        }

        return ("", nil, "其他")
    }

    private static func extractPaymentChannel(
        from normalizedLines: [(text: String, confidence: Float)]
    ) -> (channel: String?, accountHintKey: String?) {
        // Prefer lines near "支付方式" / "付款方式" first.
        for (idx, item) in normalizedLines.enumerated() {
            if item.text.range(of: "支付方式|付款方式|收/付款方式|扣款方式", options: .regularExpression) != nil {
                if let matched = inferPaymentChannel(item.text) {
                    return (matched.channel, matched.accountHintKey)
                }
                if idx + 1 < normalizedLines.count,
                   let matchedNext = inferPaymentChannel(normalizedLines[idx + 1].text) {
                    return (matchedNext.channel, matchedNext.accountHintKey)
                }
            }
        }
        // Fallback scan across all lines.
        for item in normalizedLines {
            if let matched = inferPaymentChannel(item.text) {
                return (matched.channel, matched.accountHintKey)
            }
        }
        return (nil, nil)
    }

    static func parseReceiptV2(
        _ lines: [(text: String, confidence: Float)],
        dateKey: String
    ) -> ReceiptV2Result {
        let normalized = lines.compactMap { item -> (text: String, confidence: Float)? in
            let text = normalizeText(item.text)
            guard !text.isEmpty else { return nil }
            let clampedConf = min(1.0, max(0.0, item.confidence))
            return (text, clampedConf)
        }

        let refundOrIncome = detectRefundOrIncome(normalized.map(\.text))
        let merchantInfo = extractMerchant(from: normalized)
        let channelInfo = extractPaymentChannel(from: normalized)
        let candidates = extractMoneyCandidates(from: normalized)

        guard let topPriority = candidates.map(\.priority).max() else {
            return ReceiptV2Result(
                amountCents: nil,
                merchant: merchantInfo.merchant,
                brandKey: merchantInfo.brandKey,
                category: merchantInfo.category,
                paymentChannel: channelInfo.channel,
                accountHintKey: channelInfo.accountHintKey,
                businessDate: dateKey,
                confidence: 0,
                needsReview: true,
                reviewReason: "未识别到明确消费金额",
                isRefundOrIncome: refundOrIncome
            )
        }

        let topTier = candidates.filter { $0.priority == topPriority }
        let uniqueAmounts = Set(topTier.map(\.cents))
        guard let best = topTier.max(by: { $0.confidence < $1.confidence }) else {
            return ReceiptV2Result(
                amountCents: nil,
                merchant: merchantInfo.merchant,
                brandKey: merchantInfo.brandKey,
                category: merchantInfo.category,
                paymentChannel: channelInfo.channel,
                accountHintKey: channelInfo.accountHintKey,
                businessDate: dateKey,
                confidence: 0,
                needsReview: true,
                reviewReason: "未识别到明确消费金额",
                isRefundOrIncome: refundOrIncome
            )
        }
        let ambiguous = uniqueAmounts.count > 1

        // Realistic calibration: clean explicit/hero single-total receipts with Vision conf >= 0.65
        // reach >= 0.72 so they auto-commit instead of blocking at an overly strict 0.90 gate.
        var calibrated = best.confidence
        if !ambiguous && topPriority >= 2 && best.confidence >= 0.65 {
            calibrated = min(1.0, best.confidence * 0.90 + 0.14)
        } else if !ambiguous && uniqueAmounts.count == 1 && topTier.count >= 2 && best.confidence >= 0.65 {
            calibrated = min(1.0, best.confidence + 0.06)
        }

        var reviewReason: String?
        if refundOrIncome {
            reviewReason = "检测到退款或收款字样，请人工核对"
        } else if ambiguous {
            reviewReason = "识别到多个不同金额，请人工核对"
        } else if calibrated < 0.72 {
            reviewReason = "识别置信度偏低，请人工核对"
        }

        return ReceiptV2Result(
            amountCents: best.cents,
            merchant: merchantInfo.merchant,
            brandKey: merchantInfo.brandKey,
            category: merchantInfo.category,
            paymentChannel: channelInfo.channel,
            accountHintKey: channelInfo.accountHintKey,
            businessDate: dateKey,
            confidence: calibrated,
            needsReview: reviewReason != nil,
            reviewReason: reviewReason,
            isRefundOrIncome: refundOrIncome
        )
    }

    private static func extractDurationMinutes(from line: String) -> (minutes: Int, matchRange: Range<String.Index>)? {
        let pattern = "(?<![0-9])(?:([0-9]{1,2})\\s*(?:小时|小時|时|h)\\s*(?:([0-9]{1,2})\\s*(?:分钟|分鐘|分|min|m))?|([0-9]{1,4})\\s*(?:分钟|分鐘|分|min|m))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let nsRange = NSRange(line.startIndex..., in: line)
        guard let match = regex.firstMatch(in: line, range: nsRange),
              let fullRange = Range(match.range(at: 0), in: line) else { return nil }
        func part(_ index: Int) -> String {
            guard let range = Range(match.range(at: index), in: line) else { return "" }
            return String(line[range])
        }
        let minsPart = Int(part(2)) ?? 0
        guard minsPart < 60 else { return nil }
        let total: Int
        if let pureMinutes = Int(part(3)) {
            total = pureMinutes
        } else {
            total = (Int(part(1)) ?? 0) * 60 + minsPart
        }
        guard total > 0, total <= 1440 else { return nil }
        return (total, fullRange)
    }

    private static func isPlausibleAppName(_ raw: String) -> Bool {
        let name = cleanMerchantName(raw)
        guard name.count >= 1, name.count <= 28 else { return false }
        if screenNoiseTokens.contains(name.lowercased()) || screenNoiseTokens.contains(name) { return false }
        if name.range(of: "^[0-9.,:%\\s+-]+$", options: .regularExpression) != nil { return false }
        if name.range(of: "^[0-9]{1,2}[:时][0-9]{0,2}$", options: .regularExpression) != nil { return false }
        if name.range(of: "小时|分钟|较上周|日均|周平均|平均|昨天|昨日|上周", options: .regularExpression) != nil { return false }
        return true
    }

    static func parseScreenTimeV2(
        _ lines: [(text: String, confidence: Float)],
        dateKey: String
    ) -> ScreenTimeV2Result {
        let normalized = lines.compactMap { item -> (text: String, confidence: Float)? in
            let text = normalizeText(item.text)
            guard !text.isEmpty else { return nil }
            return (text, min(1.0, max(0.0, item.confidence)))
        }

        let uncertainSummary = normalized.contains { item in
            item.text.range(of: "日均|周平均|上周|昨日|昨天|每日平均", options: .regularExpression) != nil
        }

        let mostUsedIndex = normalized.firstIndex { item in
            item.text.range(of: "最常使用|MOST USED", options: [.regularExpression, .caseInsensitive]) != nil
        }

        var totalCandidates: [ReceiptScreenCandidate] = []
        var appMinutesMap: [String: Int] = [:]

        for (idx, item) in normalized.enumerated() {
            let line = item.text
            guard let parsed = extractDurationMinutes(from: line) else { continue }
            let inMostUsedSection = mostUsedIndex.map { idx > $0 } ?? false

            // Extract app name on same line (e.g. "哔哩哔哩 1小时45分钟") or preceding line.
            if inMostUsedSection {
                let prefix = String(line[..<parsed.matchRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if isPlausibleAppName(prefix) {
                    let appName = cleanMerchantName(prefix)
                    appMinutesMap[appName] = max(appMinutesMap[appName] ?? 0, parsed.minutes)
                } else if idx > 0 {
                    let prev = normalized[idx - 1].text
                    if extractDurationMinutes(from: prev) == nil && isPlausibleAppName(prev) {
                        let appName = cleanMerchantName(prev)
                        appMinutesMap[appName] = max(appMinutesMap[appName] ?? 0, parsed.minutes)
                    }
                }
                continue
            }

            let explicitHeader = line.range(of: "屏幕使用时间|总计|合计|总时长", options: .regularExpression) != nil
                || (idx > 0 && normalized[idx - 1].text.range(of: "屏幕使用时间|今天|总计|合计", options: .regularExpression) != nil)
            // Ignore chart y-axis gridline labels like standalone "60分钟" or "30分钟" when other total exists.
            let isLikelyAxisTick = !explicitHeader && (line == "60分钟" || line == "30分钟" || line == "60m" || line == "30m")
            if !isLikelyAxisTick {
                totalCandidates.append(ReceiptScreenCandidate(
                    minutes: parsed.minutes,
                    confidence: item.confidence,
                    explicitTotal: explicitHeader,
                    lineIndex: idx
                ))
            }
        }

        let topApps = appMinutesMap
            .map { ScreenTimeAppUsage(name: $0.key, minutes: $0.value) }
            .sorted { lhs, rhs in
                if lhs.minutes != rhs.minutes { return lhs.minutes > rhs.minutes }
                return lhs.name < rhs.name
            }
            .prefix(8)
            .map { $0 }

        let explicitPool = totalCandidates.filter(\.explicitTotal)
        let pool = explicitPool.isEmpty ? totalCandidates : explicitPool
        let uniqueTotals = Set(pool.map(\.minutes))
        let best = pool.max { lhs, rhs in
            if lhs.explicitTotal != rhs.explicitTotal { return !lhs.explicitTotal && rhs.explicitTotal }
            if lhs.confidence != rhs.confidence { return lhs.confidence < rhs.confidence }
            return lhs.minutes < rhs.minutes
        }

        let totalMinutes = best?.minutes
        let conf = best?.confidence ?? 0
        let needsReview = uncertainSummary || totalMinutes == nil || uniqueTotals.count > 1 || conf < 0.70

        return ScreenTimeV2Result(
            totalMinutes: totalMinutes,
            topApps: topApps,
            dateKey: dateKey,
            confidence: conf,
            needsReview: needsReview
        )
    }

    // 100% backward-compatible entry point preserved for JournalChecks.swift and legacy callers.
    static func classify(
        _ lines: [(text: String, confidence: Float)],
        fact: Fact,
        id: String,
        now: Date,
        key: String
    ) -> CaptureDraft {
        if fact == .expense {
            let v2 = parseReceiptV2(lines, dateKey: key)
            let intValue = v2.amountCents.flatMap { Int(exactly: $0) }
            return CaptureDraft(
                id: id,
                kind: fact.rawValue,
                value: intValue,
                time: now,
                day: key,
                needsReview: v2.needsReview || intValue == nil || intValue == 0
            )
        }
        if fact == .screen {
            let screen = parseScreenTimeV2(lines, dateKey: key)
            return CaptureDraft(
                id: id,
                kind: fact.rawValue,
                value: screen.totalMinutes,
                time: now,
                day: key,
                needsReview: screen.needsReview || screen.totalMinutes == nil || screen.totalMinutes == 0
            )
        }
        return CaptureDraft(id: id, kind: fact.rawValue, value: nil, time: now, day: key, needsReview: true)
    }
}
