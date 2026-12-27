import SwiftUI
import WidgetKit
import AppIntents

struct AddSmokeIntent: AppIntent {
    static let title: LocalizedStringResource = "今天记烟 +1"
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        let now = Date()
        let payload: [String: JSONValue] = [
            "count": .int(1), "business_date": .string(Day.key(now)), "source": .string("widget")
        ]
        let command = PendingCommand(kind: "smoke", entityId: "smoke-\(UUID().uuidString.lowercased())",
                                     occurredAtMs: Int64(now.timeIntervalSince1970 * 1000),
                                     payload: String(decoding: try JSONEncoder().encode(payload), as: UTF8.self))
        _ = try SnapshotStore.enqueueCommand(command)
        WidgetCenter.shared.reloadTimelines(ofKind: "LifeOSProbeWidget")
        return .result()
    }
}

struct ProbeEntry: TimelineEntry {
    let date: Date
    let hidden: Bool
    let available: Bool
    let staleSnapshot: Bool
    let smoke: Int?
    let spend: Int?
    let sleep: Int?
}

struct ProbeTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> ProbeEntry {
        ProbeEntry(date: Date(), hidden: false, available: true, staleSnapshot: false, smoke: nil, spend: nil, sleep: nil)
    }

    private func entry(_ date: Date) -> ProbeEntry {
        let resolution = AppGroupResolver.resolve()
        let day = Day.key(date)
        let pending = SnapshotStore.drainCommands(resolution: resolution)
        let snapshot = SnapshotStore.readSnapshot(resolution: resolution)
        let current = snapshot?.businessDate == day ? snapshot : nil
        let isStale = snapshot != nil && current == nil
        let applied = Set(snapshot?.appliedCommands ?? [])
        let extra = pending.filter { item in
            let command = item.1
            guard command.kind == "smoke", !applied.contains(command.commandId),
                  let payload = try? JSONDecoder().decode([String: JSONValue].self, from: Data(command.payload.utf8))
            else { return false }
            return payload["business_date"]?.stringValue == day
        }.count
        let smoke = extra > 0 ? (current?.todaySmokeCount ?? 0) + extra : current?.todaySmokeCount
        return ProbeEntry(date: date, hidden: snapshot?.hidden ?? false,
                          available: resolution.isAvailable, staleSnapshot: isStale,
                          smoke: smoke, spend: current?.todaySpendCents, sleep: current?.sleepMinutes)
    }

    func getSnapshot(in context: Context, completion: @escaping (ProbeEntry) -> Void) {
        completion(entry(Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ProbeEntry>) -> Void) {
        let now = Date()
        let midnight = Day.nextMidnight(now)
        completion(Timeline(entries: [entry(now), entry(midnight)], policy: .after(midnight)))
    }
}

struct ProbeWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var scheme
    let entry: ProbeEntry

    private var smoke: String { entry.smoke.map { "\($0) 支" } ?? "未知" }
    private var spend: String { entry.spend.map(Day.money) ?? "未知" }
    private var sleep: String { entry.sleep.map { "\($0) 分" } ?? "未知" }

    var body: some View {
        Group {
            if !entry.available {
                Text("共享容器不可用").font(.caption)
            } else if entry.hidden {
                Label("已隐藏", systemImage: "lock")
            } else if family == .accessoryInline {
                Text(entry.staleSnapshot ? "昨日快照 · 待刷新" : "烟 \(smoke) · \(spend)")
            } else if family == .accessoryCircular {
                VStack(spacing: 0) {
                    Image(systemName: "flame")
                    Text(smoke).font(.caption.bold())
                }
            } else if family == .accessoryRectangular {
                VStack(alignment: .leading) {
                    Text(entry.staleSnapshot ? "昨日快照 · \(spend)" : "烟 \(smoke)   \(spend)").bold()
                    Text("睡眠 \(sleep)").font(.caption)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(entry.date, format: .dateTime.month().day()).font(.caption.weight(.semibold))
                        if entry.staleSnapshot {
                            Text("昨日快照")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.secondary.opacity(0.18), in: Capsule())
                        }
                        Spacer()
                        Image(systemName: "ticket")
                    }.foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if family == .systemMedium {
                        HStack {
                            metric("抽烟", smoke)
                            Spacer()
                            metric("睡眠", sleep)
                            Spacer()
                            metric("消费", spend)
                        }
                        Button(intent: AddSmokeIntent()) {
                            Label("今天记烟 +1", systemImage: "plus.circle").frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered)
                    } else {
                        Text(spend).font(.title2.bold())
                        Text("烟  \(smoke)").font(.subheadline)
                        Text("睡眠  \(sleep)").font(.subheadline)
                    }
                }
            }
        }
        .fontDesign(.rounded).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        .containerBackground(for: .widget) {
            if (family == .systemSmall || family == .systemMedium) && renderingMode == .fullColor {
                scheme == .dark
                    ? Color(red: 0.16, green: 0.15, blue: 0.135)
                    : Color(red: 1, green: 0.989, blue: 0.969)
            } else {
                Color.clear
            }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline)
        }
    }
}

@main
struct LifeOSProbeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LifeOSProbeWidget", provider: ProbeTimelineProvider()) { entry in
            ProbeWidgetView(entry: entry)
        }
        .configurationDisplayName("Life OS")
        .description("今日记录。中号可记烟，打开应用时写入本地账本。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}
