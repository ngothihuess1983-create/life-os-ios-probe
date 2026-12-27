import Foundation
import CryptoKit
import Dispatch
import ImageIO
import Vision

enum Capture {
    static func recognizeLines(_ data: Data) throws -> [(text: String, confidence: Float)] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw JournalError.invalid
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw JournalError.invalid
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let topLines = (request.results ?? []).compactMap { $0.topCandidates(1).first }
        return topLines.map { ($0.string, $0.confidence) }
    }

    static func scanReceipt(_ data: Data, date: Date = Date()) async throws -> ReceiptV2Result {
        let key = Day.key(date)
        return try await Task.detached(priority: .userInitiated) {
            let lines = try Capture.recognizeLines(data)
            return ReceiptParser.parseReceiptV2(lines, dateKey: key)
        }.value
    }

    private static func selectActiveCNYAccount(
        in snapshot: LedgerSnapshot,
        hintKey: String?,
        paymentChannel: String?
    ) -> LedgerAccount? {
        let activeCNY = snapshot.accounts.filter { !$0.archived && $0.currency == .CNY }
        guard !activeCNY.isEmpty else { return nil }

        if let hint = hintKey?.lowercased(), !hint.isEmpty {
            if let byIcon = activeCNY.first(where: { $0.iconKey.lowercased() == hint }) {
                return byIcon
            }
        }
        if let channel = paymentChannel?.lowercased(), !channel.isEmpty {
            if let byName = activeCNY.first(where: {
                let lowerName = $0.name.lowercased()
                return lowerName.contains(channel) || channel.contains(lowerName)
            }) {
                return byName
            }
            if channel.contains("微信"), let wx = activeCNY.first(where: {
                $0.iconKey.lowercased() == "wechat" || $0.name.contains("微信")
            }) {
                return wx
            }
            if channel.contains("支付宝"), let zfb = activeCNY.first(where: {
                $0.iconKey.lowercased() == "alipay" || $0.name.contains("支付宝")
            }) {
                return zfb
            }
        }
        return activeCNY.first
    }

    // Only bytes enter the worker. No image or recognized text goes to disk or the Hub.
    static func run(_ data: Data, fact: Fact, date: Date) async throws -> String {
        let start = DispatchTime.now().uptimeNanoseconds
        let now = Date()
        let key = Day.key(date)
        return try await Task.detached(priority: .userInitiated) {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let captureId = fact.rawValue + "-" + digest
            guard try !ProbeStore.shared.isCaptured(captureId) else {
                throw JournalError.duplicate
            }

            let lines = try Capture.recognizeLines(data)
            let summary: String

            if fact == .expense {
                let entryId = "ocr-" + String(digest.prefix(24))
                let snapshot = try ProbeStore.shared.ledgerSnapshot()
                if snapshot.entries.contains(where: { $0.id == entryId }) {
                    throw JournalError.duplicate
                }

                let parsed = ReceiptParser.parseReceiptV2(lines, dateKey: key)
                let matchedAccount = selectActiveCNYAccount(
                    in: snapshot,
                    hintKey: parsed.accountHintKey,
                    paymentChannel: parsed.paymentChannel
                )

                if !parsed.needsReview,
                   let cents = parsed.amountCents,
                   cents > 0,
                   let account = matchedAccount {
                    let noteText: String
                    if let channel = parsed.paymentChannel, !channel.isEmpty {
                        noteText = "识图 · \(channel)"
                    } else {
                        noteText = "识图自动入账"
                    }
                    let rawEntry = LedgerEntry(
                        id: entryId,
                        type: .expense,
                        amountCents: cents,
                        currency: .CNY,
                        fxRateMicros: LedgerEngine.scale,
                        baseCents: cents,
                        accountId: account.id,
                        targetAccountId: nil,
                        targetCents: nil,
                        targetRateMicros: nil,
                        category: parsed.category,
                        merchant: parsed.merchant,
                        brandKey: parsed.brandKey,
                        note: noteText,
                        businessDate: key,
                        recurringRuleId: nil,
                        source: "vision",
                        voided: false
                    )
                    let priced = try LedgerEngine.priced(rawEntry, in: snapshot)
                    _ = try ProbeStore.shared.save(.entry(priced), replacing: nil)
                    let amountText = LedgerFormat.money(cents)
                    let label = parsed.merchant.isEmpty ? parsed.category : parsed.merchant
                    summary = "已记入 \(account.name) · \(label) \(amountText)"
                } else {
                    let draft = CaptureDraft(
                        id: captureId,
                        kind: Fact.expense.rawValue,
                        value: parsed.amountCents.flatMap { Int(exactly: $0) },
                        time: now,
                        day: key,
                        needsReview: true
                    )
                    try ProbeStore.shared.stage(draft)
                    summary = matchedAccount == nil && !parsed.needsReview
                        ? "暂无可用账本账户，已放入待核对"
                        : "已放入待核对"
                }
            } else if fact == .screen {
                let screen = ReceiptParser.parseScreenTimeV2(lines, dateKey: key)
                let draft = CaptureDraft(
                    id: captureId,
                    kind: Fact.screen.rawValue,
                    value: screen.totalMinutes,
                    time: now,
                    day: key,
                    needsReview: screen.needsReview || screen.totalMinutes == nil
                )
                if draft.needsReview {
                    try ProbeStore.shared.stage(draft)
                    summary = "已放入待核对"
                } else {
                    var fields: [String: JSONValue] = [
                        "minutes": .number(draft.value),
                        "fingerprint": .string(captureId),
                        "source": .string("vision")
                    ]
                    if !screen.topApps.isEmpty {
                        fields["top_apps"] = .array(screen.topApps.map { app in
                            .object([
                                "name": .string(app.name),
                                "minutes": .int(Int64(app.minutes))
                            ])
                        })
                    }
                    try ProbeStore.shared.record(.screen, day: key, fields: fields, capture: draft, time: now)
                    summary = "已记入 屏幕时间 · \(Fact.screen.display(draft.value))"
                }
            } else {
                let draft = ReceiptParser.classify(lines, fact: fact, id: captureId, now: now, key: key)
                if draft.needsReview {
                    try ProbeStore.shared.stage(draft)
                    summary = "已放入待核对"
                } else if let field = fact.field {
                    try ProbeStore.shared.record(
                        fact,
                        day: key,
                        fields: [
                            field: .number(draft.value),
                            "fingerprint": .string(captureId),
                            "source": .string("vision")
                        ],
                        capture: draft,
                        time: now
                    )
                    summary = "已记入 \(fact.title) · \(fact.display(draft.value))"
                } else {
                    summary = "已放入待核对"
                }
            }

            let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            UserDefaults.standard.set(Int(elapsed), forKey: "lastOCRMilliseconds")
            return summary
        }.value
    }
}
