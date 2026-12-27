import AppIntents
import Foundation
import UniformTypeIdentifiers

extension Notification.Name {
    static let journalChanged = Notification.Name("LifeOSJournalChanged")
}

private func saved() {
    #if LIFEOS_FULL_TARGET && canImport(WidgetKit)
    _ = try? ProbeStore.shared.publishWidgetSnapshot()
    #endif
    NotificationCenter.default.post(name: .journalChanged, object: nil)
}

private func attributedDate(_ yesterday: Bool) -> Date {
    let now = Date()
    return yesterday && Day.allowsYesterday(now) ? Day.offset(-1, from: now) : now
}

struct LogSmokeProbeIntent: AppIntent {
    static let title: LocalizedStringResource = "记录抽烟 +1"
    static let openAppWhenRun = false
    @Parameter(title: "支数", default: 1) var count: Int
    @Parameter(title: "凌晨四点前记在昨天", default: false) var yesterday: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard (1...999).contains(count) else { throw JournalError.invalid }
        try ProbeStore.shared.record(.smoke, day: Day.key(attributedDate(yesterday)), fields: [
            "count": .number(count), "source": .string("app_intent")
        ])
        saved()
        return .result(dialog: "已记录抽烟 \(count) 支")
    }
}

struct LogSleepFromShortcutIntent: AppIntent {
    static let title: LocalizedStringResource = "导入睡眠时长"
    static let openAppWhenRun = false
    @Parameter(title: "睡眠分钟数") var minutes: Int
    @Parameter(title: "凌晨四点前记在昨天", default: false) var yesterday: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard (1...1440).contains(minutes) else { throw JournalError.invalid }
        try ProbeStore.shared.record(.sleep, day: Day.key(attributedDate(yesterday)), fields: [
            "minutes": .number(minutes), "source": .string("shortcut_fallback")
        ], daily: true)
        saved()
        return .result(dialog: "已记录睡眠 \(minutes) 分钟")
    }
}

struct ImportScreenshotIntent: AppIntent {
    static let title: LocalizedStringResource = "识别消费或屏幕时间截图"
    static let openAppWhenRun = false
    @Parameter(title: "截图", supportedContentTypes: [.image]) var screenshot: IntentFile
    @Parameter(title: "识别屏幕时间（关闭时识别消费）", default: false) var screen: Bool
    @Parameter(title: "凌晨四点前记在昨天", default: false) var yesterday: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await Capture.run(screenshot.data, fact: screen ? .screen : .expense,
                                            date: attributedDate(yesterday))
        saved()
        return .result(dialog: "\(message)")
    }
}

struct LifeOSProbeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LogSmokeProbeIntent(),
                    phrases: ["用 \(.applicationName) 记一根烟", "在 \(.applicationName) 记录抽烟"],
                    shortTitle: "记一根烟", systemImageName: "flame")
        AppShortcut(intent: LogSleepFromShortcutIntent(),
                    phrases: ["用 \(.applicationName) 导入睡眠"],
                    shortTitle: "导入睡眠", systemImageName: "bed.double")
        AppShortcut(intent: ImportScreenshotIntent(),
                    phrases: ["用 \(.applicationName) 识别截图"],
                    shortTitle: "识别截图", systemImageName: "text.viewfinder")
    }
}
