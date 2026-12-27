import Foundation
#if LIFEOS_FULL_TARGET
import HealthKit
#endif

public struct SleepProbeResult: Sendable {
    /// Wire status strictly matching `sync-v1.md` (`ok` | `denied` | `unavailable` | `error`)
    public let wireStatus: String
    public let detail: String
    /// Nil explicitly means "unknown / unavailable / no sample" (never coerced to 0).
    public let minutes: Int?
    public let sampleCount: Int
}

public enum SleepProbe {
    public static func requestAndReadRecentSleep() async -> SleepProbeResult {
        #if LIFEOS_FULL_TARGET
        guard HKHealthStore.isHealthDataAvailable() else {
            return SleepProbeResult(wireStatus: "unavailable", detail: "healthkit_unavailable", minutes: nil, sampleCount: 0)
        }
        guard let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            return SleepProbeResult(wireStatus: "unavailable", detail: "type_unavailable", minutes: nil, sampleCount: 0)
        }
        let healthStore = HKHealthStore()
        do {
            try await healthStore.requestAuthorization(toShare: [], read: [sleepType])
        } catch {
            return SleepProbeResult(wireStatus: "denied", detail: "auth_error: \(error.localizedDescription)", minutes: nil, sampleCount: 0)
        }

        let end = Date()
        let start = Calendar.current.date(byAdding: .hour, value: -24, to: end) ?? end.addingTimeInterval(-86400)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)

        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sort]
            ) { _, samples, error in
                if let error {
                    continuation.resume(returning: SleepProbeResult(wireStatus: "error", detail: "query_error: \(error.localizedDescription)", minutes: nil, sampleCount: 0))
                    return
                }
                let categorySamples = (samples as? [HKCategorySample]) ?? []
                let asleepValues: Set<Int> = [
                    HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                    HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                    HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                    HKCategoryValueSleepAnalysis.asleepREM.rawValue
                ]
                let intervals = categorySamples
                    .filter { asleepValues.contains($0.value) }
                    .map { ($0.startDate, $0.endDate) }
                    .sorted { $0.0 < $1.0 }

                if intervals.isEmpty {
                    // Per Apple HealthKit privacy docs, empty result may mean denied or truly no sample -> keep nil (unknown).
                    continuation.resume(returning: SleepProbeResult(wireStatus: "ok", detail: "unknown_or_empty", minutes: nil, sampleCount: 0))
                    return
                }

                // Merge overlapping sleep intervals to avoid double-counting across midnight/devices.
                var merged: [(Date, Date)] = []
                for interval in intervals {
                    if let last = merged.last, interval.0 <= last.1 {
                        merged[merged.count - 1].1 = max(last.1, interval.1)
                    } else {
                        merged.append(interval)
                    }
                }
                let totalSeconds = merged.reduce(0.0) { $0 + max(0, $1.1.timeIntervalSince($1.0)) }
                let mins = Int(round(totalSeconds / 60.0))
                continuation.resume(returning: SleepProbeResult(wireStatus: "ok", detail: "ok", minutes: mins, sampleCount: intervals.count))
            }
            healthStore.execute(query)
        }
        #else
        return SleepProbeResult(wireStatus: "unavailable", detail: "base_target_no_healthkit", minutes: nil, sampleCount: 0)
        #endif
    }
}
