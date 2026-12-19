import Foundation
import UIKit

/// Native remote-control connection. Two transports, one protocol
/// (the same JSON + binary-JPEG framing the web page used):
/// - Relay: wss://113.44.75.227/tools/remote/ws, authenticated by
///   the iOS owner token in the handshake. `hello` lists
///   devices; the owner connects to own devices with no password.
/// - LAN direct (Windows): ws://<host>:<port>/ to a
///   Bonjour-discovered client, `connect` carries its access code.
/// - LAN direct (Android): fetch a one-time ticket from the server,
///   ws://<host>:8770/, `lan_hello` {ticket} first; the phone
///   verifies + consumes the ticket server-side and replies
///   `device`, then `connect` waits for the sharing consent and
///   `connected` + binary frames follow. A direct attempt that
///   fails before `device` (unreachable, ticket rejected, timeout)
///   falls back to the relay for the same device_id automatically;
///   a refused consent does not (the relay would only re-prompt).
/// Input events are normalized coordinates (0...1): tap / swipe for
/// Android, mouse_down/move/up + tap (button 0 left / 2 right) +
/// key/combo/wheel for Windows, global back/home/recents for
/// Android. Viewer rotation sends set_display {width, height,
/// orientation} asking a Windows machine to switch resolution. Frames arrive as binary
/// JPEG and are published as UIImage, latest only. Latency is the
/// WebSocket ping/pong round trip, shown in statsText.
@MainActor
final class RemoteSession: NSObject, ObservableObject {
    struct Device: Identifiable, Equatable {
        var id: String
        var name: String
        var kind: String
        var screenW: Int?
        var screenH: Int?
        var busy: Bool
        var standby: Bool
        var sameNetwork: Bool

        var kindLabel: String { kind == "android" ? "安卓" : "Windows" }
        var stateLabel: String {
            if busy { return "查看中" }
            if standby { return "在线 · 点击连接" }
            return "可连接"
        }
    }

    /// One physical machine can register twice (old + new client
    /// instance, or a device_id change after an update): same
    /// kind + name + screen collapses to one card, preferring the
    /// LAN-reachable / actively sharing / latest registration.
    static func deduped(_ list: [Device]) -> [Device] {
        var order: [String] = []
        var best: [String: (index: Int, device: Device)] = [:]
        for (index, device) in list.enumerated() {
            let key = device.kind + "|" + device.name
                .trimmingCharacters(in: .whitespaces).lowercased()
                + "|\(device.screenW ?? 0)x\(device.screenH ?? 0)"
            func score(_ d: Device, _ i: Int) -> Int {
                (d.sameNetwork ? 8 : 0) + (d.busy ? 4 : 0)
                    + (d.standby ? 0 : 2) + (i > 0 ? 1 : 0)
            }
            if let current = best[key] {
                if score(device, index) >= score(current.device,
                                                 current.index) {
                    best[key] = (index, device)
                }
            } else {
                order.append(key)
                best[key] = (index, device)
            }
        }
        return order.compactMap { best[$0]?.device }
    }

    enum Mode { case relay, lan }

    /// Android LAN handshake stage; failures before `awaitingConsent`
    /// (i.e. before the phone answered `device`) fall back to relay.
    private enum LANPhase {
        case idle, fetchingTicket, awaitingDevice, awaitingConsent
    }

    @Published var devices: [Device] = []
    @Published var connected: Device?
    @Published var connectingName: String?
    /// Stage text while connecting (direct / consent / fallback).
    @Published var connectingHint: String?
    @Published var frame: UIImage?
    @Published var statsText = ""
    /// Structured readouts for the viewer's top info bar
    /// (在线 / 延迟 / 分辨率 / 帧率 in one strip); statsText
    /// stays for the side panel's combined line.
    @Published private(set) var latencyMs: Double?
    @Published private(set) var fps: Int?
    /// Cumulative frame traffic since `resetTraffic()` (the
    /// manual-streaming switch in 安卓控制 shows this so the
    /// owner can see what the live picture costs).
    // Not @Published (5.2): these incremented per frame
    // and re-rendered the whole viewer chrome at frame
    // rate; nothing displays them live.
    var totalFrameBytes = 0
    var totalFrameCount = 0
    @Published var relayOnline = false
    /// One-shot message for the page toast.
    @Published var message: String?

    private(set) var mode: Mode = .relay
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTimer: Timer?
    private var wantsRelay = false
    private var lanCode = ""
    private var lanKind = "windows"
    private var lanDeviceId: String?
    private var lanTicket: String?
    private var lanPhase: LANPhase = .idle
    /// Bumped whenever a LAN attempt is superseded, so a late
    /// ticket fetch cannot open a socket for a stale attempt.
    private var lanGeneration = 0
    private var handshakeTimer: Task<Void, Never>?
    /// device_id to connect via relay once its device list arrives.
    private var pendingFallbackId: String?
    private var fallbackTimer: Task<Void, Never>?
    private var frameCount = 0
    private var frameBytes = 0
    private var statsAt = Date()
    private var fpsText = ""
    private var pingSeq = 0
    private var pingInFlightAt: Date?
    private var waitTimer: Task<Void, Never>?
    private var retriedAuth = false
    /// Latest-only frame decode: while one JPEG decodes off the
    /// main actor, newer arrivals replace the pending data
    /// instead of queueing stale frames behind the decode.
    private var pendingFrameData: Data?
    private var decodingFrame = false
    private var frameEpoch = 0

    private func clearFrame() {
        frameEpoch += 1
        pendingFrameData = nil
        frame = nil
    }

    // MARK: - Relay

    func startRelay() {
        wantsRelay = true
        guard mode == .relay, task == nil else { return }
        openRelay()
    }

    /// Pull-to-refresh on the device list: reconnect a dead
    /// relay socket instead of only reloading share links.
    func retryRelay() {
        wantsRelay = true
        if mode == .relay, task == nil {
            openRelay()
        }
    }

    /// Active device-list refresh (after code pairing):
    /// re-hello on the live relay socket so the server
    /// re-sends `devices`; reconnect only if it is down.
    /// The LAN side needs nothing — Bonjour updates itself.
    func refreshDevices() {
        wantsRelay = true
        guard mode == .relay else { return }
        if task == nil {
            openRelay()
        } else {
            send(["type": "hello"])
        }
    }

    func stop() {
        wantsRelay = false
        lanGeneration += 1
        handshakeTimer?.cancel()
        handshakeTimer = nil
        fallbackTimer?.cancel()
        fallbackTimer = nil
        pendingFallbackId = nil
        lanPhase = .idle
        closeSocket()
        connected = nil
        connectingName = nil
        connectingHint = nil
        clearFrame()
        relayOnline = false
        resetStats()
    }

    private func openRelay() {
        mode = .relay
        var request = URLRequest(
            url: URL(string: "wss://113.44.75.227/tools/remote/ws")!)
        if let token = YangAPI.deviceToken {
            request.setValue("Bearer " + token,
                             forHTTPHeaderField: "Authorization")
        }
        open(request)
    }

    /// Owner connect: no device password (session already proven).
    func connect(to device: Device) {
        // Socket down (relay reconnecting): sending into the
        // void used to hang on 等待画面 for the full 30s.
        guard task != nil else {
            message = "正在连接服务器，请稍后重试"
            retryRelay()
            return
        }
        pendingFallbackId = nil
        fallbackTimer?.cancel()
        fallbackTimer = nil
        lanPhase = .idle
        connectingName = device.name
        connectingHint = nil
        clearFrame()
        resetStats()
        send(["type": "connect", "device_id": device.id])
        armWaitTimer(kind: device.kind)
    }

    func disconnectViewer() {
        lanGeneration += 1
        handshakeTimer?.cancel()
        handshakeTimer = nil
        fallbackTimer?.cancel()
        fallbackTimer = nil
        pendingFallbackId = nil
        lanPhase = .idle
        send(["type": "disconnect"])
        connected = nil
        connectingName = nil
        connectingHint = nil
        clearFrame()
        resetStats()
        waitTimer?.cancel()
        if mode == .lan {
            // LAN socket is one session; return to the relay list.
            closeSocket()
            mode = .relay
            if wantsRelay { openRelay() }
        }
    }

    // MARK: - LAN direct

    private static func lanURL(_ device: LANManager.Device) -> URL? {
        // IPv6 literals need brackets in a URL authority, and a
        // zone id (%en0) must be percent-encoded to parse.
        var authority = device.host
        if authority.contains(":") && !authority.hasPrefix("[") {
            authority = "[" + authority.replacingOccurrences(
                of: "%", with: "%25") + "]"
        }
        return URL(string: "ws://\(authority):\(device.port)/")
    }

    /// Windows direct: password code in `connect`, as before.
    func connectLAN(_ device: LANManager.Device, code: String) {
        wantsRelay = true
        lanGeneration += 1
        closeSocket()
        mode = .lan
        lanKind = "windows"
        lanDeviceId = device.deviceId
        lanTicket = nil
        lanPhase = .awaitingConsent
        lanCode = code
        connectingName = device.name
        connectingHint = nil
        clearFrame()
        resetStats()
        guard let url = Self.lanURL(device) else {
            message = "局域网地址无效"
            connectingName = nil
            lanPhase = .idle
            mode = .relay
            openRelay()
            return
        }
        open(URLRequest(url: url))
        armWaitTimer(kind: "windows")
    }

    /// Android direct: server ticket -> lan_hello -> device ->
    /// connect (consent) -> connected + frames. No password; the
    /// ticket proves the owner, consent stays on the phone.
    /// `relayDeviceId`: the relay twin's id when this LAN
    /// device was recognised as that relay device (the TXT
    /// device_id may be stale/missing); it is what the relay
    /// fallback connects to if the direct path fails.
    func connectLANAndroid(_ device: LANManager.Device,
                           relayDeviceId: String? = nil) {
        // ADB direct is the preferred channel on the same LAN
        // (speed first): fetch the ticket while the relay
        // socket stays up, and only swap sockets once the
        // ticket is in hand — a ticket failure then falls
        // back to the relay list instantly instead of paying
        // a full relay reconnect first.
        wantsRelay = true
        lanKind = "android"
        lanDeviceId = relayDeviceId ?? device.deviceId
        lanTicket = nil
        lanPhase = .fetchingTicket
        lanGeneration += 1
        let generation = lanGeneration
        connectingName = device.name
        connectingHint = "ADB直连 · 同局域网…"
        clearFrame()
        resetStats()
        armHandshakeTimer(generation: generation)
        Task { [weak self] in
            let ticket = await Self.fetchTicket()
            guard let self, self.lanGeneration == generation,
                  self.lanPhase == .fetchingTicket else { return }
            guard let ticket, let url = Self.lanURL(device) else {
                self.fallbackToRelay()
                return
            }
            self.closeSocket()
            self.mode = .lan
            self.lanTicket = ticket
            self.lanPhase = .awaitingDevice
            self.open(URLRequest(url: url))
        }
    }

    private static func fetchTicket() async -> String? {
        if let ticket = try? await YangAPI.lanTicket() {
            return ticket
        }
        // Session may have expired while the page was open; the
        // device token mints a fresh one, then retry once.
        guard await YangAPI.ensureSession() else { return nil }
        return try? await YangAPI.lanTicket()
    }

    /// Ticket fetch + socket open + `device` reply must land
    /// quickly on a LAN; past that, relay is the better path.
    /// Consent wait is separate (armWaitTimer, 30s).
    private func armHandshakeTimer(generation: Int) {
        handshakeTimer?.cancel()
        handshakeTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled, let self,
                  self.lanGeneration == generation,
                  self.lanKind == "android",
                  self.connected == nil,
                  self.lanPhase == .fetchingTicket
                    || self.lanPhase == .awaitingDevice
            else { return }
            self.fallbackToRelay()
        }
    }

    /// Direct failed before the phone answered: reconnect through
    /// the relay and connect to the same device_id once the relay
    /// device list arrives.
    private func fallbackToRelay() {
        lanGeneration += 1
        handshakeTimer?.cancel()
        handshakeTimer = nil
        waitTimer?.cancel()
        // Ticket-stage failure: the relay socket was never
        // swapped out, so fall back on it directly (speed)
        // instead of reconnecting the relay from scratch.
        let relayAlive = mode == .relay && task != nil
        if !relayAlive {
            closeSocket()
            mode = .relay
        }
        lanPhase = .idle
        lanTicket = nil
        connected = nil
        clearFrame()
        resetStats()
        guard wantsRelay else {
            connectingName = nil
            connectingHint = nil
            return
        }
        guard let deviceId = lanDeviceId, !deviceId.isEmpty else {
            // No device_id at all: cannot match the relay list.
            connectingName = nil
            connectingHint = nil
            message = "局域网直连失败，请重试"
            if !relayAlive { openRelay() }
            return
        }
        if relayAlive,
           let match = devices.first(where: { $0.id == deviceId }) {
            message = "ADB直连失败，已切换无障碍 · 中继"
            connect(to: match)
            return
        }
        pendingFallbackId = deviceId
        connectingHint = "直连失败，正在通过无障碍 · 中继连接…"
        message = "ADB直连失败，已切换无障碍 · 中继"
        if relayAlive {
            send(["type": "hello"])
        } else {
            openRelay()
        }
        fallbackTimer?.cancel()
        fallbackTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self,
                  self.pendingFallbackId != nil else { return }
            self.pendingFallbackId = nil
            self.connectingName = nil
            self.connectingHint = nil
            self.message = "局域网直连失败，服务器上也没找到这台设备"
        }
    }

    // MARK: - Input

    func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(
                withJSONObject: object),
              let text = String(data: data, encoding: .utf8)
        else { return }
        task?.send(.string(text)) { _ in }
    }

    func tap(x: Double, y: Double) {
        send(["type": "tap", "x": x, "y": y])
    }

    func swipe(x1: Double, y1: Double, x2: Double, y2: Double,
               durationMs: Int) {
        send(["type": "swipe", "x1": x1, "y1": y1, "x2": x2,
              "y2": y2, "duration": max(80, durationMs)])
    }

    func mouse(_ type: String, x: Double, y: Double, button: Int = 0) {
        send(["type": type, "button": button, "x": x, "y": y])
    }

    func wheel(delta: Int, deltaX: Int = 0,
               x: Double, y: Double) {
        var object: [String: Any] = ["type": "wheel",
                                     "delta": delta, "x": x, "y": y]
        if deltaX != 0 { object["delta_x"] = deltaX }
        send(object)
    }

    /// Ask the controlled Windows machine to switch its display
    /// to this size (viewer rotated): portrait 768x1024,
    /// landscape 1024x768, or the viewport ratio clamped to
    /// 3:4...4:3. The controlled end may answer with
    /// display_changed {screen:{w,h}} (handled below).
    func requestDisplaySize(width: Int, height: Int,
                            orientation: String) {
        send(["type": "set_display", "width": width,
              "height": height, "orientation": orientation])
    }

    func key(_ key: String) {
        send(["type": "key", "key": key, "code": key])
    }

    func combo(_ combo: String) {
        send(["type": "combo", "combo": combo])
    }

    func global(_ action: String) {
        send(["type": "global", "action": action])
    }

    // MARK: - Socket plumbing

    private func open(_ request: URLRequest) {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config,
                                 delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: request)
        // Frames can be a few hundred KB; the default 1 MB cap is
        // close enough to drop a detailed Windows screen.
        task.maximumMessageSize = 8 * 1024 * 1024
        self.task = task
        task.resume()
        pingTimer?.invalidate()
        // 1s ping doubles as keepalive and the latency
        // readout (fresher 延迟 number, faster dead-link
        // detection; one ping in flight at a time).
        let timer = Timer(timeInterval: 1, repeats: true) {
            [weak self] _ in
            Task { @MainActor in self?.sendPingNow() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pingTimer = timer
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task)
        }
    }

    private func closeSocket() {
        receiveTask?.cancel()
        receiveTask = nil
        pingTimer?.invalidate()
        pingTimer = nil
        pingInFlightAt = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    /// One ping at a time; a pong that never arrives (peer without
    /// ping support) must not wedge the readout forever, so a ping
    /// older than 4s may be superseded and its late pong ignored.
    private func sendPingNow() {
        guard let task else { return }
        if let sentAt = pingInFlightAt,
           Date().timeIntervalSince(sentAt) < 2 {
            return
        }
        pingSeq += 1
        let seq = pingSeq
        let sentAt = Date()
        pingInFlightAt = sentAt
        task.sendPing { [weak self] error in
            Task { @MainActor in
                guard let self, self.pingSeq == seq,
                      self.task === task else { return }
                self.pingInFlightAt = nil
                guard error == nil else { return }
                let rtt = Date().timeIntervalSince(sentAt) * 1000
                // Light smoothing so the readout doesn't jitter.
                self.latencyMs = self.latencyMs.map {
                    $0 * 0.7 + rtt * 0.3
                } ?? rtt
                self.composeStats()
            }
        }
    }

    private func resetStats() {
        frameCount = 0
        frameBytes = 0
        statsAt = Date()
        fpsText = ""
        latencyMs = nil
        fps = nil
        statsText = ""
    }

    private func composeStats() {
        var parts: [String] = []
        if !fpsText.isEmpty { parts.append(fpsText) }
        if let latencyMs {
            parts.append("延迟 \(Int(latencyMs.rounded()))ms")
        }
        let text = parts.joined(separator: " · ")
        if statsText != text { statsText = text }
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled, self.task === task {
            do {
                let message = try await task.receive()
                guard self.task === task else { return }
                switch message {
                case .data(let data):
                    handleFrame(data)
                case .string(let text):
                    handleText(text)
                @unknown default:
                    break
                }
            } catch {
                guard self.task === task else { return }
                handleSocketEnd()
                return
            }
        }
    }

    private func handleSocketEnd() {
        // Android direct died before `device` (unreachable, or the
        // phone closed after rejecting the ticket): relay instead.
        if mode == .lan, lanKind == "android", connected == nil,
           lanPhase == .awaitingDevice {
            fallbackToRelay()
            return
        }
        let wasConnected = connected != nil || connectingName != nil
        closeSocket()
        relayOnline = false
        // The list is stale the moment the relay drops;
        // green 在线 dots on it were a lie until reconnect.
        if mode == .relay { devices = [] }
        connected = nil
        clearFrame()
        waitTimer?.cancel()
        handshakeTimer?.cancel()
        handshakeTimer = nil
        lanPhase = .idle
        resetStats()
        // A pending relay fallback keeps its connecting UI across
        // a relay reconnect; anything else returns to the list.
        if pendingFallbackId == nil {
            connectingName = nil
            connectingHint = nil
        }
        if mode == .lan {
            mode = .relay
            if wasConnected { message = "连接已断开" }
            if wantsRelay {
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, self.wantsRelay, self.task == nil
                    else { return }
                    self.openRelay()
                }
            }
        } else if wantsRelay {
            // Relay dropped (network change): re-verify the token
            // before reconnecting.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, self.wantsRelay, self.task == nil
                else { return }
                _ = await YangAPI.ensureSession()
                guard self.wantsRelay, self.task == nil else { return }
                self.openRelay()
            }
        }
    }

    func resetTraffic() {
        totalFrameBytes = 0
        totalFrameCount = 0
    }

    private func handleFrame(_ data: Data) {
        frameCount += 1
        frameBytes += data.count
        totalFrameCount += 1
        totalFrameBytes += data.count
        let now = Date()
        if now.timeIntervalSince(statsAt) >= 1 {
            let fps = frameCount
            let kbps = frameBytes * 8 / 1000
            self.fps = fps
            fpsText = "\(fps)fps · \(kbps)kbps"
            frameCount = 0
            frameBytes = 0
            statsAt = now
            composeStats()
        }
        pendingFrameData = data
        guard !decodingFrame else { return }
        decodingFrame = true
        let epoch = frameEpoch
        Task { [weak self] in
            await self?.decodePendingFrames(epoch: epoch)
        }
    }

    private func decodePendingFrames(epoch: Int) async {
        while epoch == frameEpoch, let data = pendingFrameData {
            pendingFrameData = nil
            // Force the JPEG decode off the main actor so frame
            // arrival never stalls gestures or the toolbar.
            let image = await Task.detached(priority: .userInitiated) {
                let raw = UIImage(data: data)
                return raw?.preparingForDisplay() ?? raw
            }.value
            guard epoch == frameEpoch else { break }
            if let image {
                frame = image
                waitTimer?.cancel()
            }
        }
        decodingFrame = false
        // A clear + new session may have queued a frame while the
        // stale loop above was unwinding.
        if pendingFrameData != nil {
            decodingFrame = true
            let nextEpoch = frameEpoch
            Task { [weak self] in
                await self?.decodePendingFrames(epoch: nextEpoch)
            }
        }
    }

    private func handleText(_ text: String) {
        guard let object = (try? JSONSerialization.jsonObject(
                with: Data(text.utf8))) as? [String: Any],
              let type = object["type"] as? String else { return }
        switch type {
        case "devices":
            if !relayOnline { relayOnline = true }
            retriedAuth = false
            let raw = object["devices"] as? [[String: Any]] ?? []
            let fresh = Self.deduped(raw.compactMap { item in
                guard let id = item["device_id"] as? String
                else { return nil }
                let screen = item["screen"] as? [String: Any]
                return Device(
                    id: id,
                    name: item["name"] as? String ?? "设备",
                    kind: item["kind"] as? String ?? "windows",
                    screenW: (screen?["w"] as? NSNumber)?.intValue,
                    screenH: (screen?["h"] as? NSNumber)?.intValue,
                    busy: item["busy"] as? Bool == true,
                    standby: item["standby"] as? Bool == true,
                    sameNetwork: item["same_network"] as? Bool == true)
            })
            if devices != fresh { devices = fresh }
            // A failed LAN direct lands here: connect to the same
            // device through the relay as soon as it is listed.
            if let pending = pendingFallbackId,
               let match = devices.first(where: { $0.id == pending }) {
                pendingFallbackId = nil
                fallbackTimer?.cancel()
                fallbackTimer = nil
                connect(to: match)
            }
        case "connected":
            // Relay nests the device; LAN servers may send it flat.
            let raw = object["device"] as? [String: Any] ?? object
            let screen = raw["screen"] as? [String: Any]
            connected = Device(
                id: raw["device_id"] as? String ?? lanDeviceId
                    ?? connectingName ?? "",
                name: raw["name"] as? String ?? connectingName ?? "设备",
                kind: raw["kind"] as? String
                    ?? (mode == .lan ? lanKind : "windows"),
                screenW: (screen?["w"] as? NSNumber)?.intValue,
                screenH: (screen?["h"] as? NSNumber)?.intValue,
                busy: true, standby: false,
                sameNetwork: mode == .lan)
            connectingName = nil
            connectingHint = nil
            lanPhase = .idle
            handshakeTimer?.cancel()
            handshakeTimer = nil
            frameCount = 0
            frameBytes = 0
            statsAt = Date()
            fpsText = ""
            composeStats()
            sendPingNow()
        case "device":
            // Android LAN hello reply: ticket accepted, now ask
            // for the screen; consent happens on the phone.
            // (Windows sends `device` too; nothing to do there.)
            guard mode == .lan, lanKind == "android",
                  lanPhase == .awaitingDevice else { break }
            let raw = object["device"] as? [String: Any] ?? object
            if let deviceId = raw["device_id"] as? String,
               !deviceId.isEmpty {
                lanDeviceId = deviceId
            }
            if let name = raw["name"] as? String, !name.isEmpty {
                connectingName = name
            }
            lanPhase = .awaitingConsent
            handshakeTimer?.cancel()
            handshakeTimer = nil
            connectingHint = "等待安卓同意共享…"
            send(["type": "connect"])
            armWaitTimer(kind: "android")
        case "display_changed", "display", "set_display":
            // Controlled end switched resolution: keep the
            // connected device's screen size current so the
            // fitted picture and subtitle follow.
            let raw = object["device"] as? [String: Any] ?? object
            let screen = raw["screen"] as? [String: Any]
            let w = (screen?["w"] as? NSNumber)?.intValue
                ?? (raw["width"] as? NSNumber)?.intValue
            let h = (screen?["h"] as? NSNumber)?.intValue
                ?? (raw["height"] as? NSNumber)?.intValue
            if var current = connected, let w, let h, w > 0, h > 0 {
                current.screenW = w
                current.screenH = h
                connected = current
            }
        case "error":
            let text = object["message"] as? String ?? "连接失败"
            if text == "请在 iPhone App 中验证", mode == .relay, !retriedAuth {
                // Token rejected at handshake: re-verify it with
                // the server, retry once.
                retriedAuth = true
                closeSocket()
                Task { [weak self] in
                    guard await YangAPI.verifyToken(force: true),
                          let self, self.wantsRelay, self.task == nil
                    else {
                        self?.relayOnline = false
                        self?.message = "配对已失效，请重新配对"
                        return
                    }
                    self.openRelay()
                }
                return
            }
            // Ticket rejected before `device`: relay instead.
            // An error after `connect` is a refused consent or a
            // stopped share; relaying would only re-prompt.
            if mode == .lan, lanKind == "android", connected == nil,
               lanPhase == .awaitingDevice {
                fallbackToRelay()
                return
            }
            message = text
            if connected != nil || connectingName != nil {
                // e.g. Android refused the capture consent, or
                // sharing stopped: drop back to the device list.
                connected = nil
                connectingName = nil
                connectingHint = nil
                clearFrame()
                waitTimer?.cancel()
                handshakeTimer?.cancel()
                handshakeTimer = nil
                lanPhase = .idle
                resetStats()
                if mode == .lan {
                    closeSocket()
                    mode = .relay
                    if wantsRelay { openRelay() }
                }
            }
        case "session_end":
            if connected != nil || connectingName != nil {
                message = "连接已断开"
            }
            connected = nil
            connectingName = nil
            connectingHint = nil
            clearFrame()
            waitTimer?.cancel()
            handshakeTimer?.cancel()
            handshakeTimer = nil
            lanPhase = .idle
            resetStats()
            if mode == .lan {
                closeSocket()
                mode = .relay
                if wantsRelay { openRelay() }
            }
        default:
            break
        }
    }

    /// Android standby needs the phone's capture consent; give it
    /// 30s like the web page before giving up.
    private func armWaitTimer(kind: String) {
        waitTimer?.cancel()
        waitTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled, let self,
                  self.frame == nil,
                  self.connected != nil || self.connectingName != nil
            else { return }
            self.message = kind == "android"
                ? "等待安卓同意共享超时，请重试" : "等待画面超时，请重试"
            self.disconnectViewer()
        }
    }
}

extension RemoteSession: URLSessionWebSocketDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        Task { @MainActor [weak self] in
            guard let self, self.task === webSocketTask else { return }
            switch self.mode {
            case .relay:
                self.send(["type": "hello"])
            case .lan where self.lanKind == "android":
                self.send(["type": "lan_hello",
                           "ticket": self.lanTicket ?? ""])
            case .lan:
                self.send(["type": "connect", "code": self.lanCode])
            }
        }
    }
}
