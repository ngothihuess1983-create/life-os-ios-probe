import SwiftUI
import PhotosUI
import CryptoKit

/// Bridges screenshot Vision OCR V2 (`Capture.scanReceipt`) directly into the v3 `LedgerEntryEditor`,
/// sharing the exact SHA-256 fingerprint, deterministic entry ID, atomic `saveCapture` claim, and strict CNY account scoping with Shortcuts OCR.
struct LedgerScreenshotButton: View {
    let date: Date
    @EnvironmentObject private var model: LifeModel
    @State private var item: PhotosPickerItem?
    @State private var busy = false

    private func matchedAccountId(for result: ReceiptV2Result) -> String? {
        let activeCNY = model.ledger.accounts.filter { !$0.archived && $0.currency == .CNY }
        guard !activeCNY.isEmpty else { return nil }
        if let hint = result.accountHintKey?.lowercased() {
            let matches = activeCNY.filter { $0.iconKey.lowercased() == hint }
            if matches.count == 1 { return matches.first?.id }
        }
        if let ch = result.paymentChannel?.lowercased(), !ch.isEmpty {
            let matches = activeCNY.filter {
                $0.name.lowercased().contains(ch) || ch.contains($0.name.lowercased())
            }
            if matches.count == 1 { return matches.first?.id }
        }
        return activeCNY.count == 1 ? activeCNY.first?.id : nil
    }

    var body: some View {
        let isBusy = busy
        PhotosPicker(selection: $item, matching: .images, preferredItemEncoding: .current) {
            Label(isBusy ? "正在识别…" : "识图记账", systemImage: "text.viewfinder")
                .padding(.horizontal, 16)
                .frame(height: 46)
        }
        .lens()
        .disabled(busy)
        .onChange(of: item) { _, selected in
            guard let selected else { return }
            busy = true
            Task {
                defer { busy = false; item = nil }
                do {
                    guard let data = try await selected.loadTransferable(type: Data.self) else {
                        throw JournalError.invalid
                    }
                    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    let captureId = Fact.expense.rawValue + "-" + digest
                    let entryId = "ocr-" + String(digest.prefix(24))
                    let alreadyCaptured = try await Task.detached(priority: .userInitiated) {
                        let captured = try ProbeStore.shared.isCaptured(captureId)
                        let snap = try ProbeStore.shared.ledgerSnapshot()
                        return captured || snap.entries.contains(where: { $0.id == entryId })
                    }.value
                    if alreadyCaptured {
                        model.notice = "这张截图已经导入或正在等待核对，已自动去重。"
                        return
                    }

                    let result = try await Capture.scanReceipt(data, date: date)
                    let positiveCents = result.amountCents.flatMap { $0 > 0 ? $0 : nil }
                    let matchedAcc = matchedAccountId(for: result)
                    let inlineNotice: String?
                    if result.isRefundOrIncome {
                        inlineNotice = "检测到退款或收款字样，请核对类型（支出/收入）与金额后再入账。"
                    } else if positiveCents == nil {
                        inlineNotice = "未识别到明确实付金额，请手工核对后保存。"
                    } else if matchedAcc == nil {
                        inlineNotice = "未能唯一匹配人民币账户，请在下方明确选择入账账户。"
                    } else if result.needsReview {
                        inlineNotice = result.reviewReason ?? "识别置信度一般，请核对金额、分类与账户后保存。"
                    } else {
                        inlineNotice = nil
                    }

                    let parsedDate = Day.date(result.businessDate).map { min($0, Date()) } ?? date
                    let claim = CaptureDraft(
                        id: captureId,
                        kind: Fact.expense.rawValue,
                        value: positiveCents.flatMap { Int(exactly: $0) },
                        time: Date(),
                        day: Day.key(parsedDate),
                        needsReview: false
                    )
                    model.ledgerEditor = LedgerEntryRoute(
                        entry: nil,
                        expectedVersion: nil,
                        defaultAccountId: matchedAcc,
                        defaultDate: parsedDate,
                        prefillAmountCents: positiveCents,
                        prefillCategory: result.category.isEmpty ? nil : result.category,
                        prefillMerchant: result.merchant.isEmpty ? nil : result.merchant,
                        prefillBrandKey: result.brandKey,
                        prefillSource: "vision",
                        prefillNotice: inlineNotice,
                        prefillCaptureDraft: claim,
                        prefillEntryId: entryId,
                        restrictToCNY: true
                    )
                } catch {
                    model.notice = error.localizedDescription
                }
            }
        }
    }
}
