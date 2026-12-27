import SwiftUI

struct Editor: View {
    let route: EditorRoute
    @EnvironmentObject private var model: LifeModel
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    @State private var amount: String
    @State private var energy: String
    @State private var exercise: String
    @State private var note: String
    @State private var category: String
    @State private var level: String
    @State private var errorMessage: String?
    @State private var confirmVoid = false
    @State private var saving = false
    @FocusState private var focused: Bool

    init(route: EditorRoute) {
        self.route = route
        let data = route.event?.payload ?? [:]
        let n = route.draft?.value ?? data[route.fact.field ?? ""]?.intValue
        let initial = n.map { route.fact == .expense ? String(format: "%.2f", Double($0) / 100) : String($0) }
        _date = State(initialValue: route.date)
        _amount = State(initialValue: initial ?? (route.fact == .smoke && route.event == nil ? "1" : ""))
        _energy = State(initialValue: data["active_kcal"]?.intValue.map(String.init) ?? "")
        _exercise = State(initialValue: data["exercise_minutes"]?.intValue.map(String.init) ?? "")
        _level = State(initialValue: data["level"]?.intValue.map(String.init) ?? "")
        _note = State(initialValue: route.event?.note ?? "")
        _category = State(initialValue: data["category"]?.stringValue ?? "")
    }

    private func number(_ input: String, range: ClosedRange<Int>) throws -> JSONValue {
        if input.isEmpty { return .null }
        guard let n = Int(input), range.contains(n) else { throw JournalError.invalid }
        return .number(n)
    }

    private func cents() throws -> JSONValue {
        if amount.isEmpty { return .null }
        let text = amount.replacingOccurrences(of: ",", with: ".")
        guard text.range(of: #"^[0-9]{1,8}([.][0-9]{1,2})?\z"#, options: .regularExpression) != nil else {
            throw JournalError.invalid
        }
        let parts = text.split(separator: ".")
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard let whole = Int(parts[0]), let sub = Int((fraction + "00").prefix(2)) else { throw JournalError.invalid }
        return .number(whole * 100 + sub)
    }

    private func payload() throws -> [String: JSONValue] {
        var fields = route.event?.payload ?? [:]
        fields.removeValue(forKey: "resolved_kind")
        fields["source"] = .string(route.draft == nil ? "manual" : "vision_review")
        if let draft = route.draft {
            guard !amount.isEmpty else { throw JournalError.invalid }
            fields["fingerprint"] = .string(draft.id)
        }
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        fields["note"] = text.isEmpty ? .null : .string(text)
        switch route.fact {
        case .smoke: fields["count"] = try number(amount, range: 0...999)
        case .expense:
            fields["amount_cents"] = try cents()
            fields["category"] = category.isEmpty ? .null : .string(category)
        case .sleep:
            let newMinutes = try number(amount, range: 0...1440)
            fields["minutes"] = newMinutes
            // Clear stale Watch sleep stage breakdowns whenever total sleep duration is manually revised.
            if route.event != nil && newMinutes != route.event?.payload["minutes"] {
                for staleKey in ["deep_minutes", "core_minutes", "rem_minutes", "awake_minutes", "bedtime", "wake_time"] {
                    fields.removeValue(forKey: staleKey)
                }
            }
        case .screen:
            fields["minutes"] = try number(amount, range: 0...1440)
        case .mood: fields["score"] = try number(amount, range: 1...5)
        case .activity:
            fields["steps"] = try number(amount, range: 0...1_000_000)
            fields["active_kcal"] = try number(energy, range: 0...100_000)
            fields["exercise_minutes"] = try number(exercise, range: 0...1440)
        case .life, .milestone, .profile:
            guard !text.isEmpty else { throw JournalError.invalid }
            if route.fact == .profile {
                fields["level"] = try number(level, range: 1...9999)
                fields["category"] = category.isEmpty ? .null : .string(category)
            }
        case .void: throw JournalError.invalid
        }
        return fields
    }

    private func save(void: Bool = false) {
        guard !saving else { return }
        saving = true
        do {
            if void, let event = route.event {
                try model.db.record(.void, day: event.businessDate, fields: [
                    "voided_kind": .string(event.effectiveKind)
                ], replacing: event)
            } else {
                try model.db.record(route.fact, day: Day.key(date), fields: try payload(),
                                    replacing: route.event, capture: route.draft,
                                    daily: route.event == nil && (route.fact == .sleep || route.fact == .activity))
            }
            model.reload(sync: true)
            dismiss()
        } catch {
            saving = false
            errorMessage = error.localizedDescription
            model.reload()
        }
    }

    private var formFields: some View {
        Section {
            if route.fact.field != nil {
                TextField(route.fact == .mood ? "心情 1–5" : "\(route.fact.title)（\(route.fact.unit)）", text: $amount)
                    .keyboardType(route.fact == .expense ? .decimalPad : .numberPad)
                    .font(.title2.bold()).monospacedDigit().focused($focused)
            }
            if route.fact == .activity {
                TextField("活动千卡", text: $energy).keyboardType(.numberPad)
                TextField("锻炼分钟", text: $exercise).keyboardType(.numberPad)
            }
            if route.fact == .expense { TextField("分类", text: $category) }
            if route.fact == .profile {
                TextField("称号", text: $category)
                TextField("等级", text: $level).keyboardType(.numberPad)
            }
            TextField(route.fact == .profile ? "名字" : "写几句话", text: $note, axis: .vertical)
                .lineLimit(1...6)
        } footer: {
            if route.draft != nil { Text("截图结果待核对。确认数字和日期后才会记入。") }
            else if route.fact.field != nil { Text(route.fact == .mood ? "可填 1–5，留空为未知。" : "留空为未知，明确没有时可填 0。") }
        }
    }

    private var locksDailyEntityDate: Bool {
        route.event != nil && (route.fact == .sleep || route.fact == .activity)
    }

    var body: some View {
        NavigationStack {
            Form {
                formFields
                Section {
                    if locksDailyEntityDate {
                        LabeledContent("归属日期", value: Day.key(date))
                        Text("睡眠与活动按天绑定唯一实体；如需改记到其他日期，请先作废本条再在目标日期补录。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        DatePicker("归属日期", selection: $date, in: ...Date(), displayedComponents: .date)
                        if Day.allowsYesterday(Date()) {
                            HStack {
                                Button("记在昨天") { date = Day.offset(-1, from: Date()) }
                                Spacer()
                                Button("记在今天") { date = Date() }
                            }.buttonStyle(.borderless)
                        }
                    }
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                if route.event != nil {
                    Button("作废这条记录", role: .destructive) { confirmVoid = true }
                }
            }
            .navigationTitle(route.fact.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(saving) }
            }
            .confirmationDialog("作废后仍可在历史中查看。", isPresented: $confirmVoid) {
                Button("确认作废", role: .destructive) { save(void: true) }
            }
            .onAppear { focused = route.fact.field != nil }
        }
    }
}
