import Foundation
import CryptoKit
import Dispatch
import ImageIO
import Vision

enum Capture {
    // Only bytes enter the worker. No image or recognized text goes to disk or the Hub.
    static func run(_ data: Data, fact: Fact, date: Date) async throws -> String {
        let start = DispatchTime.now().uptimeNanoseconds
        let now = Date()
        let key = Day.key(date)
        return try await Task.detached(priority: .userInitiated) {
            let db = ProbeStore.shared
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let id = fact.rawValue + "-" + digest
            guard try !db.isCaptured(id) else { throw JournalError.duplicate }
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
            let draft = ReceiptParser.classify(lines.map { ($0.string, $0.confidence) }, fact: fact,
                                               id: id, now: now, key: key)
            if draft.needsReview {
                try db.stage(draft)
            } else if let field = fact.field {
                try db.record(fact, day: key, fields: [
                    field: .number(draft.value), "fingerprint": .string(id), "source": .string("vision")
                ], capture: draft, time: now)
            }
            let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            UserDefaults.standard.set(Int(elapsed), forKey: "lastOCRMilliseconds")
            return draft.needsReview ? "已放入待核对" : "已记入 \(fact.title) · \(fact.display(draft.value))"
        }.value
    }
}
