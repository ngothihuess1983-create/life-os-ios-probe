import Foundation
#if LIFEOS_FULL_TARGET && canImport(HealthKit)
import HealthKit

private struct HealthKitSleepMetrics: Sendable {
    let totalMinutes: Int
    let deepMinutes: Int?
    let coreMinutes: Int?
    let remMinutes: Int?
    let awakeMinutes: Int?
    let bedtime: String?
    let wakeTime: String?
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

    // Merges concurrent Watch/iPhone intervals clamped to [windowStart, windowEnd] and returns total seconds.
    private static func mergedDuration(
        _ rawIntervals: [(Date, Date)],
        clampedTo windowStart: Date,
        end windowEnd: Date
    ) -> TimeInterval {
        let clipped = rawIntervals.compactMap { pair -> (Date, Date)? in
            let s = max(pair.0, windowStart)
            let e = min(pair.1, windowEnd)
            return e > s ? (s, e) : nil
        }.sorted { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            return lhs.1 < rhs.1
        }
        guard !clipped.isEmpty else { return 0 }
        var cursor = clipped[0].0
        var total = 0.0
        for (start, end) in clipped {
            let effectiveStart = max(cursor, start)
            if end > effectiveStart {
                total += end.timeIntervalSince(effectiveStart)
                cursor = end
            }
        }
        return total
    }

    private static func roundedMinutes(_ seconds: TimeInterval) -> Int? {
        guard seconds > 0 else { return nil }
        let mins = Int((seconds / 60.0).rounded())
        return mins > 0 ? mins : nil
    }

    // Sleep is attributed to the wake date (18:00 previous day through now).
    // Merges overlapping Watch/iPhone samples and computes Watch stage breakdowns + bedtime/wake_time.
    private static func readSleep(
        _ hkStore: HKHealthStore,
        type: HKCategoryType,
        from start: Date,
        to end: Date,
        allowNotDetermined: Bool
    ) async throws -> HealthKitSleepMetrics? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let calendar = Day.calendar()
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

                let rawSamples = (samples as? [HKCategorySample] ?? [])
                    .filter { $0.endDate > start && $0.startDate < end && $0.endDate <= end }

                let deepRaw = HKCategoryValueSleepAnalysis.asleepDeep.rawValue
                let coreRaw = HKCategoryValueSleepAnalysis.asleepCore.rawValue
                let remRaw = HKCategoryValueSleepAnalysis.asleepREM.rawValue
                let unspecifiedRaw = HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue
                let awakeRaw = HKCategoryValueSleepAnalysis.awake.rawValue
                let asleepSet: Set<Int> = [unspecifiedRaw, coreRaw, deepRaw, remRaw]

                var allAsleep: [(Date, Date)] = []
                var deepIntervals: [(Date, Date)] = []
                var coreIntervals: [(Date, Date)] = []
                var remIntervals: [(Date, Date)] = []
                var awakeIntervals: [(Date, Date)] = []

                for sample in rawSamples {
                    let pair = (sample.startDate, sample.endDate)
                    if asleepSet.contains(sample.value) {
                        allAsleep.append(pair)
                    }
                    switch sample.value {
                    case deepRaw: deepIntervals.append(pair)
                    case coreRaw: coreIntervals.append(pair)
                    case remRaw: remIntervals.append(pair)
                    case awakeRaw: awakeIntervals.append(pair)
                    default: break
                    }
                }

                let totalSeconds = Self.mergedDuration(allAsleep, clampedTo: start, end: end)
                guard let totalMinutes = Self.roundedMinutes(totalSeconds) else {
                    continuation.resume(returning: nil)
                    return
                }

                let clippedAsleep = allAsleep.compactMap { pair -> (Date, Date)? in
                    let s = max(pair.0, start)
                    let e = min(pair.1, end)
                    return e > s ? (s, e) : nil
                }
                let earliestStart = clippedAsleep.map(\.0).min()
                let latestEnd = clippedAsleep.map(\.1).max()

                let deepMinutes = Self.roundedMinutes(Self.mergedDuration(deepIntervals, clampedTo: start, end: end))
                let coreMinutes = Self.roundedMinutes(Self.mergedDuration(coreIntervals, clampedTo: start, end: end))
                let remMinutes = Self.roundedMinutes(Self.mergedDuration(remIntervals, clampedTo: start, end: end))

                let awakeMinutes: Int?
                if let spanStart = earliestStart, let spanEnd = latestEnd, spanEnd > spanStart {
                    awakeMinutes = Self.roundedMinutes(
                        Self.mergedDuration(awakeIntervals, clampedTo: spanStart, end: spanEnd)
                    )
                } else {
                    awakeMinutes = nil
                }

                let bedtime = earliestStart.map { Self.formatClock($0, calendar: calendar) }
                let wakeTime = latestEnd.map { Self.formatClock($0, calendar: calendar) }

                continuation.resume(returning: HealthKitSleepMetrics(
                    totalMinutes: totalMinutes,
                    deepMinutes: deepMinutes,
                    coreMinutes: coreMinutes,
                    remMinutes: remMinutes,
                    awakeMinutes: awakeMinutes,
                    bedtime: bedtime,
                    wakeTime: wakeTime
                ))
            }
            hkStore.execute(query)
        }
    }

    private static func readCumulativeSum(
        _ hkStore: HKHealthStore,
        type: HKQuantityType,
        unit: HKUnit,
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
                let value = stats?.sumQuantity()?.doubleValue(for: unit)
                continuation.resume(returning: value.flatMap { Int(exactly: $0.rounded()) })
            }
            hkStore.execute(query)
        }
    }

    private static func readStandHours(
        _ hkStore: HKHealthStore,
        hourType: HKCategoryType?,
        timeType: HKQuantityType?,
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
                    var stoodHourSlots = Set<Int>()
                    for sample in categorySamples where sample.value == stoodValue {
                        let hourSlot = calendar.component(.hour, from: sample.startDate)
                        stoodHourSlots.insert(hourSlot)
                    }
                    continuation.resume(returning: stoodHourSlots.isEmpty ? nil : stoodHourSlots.count)
                }
                hkStore.execute(query)
            }
            if let counted { return counted }
        }

        if let timeType {
            if let standMinutes = try await readCumulativeSum(
                hkStore,
                type: timeType,
                unit: .minute(),
                from: start,
                to: end,
                allowNotDetermined: allowNotDetermined
            ), standMinutes > 0 {
                // Only convert stand time to hours when Watch stand-hour category samples are unavailable.
                return max(1, standMinutes / 60)
            }
        }
        return nil
    }

    private static func readLatestQuantity(
        _ hkStore: HKHealthStore,
        type: HKQuantityType,
        unit: HKUnit,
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
                let value = latest.quantity.doubleValue(for: unit)
                continuation.resume(returning: Int(exactly: value.rounded()))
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
        let bpmUnit = HKUnit.count().unitDivided(by: .minute())

        var stepsVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .stepCount) {
            do {
                stepsVal = try await readCumulativeSum(
                    hkStore, type: type, unit: .count(), from: midnight, to: now,
                    allowNotDetermined: allowNotDetermined
                )
            } catch { failures.append(error.localizedDescription) }
        }

        var energyVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) {
            do {
                energyVal = try await readCumulativeSum(
                    hkStore, type: type, unit: .kilocalorie(), from: midnight, to: now,
                    allowNotDetermined: allowNotDetermined
                )
            } catch { failures.append(error.localizedDescription) }
        }

        var exerciseVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .appleExerciseTime) {
            do {
                exerciseVal = try await readCumulativeSum(
                    hkStore, type: type, unit: .minute(), from: midnight, to: now,
                    allowNotDetermined: allowNotDetermined
                )
            } catch { failures.append(error.localizedDescription) }
        }

        var standVal: Int?
        do {
            standVal = try await readStandHours(
                hkStore,
                hourType: HKObjectType.categoryType(forIdentifier: .appleStandHour),
                timeType: HKObjectType.quantityType(forIdentifier: .appleStandTime),
                from: midnight,
                to: now,
                allowNotDetermined: allowNotDetermined
            )
        } catch { failures.append(error.localizedDescription) }

        var distanceVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning) {
            do {
                distanceVal = try await readCumulativeSum(
                    hkStore, type: type, unit: .meter(), from: midnight, to: now,
                    allowNotDetermined: allowNotDetermined
                )
            } catch { failures.append(error.localizedDescription) }
        }

        var restingHRVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .restingHeartRate) {
            do {
                restingHRVal = try await readLatestQuantity(
                    hkStore, type: type, unit: bpmUnit, from: midnight, to: now,
                    allowNotDetermined: allowNotDetermined
                )
            } catch { failures.append(error.localizedDescription) }
        }

        var latestHRVal: Int?
        if let type = HKObjectType.quantityType(forIdentifier: .heartRate) {
            do {
                latestHRVal = try await readLatestQuantity(
                    hkStore, type: type, unit: bpmUnit, from: midnight, to: now,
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
            HKObjectType.quantityType(forIdentifier: .appleStandTime),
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
        let allowNotDetermined = !authorize

        var failures = [String]()
        var saved = [String]()
        var protectedItems = [String]()

        do {
            if let sleepMetrics = try await readSleep(
                hkStore,
                type: sleepType,
                from: sleepWindowStart,
                to: now,
                allowNotDetermined: allowNotDetermined
            ) {
                let sleepFields: [String: JSONValue] = [
                    "minutes": .number(sleepMetrics.totalMinutes),
                    "deep_minutes": .number(sleepMetrics.deepMinutes),
                    "core_minutes": .number(sleepMetrics.coreMinutes),
                    "rem_minutes": .number(sleepMetrics.remMinutes),
                    "awake_minutes": .number(sleepMetrics.awakeMinutes),
                    "bedtime": sleepMetrics.bedtime.map { .string($0) } ?? .null,
                    "wake_time": sleepMetrics.wakeTime.map { .string($0) } ?? .null,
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
