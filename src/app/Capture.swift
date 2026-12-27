import Foundation
import CryptoKit
import Dispatch
import ImageIO
import Vision

enum Capture {
    static func recognizeLines(_ data: Data) throws -> [(text: String, confidence: Float)] {
        guard data.count <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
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
        if let hint = hintKey, !hint.isEmpty {
            let matches = activeCNY.filter { $0.iconKey.lowercased() == hint.lowercased() }
            if !matches.isEmpty { return matches.count == 1 ? matches.first : nil }
        }
        if let channel = paymentChannel, !channel.isEmpty {
            let matches = activeCNY.filter {
                $0.name.contains(channel) || channel.contains($0.name)
                    || (channel.contains("微信") && $0.name.contains("微信"))
            }
            return matches.count == 1 ? matches.first : nil
        }
        return activeCNY.count == 1 ? activeCNY.first : nil
    }

    // Only derived fields and a fingerprint persist. Never store image bytes or raw OCR lines.
    static func run(_ data: Data, fact: Fact, date: Date) async throws -> String {
        guard fact == .expense || fact == .screen, data.count <= 32 * 1024 * 1024 else { throw JournalError.invalid }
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
                    let claim = CaptureDraft(id: captureId, kind: fact.rawValue, value: Int(exactly: cents),
                                             time: now, day: key, needsReview: false)
                    try ProbeStore.shared.saveCapture(priced, draft: claim)
                    let amountText = LedgerText.money(cents)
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
                        ? "未唯一匹配到账本账户，已放入待核对"
                        : "已放入待核对"
                }
            } else {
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
            }

            let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            UserDefaults.standard.set(Int(elapsed), forKey: "lastOCRMilliseconds")
            return summary
        }.value
    }
}
