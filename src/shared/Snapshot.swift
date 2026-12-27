import Foundation

/// Resolves the active App Group dynamically so AltStore v2.3+ free re-signing
/// (which appends the free Team ID into `ALTAppGroups`) works without hardcoding.
public struct AppGroupResolution: Sendable, Equatable {
    public let groupId: String
    public let source: String
    public let containerURL: URL?

    public var isAvailable: Bool { containerURL != nil }
}

public enum AppGroupResolver {
    public static let defaultGroupId = "group.com.savepoint26.lifeos.probe"

    public static func resolve(bundle: Bundle = .main, fileManager: FileManager = .default) -> AppGroupResolution {
        if let altGroups = bundle.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
           let first = altGroups.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            let url = fileManager.containerURL(forSecurityApplicationGroupIdentifier: first)
            return AppGroupResolution(groupId: first, source: "ALTAppGroups", containerURL: url)
        }
        if let altGroup = bundle.object(forInfoDictionaryKey: "ALTAppGroup") as? String,
           !altGroup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = fileManager.containerURL(forSecurityApplicationGroupIdentifier: altGroup)
            return AppGroupResolution(groupId: altGroup, source: "ALTAppGroup", containerURL: url)
        }
        let url = fileManager.containerURL(forSecurityApplicationGroupIdentifier: defaultGroupId)
        return AppGroupResolution(groupId: defaultGroupId, source: "default", containerURL: url)
    }
}

/// Atomic snapshot written by the main app and read-only consumed by WidgetKit.
/// Eliminates multi-process SQLite contention between main app and widget extension.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public let updatedAtMs: Int64
    public let probeToken: String
    public let totalEvents: Int
    public let todaySmokeCount: Int?
    public let todaySpendCents: Int?
    public let sleepMinutes: Int?
    public let lastSyncNote: String
    public let resolvedGroupId: String

    public init(
        updatedAtMs: Int64,
        probeToken: String,
        totalEvents: Int,
        todaySmokeCount: Int?,
        todaySpendCents: Int?,
        sleepMinutes: Int?,
        lastSyncNote: String,
        resolvedGroupId: String
    ) {
        self.updatedAtMs = updatedAtMs
        self.probeToken = probeToken
        self.totalEvents = totalEvents
        self.todaySmokeCount = todaySmokeCount
        self.todaySpendCents = todaySpendCents
        self.sleepMinutes = sleepMinutes
        self.lastSyncNote = lastSyncNote
        self.resolvedGroupId = resolvedGroupId
    }
}

/// Lightweight command file dropped by Widget/Intent into shared container inbox
/// and idempotently drained by the main app into SQLite.
public struct PendingCommand: Codable, Sendable, Identifiable {
    public var id: String { commandId }
    public let commandId: String
    public let kind: String
    public let entityId: String
    public let occurredAtMs: Int64
    public let payload: String

    public init(commandId: String = UUID().uuidString.lowercased(), kind: String, entityId: String, occurredAtMs: Int64, payload: String) {
        self.commandId = commandId
        self.kind = kind
        self.entityId = entityId
        self.occurredAtMs = occurredAtMs
        self.payload = payload
    }
}

public enum SnapshotStore {
    private static let snapshotFileName = "widget_snapshot.json"
    private static let inboxDirName = "inbox"

    public static func snapshotURL(resolution: AppGroupResolution = AppGroupResolver.resolve()) -> URL? {
        resolution.containerURL?.appendingPathComponent(snapshotFileName, isDirectory: false)
    }

    public static func inboxDirectoryURL(resolution: AppGroupResolution = AppGroupResolver.resolve()) -> URL? {
        resolution.containerURL?.appendingPathComponent(inboxDirName, isDirectory: true)
    }

    public static func writeSnapshot(_ snapshot: WidgetSnapshot, resolution: AppGroupResolution = AppGroupResolver.resolve()) throws -> URL {
        guard let url = snapshotURL(resolution: resolution) else {
            throw NSError(domain: "LifeOS.Snapshot", code: 1, userInfo: [NSLocalizedDescriptionKey: "App Group container unavailable (\(resolution.groupId))"])
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: url, options: [.atomic])
        return url
    }

    public static func readSnapshot(resolution: AppGroupResolution = AppGroupResolver.resolve()) -> WidgetSnapshot? {
        guard let url = snapshotURL(resolution: resolution),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    public static func enqueueCommand(_ command: PendingCommand, resolution: AppGroupResolution = AppGroupResolver.resolve()) throws -> URL {
        guard let dir = inboxDirectoryURL(resolution: resolution) else {
            throw NSError(domain: "LifeOS.Snapshot", code: 2, userInfo: [NSLocalizedDescriptionKey: "App Group inbox unavailable (\(resolution.groupId))"])
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("\(command.commandId).json", isDirectory: false)
        let data = try JSONEncoder().encode(command)
        try data.write(to: fileURL, options: [.atomic])
        return fileURL
    }

    public static func drainCommands(resolution: AppGroupResolution = AppGroupResolver.resolve()) -> [(URL, PendingCommand)] {
        guard let dir = inboxDirectoryURL(resolution: resolution),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        return files
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let cmd = try? decoder.decode(PendingCommand.self, from: data) else {
                    return nil
                }
                return (url, cmd)
            }
    }
}
