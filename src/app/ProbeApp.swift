import SwiftUI
import Combine
import UIKit

@main
struct LifeOSProbeApp: App {
    @StateObject private var model = LifeModel()
    var body: some Scene {
        WindowGroup {
            Root().environmentObject(model)
        }
    }
}

struct EditorRoute: Identifiable {
    let id = UUID()
    let fact: Fact
    let date: Date
    var event: SyncEvent?
    var draft: CaptureDraft?
}

@MainActor
final class LifeModel: ObservableObject {
    let hub = HubClient()
    let db = ProbeStore.shared
    @Published var journal = Journal()
    @Published var ledger = LedgerSnapshot()
    @Published var aiConfig: AIConfiguration = AIConfigurationStore.load()
    @Published var aiConfigRevision: UInt64 = 0
    @Published var journalRevision: UInt64 = 0
    @Published var ledgerRevision: UInt64 = 0
    @Published var editor: EditorRoute?
    @Published var ledgerEditor: LedgerEntryRoute?
    @Published var notice: String?
    @Published var healthStatus = "尚未读取"
    @Published var healthBusy = false
    @Published var widgetStatus = ""
    @Published var today = Day.key(Date())
    private var reloadTask: Task<Void, Never>?
    private var midnightTask: Task<Void, Never>?
    private var lastAutoHealthPullAt: Date?
    private var activeHealthTask: Task<(String, String), Never>?
    private var authHealthTask: Task<String, Never>?
    private var healthTaskGen: UInt64 = 0
    private var syncPending = false

    init() {
        hub.onDataChanged = { [weak self] in self?.reload() }
        hub.onHealthPullRequested = { [weak self] request in
            guard let self else { return }
            let status = await self.health(authorize: false)
            let synced = await self.hub.syncNow()
            await self.hub.sendHealthResult(requestId: request, status: synced ? status : "error")
        }
    }

    func activate(_ active: Bool) {
        midnightTask?.cancel()
        if active {
            today = Day.key(Date())
            reload(sync: true)
            Task { [weak self] in await self?.autoPullHealthIfNeeded(force: false) }
            midnightTask = Task { [weak self] in
                while !Task.isCancelled {
                    let seconds = max(1, Day.nextMidnight(Date()).timeIntervalSinceNow + 0.1)
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                    self?.today = Day.key(Date())
                    self?.reload()
                }
            }
        }
        hub.setForeground(active)
    }

    func reload(sync: Bool = false) {
        syncPending = syncPending || sync
        reloadTask?.cancel()
        reloadTask = Task { [weak self, db] in
            do {
                let result: (Journal, LedgerSnapshot, String) = try await Task.detached(priority: .userInitiated) {
                    let book: Journal
                    let status: String
                    #if LIFEOS_FULL_TARGET && canImport(WidgetKit)
                    do { book = try db.publishWidgetSnapshot(); status = "快照已更新" }
                    catch { book = try db.journal(); status = error.localizedDescription }
                    #else
                    book = try db.journal(); status = ""
                    #endif
                    let snap = try db.ledgerSnapshot()
                    return (book, snap, status)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.journal = result.0
                self.ledger = result.1
                self.journalRevision &+= 1
                self.ledgerRevision &+= 1
                self.widgetStatus = result.2
                self.latchArchiveHighWaterFloors(journal: result.0, ledger: result.1)
                if self.syncPending {
                    self.syncPending = false
                    await self.hub.syncNow()
                }
            } catch {
                if !Task.isCancelled { self?.notice = error.localizedDescription }
            }
        }
    }

    /// Single source of truth for monotonic Archive RPG attributes (shared by reload latch and ArchiveView).
    static func computeArchiveAttributes(
        journal: Journal,
        ledger: LedgerSnapshot,
        floors: (order: Int, build: Int, curiosity: Int, level: Int)
    ) -> (order: Int, build: Int, curiosity: Int, level: Int) {
        var recordedDays = Set<String>()
        var buildPoints = 0
        var curiosityPoints = 0
        var distinctTags = Set<String>()
        var profileLevel = 1

        for ev in journal.records {
            if ev.fact == .profile {
                if let lv = ev.payload["level"]?.intValue { profileLevel = max(profileLevel, lv) }
                continue
            }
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
        for entry in ledger.entries where !entry.voided {
            recordedDays.insert(entry.businessDate)
            if !entry.category.isEmpty { distinctCategories.insert(entry.category) }
        }

        let order = max(floors.order, recordedDays.count)
        let build = max(floors.build, buildPoints)
        let curiosity = max(floors.curiosity, curiosityPoints + distinctTags.count + distinctCategories.count)
        let computedLevel = max(1, 1 + (order + build + curiosity) / 10)
        let level = max(max(1, floors.level), profileLevel, computedLevel)
        return (order, build, curiosity, level)
    }

    /// Monotonic high-water latch updated on every reload so in-place edits never reduce RPG attributes or level.
    private func latchArchiveHighWaterFloors(journal: Journal, ledger: LedgerSnapshot) {
        let defaults = UserDefaults.standard
        let currentFloors = (
            order: defaults.integer(forKey: "archive.floor.order"),
            build: defaults.integer(forKey: "archive.floor.build"),
            curiosity: defaults.integer(forKey: "archive.floor.curiosity"),
            level: max(1, defaults.integer(forKey: "archive.floor.level"))
        )
        let next = Self.computeArchiveAttributes(journal: journal, ledger: ledger, floors: currentFloors)
        if next.order != currentFloors.order { defaults.set(next.order, forKey: "archive.floor.order") }
        if next.build != currentFloors.build { defaults.set(next.build, forKey: "archive.floor.build") }
        if next.curiosity != currentFloors.curiosity { defaults.set(next.curiosity, forKey: "archive.floor.curiosity") }
        if next.level != currentFloors.level { defaults.set(next.level, forKey: "archive.floor.level") }
    }

    private func localizeError(_ error: Error) -> String {
        if let ledgerError = error as? LedgerError {
            switch ledgerError {
            case .missingRate: return "缺少对应外币汇率，请先在「钱包 → 右上角汇率」配置。"
            case .overflow: return "金额超出安全计算上限，请检查输入数值。"
            case .invalid: return "账单校验未通过（请检查账户是否存在或该期周期账单已入账）。"
            }
        }
        return error.localizedDescription
    }

    /// Executes a local write. When `surfaceRootAlert` is false (sheet-driven edits), returns the localized error string
    /// for inline display without colliding with `Root`'s `.alert`.
    @discardableResult
    func apply(surfaceRootAlert: Bool = true, _ action: () throws -> Void) -> String? {
        do {
            try action()
            notice = nil
            reload(sync: true)
            return nil
        } catch {
            let msg = localizeError(error)
            if surfaceRootAlert { notice = msg }
            reload()
            return msg
        }
    }

    @discardableResult
    func saveAccount(_ account: LedgerAccount, replacing version: String?) -> String? {
        apply(surfaceRootAlert: false) { _ = try db.save(.account(account), replacing: version) }
    }

    @discardableResult
    func saveLedgerEntry(_ entry: LedgerEntry, replacing version: String?) -> String? {
        apply(surfaceRootAlert: false) { _ = try db.save(.entry(entry), replacing: version) }
    }

    @discardableResult
    func saveCapturedLedgerEntry(_ entry: LedgerEntry, draft: CaptureDraft) -> String? {
        apply(surfaceRootAlert: false) { try db.saveCapture(entry, draft: draft) }
    }

    @discardableResult
    func voidLedgerEntry(_ entry: LedgerEntry, replacing version: String?) -> String? {
        var voided = entry
        voided.voided = true
        return apply(surfaceRootAlert: false) { _ = try db.save(.entry(voided), replacing: version) }
    }

    @discardableResult
    func saveRecurringRule(_ rule: RecurringRule, replacing version: String?) -> String? {
        apply(surfaceRootAlert: false) { _ = try db.save(.recurring(rule), replacing: version) }
    }

    /// Commits FX rate updates one by one and returns every committed `(entityId, newVersion, rate)` so retry never loops on stale versions.
    func saveFXRates(_ items: [(FXRate, String?)]) -> (committed: [(String, String, FXRate)], error: String?) {
        guard !items.isEmpty else { return ([], nil) }
        var done: [(String, String, FXRate)] = []
        do {
            for (rate, version) in items {
                let change = LedgerChange.rate(rate)
                let newVer = try db.save(change, replacing: version)
                done.append((change.entityId, newVer, rate))
            }
            notice = nil
            reload(sync: true)
            return (done, nil)
        } catch {
            reload(sync: !done.isEmpty)
            return (done, localizeError(error))
        }
    }

    @discardableResult
    func setRecurringPaused(_ paused: Bool, ruleId: String, on day: String, in snapshot: LedgerSnapshot, surfaceRootAlert: Bool = false) -> String? {
        apply(surfaceRootAlert: surfaceRootAlert) {
            _ = try db.setPaused(paused, ruleId: ruleId, on: day, in: snapshot)
        }
    }

    func settleRecurring(_ due: LedgerDue, in snapshot: LedgerSnapshot) {
        apply {
            let rule = due.rule
            let draft = LedgerEntry(
                id: "ent-\(UUID().uuidString.lowercased())",
                type: rule.direction == .income ? .income : .expense,
                amountCents: rule.amountCents,
                currency: rule.currency,
                fxRateMicros: LedgerEngine.scale,
                baseCents: rule.amountCents,
                accountId: rule.accountId,
                category: rule.category,
                merchant: rule.merchant.isEmpty ? rule.title : rule.merchant,
                brandKey: rule.brandKey,
                note: "周期账单入账",
                businessDate: due.date,
                recurringRuleId: rule.id,
                source: "recurring",
                voided: false
            )
            let priced = try LedgerEngine.priced(draft, in: snapshot)
            _ = try db.save(.entry(priced), replacing: nil)
        }
    }

    /// Creates starter CNY accounts whenever no active CNY account exists (even if foreign-currency accounts exist).
    func seedDefaultAccounts() {
        guard !ledger.accounts.contains(where: { !$0.archived && $0.currency == .CNY }) else { return }
        let existingIds = Set(ledger.accounts.map(\.id))
        let baseOrder = ledger.accounts.count
        let specs: [(String, String, AccountKind, String, String)] = [
            ("acc-wechat", "微信钱包", .ewallet, "wechat", "#2B7A4B"),
            ("acc-alipay", "支付宝", .ewallet, "alipay", "#1E66C8"),
            ("acc-debit", "工资储蓄卡", .debit, "cmb", "#B5382A"),
            ("acc-credit", "日常信用卡", .credit, "bocom", "#223D73")
        ]
        apply {
            for (idx, item) in specs.enumerated() {
                let id = existingIds.contains(item.0) ? "\(item.0)-\(UUID().uuidString.prefix(6).lowercased())" : item.0
                let acc = LedgerAccount(
                    id: id, name: item.1, kind: item.2, currency: .CNY,
                    initialCents: 0, iconKey: item.3, colorHex: item.4,
                    filmPeeled: false, archived: false, sortOrder: baseOrder + idx
                )
                _ = try db.save(.account(acc), replacing: nil)
            }
        }
    }

    @discardableResult
    func quickAddSmoke(on date: Date) -> String? {
        apply {
            try db.record(.smoke, day: Day.key(date), fields: [
                "count": .int(1), "source": .string("manual")
            ])
        }
    }

    @discardableResult
    func addLifeStamp(_ preset: LifeStampPreset, on date: Date) -> String? {
        apply {
            try db.record(.life, day: Day.key(date), fields: [
                "note": .string(preset.title), "tag": .string(preset.key), "source": .string("stamp")
            ])
        }
    }

    @discardableResult
    func voidJournalEvent(_ event: SyncEvent) -> String? {
        apply {
            try db.record(.void, day: event.businessDate, fields: [
                "voided_kind": .string(event.effectiveKind)
            ], replacing: event)
        }
    }

    @discardableResult
    func setQuickMood(_ score: Int, on date: Date, replacing existing: SyncEvent?) -> String? {
        apply {
            var fields: [String: JSONValue] = [
                "score": .number(score), "source": .string("manual")
            ]
            if let existingNote = existing?.payload["note"] {
                fields["note"] = existingNote
            }
            try db.record(.mood, day: Day.key(date), fields: fields, replacing: existing)
        }
    }

    func autoPullHealthIfNeeded(force: Bool = false) async {
        #if LIFEOS_FULL_TARGET && canImport(HealthKit)
        if !force, let last = lastAutoHealthPullAt, Date().timeIntervalSince(last) < 300 {
            return
        }
        guard activeHealthTask == nil, authHealthTask == nil else { return }
        lastAutoHealthPullAt = Date()
        _ = await health(authorize: false)
        #else
        if force { reload(sync: true) }
        #endif
    }

    @discardableResult
    func health(authorize: Bool) async -> String {
        #if LIFEOS_FULL_TARGET && canImport(HealthKit)
        if authorize {
            if let existingAuth = authHealthTask {
                return await existingAuth.value
            }
            let authTask = Task<String, Never> { @MainActor [weak self] in
                guard let self else { return "error" }
                if let bg = self.activeHealthTask {
                    _ = await bg.value
                }
                return await self.runHealthPull(authorize: true)
            }
            authHealthTask = authTask
            let status = await authTask.value
            authHealthTask = nil
            return status
        }
        if let existingAuth = authHealthTask {
            return await existingAuth.value
        }
        if let existing = activeHealthTask {
            return (await existing.value).0
        }
        return await runHealthPull(authorize: false)
        #else
        return "unavailable"
        #endif
    }

    #if LIFEOS_FULL_TARGET && canImport(HealthKit)
    private func runHealthPull(authorize: Bool) async -> String {
        healthTaskGen &+= 1
        let gen = healthTaskGen
        healthBusy = true
        healthStatus = "正在读取…"
        let task = Task<(String, String), Never> {
            await HealthReader.pull(authorize: authorize)
        }
        activeHealthTask = task
        let (status, detail) = await task.value
        if healthTaskGen == gen {
            activeHealthTask = nil
            healthBusy = false
        }
        healthStatus = detail
        if authorize && status == "ok" {
            UserDefaults.standard.set(true, forKey: "healthKitAuthRequested")
        }
        reload(sync: authorize || status == "ok")
        return status
    }
    #endif
}

private struct Root: View {
    @EnvironmentObject private var model: LifeModel
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var hidden = false

    var body: some View {
        TabView {
            Tab("状态", systemImage: "waveform.path") { NavigationStack { StatusHome() } }
            Tab("记账", systemImage: "ticket") { NavigationStack { LedgerHome() } }
            Tab("存档", systemImage: "archivebox") { NavigationStack { ArchiveHome() } }
        }
        .tint(Ink.seal)
        .fontDesign(.rounded)
        .sheet(item: $model.editor) { route in
            Editor(route: route).privacyCurtain()
        }
        .sheet(item: $model.ledgerEditor) { route in
            LedgerEntryEditor(route: route).privacyCurtain()
        }
        .privacyCurtain()
        .onChange(of: phase, initial: true) { _, value in model.activate(value == .active) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            if phase == .active { model.activate(true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .journalChanged)) { _ in model.reload(sync: true) }
        .onChange(of: hidden) { model.reload() }
        .alert("Life OS", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("好") { model.notice = nil }
        } message: { Text(model.notice ?? "") }
    }
}

struct SettingsPage: View {
    @ObservedObject var hub: HubClient
    @EnvironmentObject private var model: LifeModel
    @AppStorage("privateMode") private var hidden = false
    @AppStorage("calendarWeatherEnabled") private var weatherEnabled = true
    @AppStorage("calendarWeatherFXEnabled") private var weatherFXEnabled = true
    @State private var health = ""
    @State private var integrity = ""
    @AppStorage("lastOCRMilliseconds") private var latency = -1

    var body: some View {
        Form {
            Section {
                Toggle("隐藏小组件与后台预览数字", isOn: $hidden)
                #if LIFEOS_FULL_TARGET && canImport(WidgetKit)
                LabeledContent("小组件", value: model.widgetStatus)
                #endif
            } footer: {
                Text("默认直接显示。打开后，系统下次刷新小组件时隐藏数字。")
            }
            Section("账本工具与数据") {
                NavigationLink { ImportBackupView() } label: {
                    Label("导入 CSV 账单与本地备份", systemImage: "externaldrive.badge.checkmark")
                }
                NavigationLink { AIAssistantView() } label: {
                    Label("多模型 AI 记账助手", systemImage: "sparkles")
                }
            }
            Section("联网与外观") {
                Toggle("日历实时天气联网（Open-Meteo）", isOn: $weatherEnabled)
                    .onChange(of: weatherEnabled) { _, enabled in
                        WeatherService.shared.handleNetworkToggle(enabled: enabled)
                    }
                Toggle("日历「天光入池」Metal 天光着色", isOn: $weatherFXEnabled)
            }
            #if LIFEOS_FULL_TARGET && canImport(HealthKit)
            Section("Apple 健康") {
                Button("授权并读取今天的健康数据") { Task { await model.health(authorize: true) } }
                Text(model.healthStatus).foregroundStyle(.secondary)
                Text("睡眠从昨晚 18 点起合并重叠时段（含 Watch 分期）。步数、活动千卡、锻炼、站立、距离与心率从今天零点累计。读不到的值保留未知。")
                    .font(.caption)
            }
            #else
            Section("睡眠") { Text("基础版可用快捷指令导入睡眠分钟。") }
            #endif
            Section("家庭局域网") {
                TextField("Hub 地址（如 http://192.168.1.100:8787）", text: $hub.baseURLString)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                SecureField("配对密钥", text: $hub.token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("重新连接并同步") {
                    hub.connectWS()
                    Task { await hub.syncNow() }
                }
                Text(hub.wsState).font(.caption)
                Text(hub.lastSyncStatus).font(.caption)
                Button("测试连接") { Task { health = await hub.checkHealth() } }
                if !health.isEmpty { Text(health) }
            }
            Section("本地数据库") {
                if latency >= 0 { LabeledContent("最近截图识别至入库", value: "\(latency) ms") }
                Button("检查完整性") { integrity = (try? model.db.integrityCheck()) ?? "检查失败" }
                if !integrity.isEmpty { Text(integrity) }
                LabeledContent("备份排除", value: model.db.backupExclusionStatus)
            }
        }.navigationTitle("设置")
    }
}
