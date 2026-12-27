import SwiftUI

private struct Trace: View {
    let values: [Int?]

    var body: some View {
        Canvas { context, size in
            let points = values.compactMap { $0 }
            let floor = Double(min(0, points.min() ?? 0))
            let span = max(1, Double(points.max() ?? 1) - floor)
            let stride = (size.width - 12) / CGFloat(max(1, values.count - 1))
            var previous: CGPoint?
            for (index, value) in values.enumerated() {
                let x = 6 + CGFloat(index) * stride
                guard let value else {
                    previous = nil
                    let mark = CGRect(x: x - 1, y: size.height - 6, width: 2, height: 4)
                    context.fill(Path(mark), with: .color(.secondary.opacity(0.36)))
                    continue
                }
                let ratio = CGFloat((Double(value) - floor) / span)
                let point = CGPoint(x: x, y: size.height - 8 - (size.height - 16) * ratio)
                if let previous {
                    var path = Path()
                    path.move(to: previous)
                    path.addLine(to: point)
                    context.stroke(path, with: .color(Ink.seal), lineWidth: 2)
                }
                let rect = CGRect(x: x - 3, y: point.y - 3, width: 6, height: 6)
                context.fill(Path(ellipseIn: rect), with: .color(Ink.seal))
                previous = point
            }
        }
        .frame(height: 128).accessibilityHidden(true)
    }
}

private struct Trend: View {
    let fact: Fact
    let date: Date
    @EnvironmentObject private var model: LifeModel
    @State private var length = 7
    @State private var metric = "steps"

    private var days: [String] {
        ((1 - length)...0).map { Day.key(Day.offset($0, from: date)) }
    }
    private func value(_ day: String) -> Int? {
        model.journal.value(fact, day: day, field: fact == .activity ? metric : nil)
    }
    private func label(_ day: String) -> String {
        guard let n = value(day) else { return "未知" }
        if fact == .activity {
            if metric == "active_kcal" { return "\(n) 千卡" }
            if metric == "exercise_minutes" { return "\(n) 分钟" }
        }
        return fact.display(n)
    }

    var body: some View {
        Section {
            Picker("时段", selection: $length) {
                Text("7 日").tag(7)
                Text("30 日").tag(30)
            }.pickerStyle(.segmented)
            if fact == .activity {
                Picker("指标", selection: $metric) {
                    Text("步数").tag("steps")
                    Text("活动千卡").tag("active_kcal")
                    Text("锻炼分钟").tag("exercise_minutes")
                }
            }
            Trace(values: days.map(value))
            HStack {
                Text(days.first ?? "")
                Spacer()
                Text(days.last ?? "")
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            DisclosureGroup("每日数值") {
                ForEach(Array(days.reversed()), id: \.self) { day in
                    LabeledContent(day, value: label(day))
                }
            }
        } header: { Text("趋势") } footer: { Text("空白处为未知，折线在这里断开。") }
    }
}

struct Detail: View {
    let fact: Fact?
    let date: Date
    @EnvironmentObject private var model: LifeModel

    private var entries: [SyncEvent] {
        (model.journal.byDay[Day.key(date)] ?? []).filter { fact == nil || $0.fact == fact }
    }

    var body: some View {
        List {
            if let fact, fact.field != nil { Trend(fact: fact, date: date) }
            Section(Day.key(date)) {
                if entries.isEmpty { Text("没有记录").foregroundStyle(.secondary) }
                ForEach(entries) { event in RecordRow(event: event) }
            }
        }
        .navigationTitle(fact?.title ?? "当天记录")
        .toolbar {
            if let fact {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("新增", systemImage: "plus") { model.editor = EditorRoute(fact: fact, date: date) }
                }
            }
        }
    }
}

private struct RecordRow: View {
    let event: SyncEvent
    @EnvironmentObject private var model: LifeModel

    var body: some View {
        if let fact = event.fact, fact != .void {
            Button {
                let date = Day.date(event.businessDate) ?? Date()
                model.editor = EditorRoute(fact: fact, date: min(date, Date()), event: event)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(fact.title, systemImage: fact.icon)
                        Spacer()
                        Text(event.label).fontWeight(.semibold).lineLimit(3)
                    }
                    if let category = event.payload["category"]?.stringValue { Text(category).font(.caption) }
                    if let level = event.payload["level"]?.intValue { Text("等级 \(level)").font(.caption) }
                    if fact == .activity {
                        let kcal = event.payload["active_kcal"]?.intValue.map(String.init) ?? "未知"
                        let minutes = event.payload["exercise_minutes"]?.intValue.map(String.init) ?? "未知"
                        Text("活动千卡 \(kcal)  ·  锻炼分钟 \(minutes)").font(.caption)
                    }
                    if !event.note.isEmpty && fact.field != nil { Text(event.note).font(.subheadline) }
                    Text(event.businessDate).font(.caption).foregroundStyle(.secondary)
                }
            }.buttonStyle(.plain)
            .contextMenu {
                NavigationLink("所有版本") { HistoryPage(entity: event.entityId) }
            }
        }
    }
}

struct LibraryPage: View {
    @EnvironmentObject private var model: LifeModel
    @State private var kind: Fact?
    private var records: [SyncEvent] {
        model.journal.records.filter { kind == nil || $0.fact == kind }
    }

    var body: some View {
        List {
            if !model.journal.drafts.isEmpty {
                Section("截图待核对") {
                    ForEach(model.journal.drafts) { draft in
                        Button {
                            let targetDate = min(Day.date(draft.day) ?? Date(), Date())
                            if draft.fact == .expense {
                                let digestHex = draft.id.hasPrefix("expense-")
                                    ? String(draft.id.dropFirst("expense-".count))
                                    : draft.id
                                model.ledgerEditor = LedgerEntryRoute(
                                    entry: nil,
                                    expectedVersion: nil,
                                    defaultAccountId: nil,
                                    defaultDate: targetDate,
                                    prefillAmountCents: draft.value.map { Int64($0) },
                                    prefillCategory: "其他",
                                    prefillMerchant: nil,
                                    prefillBrandKey: nil,
                                    prefillSource: "vision_review",
                                    prefillNotice: "来自截图待核对草稿：请核对金额、人民币账户与分类后入账。",
                                    prefillCaptureDraft: draft,
                                    prefillEntryId: "ocr-" + String(digestHex.prefix(24)),
                                    restrictToCNY: true
                                )
                            } else {
                                model.editor = EditorRoute(fact: draft.fact, date: targetDate, draft: draft)
                            }
                        } label: {
                            LabeledContent("\(draft.day) · \(draft.fact.title)", value: draft.fact.display(draft.value))
                        }
                        .swipeActions {
                            Button("丢弃", role: .destructive) { model.apply { try model.db.discard(draft) } }
                        }
                    }
                }
            }
            if !model.journal.conflicts.isEmpty {
                Section("版本冲突 · 暂未计入") {
                    ForEach(model.journal.conflicts, id: \.self) { versions in
                        NavigationLink {
                            ResolvePage(heads: versions)
                        } label: {
                            Text("\(versions[0].fact?.title ?? versions[0].kind) · \(versions.count) 个版本")
                        }
                    }
                }
            }
            Section {
                NavigationLink("全部版本与作废记录") { HistoryPage(entity: nil) }
                Picker("筛选", selection: $kind) {
                    Text("全部").tag(nil as Fact?)
                    ForEach(Fact.allCases.filter { $0 != .void }) { fact in
                        Text(fact.title).tag(Optional(fact))
                    }
                }
            }
            Section("有效记录") {
                ForEach(records) { event in RecordRow(event: event) }
            }
        }.navigationTitle("档案与历史")
    }
}

private struct Version: View {
    let event: SyncEvent
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(event.businessDate) · \(event.fact?.title ?? event.kind)").bold()
            Text(event.label)
            Text(event.occurredAt + " · " + event.originId).font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("原始版本") {
                Text(event.eventId + "\n" + event.parents.joined(separator: ", ") + "\n" + event.payloadPreview)
                    .font(.caption.monospaced()).textSelection(.enabled)
            }
        }
    }
}

private struct HistoryPage: View {
    let entity: String?
    @EnvironmentObject private var model: LifeModel
    @State private var items = [SyncEvent]()
    var body: some View {
        List(items) { event in Version(event: event) }
            .navigationTitle("版本历史")
            .task {
                do {
                    let db = model.db
                    items = try await Task.detached { [entity] in try db.history(entity: entity) }.value
                } catch { model.notice = error.localizedDescription }
            }
    }
}

private struct ResolvePage: View {
    let heads: [SyncEvent]
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss
    @State private var choice: SyncEvent?

    private func isVoidHead(_ event: SyncEvent) -> Bool {
        event.fact == .void
            || event.effectiveKind == "record.void"
            || event.payload["voided"]?.boolValue == true
    }

    private var hasVoidHead: Bool {
        heads.contains(where: isVoidHead)
    }

    var body: some View {
        List {
            if hasVoidHead {
                Section {
                    Label("该实体已有作废分支：按作废不可逆原则只能确认作废版本，禁止复活已作废账单或记录。", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            ForEach(heads) { head in
                let blocked = hasVoidHead && !isVoidHead(head)
                Section {
                    Version(event: head)
                    Button(blocked ? "不可采用（冲突含作废版本）" : "采用此版本") {
                        choice = head
                    }
                    .disabled(blocked)
                }
            }
        }
        .navigationTitle("选择保留版本")
        .confirmationDialog("合并全部分支，保留每个旧版本。", isPresented: Binding(
            get: { choice != nil }, set: { if !$0 { choice = nil } }
        ), presenting: choice) { selected in
            Button("确认合并") {
                if !hasVoidHead || isVoidHead(selected) {
                    model.apply { try model.db.resolve(selected, among: heads) }
                    dismiss()
                }
            }
        }
    }
}
