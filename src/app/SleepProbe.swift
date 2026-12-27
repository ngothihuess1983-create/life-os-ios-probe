import Foundation
// Sweep interval boundaries once. Specific stages supersede broad phone samples.
// Overlapping conflicting stages contribute to total sleep but have no invented stage.
enum SleepTimeline {
    enum Stage: Hashable, Sendable { case unspecified, deep, core, rem, awake }
    typealias Segment = (start: Date, end: Date, stage: Stage)

    struct Result: Sendable {
        let totalMinutes: Int
        let deepMinutes: Int?
        let coreMinutes: Int?
        let remMinutes: Int?
        let awakeMinutes: Int?
        let bedtime: Date
        let wakeTime: Date
    }

    static func summarize(_ segments: [Segment], from start: Date, to end: Date) -> Result? {
        var events: [(time: Date, stage: Stage, delta: Int)] = []
        for item in segments {
            let lo = max(start, item.start)
            let hi = min(end, item.end)
            guard hi > lo else { continue }
            events.append((lo, item.stage, 1))
            events.append((hi, item.stage, -1))
        }
        var active: [Stage: Int] = [:]
        var seconds: [Stage: TimeInterval] = [:]
        var total: TimeInterval = 0
        var pendingAwake: TimeInterval = 0
        var bedtime: Date?
        var wakeTime: Date?
        var cursor = start
        for event in events.sorted(by: { $0.time < $1.time }) {
            let duration = event.time.timeIntervalSince(cursor)
            if duration > 0 {
                let stages = [Stage.deep, .core, .rem].filter { active[$0, default: 0] > 0 }
                if active[.awake, default: 0] > 0 {
                    if bedtime != nil { pendingAwake += duration }
                } else if !stages.isEmpty || active[.unspecified, default: 0] > 0 {
                    if bedtime == nil { bedtime = cursor }
                    wakeTime = event.time
                    seconds[.awake, default: 0] += pendingAwake
                    pendingAwake = 0
                    total += duration
                    if stages.count == 1 { seconds[stages[0], default: 0] += duration }
                }
            }
            active[event.stage, default: 0] += event.delta
            cursor = event.time
        }
        func minutes(_ value: TimeInterval?) -> Int? {
            guard let value, let result = Int(exactly: (value / 60).rounded()), result > 0 else { return nil }
            return result
        }
        guard let bedtime, let wakeTime, let totalMinutes = minutes(total) else { return nil }
        return Result(totalMinutes: totalMinutes, deepMinutes: minutes(seconds[.deep]),
                      coreMinutes: minutes(seconds[.core]), remMinutes: minutes(seconds[.rem]),
                      awakeMinutes: minutes(seconds[.awake]), bedtime: bedtime, wakeTime: wakeTime)
    }
}

#if LIFEOS_FULL_TARGET && canImport(HealthKit)
import HealthKit

private enum HealthMeasure: Sendable {
    case count, kilocalorie, minute, meter, bpm

    var unit: HKUnit {
        switch self {
        case .count: .count()
        case .kilocalorie: .kilocalorie()
        case .minute: .minute()
        case .meter: .meter()
        case .bpm: HKUnit.count().unitDivided(by: .minute())
        }
    }
}

private struct HealthKitActivityMetrics: Sendable {
    let steps: Int?
    let activeKcal: Int?
    let exerciseMinutes: Int?
    let standHours: Int?
    let distanceMeters: Int?
    let restingHR: Int?
    let latestHR: Int?

    var hasAnyValue: Bool {
        steps != nil
            || activeKcal != nil
            || exerciseMinutes != nil
            || standHours != nil
            || distanceMeters != nil
            || restingHR != nil
            || latestHR != nil
    }
}

enum HealthReader {
    private static func isIgnorableReadError(_ error: Error, allowNotDetermined: Bool) -> Bool {
        let ns = error as NSError
        guard ns.domain == HKErrorDomain else { return false }
        if ns.code == HKError.Code.errorNoData.rawValue { return true }
        if allowNotDetermined && ns.code == HKError.Code.errorAuthorizationNotDetermined.rawValue {
            return true
        }
        return false
    }

    private static func formatClock(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        return String(format: "%02ld:%02ld", hour, minute)
    }

    // Sleep is attributed to the wake date (18:00 previous day through now).
    // Merges overlapping Watch/iPhone samples and computes Watch stage breakdowns + bedtime/wake_time.
    private static func readSleep(
        _ hkStore: HKHealthStore,
        type: HKCategoryType,
        from start: Date,
        to end: Date,
        allowNotDetermined: Bool
    ) async throws -> SleepTimeline.Result? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                if let error {
                    if Self.isIgnorableReadError(error, allowNotDetermined: allowNotDetermined) {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }

                let segments = (samples as? [HKCategorySample] ?? []).compactMap { sample -> SleepTimeline.Segment? in
                    guard sample.endDate <= end else { return nil }
                    let stage: SleepTimeline.Stage
                    switch sample.value {
                    case HKCategoryValueSleepAnalysis.asleepDeep.rawValue: stage = .deep
                    case HKCategoryValueSleepAnalysis.asleepCore.rawValue: stage = .core
                    case HKCategoryValueSleepAnalysis.asleepREM.rawValue: stage = .rem
                    case HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue: stage = .unspecified
                    case HKCategoryValueSleepAnalysis.awake.rawValue: stage = .awake
                    default: return nil
                    }
                    return (sample.startDate, sample.endDate, stage)
                }
                continuation.resume(returning: SleepTimeline.summarize(segments, from: start, to: end))
            }
            hkStore.execute(query)
        }
    }

    private static func readCumulativeSum(
        _ hkStore: HKHealthStore,
        type: HKQuantityType,
        unit: HealthMeasure,
        from start: Date,
        to end: Date,
        allowNotDetermined: Bool
    ) async throws -> Int? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, stats, error in
                if let error {
                    if Self.isIgnorableReadError(error, allowNotDetermined: allowNotDetermined) {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }
                let value = stats?.sumQuantity()?.doubleValue(for: unit.unit)
                continuation.resume(returning: value.flatMap { $0 >= 0 ? Int(exactly: $0.rounded()) : nil })
            }
            hkStore.execute(query)
        }
    }

    private static func readStandHours(
        _ hkStore: HKHealthStore,
        hourType: HKCategoryType?,
        from start: Date,
        to end: Date,
        allowNotDetermined: Bool
    ) async throws -> Int? {
        if let hourType {
            let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
            let calendar = Day.calendar()
            let counted: Int? = try await withCheckedThrowingContinuation { continuation in
                let query = HKSampleQuery(
                    sampleType: hourType,
                    predicate: predicate,
                    limit: HKObjectQueryNoLimit,
                    sortDescriptors: nil
                ) { _, samples, error in
                    if let error {
                        if Self.isIgnorableReadError(error, allowNotDetermined: allowNotDetermined) {
                            continuation.resume(returning: nil)
                        } else {
                            continuation.resume(throwing: error)
                        }
                        return
                    }
                    let stoodValue = HKCategoryValueAppleStandHour.stood.rawValue
                    let categorySamples = samples as? [HKCategorySample] ?? []
                    var stoodHourSlots = Set<Date>()
                    for sample in categorySamples where sample.value == stoodValue {
                        if let hour = calendar.dateInterval(of: .hour, for: sample.startDate) {
                            stoodHourSlots.insert(hour.start)
                        }
                    }
                    continuation.resume(returning: categorySamples.isEmpty ? nil : stoodHourSlots.count)
                }
                hkStore.execute(query)
            }
            if let counted { return counted }
        }

        // Stand-time minutes do not tell us the number of distinct stood hours.
        return nil
    }

    private static func readLatestQuantity(
        _ hkStore: HKHealthStore,
        type: HKQuantityType,
        unit: HealthMeasure,
        from start: Date,
        to end: Date,
        allowNotDetermined: Bool
    ) async throws -> Int? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return try await withCheckedThrowingContinuation { continuation in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: 1,
                sortDescriptors: [sort]
            ) { _, samples, error in
                if let error {
                    if Self.isIgnorableReadError(error, allowNotDetermined: allowNotDetermined) {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }
                guard let latest = (samples as? [HKQuantitySample])?.first else {
                    continuation.resume(returning: nil)
                    return
                }
                let value = latest.quantity.doubleValue(for: unit.unit)
                continuation.resume(returning: value > 0 ? Int(exactly: value.rounded()) : nil)
            }
            hkStore.execute(query)
        }
    }

    private static func readActivityAndVitals(
        _ hkStore: HKHealthStore,
        from midnight: Date,
        to now: Date,
        allowNotDetermined: Bool,
        failures: inout [String]
    ) async -> HealthKitActivityMetrics {

        var stepsVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .stepCount) {
            do {
                stepsVal = try await readCumulativeSum(
                    hkStore, type: type, unit: .count, from: midnight, to: now,
                    allowNotDetermined: allowNotDetermined
                )
            } catch { failures.append(error.localizedDescription) }
        }

        var energyVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) {
            do {
                energyVal = try await readCumulativeSum(
                    hkStore, type: type, unit: .kilocalorie, from: midnight, to: now,
                    allowNotDetermined: allowNotDetermined
                )
            } catch { failures.append(error.localizedDescription) }
        }

        var exerciseVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .appleExerciseTime) {
            do {
                exerciseVal = try await readCumulativeSum(
                    hkStore, type: type, unit: .minute, from: midnight, to: now,
                    allowNotDetermined: allowNotDetermined
                )
            } catch { failures.append(error.localizedDescription) }
        }

        var standVal: Int?
        do {
            standVal = try await readStandHours(
                hkStore,
                hourType: HKObjectType.categoryType(forIdentifier: .appleStandHour),
                from: midnight,
                to: now,
                allowNotDetermined: allowNotDetermined
            )
        } catch { failures.append(error.localizedDescription) }

        var distanceVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning) {
            do {
                distanceVal = try await readCumulativeSum(
                    hkStore, type: type, unit: .meter, from: midnight, to: now,
                    allowNotDetermined: allowNotDetermined
                )
            } catch { failures.append(error.localizedDescription) }
        }

        var restingHRVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .restingHeartRate) {
            do {
                restingHRVal = try await readLatestQuantity(
                    hkStore, type: type, unit: .bpm, from: midnight, to: now,
                    allowNotDetermined: allowNotDetermined
                )
            } catch { failures.append(error.localizedDescription) }
        }

        var latestHRVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .heartRate) {
            do {
                latestHRVal = try await readLatestQuantity(
                    hkStore, type: type, unit: .bpm, from: midnight, to: now,
                    allowNotDetermined: allowNotDetermined
                )
            } catch { failures.append(error.localizedDescription) }
        }

        return HealthKitActivityMetrics(
            steps: stepsVal,
            activeKcal: energyVal,
            exerciseMinutes: exerciseVal,
            standHours: standVal,
            distanceMeters: distanceVal,
            restingHR: restingHRVal,
            latestHR: latestHRVal
        )
    }

    private static func readableTypes() -> Set<HKObjectType> {
        let candidates: [HKObjectType?] = [
            HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
            HKObjectType.quantityType(forIdentifier: .stepCount),
            HKObjectType.quantityType(forIdentifier: .activeEnergyBurned),
            HKObjectType.quantityType(forIdentifier: .appleExerciseTime),
            HKObjectType.categoryType(forIdentifier: .appleStandHour),
            HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning),
            HKObjectType.quantityType(forIdentifier: .restingHeartRate),
            HKObjectType.quantityType(forIdentifier: .heartRate)
        ]
        return Set(candidates.compactMap { $0 })
    }

    static func pull(authorize: Bool) async -> (String, String) {
        guard HKHealthStore.isHealthDataAvailable(),
              let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            return ("unavailable", "此设备无法读取健康数据")
        }

        let hkStore = HKHealthStore()
        let readTypes = readableTypes()
        if authorize {
            do {
                try await hkStore.requestAuthorization(toShare: [], read: readTypes)
            } catch {
                return ("denied", error.localizedDescription)
            }
        }

        let now = Date()
        let day = Day.key(now)
        let calendar = Day.calendar()
        let midnight = calendar.startOfDay(for: now)
        let sleepWindowStart = calendar.date(byAdding: .hour, value: -6, to: midnight) ?? midnight
        let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now) ?? now
        let allowNotDetermined = !authorize

        var failures = [String]()
        var saved = [String]()
        var protectedItems = [String]()

        do {
            if let sleepMetrics = try await readSleep(
                hkStore,
                type: sleepType,
                from: sleepWindowStart,
                to: min(evening, now),
                allowNotDetermined: allowNotDetermined
            ), sleepMetrics.wakeTime >= midnight {
                let sleepFields: [String: JSONValue] = [
                    "minutes": .number(sleepMetrics.totalMinutes),
                    "deep_minutes": .number(sleepMetrics.deepMinutes),
                    "core_minutes": .number(sleepMetrics.coreMinutes),
                    "rem_minutes": .number(sleepMetrics.remMinutes),
                    "awake_minutes": .number(sleepMetrics.awakeMinutes),
                    "bedtime": .string(formatClock(sleepMetrics.bedtime, calendar: calendar)),
                    "wake_time": .string(formatClock(sleepMetrics.wakeTime, calendar: calendar)),
                    "source": .string("healthkit")
                ]
                do {
                    try ProbeStore.shared.record(.sleep, day: day, fields: sleepFields, daily: true, time: now)
                    saved.append("睡眠")
                } catch JournalError.protectedEntry {
                    protectedItems.append("睡眠")
                }
            }
        } catch {
            failures.append(error.localizedDescription)
        }

        let activityMetrics = await readActivityAndVitals(
            hkStore,
            from: midnight,
            to: now,
            allowNotDetermined: allowNotDetermined,
            failures: &failures
        )

        if activityMetrics.hasAnyValue {
            let activityFields: [String: JSONValue] = [
                "steps": .number(activityMetrics.steps),
                "active_kcal": .number(activityMetrics.activeKcal),
                "exercise_minutes": .number(activityMetrics.exerciseMinutes),
                "stand_hours": .number(activityMetrics.standHours),
                "distance_meters": .number(activityMetrics.distanceMeters),
                "resting_hr": .number(activityMetrics.restingHR),
                "latest_hr": .number(activityMetrics.latestHR),
                "source": .string("healthkit")
            ]
            do {
                try ProbeStore.shared.record(.activity, day: day, fields: activityFields, daily: true, time: now)
                saved.append("活动与体征")
            } catch JournalError.protectedEntry {
                protectedItems.append("活动")
            } catch {
                failures.append(error.localizedDescription)
            }
        }

        if let message = failures.first {
            return ("error", message)
        }
        if !saved.isEmpty && !protectedItems.isEmpty {
            let savedLabel = saved.joined(separator: "、")
            let protectedLabel = protectedItems.joined(separator: "、")
            return ("ok", "已读取\(savedLabel)，保留手工\(protectedLabel)")
        }
        if !saved.isEmpty {
            return ("ok", "已读取" + saved.joined(separator: "和"))
        }
        if !protectedItems.isEmpty {
            let protectedLabel = protectedItems.joined(separator: "、")
            return ("ok", "已保留手工修订的\(protectedLabel)记录")
        }
        return ("ok", "没有可读样本，保留原记录")
    }
}
#endif
