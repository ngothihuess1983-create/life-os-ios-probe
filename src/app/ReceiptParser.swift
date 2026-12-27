import Foundation

enum ReceiptParser {
    private struct Candidate {
        let value: Int
        let confidence: Float
        let explicitTotal: Bool
    }

    private static func extract(_ text: String, confidence: Float, fact: Fact) -> [Candidate] {
        let line = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        let isMoney = fact == .expense
        let pattern = isMoney
            ? #"(?:¥|￥|人民币|实付|支付金额|合计|总计|付款金额|CNY)\s*[:：]?\s*[-−]?\s*([0-9]+(?:,[0-9]{3})*)(?:[.]([0-9]{1,2}))?(?![0-9.,])"#
            : #"(?<![0-9])(?:([0-9]{1,2})\s*(?:小时|小時|时|h)\s*(?:([0-9]{1,2})\s*(?:分钟|分鐘|分|min|m))?|([0-9]{1,4})\s*(?:分钟|分鐘|分|min|m))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        let total = line.range(of: isMoney ? "实付|合计|总计|付款金额|支付金额" : "屏幕使用时间|总计|合计|总时长",
                               options: .regularExpression) != nil
        return regex.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap { match in
            func part(_ index: Int) -> String {
                guard let range = Range(match.range(at: index), in: line) else { return "" }
                return String(line[range])
            }
            let value: Int
            if isMoney {
                guard let units = Int(part(1).replacingOccurrences(of: ",", with: "")), units <= 99_999_999,
                      let cents = Int((part(2) + "00").prefix(2)) else { return nil }
                value = units * 100 + cents
            } else {
                let minutes = Int(part(2)) ?? 0
                guard minutes < 60 else { return nil }
                value = Int(part(3)) ?? ((Int(part(1)) ?? 0) * 60 + minutes)
                guard value <= 1440 else { return nil }
            }
            return Candidate(value: value, confidence: confidence, explicitTotal: total)
        }
    }

    static func classify(_ lines: [(text: String, confidence: Float)], fact: Fact,
                         id: String, now: Date, key: String) -> CaptureDraft {
        let matches = lines.flatMap { extract($0.text, confidence: $0.confidence, fact: fact) }
        let totals = matches.filter(\.explicitTotal)
        let pool = totals.isEmpty ? matches : totals
        let best = pool.max { $0.confidence < $1.confidence }
        let uncertain = lines.contains { $0.text.range(of: "退款|收款|收入|日均|周平均|上周|昨日|昨天", options: .regularExpression) != nil }
        let review = uncertain || pool.count != 1 || (best?.confidence ?? 0) < 0.90 || best?.value == 0
        return CaptureDraft(id: id, kind: fact.rawValue, value: best?.value, time: now,
                            day: key, needsReview: review)
    }
}
