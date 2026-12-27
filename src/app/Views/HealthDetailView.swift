import SwiftUI

/// Secondary HealthKit detail & honest gap-breaking 7/30-day trend view pushed from Tab 1 (`状态`).
struct HealthDetailView: View {
    let date: Date
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme
    @State private var rangeDays = 7
    @State private var metric = "sleep"

    private var dayKey: String { Day.key(date) }
    private var dayEvents: [SyncEvent] { model.journal.byDay[dayKey] ?? [] }
    private var sleepEvent: SyncEvent? { dayEvents.first { $0.fact == .sleep } }
    private var activityEvent: SyncEvent? { dayEvents.first { $0.fact == .activity } }

    private var sleepMinutes: Int? { model.journal.value(.sleep, day: dayKey) }
    private var deepMin: Int? { sleepEvent?.payload["deep_minutes"]?.intValue }
    private var coreMin: Int? { sleepEvent?.payload["core_minutes"]?.intValue }
    private var remMin: Int? { sleepEvent?.payload["rem_minutes"]?.intValue }
    private var awakeMin: Int? { sleepEvent?.payload["awake_minutes"]?.intValue }
    private var bedtime: String? { sleepEvent?.payload["bedtime"]?.stringValue }
    private var wakeTime: String? { sleepEvent?.payload["wake_time"]?.stringValue }

    private var steps: Int? { model.journal.value(.activity, day: dayKey, field: "steps") }
    private var activeKcal: Int? { model.journal.value(.activity, day: dayKey, field: "active_kcal") }
    private var exerciseMin: Int? { model.journal.value(.activity, day: dayKey, field: "exercise_minutes") }
    private var standHours: Int? { activityEvent?.payload["stand_hours"]?.intValue }
    private var distanceMeters: Int? { activityEvent?.payload["distance_meters"]?.intValue }
    private var restingHR: Int? { activityEvent?.payload["resting_hr"]?.intValue }
    private var latestHR: Int? { activityEvent?.payload["latest_hr"]?.intValue }

    private var days: [String] {
        ((1 - rangeDays)...0).map { Day.key(Day.offset($0, from: date)) }
    }

    private func metricValue(_ key: String) -> Int? {
        switch metric {
        case "sleep": model.journal.value(.sleep, day: key)
        case "steps": model.journal.value(.activity, day: key, field: "steps")
        case "active_kcal": model.journal.value(.activity, day: key, field: "active_kcal")
        default: model.journal.value(.activity, day: key, field: "exercise_minutes")
        }
    }

    private func metricFormatted(_ val: Int?) -> String {
        guard let val else { return "未知" }
        switch metric {
        case "sleep": return StatusFormat.duration(val)
        case "steps": return "\(val) 步"
        case "active_kcal": return "\(val) 千卡"
        default: return "\(val) 分钟"
        }
    }

    private var trendStats: (loggedCount: Int, missingCount: Int, loggedAverage: Int?) {
        let vals = days.map(metricValue)
        let present = vals.compactMap { $0 }
        let avg = present.isEmpty ? nil : present.reduce(0, +) / present.count
        return (present.count, vals.count - present.count, avg)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                sleepCard
                activityGrid
                trendCard
                manualActionsCard
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            await model.autoPullHealthIfNeeded(force: true)
        }
        .background(Desk())
        .navigationTitle("睡眠与健康 · \(LedgerFormat.shortDateLabel(dayKey))")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                #if LIFEOS_FULL_TARGET && canImport(HealthKit)
                Button("刷新") {
                    Task { await model.autoPullHealthIfNeeded(force: true) }
                }
                #else
                Button("补录") {
                    model.editor = EditorRoute(fact: .sleep, date: date, event: sleepEvent)
                }
                #endif
            }
        }
    }

    private var sleepCard: some View {
        let stages: [(String, Int, Color)] = [
            ("深睡", deepMin ?? 0, Color(red: 0.25, green: 0.38, blue: 0.74)),
            ("核心", coreMin ?? 0, Ink.blue),
            ("REM", remMin ?? 0, Color(red: 0.25, green: 0.66, blue: 0.68)),
            ("清醒", awakeMin ?? 0, Ink.peach)
        ]
        let nonZero = stages.filter { $0.1 > 0 }
        let total = max(1, nonZero.reduce(0) { $0 + $1.1 })

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("睡眠总览", systemImage: "moon.stars.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(PaperPalette.blueInk(scheme))
                Spacer()
                if let src = sleepEvent?.payload["source"]?.stringValue {
                    Text(src == "healthkit" ? "Apple 健康" : (src == "manual" ? "手工修订（受保护）" : src))
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(PaperPalette.blueInk(scheme).opacity(0.14), in: Capsule())
                        .foregroundStyle(PaperPalette.blueInk(scheme))
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text(StatusFormat.duration(sleepMinutes))
                    .font(.system(size: 36, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer()
                if let bed = bedtime, let wake = wakeTime {
                    Text("\(bed) → \(wake)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if !nonZero.isEmpty {
                GeometryReader { geo in
                    let gapTotal = CGFloat(max(0, nonZero.count - 1)) * 2
                    let usableW = max(1, geo.size.width - gapTotal)
                    HStack(spacing: 2) {
                        ForEach(nonZero, id: \.0) { seg in
                            RoundedRectangle(cornerRadius: 4)
                                .fill(seg.2)
                                .frame(width: max(4, usableW * CGFloat(seg.1) / CGFloat(total)))
                        }
                    }
                }
                .frame(height: 14)

                HStack {
                    stageLegend("深睡", deepMin, Color(red: 0.25, green: 0.38, blue: 0.74))
                    Spacer()
                    stageLegend("核心", coreMin, Ink.blue)
                    Spacer()
                    stageLegend("REM", remMin, Color(red: 0.25, green: 0.66, blue: 0.68))
                    Spacer()
                    stageLegend("清醒", awakeMin, Ink.peach)
                }
            } else {
                Text("佩戴 Apple Watch 睡眠后将自动显示深睡 / 核心 / REM / 清醒分期与入睡醒来时间。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func stageLegend(_ title: String, _ mins: Int?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title).font(.caption2).foregroundStyle(.secondary)
            }
            Text(StatusFormat.compactDuration(mins))
                .font(.caption.weight(.bold).monospacedDigit())
        }
    }

    private var activityGrid: some View {
        let heartText: String = {
            switch (restingHR, latestHR) {
            case let (r?, l?): return "\(r) / \(l)"
            case let (r?, nil): return "静息 \(r)"
            case let (nil, l?): return "最近 \(l)"
            default: return "未知"
            }
        }()
        let heartUnit: String = (restingHR != nil && latestHR != nil) ? "静/近" : ((restingHR != nil || latestHR != nil) ? "bpm" : "")

        return VStack(alignment: .leading, spacing: 10) {
            Text("活动与体征")
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 4)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                vitalTile("步数", steps.map { "\($0)" } ?? "未知", "步", "figure.walk", PaperPalette.sageInk(scheme))
                vitalTile("活动能量", activeKcal.map { "\($0)" } ?? "未知", "千卡", "flame.fill", PaperPalette.accent(scheme))
                vitalTile("锻炼时长", exerciseMin.map { "\($0)" } ?? "未知", "分钟", "figure.run", PaperPalette.blueInk(scheme))
                vitalTile("站立小时", standHours.map { "\($0)" } ?? "未知", "小时", "figure.stand", .secondary)
                if distanceMeters != nil || restingHR != nil || latestHR != nil {
                    let km = distanceMeters.map { String(format: "%.2f", Double($0) / 1000.0) } ?? "未知"
                    vitalTile("步行/跑步距离", km, distanceMeters == nil ? "" : "公里", "point.topleft.down.curvedto.point.bottomright.up", PaperPalette.blueInk(scheme))
                    vitalTile("心率", heartText, heartUnit, "heart.fill", PaperPalette.accent(scheme))
                }
            }
        }
    }

    private func vitalTile(_ title: String, _ value: String, _ unit: String, _ icon: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(tint).font(.caption)
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                if !unit.isEmpty && value != "未知" {
                    Text(unit).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var trendCard: some View {
        let stats = trendStats
        let series = days.map(metricValue)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("诚实趋势", systemImage: "chart.xyaxis.line")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Picker("时段", selection: $rangeDays) {
                    Text("7 日").tag(7)
                    Text("30 日").tag(30)
                }
                .pickerStyle(.segmented)
                .frame(width: 118)
            }

            Picker("指标", selection: $metric) {
                Text("睡眠").tag("sleep")
                Text("步数").tag("steps")
                Text("千卡").tag("active_kcal")
                Text("锻炼").tag("exercise_minutes")
            }
            .pickerStyle(.segmented)

            HStack {
                Text("已记日均：\(metricFormatted(stats.loggedAverage))")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(PaperPalette.accent(scheme))
                Spacer()
                Text("有记录 \(stats.loggedCount) 天 · 空缺 \(stats.missingCount) 天")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HonestGapChart(values: series)
                .frame(height: 128)

            HStack {
                Text(days.first.map(LedgerFormat.shortDateLabel) ?? "")
                Spacer()
                Text(days.last.map(LedgerFormat.shortDateLabel) ?? "")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var manualActionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("手动修订（优先于 Apple 健康，绝不覆盖）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button {
                    model.editor = EditorRoute(fact: .sleep, date: date, event: sleepEvent)
                } label: {
                    Label(sleepEvent == nil ? "补录睡眠" : "修订睡眠", systemImage: "moon.stars")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity).frame(height: 42)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)

                Button {
                    model.editor = EditorRoute(fact: .activity, date: date, event: activityEvent)
                } label: {
                    Label(activityEvent == nil ? "补录活动" : "修订活动", systemImage: "figure.walk")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity).frame(height: 42)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
            #if LIFEOS_FULL_TARGET && canImport(HealthKit)
            Text("最近同步状态：\(model.healthStatus)")
                .font(.caption2)
                .foregroundStyle(.secondary)
            #endif
        }
        .padding(14)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Reusable honest gap-breaking line chart: `nil` points visibly break the stroke and show quiet baseline ticks.
struct HonestGapChart: View {
    let values: [Int?]

    var body: some View {
        Canvas { ctx, size in
            let present = values.compactMap { $0 }
            let floor = Double(min(0, present.min() ?? 0))
            let span = max(1.0, Double(present.max() ?? 1) - floor)
            let padX: CGFloat = 8
            let padY: CGFloat = 10
            let stride = (size.width - padX * 2) / CGFloat(max(1, values.count - 1))
            var prev: CGPoint?
            for (idx, val) in values.enumerated() {
                let x = padX + CGFloat(idx) * stride
                guard let val else {
                    prev = nil
                    let tick = CGRect(x: x - 1, y: size.height - 6, width: 2, height: 4)
                    ctx.fill(Path(tick), with: .color(.secondary.opacity(0.32)))
                    continue
                }
                let norm = CGFloat((Double(val) - floor) / span)
                let pt = CGPoint(x: x, y: size.height - padY - (size.height - padY * 2) * norm)
                if let prev {
                    var line = Path()
                    line.move(to: prev)
                    line.addLine(to: pt)
                    ctx.stroke(line, with: .color(PaperPalette.vermilion), lineWidth: 2.2)
                }
                let dot = CGRect(x: x - 3.2, y: pt.y - 3.2, width: 6.4, height: 6.4)
                ctx.fill(Path(ellipseIn: dot), with: .color(PaperPalette.vermilion))
                prev = pt
            }
        }
        .accessibilityHidden(true)
    }
}
