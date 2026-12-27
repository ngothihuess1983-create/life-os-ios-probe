import Foundation
import Security
import Combine

/// Minimal Keychain wrapper for storing the 32-byte Bearer Token outside UserDefaults.
public enum TokenKeychain {
    private static let service = "com.savepoint26.lifeos.probe"
    private static let account = "hub_bearer_token"

    public static func save(_ token: String) {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    public static func load() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    public static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Reject redirects so Bearer Token is never forwarded to another host.
        completionHandler(nil)
    }
}

/// Manages LAN-only HTTP `/sync` and Apple-native `URLSessionWebSocketTask` notifications.
@MainActor
public final class HubClient: ObservableObject {
    @Published public var baseURLString: String {
        didSet { UserDefaults.standard.set(baseURLString, forKey: "lifeos_hub_base_url") }
    }
    @Published public var token: String {
        didSet { TokenKeychain.save(token) }
    }
    @Published public private(set) var wsState: String = "disconnected"
    @Published public private(set) var lastSyncStatus: String = "未同步"
    @Published public private(set) var lastRTTMs: Int? = nil

    private let store: ProbeStore
    private let session: URLSession
    private let redirectBlocker = NoRedirectDelegate()

    private var wsTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var fallbackPollTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt: Int = 0
    private var isForeground: Bool = false

    public var onDataChanged: (() -> Void)?
    public var onHealthPullRequested: ((String) async -> Void)?

    public init(store: ProbeStore = .shared) {
        self.store = store
        self.baseURLString = UserDefaults.standard.string(forKey: "lifeos_hub_base_url") ?? "http://192.168.31.86:8787"
        self.token = TokenKeychain.load()

        let cfg = URLSessionConfiguration.default
        cfg.allowsCellularAccess = false
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: cfg, delegate: redirectBlocker, delegateQueue: nil)
    }

    public func setForeground(_ active: Bool) {
        isForeground = active
        if active {
            connectWS()
            // LifeModel runs catch-up after committing any pending widget commands.
        } else {
            disconnectWS(reason: "backgrounded")
        }
    }

    public func checkHealth() async -> String {
        guard let url = endpointURL("/health") else { return "无效地址" }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        do {
            let start = Date()
            let (data, resp) = try await session.data(for: req)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            guard let http = resp as? HTTPURLResponse else { return "非 HTTP 响应" }
            if http.statusCode == 200,
               let parsed = try? JSONDecoder().decode(HealthStatusResponse.self, from: data),
               parsed.ok {
                lastRTTMs = ms
                return "健康 (\(ms)ms)"
            }
            return "HTTP \(http.statusCode)"
        } catch {
            return "不可达: \(error.localizedDescription)"
        }
    }

    private var activeSyncTask: Task<Bool, Never>?
    private var queuedSyncTask: Task<Bool, Never>?

    @discardableResult
    public func syncNow() async -> Bool {
        if let queued = queuedSyncTask {
            return await queued.value
        }
        if let running = activeSyncTask {
            let followUp = Task<Bool, Never> { @MainActor [weak self] in
                _ = await running.value
                guard let self else { return false }
                let me = self.queuedSyncTask
                self.queuedSyncTask = nil
                self.activeSyncTask = me
                let result = await self.performSingleSyncCycle()
                if self.activeSyncTask == me {
                    self.activeSyncTask = nil
                }
                return result
            }
            queuedSyncTask = followUp
            return await followUp.value
        }

        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            return await self.performSingleSyncCycle()
        }
        activeSyncTask = task
        let result = await task.value
        if activeSyncTask == task {
            activeSyncTask = nil
        }
        return result
    }

    private func performSingleSyncCycle() async -> Bool {
        guard let url = endpointURL("/sync") else {
            lastSyncStatus = "拒绝连接：仅允许家庭内网地址 (RFC1918/回环)"
            onDataChanged?()
            return false
        }
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            lastSyncStatus = "缺少 Bearer Token"
            onDataChanged?()
            return false
        }

        let started = Date()
        var totalSent = 0
        var totalReceived = 0
        var remoteHave: [String: Int64] = [:]
        var converged = false

        do {
            for round in 0..<64 {
                let localHave = try store.currentWatermarks()
                let outgoing = round == 0 ? [] : try store.localEventsMissing(forPeerHave: remoteHave, limit: 128)
                let body = SyncRequest(version: 1, replica: store.originId, have: localHave, events: outgoing)

                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
                let enc = JSONEncoder()
                enc.outputFormatting = [.sortedKeys]
                req.httpBody = try enc.encode(body)

                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    lastSyncStatus = "同步失败: 非 HTTP 响应"
                    onDataChanged?()
                    return false
                }
                if http.statusCode != 200 {
                    let code = (try? JSONDecoder().decode(HubErrorResponse.self, from: data))?.error ?? "http_\(http.statusCode)"
                    lastSyncStatus = "同步拒绝 (\(http.statusCode) \(code))"
                    onDataChanged?()
                    return false
                }

                let reply = try JSONDecoder().decode(SyncResponse.self, from: data)
                guard reply.version == 1, reply.events.count <= 128,
                      reply.have.allSatisfy({ SyncEvent.validID($0.key) && (0...9_007_199_254_740_991).contains($0.value) }) else {
                    lastSyncStatus = "协议版本不匹配 (v\(reply.version))"
                    onDataChanged?()
                    return false
                }
                totalSent += outgoing.count
                remoteHave = reply.have
                if !reply.events.isEmpty {
                    let ingested = try store.ingestRemoteEvents(reply.events)
                    totalReceived += ingested
                }

                let nextOutgoing = try store.localEventsMissing(forPeerHave: remoteHave, limit: 1)
                if !reply.more && nextOutgoing.isEmpty {
                    converged = true
                    break
                }
            }

            let ms = Int(Date().timeIntervalSince(started) * 1000)
            lastRTTMs = ms
            if converged {
                lastSyncStatus = "同步成功 +\(totalReceived)/↑\(totalSent) (\(ms)ms)"
                onDataChanged?()
                return true
            } else {
                lastSyncStatus = "同步未收敛（超出 64 页上限，+\(totalReceived)/↑\(totalSent)）"
                onDataChanged?()
                return false
            }
        } catch {
            lastSyncStatus = "离线/失败: \(error.localizedDescription)"
            onDataChanged?()
            return false
        }
    }

    public func connectWS() {
        guard isForeground else { return }
        disconnectWS(reason: "reconnect", clearRetry: false)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let wsURL = wsEndpointURL(), !cleanToken.isEmpty else {
            wsState = "unconfigured"
            startFallbackPoll()
            return
        }

        var req = URLRequest(url: wsURL)
        req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: req)
        self.wsTask = task
        wsState = "connecting"
        task.resume()

        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
        pingTask = Task { [weak self] in
            await self?.pingLoop(task: task)
        }
    }

    public func disconnectWS(reason: String, clearRetry: Bool = true) {
        receiveTask?.cancel()
        pingTask?.cancel()
        fallbackPollTask?.cancel()
        if clearRetry {
            reconnectTask?.cancel()
            reconnectAttempt = 0
        }
        wsTask?.cancel(with: .normalClosure, reason: Data(reason.utf8))
        wsTask = nil
        wsState = "disconnected (\(reason))"
    }

    public func sendHealthResult(requestId: String, status: String) async {
        guard let wsTask else { return }
        let allowed: Set<String> = ["ok", "denied", "unavailable", "error"]
        let safeStatus = allowed.contains(status) ? status : "error"
        let msg = WSHealthResultMessage(requestId: requestId, status: safeStatus)
        guard let data = try? JSONEncoder().encode(msg),
              let text = String(data: data, encoding: .utf8) else { return }
        try? await wsTask.send(.string(text))
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                reconnectAttempt = 0
                fallbackPollTask?.cancel()
                wsState = "connected"

                let payloadData: Data
                switch message {
                case .string(let s):
                    payloadData = Data(s.utf8)
                case .data:
                    // Per sync-v1.md, only UTF-8 JSON text frames are valid.
                    task.cancel(with: .unsupportedData, reason: nil)
                    continue
                @unknown default:
                    continue
                }
                guard let decoded = try? JSONDecoder().decode(WSIncomingMessage.self, from: payloadData) else {
                    continue
                }
                switch decoded.type {
                case "hello":
                    wsState = "connected (v\(decoded.version ?? 1) · \(decoded.replica ?? "hub"))"
                    // Per sync-v1.md: always run catch-up sync upon every successful foreground WS connection.
                    Task { _ = await self.syncNow() }
                case "changed":
                    _ = await syncNow()
                case "health.pull":
                    if let reqId = decoded.requestId {
                        await onHealthPullRequested?(reqId)
                    }
                default:
                    break
                }
            } catch {
                if !Task.isCancelled {
                    wsState = "disconnected"
                    scheduleReconnect()
                }
                break
            }
        }
    }

    private func pingLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(25))
            if Task.isCancelled { break }
            let pongOk = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    await withCheckedContinuation { cont in
                        task.sendPing { err in cont.resume(returning: err == nil) }
                    }
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(8))
                    return false
                }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
            if !pongOk {
                wsState = "ping-timeout"
                task.cancel(with: .goingAway, reason: nil)
                scheduleReconnect()
                break
            }
        }
    }

    private func scheduleReconnect() {
        guard isForeground else { return }
        startFallbackPoll()
        reconnectTask?.cancel()
        let delays: [Double] = [1, 2, 4, 8, 16, 30]
        let base = delays[min(reconnectAttempt, delays.count - 1)]
        reconnectAttempt += 1
        let jitter = Double.random(in: 0...(base * 0.25))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(base + jitter))
            guard !Task.isCancelled else { return }
            self?.connectWS()
        }
    }

    private func startFallbackPoll() {
        fallbackPollTask?.cancel()
        fallbackPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self, self.isForeground else { break }
                await self.syncNow()
            }
        }
    }

    private func endpointURL(_ path: String) -> URL? {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed + path),
              let scheme = url.scheme?.lowercased(),
              scheme == "http",
              let host = url.host,
              Self.isAllowedLANHost(host) else {
            return nil
        }
        return url
    }

    private func wsEndpointURL() -> URL? {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard trimmed.lowercased().hasPrefix("http://"),
              let url = URL(string: "ws://" + trimmed.dropFirst("http://".count) + "/ws"),
              let host = url.host,
              Self.isAllowedLANHost(host) else {
            return nil
        }
        return url
    }

    /// Strictly restricts plaintext Bearer Token traffic to loopback or canonical decimal RFC1918 IPv4 addresses.
    public static func isAllowedLANHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "127.0.0.1" || lower == "localhost" { return true }
        let parts = lower.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [Int] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, part.count <= 3 else { return false }
            guard part.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return false }
            if part.count > 1 && part.hasPrefix("0") { return false }
            guard let val = Int(part), val >= 0, val <= 255 else { return false }
            octets.append(val)
        }
        let (a, b) = (octets[0], octets[1])
        return a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168)
    }
}
