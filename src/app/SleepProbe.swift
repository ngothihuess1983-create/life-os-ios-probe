import Foundation
#if LIFEOS_FULL_TARGET && canImport(HealthKit)
import HealthKit

enum HealthReader {
    // Sleep is attributed to the wake date. Merge concurrent watch/phone intervals.
    private static func sleep(_ store: HKHealthStore, _ type: HKCategoryType,
                              from start: Date, to end: Date) async throws -> Int? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                let asleep: Set<Int> = [
                    HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                    HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                    HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                    HKCategoryValueSleepAnalysis.asleepREM.rawValue
                ]
                let intervals = (samples as? [HKCategorySample] ?? [])
                    .filter { asleep.contains($0.value) && $0.endDate <= end }
                    .sorted { $0.startDate < $1.startDate }
                var cursor = start
                var seconds = 0.0
                for segment in intervals {
                    seconds += max(0, segment.endDate.timeIntervalSince(max(cursor, segment.startDate)))
                    cursor = max(cursor, segment.endDate)
                }
                continuation.resume(returning: seconds > 0 ? Int((seconds / 60).rounded()) : nil)
            }
            store.execute(query)
        }
    }

    private static func sum(_ store: HKHealthStore, _ type: HKQuantityType, _ unit: HKUnit,
                            from start: Date, to end: Date) async throws -> Int? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate,
                                          options: .cumulativeSum) { _, stats, error in
                if let error {
                    let ns = error as NSError
                    if ns.domain == HKErrorDomain && ns.code == HKError.Code.errorNoData.rawValue {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }
                let value = stats?.sumQuantity()?.doubleValue(for: unit)
                continuation.resume(returning: value.flatMap { Int(exactly: $0.rounded()) })
            }
            store.execute(query)
        }
    }

    static func pull(authorize: Bool) async -> (String, String) {
        guard HKHealthStore.isHealthDataAvailable(),
              let nights = HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
              let steps = HKObjectType.quantityType(forIdentifier: .stepCount),
              let energy = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned),
              let exercise = HKObjectType.quantityType(forIdentifier: .appleExerciseTime) else {
            return ("unavailable", "此设备无法读取健康数据")
        }
        let store = HKHealthStore()
        if authorize {
            do {
                try await store.requestAuthorization(toShare: [], read: [nights, steps, energy, exercise])
            } catch { return ("denied", error.localizedDescription) }
        }

        let now = Date()
        let day = Day.key(now)
        let midnight = Day.calendar().startOfDay(for: now)
        let start = Day.calendar().date(byAdding: .hour, value: -6, to: midnight) ?? midnight
        let db = ProbeStore.shared
        var failures = [String]()
        var saved = [String]()
        do {
            if let minutes = try await sleep(store, nights, from: start, to: now) {
                try db.record(.sleep, day: day, fields: [
                    "minutes": .number(minutes), "source": .string("healthkit")
                ], daily: true, time: now)
                saved.append("睡眠")
            }
        } catch { failures.append(error.localizedDescription) }

        var fields: [String: JSONValue] = ["source": .string("healthkit")]
        let items: [(String, HKQuantityType, HKUnit)] = [
            ("steps", steps, .count()), ("active_kcal", energy, .kilocalorie()),
            ("exercise_minutes", exercise, .minute())
        ]
        var found = false
        for (key, type, unit) in items {
            do {
                let n = try await sum(store, type, unit, from: midnight, to: now)
                fields[key] = .number(n)
                if n != nil { found = true }
            } catch {
                fields[key] = .null
                failures.append(error.localizedDescription)
            }
        }
        if found {
            do {
                try db.record(.activity, day: day, fields: fields, daily: true, time: now)
                saved.append("活动")
            } catch { failures.append(error.localizedDescription) }
        }
        if let message = failures.first { return ("error", message) }
        return ("ok", saved.isEmpty ? "没有可读样本，保留原记录" : "已读取" + saved.joined(separator: "和"))
    }
}
#endif
