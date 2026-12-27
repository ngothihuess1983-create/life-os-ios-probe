import AppIntents
import Foundation

public struct LogSmokeProbeIntent: AppIntent {
    public static let title: LocalizedStringResource = "记录抽烟 +1"
    public static let description = IntentDescription("1 秒离线写入本地 Life OS 数据库（适用于操作按钮与锁屏快捷指令）。")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "支数", default: 1)
    public var count: Int

    public init() {
        self.count = 1
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let safeCount = max(1, min(count, 20))
        _ = try ProbeStore.shared.appendLocalEvent(
            kind: "smoke.add",
            entityId: "smoke-\(UUID().uuidString.lowercased())",
            payload: ["count": .int(Int64(safeCount)), "source": .string("app_intent")]
        )
        _ = ProbeStore.shared.publishWidgetSnapshot(
            probeToken: String(UUID().uuidString.prefix(6)),
            lastSyncNote: "AppIntent +\(safeCount)"
        )
        return .result(dialog: "已离线记入本地：抽烟 +\(safeCount)")
    }
}

/// Fallback shortcut action if free AltStore re-signing strips HealthKit entitlement:
/// Apple's built-in Shortcuts reads Health sleep samples and passes minutes here.
public struct LogSleepFromShortcutIntent: AppIntent {
    public static let title: LocalizedStringResource = "导入睡眠时长（快捷指令降级入口）"
    public static let description = IntentDescription("接收系统快捷指令查到的睡眠分钟数并写入本地 Life OS 数据库。")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "睡眠分钟数")
    public var minutes: Int

    public init() {
        self.minutes = 0
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        guard minutes > 0 && minutes <= 1440 else {
            return .result(dialog: "未收到有效睡眠分钟数，已保持未知。")
        }
        let dayKey = Self.todayDateKey()
        let sleepEntity = "sleep-\(dayKey)"
        let prevHead = ProbeStore.shared.latestHeadEventId(forEntity: sleepEntity)
        _ = try ProbeStore.shared.appendLocalEvent(
            kind: "sleep.sample",
            entityId: sleepEntity,
            parents: prevHead.map { [$0] } ?? [],
            payload: ["minutes": .int(Int64(minutes)), "source": .string("shortcut_fallback")]
        )
        _ = ProbeStore.shared.publishWidgetSnapshot(
            probeToken: String(UUID().uuidString.prefix(6)),
            lastSyncNote: "快捷指令睡眠 \(minutes)m"
        )
        return .result(dialog: "已记录睡眠 \(minutes) 分钟")
    }

    private static func todayDateKey() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.timeZone = .current
        return fmt.string(from: Date())
    }
}

public struct LifeOSProbeShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LogSmokeProbeIntent(),
            phrases: [
                "用 \(.applicationName) 记一根烟",
                "在 \(.applicationName) 记录抽烟"
            ],
            shortTitle: "记一根烟",
            systemImageName: "flame"
        )
        AppShortcut(
            intent: LogSleepFromShortcutIntent(),
            phrases: [
                "用 \(.applicationName) 导入睡眠"
            ],
            shortTitle: "导入睡眠",
            systemImageName: "bed.double"
        )
    }
}
