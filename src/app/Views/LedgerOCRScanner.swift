import SwiftUI
import PhotosUI

/// Bridges screenshot Vision OCR V2 (`Capture.scanReceipt`) directly into the v3 `LedgerEntryEditor`,
/// carrying merchant, category, brand, payment channel account match, and inline review notices (zero alert collision).
struct LedgerScreenshotButton: View {
    let date: Date
    @EnvironmentObject private var model: LifeModel
    @State private var item: PhotosPickerItem?
    @State private var busy = false

    private func matchedAccountId(for result: ReceiptV2Result) -> String? {
        let activeCNY = model.ledger.accounts.filter { !$0.archived && $0.currency == .CNY }
        guard !activeCNY.isEmpty else { return nil }
        if let hint = result.accountHintKey?.lowercased(),
           let found = activeCNY.first(where: { $0.iconKey.lowercased() == hint }) {
            return found.id
        }
        if let ch = result.paymentChannel?.lowercased(), !ch.isEmpty {
            if let found = activeCNY.first(where: { $0.name.lowercased().contains(ch) || ch.contains($0.name.lowercased()) }) {
                return found.id
            }
        }
        return activeCNY.first?.id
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
                    let result = try await Capture.scanReceipt(data, date: date)
                    let positiveCents = result.amountCents.flatMap { $0 > 0 ? $0 : nil }
                    let inlineNotice: String?
                    if result.isRefundOrIncome {
                        inlineNotice = "检测到退款或收款字样，请核对类型（支出/收入）与金额后再入账。"
                    } else if positiveCents == nil {
                        inlineNotice = "未识别到明确实付金额，请手工核对后保存。"
                    } else if result.needsReview {
                        inlineNotice = result.reviewReason ?? "识别置信度一般，请核对金额、分类与账户后保存。"
                    } else {
                        inlineNotice = nil
                    }

                    let parsedDate = Day.date(result.businessDate).map { min($0, Date()) } ?? date
                    model.ledgerEditor = LedgerEntryRoute(
                        entry: nil,
                        expectedVersion: nil,
                        defaultAccountId: matchedAccountId(for: result),
                        defaultDate: parsedDate,
                        prefillAmountCents: positiveCents,
                        prefillCategory: result.category.isEmpty ? nil : result.category,
                        prefillMerchant: result.merchant.isEmpty ? nil : result.merchant,
                        prefillBrandKey: result.brandKey,
                        prefillSource: "vision",
                        prefillNotice: inlineNotice
                    )
                } catch {
                    model.notice = error.localizedDescription
                }
            }
        }
    }
}
