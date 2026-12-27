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
    @Published var editor: EditorRoute?
    @Published var notice: String?
    @Published var healthStatus = "尚未读取"
    @Published var widgetStatus = ""
    @Published var today = Day.key(Date())
    private var reloadTask: Task<Void, Never>?
    private var midnightTask: Task<Void, Never>?
    private var reading = false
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
                let result: (Journal, String) = try await Task.detached(priority: .userInitiated) {
                    #if LIFEOS_FULL_TARGET && canImport(WidgetKit)
                    do { return (try db.publishWidgetSnapshot(), "快照已更新") }
                    catch { return (try db.journal(), error.localizedDescription) }
                    #else
                    return (try db.journal(), "")
                    #endif
                }.value
                guard let self, !Task.isCancelled else { return }
                self.journal = result.0
                self.widgetStatus = result.1
                if self.syncPending {
                    self.syncPending = false
                    await self.hub.syncNow()
                }
            } catch {
                if !Task.isCancelled { self?.notice = error.localizedDescription }
            }
        }
    }

    func apply(_ action: () throws -> Void) {
        do { try action(); reload(sync: true) }
        catch { notice = error.localizedDescription; reload() }
    }

    @discardableResult
    func health(authorize: Bool) async -> String {
        #if LIFEOS_FULL_TARGET && canImport(HealthKit)
        guard !reading else { return "error" }
        reading = true
        defer { reading = false }
        healthStatus = "正在读取…"
        let (status, detail) = await HealthReader.pull(authorize: authorize)
        healthStatus = detail
        reload(sync: authorize)
        return status
        #else
        return "unavailable"
        #endif
    }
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
            Editor(route: route).overlay { curtain }
        }
        .overlay { curtain }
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

    @ViewBuilder private var curtain: some View {
        if hidden && phase != .active {
            ZStack {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                Image(systemName: "lock").font(.largeTitle)
            }
        }
    }
}

struct SettingsPage: View {
    @ObservedObject var hub: HubClient
    @EnvironmentObject private var model: LifeModel
    @AppStorage("privateMode") private var hidden = false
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
            #if LIFEOS_FULL_TARGET && canImport(HealthKit)
            Section("Apple 健康") {
                Button("授权并读取今天的健康数据") { Task { await model.health(authorize: true) } }
                Text(model.healthStatus).foregroundStyle(.secondary)
                Text("睡眠从昨晚 18 点起合并重叠时段。步数、活动千卡和锻炼分钟从今天零点累计。读不到的值保留未知。")
                    .font(.caption)
            }
            #else
            Section("睡眠") { Text("基础版可用快捷指令导入睡眠分钟。") }
            #endif
            Section("家庭局域网") {
                TextField("Hub 地址", text: $hub.baseURLString)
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
