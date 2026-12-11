import Foundation
import AppKit
import Network
import Darwin
import Combine

public struct DiscoveredSyncDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let address: String
    public let port: Int
    public let source: String // "tailscale" | "lan"
    public let os: String?

    public init(id: String, name: String, address: String, port: Int, source: String, os: String? = nil) {
        self.id = id
        self.name = name
        self.address = address
        self.port = port
        self.source = source
        self.os = os
    }
}

public struct PairRequestDTO: Codable, Sendable {
    public let deviceName: String
    public let address: String
    public let port: Int
    public let code: String
    public let proposedKey: String
    public let source: String
}

public struct PairResponseDTO: Codable, Sendable {
    public let accepted: Bool
    public let deviceName: String
    public let port: Int
}

public struct TailscaleClipDTO: Codable, Sendable {
    public let id: String
    public let contentHash: String
    public let type: String
    public let customTitle: String?
    public let plainText: String?
    public let linkTitle: String?
    public let linkDesc: String?
    public let metaJSON: String?
    public let sourceAppName: String?
    public let createdAt: Int64
    public let lastUsedAt: Int64
    public let imageBase64: String?
    public let imageMimeType: String?
    public let rtfBase64: String?
    public let rtfIsHTML: Bool?
}

public struct TailscalePullResponse: Codable, Sendable {
    public let clips: [TailscaleClipDTO]
}

public struct TailscaleHealthResponse: Codable, Sendable {
    public let app: String
    public let status: String
    public let device: String?
}

public final class TailscaleSyncManager: ObservableObject {
    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var localTailscaleIP: String?
    @Published public private(set) var localLANIP: String?
    @Published public private(set) var statusMessage: String = "Stopped"
    @Published public private(set) var lastSyncFeedback: String?
    @Published public private(set) var isSyncing: Bool = false
    @Published public private(set) var isTestingConnection: Bool = false
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var pairingDeviceId: String?
    @Published public private(set) var discoveredDevices: [DiscoveredSyncDevice] = []

    private let database: DatabaseManager
    private let blobStorage: BlobStorage
    private let pasteEngine: PasteEngine?
    private let settings: SlipSettings

    private let serverQueue = DispatchQueue(label: "com.slip.tailscale.server", qos: .utility)
    private let cliQueue = DispatchQueue(label: "com.slip.tailscale.cli", qos: .utility)
    private let hashLock = NSLock()
    private let authLock = NSLock()
    private var cachedLocalKey: String = ""
    private var cachedEnabledPeerKeys: [String] = []
    private var settingsCancellables = Set<AnyCancellable>()
    private var recentRemoteHashes: [String: Date] = [:]
    private var listener: NWListener?
    private var bonjourBrowser: NWBrowser?
    private var activeBonjourProbes: [String: NWConnection] = [:]
    private var resolvedLANDevices: [DiscoveredSyncDevice] = []
    private var isPairingPromptActive: Bool = false
    private var lastPairRequestAt: Date = .distantPast
    private let session: URLSession
    private let pairingSession: URLSession

    public init(
        database: DatabaseManager,
        blobStorage: BlobStorage,
        pasteEngine: PasteEngine? = nil,
        settings: SlipSettings = .shared
    ) {
        self.database = database
        self.blobStorage = blobStorage
        self.pasteEngine = pasteEngine
        self.settings = settings

        // CRITICAL: connectionProxyDictionary = [:] bypasses macOS system HTTP/SOCKS proxies (Clash/Surge/etc.)
        // so direct requests to Tailscale 100.x.y.z and LAN 192.168.x.x never get hijacked by a local proxy!
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.httpCookieAcceptPolicy = .never
        config.connectionProxyDictionary = [:]
        self.session = URLSession(configuration: config)

        let pairConfig = URLSessionConfiguration.ephemeral
        pairConfig.timeoutIntervalForRequest = 65
        pairConfig.timeoutIntervalForResource = 70
        pairConfig.httpCookieAcceptPolicy = .never
        pairConfig.connectionProxyDictionary = [:]
        self.pairingSession = URLSession(configuration: pairConfig)

        syncAuthSnapshot()
        settings.$tailscaleLocalKey
            .sink { [weak self] newKey in
                guard let self else { return }
                self.authLock.lock()
                self.cachedLocalKey = newKey
                self.authLock.unlock()
            }
            .store(in: &settingsCancellables)
        settings.$syncPeers
            .sink { [weak self] newPeers in
                guard let self else { return }
                let keys = newPeers.filter(\.isEnabled).map(\.sharedKey)
                self.authLock.lock()
                self.cachedEnabledPeerKeys = keys
                self.authLock.unlock()
            }
            .store(in: &settingsCancellables)

        refreshStatus()
        if settings.tailscaleEnabled {
            startListener()
            if !settings.syncPeers.isEmpty || !settings.tailscalePeerAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    self?.pullFromAllPeers(limit: 20, silent: true)
                }
            }
        }
    }

    private func syncAuthSnapshot() {
        let local = settings.tailscaleLocalKey
        let peerKeys = settings.syncPeers.filter(\.isEnabled).map(\.sharedKey)
        authLock.lock()
        cachedLocalKey = local
        cachedEnabledPeerKeys = peerKeys
        authLock.unlock()
    }

    private func isAuthorizedToken(_ presentedToken: String) -> Bool {
        authLock.lock()
        let local = cachedLocalKey
        let peerKeys = cachedEnabledPeerKeys
        authLock.unlock()
        if Self.constantTimeEqual(presentedToken, local) {
            return true
        }
        return peerKeys.contains { Self.constantTimeEqual(presentedToken, $0) }
    }

    public static func localDeviceName() -> String {
        let host = ProcessInfo.processInfo.hostName
        if host.hasSuffix(".local") {
            return String(host.dropLast(".local".count))
        }
        return host
    }

    public static func isSyncableType(_ type: ClipItemType) -> Bool {
        type != .file
    }

    private func markRemoteHash(_ hash: String) {
        hashLock.lock()
        defer { hashLock.unlock() }
        let now = Date()
        recentRemoteHashes = recentRemoteHashes.filter { now.timeIntervalSince($0.value) < 30 }
        recentRemoteHashes[hash] = now
    }

    private func isRecentRemoteHash(_ hash: String) -> Bool {
        hashLock.lock()
        defer { hashLock.unlock() }
        guard let ts = recentRemoteHashes[hash] else { return false }
        return Date().timeIntervalSince(ts) < 30
    }

    // MARK: - Tailscale Interface & Status Helpers

    public static func isTailscaleIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        // Tailscale CGNAT range: 100.64.0.0/10 (100.64.0.0 - 100.127.255.255)
        return parts[0] == 100 && (parts[1] & 0xC0) == 64
    }

    public static func detectLocalTailscaleIP() -> String? {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else { return nil }
        defer { freeifaddrs(ifaddrPointer) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let iface = current.pointee
            let flags = Int32(iface.ifa_flags)
            let name = String(cString: iface.ifa_name)
            if (flags & IFF_UP) != 0,
               (flags & IFF_RUNNING) != 0,
               name.hasPrefix("utun"),
               let addr = iface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if isTailscaleIPv4(ip) {
                        return ip
                    }
                }
            }
            ptr = iface.ifa_next
        }
        return nil
    }

    public static func maskKey(_ key: String) -> String {
        guard key.count > 16 else { return String(repeating: "•", count: max(4, key.count)) }
        let prefix = key.prefix(10)
        let suffix = key.suffix(6)
        return "\(prefix)••••••••\(suffix)"
    }

    public static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count, !aBytes.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }

    public static func buildPeerBaseURL(peerAddress: String, defaultPort: Int) -> URL? {
        var trimmed = peerAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") {
            trimmed = "http://\(trimmed)"
        }
        guard var comps = URLComponents(string: trimmed), let host = comps.host, !host.isEmpty else {
            return nil
        }
        if comps.port == nil {
            comps.port = defaultPort
        }
        comps.path = ""
        comps.query = nil
        return comps.url
    }

    public var effectivePeerKey: String {
        let custom = settings.tailscalePeerKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? settings.tailscaleLocalKey : custom
    }

    public func refreshStatus() {
        let detectedTS = Self.detectLocalTailscaleIP()
        let detectedLAN = NetworkInterfaceHelper.availableLANInterfaces().first?.ipAddress
        DispatchQueue.main.async {
            self.localTailscaleIP = detectedTS
            self.localLANIP = detectedLAN
            self.updateStatusText()
        }
    }

    private func updateStatusText() {
        let primaryIP = localTailscaleIP ?? localLANIP
        if isListening {
            if let ip = primaryIP {
                statusMessage = "Running (\(ip):\(settings.tailscalePort))"
            } else {
                statusMessage = "Listening (:\(settings.tailscalePort))"
            }
        } else {
            if let ip = primaryIP {
                statusMessage = "Stopped (\(ip))"
            } else {
                statusMessage = "Stopped"
            }
        }
    }

    // MARK: - Listener Lifecycle

    public func setEnabled(_ enabled: Bool) {
        settings.tailscaleEnabled = enabled
        if enabled {
            startListener()
        } else {
            stopListener()
        }
    }

    public func restartListenerIfEnabled() {
        if settings.tailscaleEnabled {
            startListener()
        }
    }

    public func startListener() {
        stopListener()
        let portValue = UInt16(max(1024, min(65535, settings.tailscalePort)))
        guard let nwPort = NWEndpoint.Port(rawValue: portValue) else { return }

        serverQueue.async { [weak self] in
            guard let self else { return }
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                let newListener = try NWListener(using: params, on: nwPort)
                // Advertise over local Bonjour so Macs on the same Wi-Fi auto-discover each other
                let txt = NWTXTRecord(["port": "\(portValue)", "app": "Slip"])
                newListener.service = NWListener.Service(
                    name: Self.localDeviceName(),
                    type: "_slip-sync._tcp",
                    txtRecord: txt
                )
                newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                    guard let self, let newListener else { return }
                    guard self.listener === newListener else { return }
                    DispatchQueue.main.async {
                        switch state {
                        case .ready:
                            self.isListening = true
                            self.localTailscaleIP = Self.detectLocalTailscaleIP()
                            self.updateStatusText()
                        case .failed(let error):
                            self.isListening = false
                            self.statusMessage = "Error: \(error.localizedDescription)"
                        case .cancelled:
                            self.isListening = false
                            self.updateStatusText()
                        default:
                            break
                        }
                    }
                }
                newListener.newConnectionHandler = { [weak self] conn in
                    self?.handleConnection(conn)
                }
                self.listener = newListener
                newListener.start(queue: self.serverQueue)
            } catch {
                DispatchQueue.main.async {
                    self.isListening = false
                    self.statusMessage = "Error: \(error.localizedDescription)"
                }
            }
        }
    }

    public func stopListener() {
        serverQueue.async { [weak self] in
            self?.listener?.cancel()
            self?.listener = nil
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isListening = false
            self.updateStatusText()
        }
    }

    public func resetLocalKey() {
        settings.tailscaleLocalKey = SlipSettings.generateHexKey(byteCount: 32)
    }

    @discardableResult
    public func importLocalKey(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 16 else { return false }
        settings.tailscaleLocalKey = trimmed
        return true
    }

    // MARK: - Automatic Discovery (Tailscale CLI + LAN Bonjour) & Mutual Pairing

    public func discoverDevices() {
        DispatchQueue.main.async {
            self.isScanning = true
        }

        // 1. Discover Tailscale Tailnet peers via local Tailscale CLI on a dedicated queue with 5s timeout
        let defaultPort = settings.tailscalePort
        cliQueue.async { [weak self] in
            guard let self else { return }
            let tsDevices = Self.discoverTailscalePeersViaCLI(defaultPort: defaultPort)
            DispatchQueue.main.async {
                self.mergeDiscoveredDevices(tsDevices, source: "tailscale")
            }
        }

        // 2. Discover local LAN Macs via Bonjour (_slip-sync._tcp)
        serverQueue.async { [weak self] in
            guard let self else { return }
            self.cancelBonjourDiscoveryOnQueue()
            self.resolvedLANDevices.removeAll()
            let params = NWParameters()
            params.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_slip-sync._tcp", domain: nil), using: params)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                self?.resolveBonjourResults(results)
            }
            self.bonjourBrowser = browser
            browser.start(queue: self.serverQueue)

            self.serverQueue.asyncAfter(deadline: .now() + 3.5) { [weak self, weak browser] in
                guard let self, self.bonjourBrowser === browser else { return }
                let lanSnapshot = self.resolvedLANDevices
                self.cancelBonjourDiscoveryOnQueue()
                DispatchQueue.main.async {
                    self.mergeDiscoveredDevices(lanSnapshot, source: "lan")
                    self.isScanning = false
                }
            }
        }
    }

    private func cancelBonjourDiscoveryOnQueue() {
        bonjourBrowser?.cancel()
        bonjourBrowser = nil
        for (_, conn) in activeBonjourProbes {
            conn.cancel()
        }
        activeBonjourProbes.removeAll()
    }

    private func mergeDiscoveredDevices(_ incoming: [DiscoveredSyncDevice], source: String) {
        var existing = discoveredDevices.filter { $0.source != source }
        let localTS = localTailscaleIP
        let localLAN = localLANIP
        for dev in incoming {
            if dev.address == localTS || dev.address == localLAN || dev.address == "127.0.0.1" {
                continue
            }
            if !existing.contains(where: { $0.address == dev.address }) {
                existing.append(dev)
            }
        }
        discoveredDevices = existing.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func resolveBonjourResults(_ results: Set<NWBrowser.Result>) {
        let myName = Self.localDeviceName()
        for result in results {
            guard case .service(let serviceName, _, _, _) = result.endpoint else { continue }
            if serviceName == myName { continue }
            // Skip if already probing or already resolved this service in the current scan
            if activeBonjourProbes[serviceName] != nil || resolvedLANDevices.contains(where: { $0.name == serviceName }) {
                continue
            }
            var advertisedPort = settings.tailscalePort
            if case .bonjour(let txt) = result.metadata,
               let portStr = txt["port"], let parsedPort = Int(portStr) {
                advertisedPort = parsedPort
            }
            let conn = NWConnection(to: result.endpoint, using: .tcp)
            activeBonjourProbes[serviceName] = conn
            conn.stateUpdateHandler = { [weak self, weak conn] state in
                guard let self, let conn else { return }
                if case .ready = state {
                    if let remote = conn.currentPath?.remoteEndpoint,
                       let ip = Self.remoteIPString(from: remote) {
                        let portNum: Int
                        if case .hostPort(_, let port) = remote, Int(port.rawValue) > 0 {
                            portNum = Int(port.rawValue)
                        } else {
                            portNum = advertisedPort
                        }
                        let dev = DiscoveredSyncDevice(
                            id: "lan:\(ip):\(portNum)",
                            name: serviceName,
                            address: ip,
                            port: portNum,
                            source: "lan",
                            os: "macOS"
                        )
                        if !self.resolvedLANDevices.contains(where: { $0.address == ip }) {
                            self.resolvedLANDevices.append(dev)
                        }
                        let snapshot = self.resolvedLANDevices
                        DispatchQueue.main.async {
                            self.mergeDiscoveredDevices(snapshot, source: "lan")
                        }
                    }
                    self.activeBonjourProbes.removeValue(forKey: serviceName)
                    conn.cancel()
                } else if case .failed = state {
                    self.activeBonjourProbes.removeValue(forKey: serviceName)
                    conn.cancel()
                }
            }
            conn.start(queue: serverQueue)
        }
    }

    private static func discoverTailscalePeersViaCLI(defaultPort: Int) -> [DiscoveredSyncDevice] {
        let candidatePaths = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale"
        ]
        guard let binary = candidatePaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return []
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = ["status", "--json"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let timeoutItem = DispatchWorkItem {
                if proc.isRunning {
                    proc.terminate()
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5.0, execute: timeoutItem)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            timeoutItem.cancel()
            guard proc.terminationStatus == 0,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let peers = root["Peer"] as? [String: Any] else {
                return []
            }
            var found: [DiscoveredSyncDevice] = []
            for (_, rawPeer) in peers {
                guard let info = rawPeer as? [String: Any] else { continue }
                let isOnline = (info["Online"] as? Bool) ?? false
                guard isOnline else { continue }
                let ips = (info["TailscaleIPs"] as? [String]) ?? []
                guard let ipv4 = ips.first(where: { isTailscaleIPv4($0) }) else { continue }
                let hostName = (info["HostName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let dnsName = (info["DNSName"] as? String)?.split(separator: ".").first.map(String.init)
                let displayName = (hostName?.isEmpty == false ? hostName! : (dnsName ?? ipv4))
                let os = info["OS"] as? String
                found.append(DiscoveredSyncDevice(
                    id: "ts:\(ipv4)",
                    name: displayName,
                    address: ipv4,
                    port: defaultPort,
                    source: "tailscale",
                    os: os
                ))
            }
            return found
        } catch {
            return []
        }
    }

    public func requestPairing(with device: DiscoveredSyncDevice) {
        guard let baseURL = Self.buildPeerBaseURL(peerAddress: device.address, defaultPort: device.port) else {
            DispatchQueue.main.async { self.lastSyncFeedback = L10n.t("ts.err_invalid_peer") }
            return
        }
        if !settings.tailscaleEnabled {
            setEnabled(true)
        }
        let code = String(format: "%06d", Int.random(in: 100000...999999))
        let formattedCode = "\(code.prefix(3)) \(code.suffix(3))"
        let proposedKey = SlipSettings.generateHexKey(byteCount: 32)
        let myAddress = (device.source == "tailscale" ? (localTailscaleIP ?? localLANIP) : (localLANIP ?? localTailscaleIP)) ?? ""
        let reqDTO = PairRequestDTO(
            deviceName: Self.localDeviceName(),
            address: myAddress,
            port: settings.tailscalePort,
            code: formattedCode,
            proposedKey: proposedKey,
            source: device.source
        )
        guard let body = try? JSONEncoder().encode(reqDTO) else { return }

        var request = URLRequest(url: baseURL.appendingPathComponent("api/v1/pair/request"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        DispatchQueue.main.async {
            self.pairingDeviceId = device.id
            self.lastSyncFeedback = "\(L10n.t("ts.pairing")) (\(formattedCode))"
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let (data, response) = try await self.pairingSession.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                if (200..<300).contains(http.statusCode),
                   let resp = try? JSONDecoder().decode(PairResponseDTO.self, from: data),
                   resp.accepted {
                    let peer = SyncPeer(
                        name: resp.deviceName.isEmpty ? device.name : resp.deviceName,
                        address: device.address,
                        port: resp.port > 0 ? resp.port : device.port,
                        sharedKey: proposedKey,
                        isEnabled: true,
                        source: device.source,
                        lastSeenAt: Date.nowMillis
                    )
                    await MainActor.run {
                        self.upsertPairedPeer(peer)
                        self.pairingDeviceId = nil
                        self.lastSyncFeedback = "\(L10n.t("ts.pair_ok")) (\(peer.name))"
                    }
                } else {
                    await MainActor.run {
                        self.pairingDeviceId = nil
                        self.lastSyncFeedback = http.statusCode == 403
                            ? L10n.t("ts.pair_declined")
                            : "HTTP \(http.statusCode)"
                    }
                }
            } catch {
                await MainActor.run {
                    self.pairingDeviceId = nil
                    self.lastSyncFeedback = error.localizedDescription
                }
            }
        }
    }

    public func upsertPairedPeer(_ peer: SyncPeer) {
        var list = settings.syncPeers
        if let idx = list.firstIndex(where: { $0.address == peer.address && $0.port == peer.port }) {
            list[idx] = peer
        } else {
            list.append(peer)
        }
        settings.syncPeers = list
    }

    public func removePeer(id: String) {
        settings.syncPeers.removeAll { $0.id == id }
    }

    public func togglePeer(id: String, enabled: Bool) {
        if let idx = settings.syncPeers.firstIndex(where: { $0.id == id }) {
            settings.syncPeers[idx].isEnabled = enabled
        }
    }

    public func addManualPeer(name: String, address: String, port: Int, sharedKey: String) {
        let trimmedAddr = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddr.isEmpty else { return }
        let trimmedKey = sharedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = trimmedKey.isEmpty ? settings.tailscaleLocalKey : trimmedKey
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let peer = SyncPeer(
            name: displayName.isEmpty ? trimmedAddr : displayName,
            address: trimmedAddr,
            port: min(max(port, 1024), 65535),
            sharedKey: key,
            isEnabled: true,
            source: Self.isTailscaleIPv4(trimmedAddr) ? "tailscale" : "manual"
        )
        upsertPairedPeer(peer)
    }

    public func isAlreadyPaired(address: String) -> Bool {
        settings.syncPeers.contains { $0.address == address }
    }

    // MARK: - Peer Health, Pull & Push (Multi-Device)

    public func testConnection(peer: SyncPeer) {
        testConnection(address: peer.address, port: peer.port, key: peer.sharedKey)
    }

    public func testConnection() {
        if let first = settings.syncPeers.first(where: { $0.isEnabled }) ?? settings.syncPeers.first {
            testConnection(peer: first)
            return
        }
        testConnection(address: settings.tailscalePeerAddress, port: settings.tailscalePort, key: effectivePeerKey)
    }

    private func testConnection(address: String, port: Int, key: String) {
        guard let baseURL = Self.buildPeerBaseURL(peerAddress: address, defaultPort: port) else {
            DispatchQueue.main.async {
                self.lastSyncFeedback = L10n.t("ts.err_invalid_peer")
            }
            return
        }

        let url = baseURL.appendingPathComponent("api/v1/health")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        DispatchQueue.main.async {
            self.isTestingConnection = true
            self.lastSyncFeedback = nil
        }

        let startTime = CFAbsoluteTimeGetCurrent()
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let (data, response) = try await self.session.data(for: request)
                let elapsedMs = max(1, Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000))
                guard let http = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                if http.statusCode == 401 {
                    await MainActor.run {
                        self.isTestingConnection = false
                        self.lastSyncFeedback = L10n.t("ts.err_auth")
                    }
                    return
                }
                guard (200..<300).contains(http.statusCode) else {
                    await MainActor.run {
                        self.isTestingConnection = false
                        self.lastSyncFeedback = "HTTP \(http.statusCode)"
                    }
                    return
                }
                let health = try? JSONDecoder().decode(TailscaleHealthResponse.self, from: data)
                let deviceLabel = health?.device.map { " \($0)" } ?? ""
                await MainActor.run {
                    self.isTestingConnection = false
                    self.lastSyncFeedback = "\(L10n.t("ts.conn_ok"))\(deviceLabel) (\(elapsedMs) ms)"
                }
            } catch {
                await MainActor.run {
                    self.isTestingConnection = false
                    self.lastSyncFeedback = error.localizedDescription
                }
            }
        }
    }

    public func pullFromAllPeers(limit: Int = 20, silent: Bool = false) {
        let activePeers = settings.syncPeers.filter { $0.isEnabled }
        if activePeers.isEmpty {
            pullFromPeer(limit: limit, silent: silent)
            return
        }
        if !silent {
            DispatchQueue.main.async {
                self.isSyncing = true
                self.lastSyncFeedback = nil
            }
        }
        Task.detached(priority: silent ? .utility : .userInitiated) { [weak self] in
            guard let self else { return }
            var totalFetched = 0
            var totalImported = 0
            var firstError: String?

            await withTaskGroup(of: (fetched: Int, imported: Int, error: String?).self) { group in
                for peer in activePeers {
                    group.addTask {
                        await self.pullSingleEndpointAsync(
                            address: peer.address,
                            port: peer.port,
                            key: peer.sharedKey,
                            limit: limit
                        )
                    }
                }
                for await res in group {
                    totalFetched += res.fetched
                    totalImported += res.imported
                    if firstError == nil, let err = res.error {
                        firstError = err
                    }
                }
            }

            let fetched = totalFetched
            let imported = totalImported
            let summaryError = firstError
            await MainActor.run {
                if !silent {
                    self.isSyncing = false
                    if fetched > 0 || summaryError == nil {
                        self.lastSyncFeedback = "\(L10n.t("ts.pull_ok")) (\(fetched) / +\(imported))"
                    } else if let summaryError {
                        self.lastSyncFeedback = summaryError
                    }
                }
                if imported > 0 || !silent {
                    NotificationCenter.default.post(name: .slipDatabaseDidChange, object: nil)
                }
            }
        }
    }

    private func pullSingleEndpointAsync(address: String, port: Int, key: String, limit: Int) async -> (fetched: Int, imported: Int, error: String?) {
        guard let baseURL = Self.buildPeerBaseURL(peerAddress: address, defaultPort: port) else {
            return (0, 0, L10n.t("ts.err_invalid_peer"))
        }
        let endpoint = baseURL.appendingPathComponent("api/v1/clips")
        var comps = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "limit", value: "\(limit)")]
        guard let url = comps?.url else { return (0, 0, nil) }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await self.session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return (0, 0, URLError(.badServerResponse).localizedDescription)
            }
            if http.statusCode == 401 {
                return (0, 0, L10n.t("ts.err_auth"))
            }
            guard (200..<300).contains(http.statusCode) else {
                return (0, 0, "HTTP \(http.statusCode)")
            }
            let decoded = try JSONDecoder().decode(TailscalePullResponse.self, from: data)
            let (imported, _) = self.ingestDTOs(decoded.clips)
            return (decoded.clips.count, imported, nil)
        } catch {
            return (0, 0, error.localizedDescription)
        }
    }

    public func pullFromPeer(_ peer: SyncPeer, limit: Int = 20, silent: Bool = false) {
        pullFromEndpoint(address: peer.address, port: peer.port, key: peer.sharedKey, limit: limit, silent: silent)
    }

    public func pullFromPeer(limit: Int = 20, silent: Bool = false) {
        pullFromEndpoint(
            address: settings.tailscalePeerAddress,
            port: settings.tailscalePort,
            key: effectivePeerKey,
            limit: limit,
            silent: silent
        )
    }

    private func pullFromEndpoint(address: String, port: Int, key: String, limit: Int, silent: Bool) {
        guard let baseURL = Self.buildPeerBaseURL(
            peerAddress: address,
            defaultPort: port
        ) else {
            if !silent {
                DispatchQueue.main.async {
                    self.lastSyncFeedback = L10n.t("ts.err_invalid_peer")
                }
            }
            return
        }

        let endpoint = baseURL.appendingPathComponent("api/v1/clips")
        var comps = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "limit", value: "\(limit)")]
        guard let url = comps?.url else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        if !silent {
            DispatchQueue.main.async {
                self.isSyncing = true
                self.lastSyncFeedback = nil
            }
        }

        Task.detached(priority: silent ? .utility : .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let (data, response) = try await self.session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                if http.statusCode == 401 {
                    if !silent {
                        await MainActor.run {
                            self.isSyncing = false
                            self.lastSyncFeedback = L10n.t("ts.err_auth")
                        }
                    }
                    return
                }
                guard (200..<300).contains(http.statusCode) else {
                    if !silent {
                        await MainActor.run {
                            self.isSyncing = false
                            self.lastSyncFeedback = "HTTP \(http.statusCode)"
                        }
                    }
                    return
                }
                let decoded = try JSONDecoder().decode(TailscalePullResponse.self, from: data)
                let (imported, _) = self.ingestDTOs(decoded.clips)
                await MainActor.run {
                    if !silent {
                        self.isSyncing = false
                        self.lastSyncFeedback = "\(L10n.t("ts.pull_ok")) (\(decoded.clips.count) / +\(imported))"
                    }
                    if imported > 0 || !silent {
                        NotificationCenter.default.post(name: .slipDatabaseDidChange, object: nil)
                    }
                }
            } catch {
                if !silent {
                    await MainActor.run {
                        self.isSyncing = false
                        self.lastSyncFeedback = error.localizedDescription
                    }
                }
            }
        }
    }

    public func pushItemToPeerIfConfigured(_ item: ClipItem) {
        guard settings.tailscaleEnabled,
              settings.tailscaleAutoPush,
              Self.isSyncableType(item.type),
              item.sourceBundleId != "com.slip.tailscale",
              item.sourceAppName?.hasPrefix("Tailscale") != true,
              !isRecentRemoteHash(item.contentHash) else {
            return
        }

        var targets: [(address: String, port: Int, key: String)] = settings.syncPeers
            .filter { $0.isEnabled }
            .map { ($0.address, $0.port, $0.sharedKey) }

        if targets.isEmpty {
            let legacy = settings.tailscalePeerAddress.trimmingCharacters(in: .whitespacesAndNewlines)
            if !legacy.isEmpty {
                targets.append((legacy, settings.tailscalePort, effectivePeerKey))
            }
        }
        guard !targets.isEmpty else { return }

        let dto = makeDTO(from: item)
        guard let payload = try? JSONEncoder().encode(dto) else { return }

        for target in targets {
            guard let baseURL = Self.buildPeerBaseURL(peerAddress: target.address, defaultPort: target.port) else {
                continue
            }
            let url = baseURL.appendingPathComponent("api/v1/clips")
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("Bearer \(target.key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = payload

            Task.detached(priority: .utility) { [weak self] in
                _ = try? await self?.session.data(for: request)
            }
        }
    }

    // MARK: - HTTP/1.1 Server Routing

    private func handleConnection(_ connection: NWConnection) {
        if !Self.isAllowedPrivateEndpoint(connection.endpoint) {
            connection.cancel()
            return
        }
        connection.start(queue: serverQueue)
        readRequest(on: connection, buffer: Data())
    }

    private static func isPrivateOrTailscaleIPv4(_ ip: String) -> Bool {
        if isTailscaleIPv4(ip) || ip == "127.0.0.1" { return true }
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        let a = parts[0], b = parts[1]
        if a == 10 { return true }                       // 10.0.0.0/8
        if a == 172 && (16...31).contains(b) { return true } // 172.16.0.0/12
        if a == 192 && b == 168 { return true }          // 192.168.0.0/16
        if a == 169 && b == 254 { return true }          // 169.254.0.0/16
        return false
    }

    private static func isAllowedPrivateEndpoint(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let addr):
            let raw = addr.rawValue
            guard raw.count == 4 else { return false }
            let ip = "\(raw[0]).\(raw[1]).\(raw[2]).\(raw[3])"
            return isPrivateOrTailscaleIPv4(ip)
        case .ipv6(let addr):
            let raw = addr.rawValue
            guard raw.count == 16 else { return false }
            let isLoopback = raw[0..<15].allSatisfy({ $0 == 0 }) && raw[15] == 1
            if isLoopback { return true }
            let isV4Mapped = raw[0..<10].allSatisfy({ $0 == 0 }) && raw[10] == 0xff && raw[11] == 0xff
            if isV4Mapped {
                let ip = "\(raw[12]).\(raw[13]).\(raw[14]).\(raw[15])"
                return isPrivateOrTailscaleIPv4(ip)
            }
            // Tailscale ULA (fd7a:115c:a1e0::/48), ULA (fc00::/7), or Link-Local (fe80::/10)
            let isULA = (raw[0] & 0xfe) == 0xfc
            let isLinkLocal = raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80
            return isULA || isLinkLocal
        default:
            return false
        }
    }

    private static func remoteIPString(from endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let addr):
            let raw = addr.rawValue
            guard raw.count == 4 else { return nil }
            return "\(raw[0]).\(raw[1]).\(raw[2]).\(raw[3])"
        case .ipv6(let addr):
            let raw = addr.rawValue
            guard raw.count == 16 else { return nil }
            if raw[0..<10].allSatisfy({ $0 == 0 }) && raw[10] == 0xff && raw[11] == 0xff {
                return "\(raw[12]).\(raw[13]).\(raw[14]).\(raw[15])"
            }
            // Format full IPv6 literal wrapped in brackets for URL compatibility
            var groups: [String] = []
            for i in stride(from: 0, to: 16, by: 2) {
                let val = (UInt16(raw[i]) << 8) | UInt16(raw[i + 1])
                groups.append(String(format: "%x", val))
            }
            return "[\(groups.joined(separator: ":"))]"
        default:
            return nil
        }
    }

    private func readRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { connection.cancel(); return }
            var acc = buffer
            if let data { acc.append(data) }

            let sep = Data("\r\n\r\n".utf8)
            if let range = acc.range(of: sep) {
                let headerData = acc.subdata(in: 0..<range.lowerBound)
                let bodyStart = acc.subdata(in: range.upperBound..<acc.count)
                self.dispatchHTTP(headerData: headerData, initialBody: bodyStart, connection: connection)
            } else if acc.count > 64 * 1024 || isComplete {
                self.sendJSON(connection, status: "400 Bad Request", body: Data("{\"error\":\"bad_request\"}".utf8))
            } else {
                self.readRequest(on: connection, buffer: acc)
            }
        }
    }

    private func dispatchHTTP(headerData: Data, initialBody: Data, connection: NWConnection) {
        guard let headerStr = String(data: headerData, encoding: .utf8) else {
            sendJSON(connection, status: "400 Bad Request", body: Data("{\"error\":\"invalid\"}".utf8))
            return
        }
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let reqLine = lines.first else {
            sendJSON(connection, status: "400 Bad Request", body: Data("{}".utf8))
            return
        }
        let parts = reqLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendJSON(connection, status: "400 Bad Request", body: Data("{}".utf8))
            return
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let comps = URLComponents(string: rawTarget)
        let path = comps?.path ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let idx = line.firstIndex(of: ":") {
                let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        // Interactive mutual-confirmation pairing endpoint (protected by private-network check + rate limit + user NSAlert)
        if method == "POST" && path == "/api/v1/pair/request" {
            let now = Date()
            if isPairingPromptActive || now.timeIntervalSince(lastPairRequestAt) < 3.0 {
                sendJSON(connection, status: "429 Too Many Requests", body: Data("{\"error\":\"pairing_busy\"}".utf8))
                return
            }
            let contentLength = Int(headers["content-length"] ?? "0") ?? 0
            guard contentLength > 0, contentLength <= 16 * 1024 else {
                sendJSON(connection, status: "400 Bad Request", body: Data("{\"error\":\"invalid_pair_request\"}".utf8))
                return
            }
            guard let senderIP = Self.remoteIPString(from: connection.endpoint), !senderIP.isEmpty else {
                sendJSON(connection, status: "403 Forbidden", body: Data("{\"error\":\"unverified_sender\"}".utf8))
                return
            }
            let requestReceivedAt = now
            readBody(connection: connection, initial: initialBody, expected: contentLength) { body in
                if self.isPairingPromptActive || Date().timeIntervalSince(self.lastPairRequestAt) < 3.0 {
                    self.sendJSON(connection, status: "429 Too Many Requests", body: Data("{\"error\":\"pairing_busy\"}".utf8))
                    return
                }
                guard let req = try? JSONDecoder().decode(PairRequestDTO.self, from: body),
                      (16...128).contains(req.proposedKey.count),
                      req.proposedKey.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }) else {
                    self.sendJSON(connection, status: "400 Bad Request", body: Data("{\"error\":\"invalid_json\"}".utf8))
                    return
                }
                self.isPairingPromptActive = true
                self.lastPairRequestAt = Date()
                let safeDeviceName = String(req.deviceName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
                let safeCode = String(req.code.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.alertStyle = .informational
                    alert.messageText = L10n.t("ts.pair_request_title")
                    alert.informativeText = "\(safeDeviceName.isEmpty ? senderIP : safeDeviceName) (\(senderIP))\nCode: \(safeCode)"
                    alert.addButton(withTitle: L10n.t("ts.pair_allow"))
                    alert.addButton(withTitle: L10n.t("ts.pair_reject"))
                    NSApp.activate(ignoringOtherApps: true)
                    let userClickedAllow = (alert.runModal() == .alertFirstButtonReturn)
                    let isStale = Date().timeIntervalSince(requestReceivedAt) > 60
                    let accepted = userClickedAllow && !isStale
                    if accepted {
                        let newPeer = SyncPeer(
                            name: safeDeviceName.isEmpty ? senderIP : safeDeviceName,
                            address: senderIP,
                            port: min(max(req.port, 1024), 65535),
                            sharedKey: req.proposedKey,
                            isEnabled: true,
                            source: req.source,
                            lastSeenAt: Date.nowMillis
                        )
                        self.upsertPairedPeer(newPeer)
                        self.lastSyncFeedback = "\(L10n.t("ts.pair_ok")) (\(newPeer.name))"
                    }
                    let resp = PairResponseDTO(
                        accepted: accepted,
                        deviceName: Self.localDeviceName(),
                        port: self.settings.tailscalePort
                    )
                    let respData = (try? JSONEncoder().encode(resp)) ?? Data("{\"accepted\":false,\"deviceName\":\"\",\"port\":9477}".utf8)
                    self.serverQueue.async {
                        self.isPairingPromptActive = false
                        self.sendJSON(connection, status: accepted ? "200 OK" : "403 Forbidden", body: respData)
                    }
                }
            }
            return
        }

        // Strict constant-time Bearer token check (thread-safe snapshot of localKey + enabled paired keys)
        let authHeader = headers["authorization"] ?? ""
        let expectedPrefix = "Bearer "
        guard authHeader.hasPrefix(expectedPrefix) else {
            sendJSON(connection, status: "401 Unauthorized", body: Data("{\"error\":\"unauthorized\"}".utf8))
            return
        }
        let presentedToken = String(authHeader.dropFirst(expectedPrefix.count))
        guard isAuthorizedToken(presentedToken) else {
            sendJSON(connection, status: "401 Unauthorized", body: Data("{\"error\":\"invalid_token\"}".utf8))
            return
        }

        if method == "GET" && path == "/api/v1/health" {
            let health = TailscaleHealthResponse(
                app: "Slip",
                status: "ok",
                device: ProcessInfo.processInfo.hostName
            )
            let body = (try? JSONEncoder().encode(health)) ?? Data("{\"app\":\"Slip\",\"status\":\"ok\"}".utf8)
            sendJSON(connection, status: "200 OK", body: body)
            return
        }

        if method == "GET" && path == "/api/v1/clips" {
            let limit = Int(comps?.queryItems?.first(where: { $0.name == "limit" })?.value ?? "20") ?? 20
            let safeLimit = max(1, min(50, limit))
            let items = ((try? database.fetchHistory(limit: safeLimit)) ?? []).filter { Self.isSyncableType($0.type) }
            let dtos = items.map { makeDTO(from: $0) }
            let resp = TailscalePullResponse(clips: dtos)
            let body = (try? JSONEncoder().encode(resp)) ?? Data("{\"clips\":[]}".utf8)
            sendJSON(connection, status: "200 OK", body: body)
            return
        }

        if method == "POST" && path == "/api/v1/clips" {
            let contentLength = Int(headers["content-length"] ?? "0") ?? 0
            if contentLength <= 0 {
                sendJSON(connection, status: "400 Bad Request", body: Data("{\"error\":\"empty_body\"}".utf8))
                return
            }
            if contentLength > 12 * 1024 * 1024 {
                sendJSON(connection, status: "413 Payload Too Large", body: Data("{\"error\":\"too_large\"}".utf8))
                return
            }
            readBody(connection: connection, initial: initialBody, expected: contentLength) { body in
                guard let dto = try? JSONDecoder().decode(TailscaleClipDTO.self, from: body) else {
                    self.sendJSON(connection, status: "400 Bad Request", body: Data("{\"error\":\"invalid_json\"}".utf8))
                    return
                }
                let (_, savedItems) = self.ingestDTOs([dto])
                DispatchQueue.main.async {
                    if self.settings.tailscaleAutoWritePasteboard, let first = savedItems.first {
                        self.pasteEngine?.writeItemToPasteboard(first)
                        self.lastSyncFeedback = L10n.t("ts.synced_from_peer")
                    }
                    NotificationCenter.default.post(name: .slipDatabaseDidChange, object: nil)
                }
                self.sendJSON(connection, status: "200 OK", body: Data("{\"ok\":true}".utf8))
            }
            return
        }

        sendJSON(connection, status: "404 Not Found", body: Data("{\"error\":\"not_found\"}".utf8))
    }

    private func readBody(connection: NWConnection, initial: Data, expected: Int, completion: @escaping (Data) -> Void) {
        if initial.count >= expected {
            completion(Data(initial.prefix(expected)))
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { connection.cancel(); return }
            var acc = initial
            if let data { acc.append(data) }
            if acc.count >= expected || isComplete {
                completion(Data(acc.prefix(expected)))
            } else {
                self.readBody(connection: connection, initial: acc, expected: expected, completion: completion)
            }
        }
    }

    private func sendJSON(_ connection: NWConnection, status: String, body: Data) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: application/json; charset=utf-8\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n\r\n"
        var full = Data(header.utf8)
        full.append(body)
        connection.send(content: full, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - DTO Conversion

    private func makeDTO(from item: ClipItem) -> TailscaleClipDTO {
        var imgB64: String?
        var imgMime: String?
        if item.type == .image,
           let blobId = item.imageBlobId,
           let blob = try? database.fetchBlob(id: blobId),
           blob.byteSize <= 8 * 1024 * 1024,
           let data = blobStorage.readData(relativePath: blob.relativePath) {
            imgB64 = data.base64EncodedString()
            imgMime = blob.mimeType
        }
        var rtfB64: String?
        var rtfHTML: Bool?
        if item.type == .rtf,
           let rtfId = item.rtfBlobId,
           let blob = try? database.fetchBlob(id: rtfId),
           blob.byteSize <= 2 * 1024 * 1024,
           let data = blobStorage.readData(relativePath: blob.relativePath) {
            rtfB64 = data.base64EncodedString()
            rtfHTML = item.metadata?.isHTML ?? false
        }
        return TailscaleClipDTO(
            id: item.id,
            contentHash: item.contentHash,
            type: item.type.rawValue,
            customTitle: item.customTitle,
            plainText: item.plainText,
            linkTitle: item.linkTitle,
            linkDesc: item.linkDesc,
            metaJSON: item.metaJSON,
            sourceAppName: item.sourceAppName,
            createdAt: item.createdAt,
            lastUsedAt: item.lastUsedAt,
            imageBase64: imgB64,
            imageMimeType: imgMime,
            rtfBase64: rtfB64,
            rtfIsHTML: rtfHTML
        )
    }

    private func ingestDTOs(_ dtos: [TailscaleClipDTO]) -> (insertedCount: Int, savedItems: [ClipItem]) {
        var insertedCount = 0
        var savedItems: [ClipItem] = []
        for dto in dtos {
            let rawType = ClipItemType(rawValue: dto.type) ?? .text
            guard Self.isSyncableType(rawType) else { continue }
            var clipType = rawType
            var imageBlobId: String?
            var thumbBlobId: String?
            var rtfBlobId: String?

            if clipType == .link {
                let rawLink = (dto.plainText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let scheme = URL(string: rawLink)?.scheme?.lowercased()
                if scheme != "http" && scheme != "https" {
                    clipType = .text
                }
            }

            if clipType == .image,
               let b64 = dto.imageBase64,
               let imgData = Data(base64Encoded: b64) {
                let allowedImageMimes: [String: String] = [
                    "image/png": "png",
                    "image/jpeg": "jpg",
                    "image/webp": "webp",
                    "image/gif": "gif"
                ]
                let requestedMime = (dto.imageMimeType ?? "image/png").lowercased()
                let mime = allowedImageMimes[requestedMime] != nil ? requestedMime : "image/png"
                let ext = allowedImageMimes[mime] ?? "png"
                if let blob = try? blobStorage.saveBlob(data: imgData, mimeType: mime, fileExtension: ext) {
                    try? database.insertBlobIfNeeded(blob)
                    imageBlobId = blob.id
                    if let thumb = blobStorage.saveThumbnail(for: imgData, sourceHash: blob.id) {
                        try? database.insertBlobIfNeeded(thumb)
                        thumbBlobId = thumb.id
                    }
                }
            } else if clipType == .rtf {
                if let b64 = dto.rtfBase64, let rtfData = Data(base64Encoded: b64) {
                    let isHTML = dto.rtfIsHTML == true
                    let mime = isHTML ? "text/html" : "application/rtf"
                    let ext = isHTML ? "html" : "rtf"
                    if let blob = try? blobStorage.saveBlob(data: rtfData, mimeType: mime, fileExtension: ext) {
                        try? database.insertBlobIfNeeded(blob)
                        rtfBlobId = blob.id
                    }
                }
                if rtfBlobId == nil {
                    clipType = .text
                }
            }

            markRemoteHash(dto.contentHash)

            let sourceName = dto.sourceAppName.map { "Tailscale · \($0)" } ?? "Tailscale Peer"
            let item = ClipItem(
                contentHash: dto.contentHash,
                type: clipType,
                customTitle: dto.customTitle,
                plainText: dto.plainText,
                rtfBlobId: rtfBlobId,
                imageBlobId: imageBlobId,
                thumbBlobId: thumbBlobId,
                linkTitle: dto.linkTitle,
                linkDesc: dto.linkDesc,
                metaJSON: dto.metaJSON,
                sourceBundleId: "com.slip.tailscale",
                sourceAppName: sourceName,
                inHistory: true,
                createdAt: dto.createdAt,
                lastUsedAt: dto.lastUsedAt
            )
            if let res = try? database.upsertClipItem(item) {
                savedItems.append(res.item)
                if !res.wasDeduplicated {
                    insertedCount += 1
                }
            }
        }
        return (insertedCount, savedItems)
    }

    deinit {
        bonjourBrowser?.cancel()
        for (_, conn) in activeBonjourProbes {
            conn.cancel()
        }
        listener?.cancel()
    }
}
