import SwiftUI

@main
struct LifeOSProbeApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var hub = HubClient()

    var body: some Scene {
        WindowGroup {
            ProbeRootView(hub: hub)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    hub.setForeground(phase == .active)
                }
        }
    }
}

@MainActor
struct ProbeRootView: View {
    @ObservedObject var hub: HubClient
    @State private var summary: StoredSummary?
    @State private var integrityText: String = "未检"
    @State private var groupInfo: AppGroupResolution = AppGroupResolver.resolve()
    @State private var snapshotStatus: String = "未写入"
    @State private var probeToken: String = String(UUID().uuidString.prefix(6))
    @State private var healthStatus: String = "未探测"
    @State private var hubHealthNote: String = "未探测"
    @State private var actionNotice: String = ""

    private var targetFlavor: String {
        #if LIFEOS_FULL_TARGET
        return "LifeOSFull (Widget + HealthKit)"
        #else
        return "LifeOSBase (无扩展基础版)"
        #endif
    }

    var body: some View {
        NavigationStack {
            List {
                Section("P0 运行环境") {
                    row("构建版本", targetFlavor)
                    row("本机副本 ID", summary?.originId ?? ProbeStore.shared.originId)
                    row("SQLite 完整性", integrityText)
                    row("iCloud 备份排除", ProbeStore.shared.backupExclusionStatus)
                    row("App Group", "\(groupInfo.groupId) (\(groupInfo.source))")
                    row("共享容器", groupInfo.isAvailable ? "可用 ✅" : "不可用 ⚠️")
                    row("Widget 快照", snapshotStatus)
                }

                Section("今日冷静事实（漏记标未知）") {
                    row("今日抽烟", summary?.todaySmokeCount.map { "\($0) 支" } ?? "未知")
                    row("今日消费", summary?.todaySpendCents.map { String(format: "¥%.2f", Double($0) / 100.0) } ?? "未知")
                    row("今日睡眠", summary?.latestSleepMinutes.map { "\($0) 分钟" } ?? "未知")
                    row("累计事件 / 冲突", "\(summary?.totalEvents ?? 0) 条 / \(summary?.conflictCount ?? 0) 冲突")
                }

                Section("P0 本地与扩展探针操作") {
                    Button("记录抽烟 +1（本地 SQLite + 推快照）") {
                        logSmoke(1)
                    }
                    Button("模拟消费 ¥18.00（1800 分）") {
                        logExpense(cents: 1800, note: "探针外卖")
                    }
                    Button("P0-08 压测：批量离线写入 100 条事件") {
                        logBatch100()
                    }
                    Button("P0-03/04 刷新随机探针码到 Widget 快照") {
                        probeToken = String(UUID().uuidString.prefix(6))
                        refreshSnapshot()
                    }
                    Button("P0-06 探测 HealthKit 只读睡眠") {
                        Task { await runSleepProbe(triggerSync: true) }
                    }
                    if !healthStatus.isEmpty {
                        row("HealthKit 状态", healthStatus)
                    }
                    if !actionNotice.isEmpty {
                        Text(actionNotice).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("Windows Hub 纯局域网联调") {
                    TextField("Hub 地址，如 http://192.168.31.86:8787", text: $hub.baseURLString)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("32 字节 Bearer Token（存 Keychain）", text: $hub.token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    row("WS 状态", hub.wsState)
                    row("上次同步", hub.lastSyncStatus)
                    row("/health 探测", hubHealthNote)

                    HStack(spacing: 12) {
                        Button("测 /health") {
                            Task { hubHealthNote = await hub.checkHealth() }
                        }
                        .buttonStyle(.bordered)

                        Button("立即 /sync") {
                            Task {
                                await hub.syncNow()
                                reloadLocalState()
                            }
                        }
                        .buttonStyle(.borderedProminent)

                        Button("重连 WS") {
                            hub.connectWS()
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if let watermarks = summary?.watermarks, !watermarks.isEmpty {
                    Section("连续同步水位 (sync_cursors)") {
                        ForEach(watermarks.keys.sorted(), id: \.self) { key in
                            row(key, "seq \(watermarks[key] ?? 0)")
                        }
                    }
                }

                Section("最近事件（最新 25 条）") {
                    if let events = summary?.recentEvents, !events.isEmpty {
                        ForEach(events) { ev in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(ev.kind).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text("#\(ev.originSeq)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                Text(ev.payloadPreview).font(.caption.monospaced()).foregroundStyle(.secondary)
                                Text("\(ev.originId) · \(ev.entityId)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 2)
                        }
                    } else {
                        Text("暂无本地事件，点击上方按钮写入第一条。").foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Life OS · P0 探针")
            .task {
                hub.onDataChanged = {
                    reloadLocalState()
                    refreshSnapshot()
                }
                hub.onHealthPullRequested = { reqId in
                    let res = await runSleepProbe(triggerSync: false)
                    let synced = await hub.syncNow()
                    await hub.sendHealthResult(
                        requestId: reqId,
                        status: synced ? res.wireStatus : "error"
                    )
                    reloadLocalState()
                }
                reloadLocalState()
                refreshSnapshot()
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing).font(.callout.monospaced())
        }
    }

    private func reloadLocalState() {
        _ = ProbeStore.shared.drainInboxCommands()
        groupInfo = AppGroupResolver.resolve()
        integrityText = (try? ProbeStore.shared.integrityCheck()) ?? "检查异常"
        summary = try? ProbeStore.shared.summarize(limitRecent: 25)
    }

    private func refreshSnapshot() {
        let (res, status) = ProbeStore.shared.publishWidgetSnapshot(
            probeToken: probeToken,
            lastSyncNote: hub.lastSyncStatus
        )
        groupInfo = res
        snapshotStatus = status
    }

    private func logSmoke(_ count: Int) {
        do {
            _ = try ProbeStore.shared.appendLocalEvent(
                kind: "smoke.add",
                entityId: "smoke-\(UUID().uuidString.lowercased())",
                payload: ["count": .int(Int64(count)), "source": .string("ui")]
            )
            actionNotice = "已本地记入抽烟 +\(count)"
            reloadLocalState()
            refreshSnapshot()
            Task { await hub.syncNow() }
        } catch {
            actionNotice = "写入失败: \(error.localizedDescription)"
        }
    }

    private func logExpense(cents: Int, note: String) {
        do {
            _ = try ProbeStore.shared.appendLocalEvent(
                kind: "expense.add",
                entityId: "exp-\(UUID().uuidString.lowercased())",
                payload: ["amount_cents": .int(Int64(cents)), "note": .string(note), "source": .string("ui")]
            )
            actionNotice = "已本地记入消费 \(cents) 分"
            reloadLocalState()
            refreshSnapshot()
            Task { await hub.syncNow() }
        } catch {
            actionNotice = "写入失败: \(error.localizedDescription)"
        }
    }

    private func logBatch100() {
        do {
            let batchId = String(UUID().uuidString.prefix(6))
            for idx in 1...100 {
                _ = try ProbeStore.shared.appendLocalEvent(
                    kind: "probe.batch",
                    entityId: "batch-\(batchId)-\(idx)",
                    payload: ["batch": .string(batchId), "index": .int(Int64(idx))]
                )
            }
            actionNotice = "已离线写入 100 条压测事件 (batch \(batchId))"
            reloadLocalState()
            refreshSnapshot()
        } catch {
            actionNotice = "批量写入失败: \(error.localizedDescription)"
        }
    }

    @discardableResult
    private func runSleepProbe(triggerSync: Bool) async -> SleepProbeResult {
        let res = await SleepProbe.requestAndReadRecentSleep()
        healthStatus = "\(res.wireStatus) (\(res.detail)) · 样本 \(res.sampleCount) · \(res.minutes.map { "\($0)m" } ?? "未知")"
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.timeZone = .current
        let dayKey = fmt.string(from: Date())
        let sleepEntity = "sleep-\(dayKey)"
        let prevHead = ProbeStore.shared.latestHeadEventId(forEntity: sleepEntity)
        let minutesVal: JSONValue = res.minutes.map { .int(Int64($0)) } ?? .null
        do {
            _ = try ProbeStore.shared.appendLocalEvent(
                kind: "sleep.sample",
                entityId: sleepEntity,
                parents: prevHead.map { [$0] } ?? [],
                payload: [
                    "minutes": minutesVal,
                    "samples": .int(Int64(res.sampleCount)),
                    "status": .string(res.detail),
                    "source": .string("healthkit")
                ]
            )
        } catch {
            healthStatus = "落库失败: \(error.localizedDescription)"
            return SleepProbeResult(wireStatus: "error", detail: "store_error", minutes: nil, sampleCount: res.sampleCount)
        }
        reloadLocalState()
        refreshSnapshot()
        if triggerSync {
            await hub.syncNow()
        }
        return res
    }
}
