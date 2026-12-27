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
        var candidates: [(groupId: String, source: String)] = []

        if let altGroups = bundle.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            for raw in altGroups {
                let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !id.isEmpty { candidates.append((id, "ALTAppGroups")) }
            }
        }
        if let altGroup = bundle.object(forInfoDictionaryKey: "ALTAppGroup") as? String {
            let id = altGroup.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty { candidates.append((id, "ALTAppGroup")) }
        }
        for id in appGroupsFromEmbeddedProvision(in: bundle) {
            candidates.append((id, "mobileprovision"))
        }
        if bundle.bundleURL.pathExtension == "appex" {
            let parentAppURL = bundle.bundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            if let parentBundle = Bundle(url: parentAppURL) {
                for id in appGroupsFromEmbeddedProvision(in: parentBundle) {
                    candidates.append((id, "parent-mobileprovision"))
                }
            }
        }
        candidates.append((defaultGroupId, "default"))

        var seen = Set<String>()
        var firstFallback: AppGroupResolution?
        for item in candidates where seen.insert(item.groupId).inserted {
            let url = fileManager.containerURL(forSecurityApplicationGroupIdentifier: item.groupId)
            let res = AppGroupResolution(groupId: item.groupId, source: item.source, containerURL: url)
            if url != nil {
                return res
            }
            if firstFallback == nil {
                firstFallback = res
            }
        }
        return firstFallback ?? AppGroupResolution(groupId: defaultGroupId, source: "default", containerURL: nil)
    }

    /// Extracts `Entitlements["com.apple.security.application-groups"]` from the
    /// CMS-signed `embedded.mobileprovision` bundled by sideloaders (iloader,
    /// SideStore, AltStore, Sideloadly, Xcode) so TeamID-rewritten App Groups
    /// work automatically even when `ALTAppGroups` is not written to Info.plist.
    public static func appGroupsFromEmbeddedProvision(in bundle: Bundle) -> [String] {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else {
            return []
        }
        let openTag = Data("<plist".utf8)
        let closeTag = Data("</plist>".utf8)
        guard let start = data.range(of: openTag)?.lowerBound,
              let end = data.range(of: closeTag, in: start..<data.endIndex)?.upperBound else {
            return []
        }
        let plistData = data.subdata(in: start..<end)
        guard let obj = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dict = obj as? [String: Any],
              let entitlements = dict["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else {
            return []
        }
        return groups
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// Atomic snapshot written by the main app and read-only consumed by WidgetKit.
/// Eliminates multi-process SQLite contention between main app and widget extension.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public let updatedAtMs: Int64

    public let businessDate: String
    public let hidden: Bool
    public let appliedCommands: [String]
    public let todaySmokeCount: Int?
    public let todaySpendCents: Int?
    public let sleepMinutes: Int?

    public init(
        updatedAtMs: Int64,
        businessDate: String,
        hidden: Bool,
        appliedCommands: [String],
        todaySmokeCount: Int?,
        todaySpendCents: Int?,
        sleepMinutes: Int?
    ) {
        self.updatedAtMs = updatedAtMs
        self.businessDate = businessDate
        self.hidden = hidden
        self.appliedCommands = appliedCommands
        self.todaySmokeCount = todaySmokeCount
        self.todaySpendCents = todaySpendCents
        self.sleepMinutes = sleepMinutes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        updatedAtMs = try c.decode(Int64.self, forKey: .updatedAtMs)
        businessDate = try c.decodeIfPresent(String.self, forKey: .businessDate) ?? ""
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        appliedCommands = try c.decodeIfPresent([String].self, forKey: .appliedCommands) ?? []
        todaySmokeCount = try c.decodeIfPresent(Int.self, forKey: .todaySmokeCount)
        todaySpendCents = try c.decodeIfPresent(Int.self, forKey: .todaySpendCents)
        sleepMinutes = try c.decodeIfPresent(Int.self, forKey: .sleepMinutes)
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
    public let timezone: String?

    public init(commandId: String = UUID().uuidString.lowercased(), kind: String, entityId: String, occurredAtMs: Int64, payload: String) {
        self.commandId = commandId
        self.kind = kind
        self.entityId = entityId
        self.occurredAtMs = occurredAtMs
        self.payload = payload
        self.timezone = TimeZone.current.identifier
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
