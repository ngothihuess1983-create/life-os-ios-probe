import SwiftUI
import WidgetKit

struct ProbeEntry: TimelineEntry {
    let date: Date
    let resolution: AppGroupResolution
    let snapshot: WidgetSnapshot?
}

struct ProbeTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> ProbeEntry {
        ProbeEntry(
            date: Date(),
            resolution: AppGroupResolver.resolve(),
            snapshot: WidgetSnapshot(
                updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                probeToken: "DEMO01",
                totalEvents: 12,
                todaySmokeCount: 2,
                todaySpendCents: 2800,
                sleepMinutes: nil,
                lastSyncNote: "占位快照",
                resolvedGroupId: AppGroupResolver.defaultGroupId
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (ProbeEntry) -> Void) {
        let res = AppGroupResolver.resolve()
        completion(ProbeEntry(date: Date(), resolution: res, snapshot: SnapshotStore.readSnapshot(resolution: res)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ProbeEntry>) -> Void) {
        let res = AppGroupResolver.resolve()
        let entry = ProbeEntry(date: Date(), resolution: res, snapshot: SnapshotStore.readSnapshot(resolution: res))
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }
}

struct ProbeWidgetView: View {
    let entry: ProbeEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Life OS · P0")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(entry.resolution.isAvailable ? "组容器 OK" : "组容器缺失")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(entry.resolution.isAvailable ? .green : .orange)
            }

            if let snap = entry.snapshot {
                HStack(spacing: 12) {
                    metric("烟", snap.todaySmokeCount.map { "\($0)" } ?? "未知")
                    metric("消费", snap.todaySpendCents.map { String(format: "¥%.2f", Double($0) / 100.0) } ?? "未知")
                    metric("睡眠", snap.sleepMinutes.map { "\($0)m" } ?? "未知")
                }
                Spacer(minLength: 2)
                HStack {
                    Text("探针码 \(snap.probeToken) · 共\(snap.totalEvents)条")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                Text(snap.lastSyncNote)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            } else {
                Text("暂无快照（请先打开主 App 写入）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Group: \(entry.resolution.groupId)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
        }
    }
}

@main
struct LifeOSProbeWidgetBundle: WidgetBundle {
    var body: some Widget {
        LifeOSProbeWidget()
    }
}

struct LifeOSProbeWidget: Widget {
    let kind: String = "LifeOSProbeWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ProbeTimelineProvider()) { entry in
            ProbeWidgetView(entry: entry)
        }
        .configurationDisplayName("Life OS 状态探针")
        .description("读取主程序原子快照，验证 AltStore 动态 App Groups 与离线状态展示。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
