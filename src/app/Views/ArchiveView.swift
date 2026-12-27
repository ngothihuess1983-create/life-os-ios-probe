import SwiftUI

private struct MonthWallGroup: Identifiable {
    let monthKey: String
    let events: [SyncEvent]
    var id: String { monthKey }
}

/// Tab 3 (`存档`): Light RPG Save-Point Card Stack (switchable title + truly monotonic never-decreasing Order/Build/Curiosity bars)
/// + Monthly Milestone Wall (life stamps + PC-Agent pushed milestones) + Conflicts / Drafts / Hub Data Center.
struct ArchiveView: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var frontCardIndex = 0

    // Monotonic high-water floors ensure sync conflicts, edits, or voiding a typo can NEVER reduce attributes or level.
    @AppStorage("archive.floor.order") private var floorOrder = 0
    @AppStorage("archive.floor.build") private var floorBuild = 0
    @AppStorage("archive.floor.curiosity") private var floorCuriosity = 0
    @AppStorage("archive.floor.level") private var floorLevel = 1

    private var profileEvent: SyncEvent? {
        model.journal.records.first { $0.fact == .profile }
    }

    private var displayName: String {
        let n = profileEvent?.note ?? ""
        return n.isEmpty ? "冒险者" : n
    }

    private var displayTitle: String {
        let t = profileEvent?.payload["category"]?.stringValue ?? ""
        return t.isEmpty ? "秩序记录者" : t
    }

    private var currentMonthPrefix: String {
        String(model.today.prefix(7))
    }

    private var rawAttributes: (order: Int, build: Int, curiosity: Int, level: Int) {
        var recordedDays = Set<String>()
        var buildPoints = 0
        var curiosityPoints = 0
        var distinctTags = Set<String>()

        for ev in model.journal.records where ev.fact != .profile {
            if !ev.businessDate.isEmpty { recordedDays.insert(ev.businessDate) }
            if ev.fact == .milestone {
                buildPoints += 3
            } else if ev.fact == .life {
                let tag = ev.payload["tag"]?.stringValue ?? ev.note
                if tag == "build_project" || tag == "client_visit" || ev.note.contains("项目") || ev.note.contains("客户") {
                    buildPoints += 2
                } else {
                    curiosityPoints += 1
                }
                if !tag.isEmpty { distinctTags.insert(tag) }
            }
        }
        var distinctCategories = Set<String>()
        for entry in model.ledger.entries where !entry.voided {
            recordedDays.insert(entry.businessDate)
            if !entry.category.isEmpty { distinctCategories.insert(entry.category) }
        }

        let order = max(floorOrder, recordedDays.count)
        let build = max(floorBuild, buildPoints)
        let curiosity = max(floorCuriosity, curiosityPoints + distinctTags.count + distinctCategories.count)
        let explicitLevel = profileEvent?.payload["level"]?.intValue ?? 1
        let computedLevel = max(1, 1 + (order + build + curiosity) / 10)
        let level = max(floorLevel, explicitLevel, computedLevel)
        return (order, build, curiosity, level)
    }

    private func latchMonotonicFloors() {
        let current = rawAttributes
        if current.order > floorOrder { floorOrder = current.order }
        if current.build > floorBuild { floorBuild = current.build }
        if current.curiosity > floorCuriosity { floorCuriosity = current.curiosity }
        if current.level > floorLevel { floorLevel = current.level }
    }

    private var milestoneEvents: [SyncEvent] {
        model.journal.records.filter { $0.fact == .milestone || $0.fact == .life }
    }

    private var monthGroups: [MonthWallGroup] {
        let grouped = Dictionary(grouping: milestoneEvents) { ev in
            String(ev.businessDate.prefix(7))
        }
        return grouped.keys.sorted(by: >).map { key in
            MonthWallGroup(monthKey: key.isEmpty ? "未标日期" : key, events: grouped[key] ?? [])
        }
    }

    private var thisMonthCount: Int {
        milestoneEvents.filter { $0.businessDate.hasPrefix(currentMonthPrefix) }.count
    }

    private var pendingAttentionCount: Int {
        model.journal.drafts.count + model.journal.conflicts.count
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                savePointCardStack
                dataCenterStrip
                milestoneWallSection
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
        .background(Desk())
        .navigationTitle("存档")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink { SettingsPage(hub: model.hub) } label: {
                    Image(systemName: "gearshape").accessibilityLabel("设置与同步")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("记一条里程碑", systemImage: "flag") {
                        model.editor = EditorRoute(fact: .milestone, date: Date())
                    }
                    Button("写一条生活记事", systemImage: "pencil.line") {
                        model.editor = EditorRoute(fact: .life, date: Date())
                    }
                    Button("编辑角色与称号", systemImage: "person.crop.circle") {
                        model.editor = EditorRoute(fact: .profile, date: Date(), event: profileEvent)
                    }
                } label: {
                    Image(systemName: "plus").accessibilityLabel("新增存档")
                }
            }
        }
        .onAppear { latchMonotonicFloors() }
        .onChange(of: model.journal.records.count) { _, _ in latchMonotonicFloors() }
        .onChange(of: model.ledger.entries.count) { _, _ in latchMonotonicFloors() }
    }

    private var savePointCardStack: some View {
        let stats = rawAttributes
        let cards = [0, 1]
        let ordered = cards.filter { $0 != frontCardIndex } + [frontCardIndex]

        return ZStack(alignment: .top) {
            ForEach(Array(ordered.enumerated()), id: \.element) { stackIdx, cardId in
                let isFront = stackIdx == ordered.count - 1
                Group {
                    if cardId == 0 {
                        characterSaveCard(stats: stats, isFront: isFront)
                    } else {
                        monthlyProgressCard(stats: stats, isFront: isFront)
                    }
                }
                .offset(y: CGFloat(stackIdx) * 28)
                .scaleEffect(isFront ? 1.0 : 0.95)
                .zIndex(Double(stackIdx))
                .onTapGesture {
                    withAnimation(reduce ? nil : .spring(duration: 0.4, bounce: 0.2)) {
                        frontCardIndex = (frontCardIndex + 1) % 2
                    }
                }
            }
        }
        .frame(height: 248)
        .sensoryFeedback(.selection, trigger: frontCardIndex)
    }

    private func characterSaveCard(stats: (order: Int, build: Int, curiosity: Int, level: Int), isFront: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("SAVE POINT · LV.\(stats.level)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.68))
                    HStack(spacing: 8) {
                        Text(displayName)
                            .font(.title2.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(.white)
                        Text(displayTitle)
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(PaperPalette.vermilion.opacity(0.88), in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
                Spacer(minLength: 4)
                Button {
                    model.editor = EditorRoute(fact: .profile, date: Date(), event: profileEvent)
                } label: {
                    Text("换称号")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(.white.opacity(0.14), in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
            }

            VStack(spacing: 9) {
                attributeBar("有序", value: stats.order, color: Ink.blue)
                attributeBar("建造", value: stats.build, color: PaperPalette.vermilionDark)
                attributeBar("好奇", value: stats.curiosity, color: Ink.leaf)
            }

            HStack {
                Text("只增不减 · 漏记绝不倒扣")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.58))
                Spacer()
                Text("点卡片翻页")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(20)
        .frame(height: 214)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(red: 0.19, green: 0.16, blue: 0.14), Color(red: 0.11, green: 0.095, blue: 0.085)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(0.16), lineWidth: 1))
                .shadow(color: .black.opacity(isFront ? 0.25 : 0.12), radius: isFront ? 14 : 6, y: isFront ? 8 : 3)
        )
    }

    private func monthlyProgressCard(stats: (order: Int, build: Int, curiosity: Int, level: Int), isFront: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("\(currentMonthPrefix) 战绩摘要")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(PaperPalette.accent(scheme))
                Spacer()
                Text("点卡片切回角色卡")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("本月足迹").font(.caption2).foregroundStyle(.secondary)
                    Text("\(thisMonthCount)")
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.65)
                }
                Spacer()
                VStack(alignment: .leading, spacing: 3) {
                    Text("累计记录日").font(.caption2).foregroundStyle(.secondary)
                    Text("\(stats.order)")
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.65)
                }
                Spacer()
                VStack(alignment: .leading, spacing: 3) {
                    Text("总账单票根").font(.caption2).foregroundStyle(.secondary)
                    Text("\(model.ledger.entries.filter { !$0.voided }.count)")
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.65)
                }
            }

            Spacer()

            Text("生活印记与电脑端推送的里程碑都会沉淀在这里，随时翻看你走过的路。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(20)
        .frame(height: 214)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(PaperPalette.cardSurface(scheme))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(scheme == .dark ? 0.1 : 0.8), lineWidth: 1))
                .shadow(color: .black.opacity(isFront ? 0.16 : 0.08), radius: isFront ? 12 : 6, y: isFront ? 7 : 3)
        )
    }

    private func attributeBar(_ title: String, value: Int, color: Color) -> some View {
        let milestones = [10, 25, 50, 100, 200, 500, 1000]
        let target = milestones.first { value < $0 } ?? ((value / 500 + 1) * 500)
        let progress = min(1.0, Double(value) / Double(max(1, target)))
        return HStack(spacing: 10) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.86))
                .frame(width: 34, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14))
                    Capsule().fill(color).frame(width: value == 0 ? 0 : max(8, geo.size.width * CGFloat(progress)))
                }
            }
            .frame(height: 7)
            Text("\(value)/\(target)")
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.86))
                .frame(width: 52, alignment: .trailing)
        }
    }

    private var dataCenterStrip: some View {
        VStack(spacing: 10) {
            NavigationLink {
                LibraryPage()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "books.vertical.fill")
                        .foregroundStyle(PaperPalette.accent(scheme))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("全部档案、待核对与版本历史")
                            .font(.subheadline.weight(.semibold))
                        Text("含多端冲突合并与作废追溯")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if pendingAttentionCount > 0 {
                        Text("\(pendingAttentionCount) 待处理")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(PaperPalette.accent(scheme), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var milestoneWallSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("月度战绩墙", systemImage: "flag.2.crossed")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text("共 \(milestoneEvents.count) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if monthGroups.isEmpty {
                VStack(spacing: 10) {
                    Text("还没有沉淀下战绩或生活印记")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("在「状态」页点一枚今日印记，或在这里记一条里程碑，就会出现在战绩墙。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ForEach(monthGroups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.monthKey)
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)

                        ForEach(group.events) { ev in
                            let isMilestone = ev.fact == .milestone
                            let isPC = ev.originId != model.db.originId
                            let badgeColor = isMilestone ? PaperPalette.accent(scheme) : PaperPalette.blueInk(scheme)
                            Button {
                                if let fact = ev.fact {
                                    let clampedDate = min(Day.date(ev.businessDate) ?? Date(), Date())
                                    model.editor = EditorRoute(
                                        fact: fact,
                                        date: clampedDate,
                                        event: ev
                                    )
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(badgeColor.opacity(0.16))
                                            .frame(width: 36, height: 36)
                                        Image(systemName: isMilestone ? "flag.fill" : "seal.fill")
                                            .font(.subheadline)
                                            .foregroundStyle(badgeColor)
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(ev.note.isEmpty ? (ev.fact?.title ?? "记录") : ev.note)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(2)
                                        Text(ev.businessDate)
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(isPC ? "电脑推送" : (isMilestone ? "里程碑" : "印记"))
                                        .font(.system(size: 10, weight: .bold, design: .rounded))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(badgeColor.opacity(0.82), lineWidth: 1))
                                        .foregroundStyle(badgeColor)
                                        .rotationEffect(.degrees(-6))
                                        .layoutPriority(1)
                                }
                                .padding(12)
                                .background(PaperPalette.cardSurface(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(PaperPalette.drawerSurface(scheme), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(scheme == .dark ? 0.08 : 0.72), lineWidth: 1))
    }
}
