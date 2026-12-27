import Foundation
import CoreFoundation
import CryptoKit

enum BillCSVSource: String, Codable, CaseIterable, Sendable {
    case wechat
    case alipay

    var displayName: String {
        switch self {
        case .wechat: return "微信支付账单"
        case .alipay: return "支付宝账单"
        }
    }

    var shortTag: String {
        switch self {
        case .wechat: return "wx"
        case .alipay: return "zfb"
        }
    }
}

enum BillCSVImportError: LocalizedError, Sendable {
    case malformedCSV
    case unreadableEncoding
    case unrecognizedFormat
    case missingRequiredColumns([String])
    case noActiveCNYAccount

    var errorDescription: String? {
        switch self {
        case .malformedCSV: return "CSV 文件过大、列数异常或引号未闭合。"
        case .unreadableEncoding:
            return "无法解码 CSV 文件，请确认导出自微信支付或支付宝官方账单（UTF-8 / GB18030）。"
        case .unrecognizedFormat:
            return "未识别到微信支付或支付宝账单表头，请确认选择了完整的账单明细 CSV。"
        case .missingRequiredColumns(let cols):
            let joined = cols.joined(separator: "、")
            return "账单表头缺少必要列：\(joined)"
        case .noActiveCNYAccount:
            return "暂无可用的人民币账本账户，请先在钱包中创建至少一个 CNY 账户。"
        }
    }
}

struct BillCSVRowDraft: Identifiable, Equatable, Sendable {
    let id: String
    let rowNumber: Int
    let source: BillCSVSource
    let transactionId: String
    let occurredAtRaw: String
    let businessDate: String
    let type: LedgerType
    let amountCents: Int64
    let accountId: String
    let targetAccountId: String?
    let paymentMethodRaw: String
    let category: String
    let merchant: String
    let brandKey: String?
    let note: String
    let statusRaw: String
    let isDuplicate: Bool
}

struct BillCSVSkippedRow: Identifiable, Equatable, Sendable {
    let id: String
    let rowNumber: Int
    let summary: String
    let reason: String
}

struct CSVImportPreview: Equatable, Sendable {
    let source: BillCSVSource
    let totalDataRows: Int
    let readyRows: [BillCSVRowDraft]
    let duplicateRows: [BillCSVRowDraft]
    let skippedRows: [BillCSVSkippedRow]
    let totalExpenseCents: Int64
    let totalIncomeCents: Int64
    let dateRangeStart: String?
    let dateRangeEnd: String?
    let warnings: [String]
}

struct CSVImportCommitReport: Equatable, Sendable {
    let source: BillCSVSource
    let importedCount: Int
    let duplicateSkippedCount: Int
    let failedCount: Int
    let importedExpenseCents: Int64
    let importedIncomeCents: Int64
    let warnings: [String]
}

private struct BillCSVColumnMap: Sendable {
    let timeIdx: Int
    let typeOrCategoryIdx: Int?
    let counterpartyIdx: Int?
    let productIdx: Int?
    let directionIdx: Int
    let amountIdx: Int
    let paymentMethodIdx: Int?
    let statusIdx: Int?
    let txIdIdx: Int?
    let noteIdx: Int?
}

enum BillCSVImporter {
    // Decodes UTF-8 (with or without BOM), GB18030, GBK, or UTF-16 exported from WeChat Pay / Alipay.
    static func decodeCSVData(_ data: Data) throws -> String {
        guard data.count <= 32 * 1024 * 1024 else { throw BillCSVImportError.malformedCSV }
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes = Data(bytes.dropFirst(3))
        }

        if let utf8 = String(data: bytes, encoding: .utf8), looksLikeBillText(utf8) {
            return normalizeLineEndings(utf8)
        }

        let gb18030Raw = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        let gb18030Enc = String.Encoding(rawValue: gb18030Raw)
        if let gb18030 = String(data: bytes, encoding: gb18030Enc), looksLikeBillText(gb18030) {
            return normalizeLineEndings(gb18030)
        }

        if let utf8Fallback = String(data: bytes, encoding: .utf8), !utf8Fallback.isEmpty {
            return normalizeLineEndings(utf8Fallback)
        }
        if let gbFallback = String(data: bytes, encoding: gb18030Enc), !gbFallback.isEmpty {
            return normalizeLineEndings(gbFallback)
        }
        if (bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff])),
           let utf16 = String(data: bytes, encoding: .utf16), !utf16.isEmpty {
            return normalizeLineEndings(utf16)
        }
        throw BillCSVImportError.unreadableEncoding
    }

    private static func looksLikeBillText(_ text: String) -> Bool {
        text.contains("交易时间")
            || text.contains("交易创建时间")
            || text.contains("微信支付账单")
            || text.contains("支付宝")
            || text.contains("收/支")
    }

    private static func normalizeLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    // RFC-4180 CSV row parser handling quoted commas, escaped quotes (""), and Alipay trailing tabs.
    static func parseCSVRecords(_ text: String) -> [[String]] {
        (try? checkedRecords(text)) ?? []
    }

    private static func checkedRecords(_ text: String) throws -> [[String]] {
        guard text.utf8.count <= 64 * 1024 * 1024 else { throw BillCSVImportError.malformedCSV }
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        var closedQuote = false
        var iterator = normalizeLineEndings(text).makeIterator()
        while let ch = iterator.next() {
            guard currentRow.count < 256, rows.count < 250_000 else { throw BillCSVImportError.malformedCSV }
            if inQuotes {
                if ch == "\"" {
                    inQuotes = false
                    closedQuote = true
                } else {
                    currentField.append(ch)
                }
            } else if ch == "," || ch == "\n" {
                currentRow.append(cleanCell(currentField))
                currentField = ""
                closedQuote = false
                if ch == "\n" {
                    rows.append(currentRow)
                    currentRow = []
                }
            } else if ch == "\"" && closedQuote {
                currentField.append(ch)
                inQuotes = true
                closedQuote = false
            } else if closedQuote {
                guard ch.isWhitespace else { throw BillCSVImportError.malformedCSV }
            } else if ch == "\"" && currentField.trimmingCharacters(in: .whitespaces).isEmpty {
                currentField = ""
                inQuotes = true
            } else {
                currentField.append(ch)
            }
        }
        guard !inQuotes else { throw BillCSVImportError.malformedCSV }
        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(cleanCell(currentField))
            rows.append(currentRow)
        }
        return rows
    }

    private static func cleanCell(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{FEFF}", with: "")
    }

    private static func normalizeHeaderName(_ raw: String) -> String {
        let half = raw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? raw
        return half.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func detectSourceAndHeader(
        in rows: [[String]]
    ) throws -> (source: BillCSVSource, headerRowIndex: Int, columns: BillCSVColumnMap) {
        var hintedSource: BillCSVSource?
        let scanLimit = min(rows.count, 40)

        for idx in 0..<scanLimit {
            let joined = rows[idx].joined(separator: ",")
            if joined.contains("微信支付账单") {
                hintedSource = .wechat
            } else if joined.contains("支付宝交易") || joined.contains("支付宝（中国）") || joined.contains("支付宝账单") {
                hintedSource = .alipay
            }

            let headers = rows[idx].map(normalizeHeaderName)
            let isWeChatHeader = headers.contains("交易时间")
                && headers.contains("交易单号")
                && headers.contains("收/支")
            let isAlipayModernHeader = headers.contains("交易时间")
                && (headers.contains("交易订单号") || headers.contains("交易分类"))
                && headers.contains("收/支")
            let isAlipayLegacyHeader = headers.contains("交易号")
                && (headers.contains("交易创建时间") || headers.contains("付款时间"))
                && headers.contains("收/支")

            if isWeChatHeader || isAlipayModernHeader || isAlipayLegacyHeader {
                let source: BillCSVSource
                if isWeChatHeader && !isAlipayModernHeader {
                    source = .wechat
                } else if isAlipayModernHeader || isAlipayLegacyHeader {
                    source = .alipay
                } else {
                    source = hintedSource ?? .wechat
                }

                let timeIdx = firstHeaderIndex(in: headers, matching: ["交易时间", "付款时间", "交易创建时间"])
                let directionIdx = firstHeaderIndex(in: headers, matching: ["收/支"])
                let amountIdx = firstHeaderIndex(in: headers, matching: ["金额(元)", "金额", "交易金额(元)", "交易金额"])

                var missing: [String] = []
                if timeIdx == nil { missing.append("交易时间") }
                if directionIdx == nil { missing.append("收/支") }
                if amountIdx == nil { missing.append("金额") }
                guard let resolvedTime = timeIdx,
                      let resolvedDirection = directionIdx,
                      let resolvedAmount = amountIdx else {
                    throw BillCSVImportError.missingRequiredColumns(missing)
                }

                let map = BillCSVColumnMap(
                    timeIdx: resolvedTime,
                    typeOrCategoryIdx: firstHeaderIndex(in: headers, matching: ["交易分类", "交易类型", "类型"]),
                    counterpartyIdx: firstHeaderIndex(in: headers, matching: ["交易对方", "对方名称"]),
                    productIdx: firstHeaderIndex(in: headers, matching: ["商品说明", "商品名称", "商品"]),
                    directionIdx: resolvedDirection,
                    amountIdx: resolvedAmount,
                    paymentMethodIdx: firstHeaderIndex(in: headers, matching: ["支付方式", "收/付款方式", "付款方式"]),
                    statusIdx: firstHeaderIndex(in: headers, matching: ["当前状态", "交易状态"]),
                    txIdIdx: firstHeaderIndex(in: headers, matching: ["交易单号", "交易订单号", "交易号"]),
                    noteIdx: firstHeaderIndex(in: headers, matching: ["备注"])
                )
                return (source, idx, map)
            }
        }
        throw BillCSVImportError.unrecognizedFormat
    }

    private static func firstHeaderIndex(in headers: [String], matching candidates: [String]) -> Int? {
        for name in candidates {
            if let idx = headers.firstIndex(of: name) {
                return idx
            }
        }
        return nil
    }

    private static func cell(_ row: [String], at index: Int?) -> String {
        guard let index, index >= 0, index < row.count else { return "" }
        return cleanCell(row[index])
    }

    private static func parseBusinessDate(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let dateToken = trimmed.split(whereSeparator: { $0 == " " || $0 == "T" }).first.map(String.init) ?? trimmed
        let normalized = dateToken.replacingOccurrences(of: "/", with: "-")
        guard normalized.range(of: #"^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}\z"#,
                               options: .regularExpression) != nil else { return nil }
        let parts = normalized.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let formatted = String(format: "%04ld-%02ld-%02ld", parts[0], parts[1], parts[2])
        guard Day.date(formatted) != nil else { return nil }
        return formatted
    }

    private static func parseAmountCents(_ raw: String) -> Int64? {
        let half = raw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? raw
        var value = half.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "-" || value.first == "+" { value.removeFirst() }
        for prefix in ["¥", "￥", "CNY", "RMB"] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
            break
        }
        if value.last == "元" { value.removeLast() }
        return LedgerText.parseCents(value)
    }

    private static func isExcludedStatus(_ status: String) -> Bool {
        guard !status.isEmpty else { return false }
        let blocked = [
            "退款", "退还", "待支付", "未支付", "待付款", "取消", "失败",
            "交易关闭", "已关闭", "已撤销", "支付失败", "已退回", "等待付款"
        ]
        return blocked.contains { status.contains($0) }
    }

    private static func deterministicId(
        source: BillCSVSource,
        transactionId: String,
        occurredAtRaw: String,
        direction: String,
        amountCents: Int64,
        counterparty: String,
        product: String
    ) -> String {
        let seed: String
        let cleanTx = transactionId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTx.isEmpty && cleanTx != "/" {
            seed = "\(source.rawValue)|tx|\(cleanTx)"
        } else {
            seed = "\(source.rawValue)|row|\(occurredAtRaw)|\(direction)|\(amountCents)|\(counterparty)|\(product)"
        }
        let digest = SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
        return "csv-\(source.shortTag)-\(String(digest.prefix(24)))"
    }

    private static func matchAccount(
        methodRaw: String,
        source: BillCSVSource,
        activeCNY: [LedgerAccount],
        defaultAccountId: String?
    ) -> LedgerAccount? {
        let trimmed = methodRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != "/" {
            let lower = trimmed.lowercased()
            if let exact = activeCNY.first(where: {
                let nameLower = $0.name.lowercased()
                return lower.contains(nameLower) || nameLower.contains(lower)
            }) {
                return exact
            }
            if let inferred = ReceiptParser.inferPaymentChannel(trimmed) {
                if let hint = inferred.accountHintKey?.lowercased(),
                   let byIcon = activeCNY.first(where: { $0.iconKey.lowercased() == hint }) {
                    return byIcon
                }
            }
            if trimmed.contains("信用卡"), let credit = activeCNY.first(where: { $0.kind == .credit }) {
                return credit
            }
            if trimmed.contains("储蓄卡") || trimmed.contains("借记卡"),
               let debit = activeCNY.first(where: { $0.kind == .debit }) {
                return debit
            }
        }

        if let defaultAccountId,
           let preferred = activeCNY.first(where: { $0.id == defaultAccountId }) {
            return preferred
        }

        let platformHint = source == .wechat ? "wechat" : "alipay"
        if let byPlatform = activeCNY.first(where: { $0.iconKey.lowercased() == platformHint }) {
            return byPlatform
        }
        return activeCNY.first
    }

    private static func resolveTransferTarget(
        primaryAccount: LedgerAccount,
        isRepayment: Bool,
        combinedHint: String,
        activeCNY: [LedgerAccount]
    ) -> LedgerAccount? {
        let candidates = activeCNY.filter { $0.id != primaryAccount.id }
        guard !candidates.isEmpty else { return nil }

        if isRepayment {
            let cards = candidates.filter { $0.kind == .credit }
            let named = cards.filter { combinedHint.contains($0.name) }
            return named.count == 1 ? named.first : (cards.count == 1 ? cards.first : nil)
        }
        let named = candidates.filter { combinedHint.contains($0.name) }
        if !named.isEmpty { return named.count == 1 ? named.first : nil }
        let matching = candidates.filter { account in
            if combinedHint.contains("提现") { return account.kind == .debit }
            guard let hint = ReceiptParser.inferPaymentChannel(combinedHint)?.accountHintKey else { return false }
            return account.iconKey.lowercased() == hint
        }
        return matching.count == 1 ? matching.first : nil
    }

    private static func mapCategory(
        type: LedgerType,
        billCategory: String,
        merchant: String,
        product: String
    ) -> (category: String, brandKey: String?) {
        if type == .transfer { return ("转账", nil) }
        if type == .repayment { return ("还款", nil) }

        let combined = "\(merchant) \(product)"
        let inferred = ReceiptParser.inferMerchantAndCategory(combined)
        if type == .income {
            let text = "\(billCategory) \(combined)"
            if text.contains("工资") || text.contains("薪资") { return ("工资", inferred.brandKey) }
            if text.contains("提成") || text.contains("奖金") { return ("提成", inferred.brandKey) }
            if text.contains("报销") { return ("报销", inferred.brandKey) }
            if text.contains("理财") || text.contains("收益") || text.contains("利息") || text.contains("分红") {
                return ("理财", inferred.brandKey)
            }
            if text.contains("红包") || text.contains("转账") { return ("红包", inferred.brandKey) }
            return ("其他", inferred.brandKey)
        }

        if inferred.brandKey != nil || inferred.category != "其他" {
            return (inferred.category, inferred.brandKey)
        }

        // Map Alipay / WeChat built-in bill category strings cleanly to BrandCatalog.expenseCategories.
        let cat = billCategory
        if cat.contains("餐饮") || cat.contains("美食") { return ("餐饮", nil) }
        if cat.contains("外卖") { return ("外卖", nil) }
        if cat.contains("交通") || cat.contains("出行") { return ("交通", nil) }
        if cat.contains("日用") || cat.contains("百货") || cat.contains("家居") || cat.contains("生活服务") {
            return ("日用", nil)
        }
        if cat.contains("文化") || cat.contains("休闲") || cat.contains("娱乐") || cat.contains("运动") {
            return ("娱乐", nil)
        }
        if cat.contains("住房") || cat.contains("物业") || cat.contains("充值缴费") || cat.contains("通讯") {
            return ("房租水电", nil)
        }
        if cat.contains("数码") || cat.contains("电器") { return ("数码", nil) }
        if cat.contains("红包") || cat.contains("亲友") || cat.contains("人情") { return ("人情", nil) }
        return ("其他", nil)
    }

    static func preview(
        data: Data,
        snapshot: LedgerSnapshot,
        defaultAccountId: String? = nil
    ) throws -> CSVImportPreview {
        let text = try decodeCSVData(data)
        return try preview(text: text, snapshot: snapshot, defaultAccountId: defaultAccountId)
    }

    static func preview(
        text: String,
        snapshot: LedgerSnapshot,
        defaultAccountId: String? = nil
    ) throws -> CSVImportPreview {
        let activeCNY = snapshot.accounts.filter { !$0.archived && $0.currency == .CNY }
        guard !activeCNY.isEmpty else {
            throw BillCSVImportError.noActiveCNYAccount
        }

        let records = try checkedRecords(text)
        let detected = try detectSourceAndHeader(in: records)
        let cols = detected.columns

        let existingEntryIds = Set(snapshot.entries.map(\.id))
        var seenInFileIds = Set<String>()
        var readyRows: [BillCSVRowDraft] = []
        var duplicateRows: [BillCSVRowDraft] = []
        var skippedRows: [BillCSVSkippedRow] = []
        var warnings: [String] = []
        var totalDataRows = 0
        var totalExpenseCents: Int64 = 0
        var totalIncomeCents: Int64 = 0
        var minDate: String?
        var maxDate: String?

        let startIdx = detected.headerRowIndex + 1
        if startIdx < records.count {
            for idx in startIdx..<records.count {
                let row = records[idx]
                let rowNumber = idx + 1
                let nonEmpty = row.contains { !$0.isEmpty }
                if !nonEmpty { continue }

                let timeRaw = cell(row, at: cols.timeIdx)
                // Stop or skip Alipay/WeChat footer separator lines.
                if timeRaw.hasPrefix("---") || timeRaw.hasPrefix("共") || timeRaw.hasPrefix("导出") {
                    continue
                }
                totalDataRows += 1
                guard let businessDate = parseBusinessDate(timeRaw) else {
                    skippedRows.append(BillCSVSkippedRow(id: "skip-\(rowNumber)", rowNumber: rowNumber,
                                                         summary: timeRaw, reason: "日期无效"))
                    continue
                }

                let billCategory = cell(row, at: cols.typeOrCategoryIdx)
                let counterpartyRaw = cell(row, at: cols.counterpartyIdx)
                let productRaw = cell(row, at: cols.productIdx)
                let directionRaw = cell(row, at: cols.directionIdx)
                let amountRaw = cell(row, at: cols.amountIdx)
                let paymentMethodRaw = cell(row, at: cols.paymentMethodIdx)
                let statusRaw = cell(row, at: cols.statusIdx)
                let txIdRaw = cell(row, at: cols.txIdIdx)
                let noteRaw = cell(row, at: cols.noteIdx)

                let merchantClean = counterpartyRaw == "/" ? "" : counterpartyRaw
                let productClean = productRaw == "/" ? "" : productRaw
                let rowSummary = [businessDate, merchantClean.isEmpty ? productClean : merchantClean, amountRaw]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")

                if isExcludedStatus(statusRaw) || billCategory.contains("退款") || productRaw.hasPrefix("退款") {
                    skippedRows.append(BillCSVSkippedRow(
                        id: "skip-\(rowNumber)",
                        rowNumber: rowNumber,
                        summary: rowSummary,
                        reason: "交易状态为「\(statusRaw)」，已忽略"
                    ))
                    continue
                }

                guard let amountCents = parseAmountCents(amountRaw) else {
                    skippedRows.append(BillCSVSkippedRow(
                        id: "skip-\(rowNumber)",
                        rowNumber: rowNumber,
                        summary: rowSummary,
                        reason: "金额无效或为 0"
                    ))
                    continue
                }

                let combinedDesc = "\(billCategory) \(merchantClean) \(productClean)"
                let ledgerType: LedgerType
                var targetAccountId: String?

                guard let primaryAccount = matchAccount(
                    methodRaw: paymentMethodRaw,
                    source: detected.source,
                    activeCNY: activeCNY,
                    defaultAccountId: defaultAccountId
                ) else {
                    throw BillCSVImportError.noActiveCNYAccount
                }

                let isRepay = combinedDesc.contains("还款")
                let isTransfer = billCategory.contains("转账") || billCategory.contains("提现")
                    || combinedDesc.contains("零钱充值") || combinedDesc.contains("零钱提现")
                    || combinedDesc.contains("转入零钱通") || combinedDesc.contains("零钱通转出")
                    || (directionRaw != "支出" && directionRaw != "收入" && combinedDesc.contains("余额宝"))
                if isRepay || isTransfer {
                    guard directionRaw != "收入",
                          let target = resolveTransferTarget(primaryAccount: primaryAccount, isRepayment: isRepay,
                                                             combinedHint: combinedDesc, activeCNY: activeCNY) else {
                        skippedRows.append(BillCSVSkippedRow(id: "skip-\(rowNumber)", rowNumber: rowNumber,
                            summary: rowSummary, reason: "内部划转方向或目标不明确，已跳过"))
                        continue
                    }
                    ledgerType = isRepay ? .repayment : .transfer
                    targetAccountId = target.id
                } else if directionRaw == "支出" {
                    ledgerType = .expense
                } else if directionRaw == "收入" {
                    ledgerType = .income
                } else {
                    skippedRows.append(BillCSVSkippedRow(id: "skip-\(rowNumber)", rowNumber: rowNumber,
                        summary: rowSummary, reason: "不计收支记录，已跳过"))
                    continue
                }

                let entryId = deterministicId(
                    source: detected.source,
                    transactionId: txIdRaw,
                    occurredAtRaw: timeRaw,
                    direction: directionRaw,
                    amountCents: amountCents,
                    counterparty: merchantClean,
                    product: productClean
                )

                let isDuplicate = existingEntryIds.contains(entryId) || seenInFileIds.contains(entryId)
                seenInFileIds.insert(entryId)

                let mapped = mapCategory(
                    type: ledgerType,
                    billCategory: billCategory,
                    merchant: merchantClean,
                    product: productClean
                )
                let finalMerchant = merchantClean.isEmpty ? productClean : merchantClean
                let noteParts = [
                    productClean != finalMerchant ? productClean : "",
                    noteRaw == "/" ? "" : noteRaw
                ].filter { !$0.isEmpty }
                let finalNote = String(noteParts.joined(separator: " · ").prefix(120))

                let draft = BillCSVRowDraft(
                    id: entryId,
                    rowNumber: rowNumber,
                    source: detected.source,
                    transactionId: txIdRaw,
                    occurredAtRaw: timeRaw,
                    businessDate: businessDate,
                    type: ledgerType,
                    amountCents: amountCents,
                    accountId: primaryAccount.id,
                    targetAccountId: targetAccountId,
                    paymentMethodRaw: paymentMethodRaw,
                    category: mapped.category,
                    merchant: String(finalMerchant.prefix(48)),
                    brandKey: mapped.brandKey,
                    note: finalNote,
                    statusRaw: statusRaw,
                    isDuplicate: isDuplicate
                )

                if isDuplicate {
                    duplicateRows.append(draft)
                } else {
                    readyRows.append(draft)
                    if ledgerType == .expense {
                        totalExpenseCents = try LedgerEngine.add(totalExpenseCents, amountCents)
                    } else if ledgerType == .income {
                        totalIncomeCents = try LedgerEngine.add(totalIncomeCents, amountCents)
                    }
                    if let currentMin = minDate {
                        if businessDate < currentMin { minDate = businessDate }
                    } else {
                        minDate = businessDate
                    }
                    if let currentMax = maxDate {
                        if businessDate > currentMax { maxDate = businessDate }
                    } else {
                        maxDate = businessDate
                    }
                }
            }
        }

        if totalDataRows == 0 {
            warnings.append("账单表头已识别，但未包含有效交易数据行。")
        }

        return CSVImportPreview(
            source: detected.source,
            totalDataRows: totalDataRows,
            readyRows: readyRows,
            duplicateRows: duplicateRows,
            skippedRows: skippedRows,
            totalExpenseCents: totalExpenseCents,
            totalIncomeCents: totalIncomeCents,
            dateRangeStart: minDate,
            dateRangeEnd: maxDate,
            warnings: warnings
        )
    }

    static func commit(
        _ preview: CSVImportPreview,
        into repository: LedgerRepository,
        defaultAccountId: String? = nil
    ) throws -> CSVImportCommitReport {
        var liveBook = try repository.ledgerSnapshot()
        let activeCNY = liveBook.accounts.filter { !$0.archived && $0.currency == .CNY }
        guard !activeCNY.isEmpty else {
            throw BillCSVImportError.noActiveCNYAccount
        }

        var existingIds = Set(liveBook.entries.map(\.id))
        var importedCount = 0
        var duplicateSkipped = preview.duplicateRows.count
        var failedCount = 0
        var importedExpense: Int64 = 0
        var importedIncome: Int64 = 0
        var warnings = preview.warnings

        for row in preview.readyRows {
            if existingIds.contains(row.id) {
                duplicateSkipped += 1
                continue
            }

            // Do not silently redirect a previewed row to a different wallet.
            let resolvedAccountId = row.accountId
            guard activeCNY.contains(where: { $0.id == resolvedAccountId }) else {
                failedCount += 1
                warnings.append("第 \(row.rowNumber) 行账户已不可用，请重新预览。")
                continue
            }
            var resolvedTargetId = row.targetAccountId
            if row.type == .transfer || row.type == .repayment {
                if resolvedTargetId == nil || resolvedTargetId == resolvedAccountId
                    || !activeCNY.contains(where: { $0.id == resolvedTargetId }) {
                    failedCount += 1
                    warnings.append("第 \(row.rowNumber) 行内部划转目标账户无效，已跳过。")
                    continue
                }
            } else {
                resolvedTargetId = nil
            }

            let rawEntry = LedgerEntry(
                id: row.id,
                type: row.type,
                amountCents: row.amountCents,
                currency: .CNY,
                fxRateMicros: LedgerEngine.scale,
                baseCents: row.amountCents,
                accountId: resolvedAccountId,
                targetAccountId: resolvedTargetId,
                targetCents: nil,
                targetRateMicros: nil,
                category: row.category,
                merchant: row.merchant,
                brandKey: row.brandKey,
                note: row.note,
                businessDate: row.businessDate,
                recurringRuleId: nil,
                source: "csv_\(row.source.rawValue)",
                voided: false
            )

            do {
                let priced = try LedgerEngine.priced(rawEntry, in: liveBook)
                let expense = try LedgerEngine.add(importedExpense, priced.type == .expense ? priced.baseCents : 0)
                let income = try LedgerEngine.add(importedIncome, priced.type == .income ? priced.baseCents : 0)
                _ = try repository.save(.entry(priced), replacing: nil)
                liveBook.entries.append(priced)
                existingIds.insert(priced.id)
                importedCount += 1
                importedExpense = expense
                importedIncome = income
            } catch {
                failedCount += 1
                warnings.append("第 \(row.rowNumber) 行写入失败：\(error.localizedDescription)")
            }
        }

        return CSVImportCommitReport(
            source: preview.source,
            importedCount: importedCount,
            duplicateSkippedCount: duplicateSkipped,
            failedCount: failedCount,
            importedExpenseCents: importedExpense,
            importedIncomeCents: importedIncome,
            warnings: warnings
        )
    }

    static func importCSV(
        data: Data,
        into repository: LedgerRepository,
        defaultAccountId: String? = nil
    ) throws -> CSVImportCommitReport {
        let snapshot = try repository.ledgerSnapshot()
        let previewResult = try preview(data: data, snapshot: snapshot, defaultAccountId: defaultAccountId)
        return try commit(previewResult, into: repository, defaultAccountId: defaultAccountId)
    }
}
