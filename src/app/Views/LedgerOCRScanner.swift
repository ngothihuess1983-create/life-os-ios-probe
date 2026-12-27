import SwiftUI
import PhotosUI
import ImageIO
import Vision

/// Bridges screenshot Vision OCR directly into the v3 `LedgerEntryEditor` so scanned receipts land inside `v3_ledger_core`.
struct LedgerScreenshotButton: View {
    let date: Date
    @EnvironmentObject private var model: LifeModel
    @State private var item: PhotosPickerItem?
    @State private var busy = false

    private static func scanReceipt(_ data: Data, dateKey: String) async throws -> (amountCents: Int64?, merchant: String?, brandKey: String?) {
        try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw JournalError.invalid }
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
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first }
            let draft = ReceiptParser.classify(
                lines.map { ($0.string, $0.confidence) },
                fact: .expense,
                id: "ledger-ocr",
                now: Date(),
                key: dateKey
            )
            let matchedBrand = lines.lazy.compactMap { BrandCatalog.matchMerchant($0.string) }.first
            let cents = draft.value.map { Int64($0) }
            return (cents, matchedBrand?.name, matchedBrand?.key)
        }.value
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
            let key = Day.key(date)
            busy = true
            Task {
                defer { busy = false; item = nil }
                do {
                    guard let data = try await selected.loadTransferable(type: Data.self) else {
                        throw JournalError.invalid
                    }
                    let extracted = try await Self.scanReceipt(data, dateKey: key)
                    if extracted.amountCents == nil && extracted.merchant == nil {
                        model.notice = "未识别到明确金额，已打开记账页供手工确认"
                    }
                    model.ledgerEditor = LedgerEntryRoute(
                        entry: nil,
                        expectedVersion: nil,
                        defaultAccountId: nil,
                        defaultDate: date,
                        prefillAmountCents: extracted.amountCents,
                        prefillMerchant: extracted.merchant,
                        prefillBrandKey: extracted.brandKey,
                        prefillSource: "vision"
                    )
                } catch {
                    model.notice = error.localizedDescription
                }
            }
        }
    }
}
