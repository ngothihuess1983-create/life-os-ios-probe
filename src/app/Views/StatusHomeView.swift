import SwiftUI

struct LifeStampPreset: Identifiable, Hashable, Sendable {
    let key: String
    let title: String
    let icon: String
    let tintHex: String
    var id: String { key }
}

enum LifeStampCatalog {
    static let presets: [LifeStampPreset] = [
        LifeStampPreset(key: "client_visit", title: "跑了客户上门", icon: "briefcase.fill", tintHex: "#B54A2E"),
        LifeStampPreset(key: "build_project", title: "折腾项目", icon: "hammer.fill", tintHex: "#2F5E8E"),
        LifeStampPreset(key: "coop_gaming", title: "朋友开黑", icon: "gamecontroller.fill", tintHex: "#5B4A8A"),
        LifeStampPreset(key: "solo_lol", title: "独处LOL", icon: "headphones", tintHex: "#396A6D"),
        LifeStampPreset(key: "good_meal", title: "好好吃饭", icon: "fork.knife", tintHex: "#C1742A"),
        LifeStampPreset(key: "milk_tea", title: "喝奶茶", icon: "cup.and.saucer.fill", tintHex: "#9A6342"),
        LifeStampPreset(key: "anime", title: "看番", icon: "tv.fill", tintHex: "#B04E6B"),
        LifeStampPreset(key: "good_sleep", title: "睡了个好觉", icon: "moon.stars.fill", tintHex: "#3C6E52")
    ]
}

enum StatusFocus: Int, CaseIterable, Identifiable {
    case health = 0
    case smoke = 1
    case mindScreen = 2
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .health: "睡眠与活动"
        case .smoke: "今日抽烟"
        case .mindScreen: "心情与屏幕"
        }
    }
}

enum StatusFormat {
    static func duration(_ minutes: Int?) -> String {
        guard let minutes else { return "未知" }
        if minutes == 0 { return "0 分钟" }
        let h = minutes / 60
        let m = minutes % 60
        if h == 0 { return "\(m) 分钟" }
        if m == 0 { return "\(h) 小时" }
        return "\(h)小时\(m)分"
    }

    static func compactDuration(_ minutes: Int?) -> String {
        guard let minutes else { return "—" }
        let h = minutes / 60
        let m = minutes % 60
        if h == 0 { return "\(m)m" }
        let padded = m < 10 ? "0\(m)" : "\(m)"
        return "\(h)h\(padded)m"
    }

    static func moodLabel(_ score: Int?) -> String {
        guard let score else { return "未知" }
        switch score {
        case 1: return "1 · 低谷"
        case 2: return "2 · 偏累"
        case 3: return "3 · 平稳"
        case 4: return "4 · 不错"
        case 5: return "5 · 很棒"
        default: return "\(score) / 5"
        }
    }
}

/// Calm, uncrowded Tab 1 (`状态`): auto HealthKit summary + in-page auth banner + tactile 3-ticket fan + `/grill-me` Life Stamp drawer.
struct StatusHomeView: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("healthKitAuthRequested") private var healthAuthRequested = false

    @State private var date = Date()
    @State private var focus: StatusFocus = .health
    @State private var fanned = false
    @GestureState private var dragX: CGFloat = 0
    @State private var smokeTick = 0
    @State private var stampTick = 0
    @State private var stampToUndo: SyncEvent?
    @State private var pendingStampKeys: Set<String> = []
    @State private var moodBusy = false

    private var dayKey: String { Day.key(date) }
    private var dayEvents: [SyncEvent] { model.journal.byDay[dayKey] ?? [] }

    private var sleepMinutes: Int? { model.journal.value(.sleep, day: dayKey) }
    private var steps: Int? { model.journal.value(.activity, day: dayKey, field: "steps") }
    private var activeKcal: Int? { model.journal.value(.activity, day: dayKey, field: "active_kcal") }
    private var exerciseMin: Int? { model.journal.value(.activity, day: dayKey, field: "exercise_minutes") }
    private var smokeCount: Int? { model.journal.value(.smoke, day: dayKey) }
    private var moodScore: Int? { model.journal.value(.mood, day: dayKey) }
    private var screenMinutes: Int? { model.journal.value(.screen, day: dayKey) }

    private var latestSleepEvent: SyncEvent? { dayEvents.first { $0.fact == .sleep } }
    private var latestMoodEvent: SyncEvent? { dayEvents.first { $0.fact == .mood } }
    private var todayLifeEvents: [SyncEvent] { dayEvents.filter { $0.fact == .life } }

    /// Only true when real HealthKit-sourced samples arrived today (manual entries never suppress the HealthKit auth prompt).
    private var hasHealthKitDataToday: Bool {
        dayEvents.contains {
            ($0.fact == .sleep || $0.fact == .activity)
                && $0.payload["source"]?.stringValue == "healthkit"
        }
    }

    private func matchingStampEvent(for preset: LifeStampPreset) -> SyncEvent? {
        todayLifeEvents.first { ev in
            ev.payload["tag"]?.stringValue == preset.key || ev.note == preset.title
        }
    }

    private func shiftFocus(_ delta: Int) {
        let all = StatusFocus.allCases
        let idx = all.firstIndex(of: focus) ?? 0
        withAnimation(reduce ? nil : .spring(duration: 0.36, bounce: 0.2)) {
            focus = all[(idx + delta + all.count) % all.count]
        }
    }

    private func neighbor(_ delta: Int) -> StatusFocus {
        let all = StatusFocus.allCases
        let idx = all.firstIndex(of: focus) ?? 0
        return all[(idx + delta + all.count) % all.count]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                DateRuler(date: $date)

                if Day.allowsYesterday(Date()) {
                    midnightBanner
                }

                #if LIFEOS_FULL_TARGET && canImport(HealthKit)
                if !healthAuthRequested && !hasHealthKitDataToday {
                    healthAuthBanner
                } else if !hasHealthKitDataToday {
                    healthRetryStrip
                }
                #endif

                statusTicketFan

                quickActionStrip

                lifeStampDrawer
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
        .navigationTitle("状态")
        .toolbar {
            #if LIFEOS_FULL_TARGET && canImport(HealthKit)
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    Task { await model.autoPullHealthIfNeeded(force: true) }
                } label: {
                    Image(systemName: "heart.text.square")
                        .accessibilityLabel("同步 Apple 健康")
                }
            }
            #endif
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { SettingsPage(hub: model.hub) } label: {
                    Image(systemName: "gearshape").accessibilityLabel("设置")
                }
            }
        }
        .task {
            await model.autoPullHealthIfNeeded(force: false)
        }
        .onChange(of: model.today) { old, _ in
            if Day.key(date) == old { date = Date() }
        }
        .onChange(of: dayKey) { _, _ in
            pendingStampKeys.removeAll()
            moodBusy = false
        }
        .onChange(of: model.journalRevision) { _, _ in
            pendingStampKeys.removeAll()
            moodBusy = false
        }
        .confirmationDialog("已盖下这个印记", isPresented: Binding(
            get: { stampToUndo != nil },
            set: { if !$0 { stampToUndo = nil } }
        ), presenting: stampToUndo) { event in
            Button("撤销今日此印记", role: .destructive) {
                model.voidJournalEvent(event)
                stampToUndo = nil
            }
            Button("编辑印记备注") {
                model.editor = EditorRoute(fact: .life, date: date, event: event)
                stampToUndo = nil
            }
        } message: { event in
            Text("\(event.businessDate) · \(event.note)")
        }
    }

    private var midnightBanner: some View {
        let cal = Day.calendar()
        let isToday = cal.isDateInToday(date)
        let isYesterday = cal.isDateInYesterday(date)
        let text: String = isToday
            ? "凌晨时段 · 当前默认归属今天"
            : (isYesterday ? "凌晨时段 · 当前已归属昨天 (\(dayKey))" : "凌晨时段 · 当前查看 \(dayKey)")
        return HStack(spacing: 8) {
            Image(systemName: "moon.zzz")
                .font(.caption.weight(.bold))
                .foregroundStyle(PaperPalette.accent(scheme))
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer()
            Button(isToday ? "改算昨天" : "切回今天") {
                withAnimation(reduce ? nil : .snappy) {
                    date = isToday ? Day.offset(-1, from: Date()) : Date()
                }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(PaperPalette.accent(scheme))
            .layoutPriority(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    #if LIFEOS_FULL_TARGET && canImport(HealthKit)
    private var healthAuthBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(PaperPalette.accent(scheme).opacity(0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: "heart.fill")
                        .foregroundStyle(PaperPalette.accent(scheme))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动同步 Apple 健康与 Watch")
                        .font(.subheadline.weight(.bold))
                    Text("只读睡眠分期、步数、活动千卡、锻炼、站立与心率，回到前台自动更新。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                Task { _ = await model.health(authorize: true) }
            } label: {
                Label(model.healthBusy ? "正在同步健康数据…" : "连接 Apple 健康", systemImage: "checkmark.shield")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .disabled(model.healthBusy)
        }
        .padding(14)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(scheme == .dark ? 0.08 : 0.72), lineWidth: 1))
        .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.06), radius: 8, y: 3)
    }

    private var healthRetryStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "heart.text.square")
                .font(.caption.weight(.bold))
                .foregroundStyle(PaperPalette.blueInk(scheme))
            Text("Apple 健康：\(model.healthStatus)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button(model.healthBusy ? "同步中…" : "重新授权/读取") {
                Task { _ = await model.health(authorize: true) }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(PaperPalette.accent(scheme))
            .disabled(model.healthBusy)
            .layoutPriority(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    #endif

    private func backSummary(for mode: StatusFocus) -> (title: String, value: String, tint: Color) {
        switch mode {
        case .health:
            return ("睡眠与活动", StatusFormat.compactDuration(sleepMinutes), Ink.blue)
        case .smoke:
            return ("抽烟", smokeCount.map { "\($0) 支" } ?? "—", Ink.peach)
        case .mindScreen:
            return ("心情/屏幕", screenMinutes.map { StatusFormat.compactDuration($0) } ?? (moodScore.map { "\($0)/5" } ?? "—"), Ink.leaf)
        }
    }

    private var statusTicketFan: some View {
        let left = backSummary(for: neighbor(-1))
        let right = backSummary(for: neighbor(1))

        return VStack(spacing: 14) {
            GeometryReader { geo in
                let fanShift = min(18, max(10, geo.size.width * 0.045))
                let sideInset = max(34, geo.size.width * 0.095)
                let cardWidth = max(204, geo.size.width - sideInset * 2)

                ZStack {
                    StatusBackCard(title: left.title, value: left.value, tint: left.tint)
                        .frame(width: cardWidth, height: 242)
                        .rotationEffect(.degrees(fanned ? -7 : 0), anchor: .bottom)
                        .offset(x: (fanned ? -fanShift : 0) + dragX * 0.22, y: 10)
                        .onTapGesture { shiftFocus(-1) }

                    StatusBackCard(title: right.title, value: right.value, tint: right.tint)
                        .frame(width: cardWidth, height: 242)
                        .rotationEffect(.degrees(fanned ? 7 : 0), anchor: .bottom)
                        .offset(x: (fanned ? fanShift : 0) + dragX * 0.22, y: 10)
                        .onTapGesture { shiftFocus(1) }

                    activeStatusCard
                        .frame(width: cardWidth, height: 256)
                        .offset(x: dragX)
                        .rotationEffect(.degrees(Double(dragX) * 0.03), anchor: .bottom)
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 22)
                                .updating($dragX) { value, state, _ in
                                    if abs(value.translation.width) > abs(value.translation.height) * 1.4 {
                                        state = max(-68, min(68, value.translation.width * 0.65))
                                    }
                                }
                                .onEnded { value in
                                    if abs(value.translation.width) > abs(value.translation.height) * 1.2 {
                                        if value.translation.width < -42 {
                                            shiftFocus(1)
                                        } else if value.translation.width > 42 {
                                            shiftFocus(-1)
                                        }
                                    }
                                }
                        )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 278)
            .onAppear {
                withAnimation(reduce ? nil : .spring(duration: 0.48, bounce: 0.18)) { fanned = true }
            }
            .sensoryFeedback(.selection, trigger: focus)

            HStack(spacing: 6) {
                ForEach(StatusFocus.allCases) { item in
                    Button {
                        withAnimation(reduce ? nil : .spring(duration: 0.32, bounce: 0.18)) { focus = item }
                    } label: {
                        Text(item.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(item == focus ? PaperPalette.accent(scheme).opacity(0.16) : .clear, in: Capsule())
                            .foregroundStyle(item == focus ? PaperPalette.accent(scheme) : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .lens()
        }
    }

    @ViewBuilder
    private var activeStatusCard: some View {
        switch focus {
        case .health:
            NavigationLink {
                HealthDetailView(date: date)
            } label: {
                let isHK = latestSleepEvent?.payload["source"]?.stringValue == "healthkit"
                let stepStr = steps.map { "\($0) 步" } ?? "步数未知"
                let kcalStr = activeKcal.map { "\($0) 千卡" } ?? "活动未知"
                TicketFace(
                    title: "睡眠与活动",
                    icon: "moon.stars",
                    value: StatusFormat.duration(sleepMinutes),
                    foot: "\(stepStr) · \(kcalStr)",
                    tint: Ink.blue
                )
                .overlay(alignment: .topTrailing) {
                    Text(isHK ? "HK" : "体征")
                        .font(.caption2.bold()).tracking(1.1)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1.4))
                        .foregroundStyle(PaperPalette.blueInk(scheme))
                        .rotationEffect(.degrees(10))
                        .padding(18)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)

        case .smoke:
            NavigationLink {
                Detail(fact: .smoke, date: date)
            } label: {
                TicketFace(
                    title: "今日抽烟",
                    icon: "flame",
                    value: Fact.smoke.display(smokeCount),
                    foot: "点按看明细与 7/30 日趋势",
                    tint: Ink.peach
                )
                .overlay(alignment: .topTrailing) {
                    Text("实录")
                        .font(.caption2.bold()).tracking(1.1)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1.4))
                        .foregroundStyle(PaperPalette.accent(scheme))
                        .rotationEffect(.degrees(10))
                        .padding(18)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)

        case .mindScreen:
            NavigationLink {
                Detail(fact: .screen, date: date)
            } label: {
                TicketFace(
                    title: "屏幕与心情",
                    icon: "iphone",
                    value: StatusFormat.duration(screenMinutes),
                    foot: "心情：\(StatusFormat.moodLabel(moodScore))",
                    tint: Ink.leaf
                )
                .overlay(alignment: .topTrailing) {
                    Text("OCR")
                        .font(.caption2.bold()).tracking(1.1)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1.4))
                        .foregroundStyle(PaperPalette.sageInk(scheme))
                        .rotationEffect(.degrees(-9))
                        .padding(18)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var quickActionStrip: some View {
        HStack(spacing: 10) {
            Button {
                smokeTick += 1
                model.quickAddSmoke(on: date)
            } label: {
                Label("记烟 +1", systemImage: "flame.fill")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .sensoryFeedback(.impact(weight: .medium), trigger: smokeTick)

            ScreenshotButton(fact: .screen, date: date)
        }
    }

    private var lifeStampDrawer: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("今日印记", systemImage: "seal")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text(todayLifeEvents.isEmpty ? "点一枚盖章留痕" : "已盖 \(todayLifeEvents.count) 枚")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) {
                ForEach(LifeStampCatalog.presets) { preset in
                    let existing = matchingStampEvent(for: preset)
                    let stamped = existing != nil || pendingStampKeys.contains(preset.key)
                    let tint = PaperPalette.adaptiveTint(hex: preset.tintHex, scheme: scheme)
                    Button {
                        if let existing {
                            stampToUndo = existing
                        } else if !pendingStampKeys.contains(preset.key) {
                            pendingStampKeys.insert(preset.key)
                            stampTick += 1
                            if model.addLifeStamp(preset, on: date) != nil {
                                pendingStampKeys.remove(preset.key)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: stamped ? "checkmark.seal.fill" : preset.icon)
                                .font(.caption.weight(.bold))
                            Text(preset.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(
                            stamped ? tint.opacity(0.18) : PaperPalette.cardSurface(scheme),
                            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .stroke(stamped ? tint.opacity(0.85) : .secondary.opacity(0.14),
                                        style: StrokeStyle(lineWidth: stamped ? 1.4 : 1, dash: stamped ? [] : [4, 3]))
                        )
                        .foregroundStyle(stamped ? tint : Color.primary)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    model.editor = EditorRoute(fact: .life, date: date)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                        Text("自定义记事")
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .sensoryFeedback(.impact(weight: .light), trigger: stampTick)

            Divider().opacity(0.3)

            // Calm 1-5 mood selector strip with direct link to Mood detail & trends
            HStack(spacing: 6) {
                NavigationLink {
                    Detail(fact: .mood, date: date)
                } label: {
                    HStack(spacing: 3) {
                        Text("今日心情")
                            .font(.caption.weight(.bold))
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer()
                ForEach(1...5, id: \.self) { score in
                    let active = moodScore == score
                    Button {
                        guard !moodBusy, moodScore != score else { return }
                        moodBusy = true
                        stampTick += 1
                        if model.setQuickMood(score, on: date, replacing: latestMoodEvent) != nil {
                            moodBusy = false
                        }
                    } label: {
                        Text("\(score)")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .frame(width: 34, height: 32)
                            .background(active ? PaperPalette.accent(scheme) : PaperPalette.cardSurface(scheme), in: Circle())
                            .foregroundStyle(active ? .white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(moodBusy)
                    .accessibilityLabel("心情 \(score) 分")
                }
            }
        }
        .padding(16)
        .background(PaperPalette.drawerSurface(scheme), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(scheme == .dark ? 0.08 : 0.72), lineWidth: 1))
        .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.07), radius: 12, y: 4)
    }
}

private struct StatusBackCard: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        ZStack(alignment: .top) {
            TicketStock(tint: tint)
            HStack {
                Text(title).font(.caption2.weight(.bold)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(value).font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
        }
    }
}
