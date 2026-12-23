import CoreBluetooth
import Foundation

public enum N1BLEProtocol {
    public static let voiceServiceUUID = CBUUID(string: "00001920-0000-1000-8000-00805f9b34fb")
    public static let rxCharUUID = CBUUID(string: "00002b00-0000-1000-8000-00805f9b34fb")
    public static let txCharUUID = CBUUID(string: "00002b01-0000-1000-8000-00805f9b34fb")
    public static let batteryServiceUUID = CBUUID(string: "0000180f-0000-1000-8000-00805f9b34fb")
    public static let batteryCharUUID = CBUUID(string: "00002a19-0000-1000-8000-00805f9b34fb")

    public static let allowedNameTokens = ["斐讯", "phicomm", "bd1", "db1"]

    /// Normalize both 16-bit ("1920") and 128-bit ("00001920-0000-...") UUID strings.
    public static func normalizeUUID(_ raw: String) -> String {
        let head = raw.lowercased().split(separator: "-").first.map(String.init) ?? raw.lowercased()
        if head.count == 8 && head.hasPrefix("0000") {
            return String(head.dropFirst(4))
        }
        return head
    }

    public static func isPhicommCandidate(name: String?) -> Bool {
        let cleaned = (name ?? "")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !cleaned.isEmpty else { return false }
        return allowedNameTokens.contains { cleaned.contains($0) }
    }

    public static func buildHS1Payload() -> Data {
        var data = Data(count: 20)
        data[0] = 8
        data[1] = 1
        var rnd = UInt32.random(in: 0..<0x8000_0000).littleEndian
        withUnsafeBytes(of: &rnd) { buf in
            for i in 0..<4 { data[2 + i] = buf[i] }
        }
        data[6] = 1
        data[7] = 3
        return data
    }

    public static func buildHS2Payload() -> Data {
        var data = Data(count: 20)
        data[0] = 8
        data[1] = 12
        data[6] = 1
        return data
    }

    public static func buildVoiceOpenPayload() -> Data {
        var data = Data(count: 20)
        data[0] = 8
        data[1] = 6
        data[2] = 1
        return data
    }

    public static func buildVoiceClosePayload() -> Data {
        var data = Data(count: 20)
        data[0] = 8
        data[1] = 6
        data[2] = 0
        return data
    }

    public static func stateName(_ state: CBManagerState) -> String {
        switch state {
        case .unknown: return "unknown"
        case .resetting: return "resetting"
        case .unsupported: return "unsupported"
        case .unauthorized: return "unauthorized"
        case .poweredOff: return "powered_off"
        case .poweredOn: return "powered_on"
        @unknown default: return "unknown"
        }
    }
}

/// Single-actor CoreBluetooth controller running all CB calls strictly on serial `bleQueue`.
public final class BLEController: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    private let audio: AudioEngine
    private let log: LogBus?
    private let bleQueue = DispatchQueue(label: "com.mini.phicomm.remotemic.ble")
    private let snapshotLock = NSLock()

    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var rxChar: CBCharacteristic?
    private var txChar: CBCharacteristic?
    private var batteryChar: CBCharacteristic?

    private var bleState: CBManagerState = .unknown
    private var deviceName: String?
    private var lastUUID: String?
    private var connected = false
    private var notifyReady = false
    private var voiceReady = false
    private var stage = 0
    private var sessionGen: UInt64 = 0
    private var pendingAck: String?
    private var rssiValue: Int?
    private var batteryPct: Int?
    private var reconnectAttempts = 0
    private var autoReconnectEnabled: Bool
    private var userDisconnected = false
    private var sleeping = false
    private var stopped = true
    private var scanning = false
    private var statusMessage = "等待蓝牙初始化"

    private var scheduledItems: [DispatchWorkItem] = []

    public var onSavePeripheralUUID: ((String) -> Void)?
    public var onVoiceReadyChanged: ((Bool) -> Void)?
    public var onDisconnected: (() -> Void)?
    public var onTelemetryChanged: ((BLETelemetry) -> Void)?

    public init(
        audio: AudioEngine,
        logBus: LogBus? = nil,
        peripheralUuid: String? = nil,
        autoReconnect: Bool = true
    ) {
        self.audio = audio
        self.log = logBus
        self.lastUUID = peripheralUuid
        self.autoReconnectEnabled = autoReconnect
        super.init()
    }

    // MARK: - Public Controls

    public func setAutoReconnect(_ enabled: Bool) {
        bleQueue.async { [weak self] in
            self?.autoReconnectEnabled = enabled
        }
    }

    public func start() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            if !self.stopped && self.manager != nil { return }
            self.stopped = false
            self.userDisconnected = false
            self.sleeping = false
            self.sessionGen &+= 1
            self.manager = CBCentralManager(delegate: self, queue: self.bleQueue)
            self.statusMessage = "正在初始化蓝牙…"
            self.log?.info("ble", "CBCentralManager 已创建 (single-actor GCD)")
            self.emitTelemetryLocked()
        }
    }

    public func connect() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.userDisconnected = false
            self.sleeping = false
            if self.manager == nil {
                self.stopped = false
                self.manager = CBCentralManager(delegate: self, queue: self.bleQueue)
                return
            }
            if self.connected && self.voiceReady { return }
            if self.bleState == .poweredOn {
                self.discoverOrConnectLocked()
            }
        }
    }

    public func disconnect() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.userDisconnected = true
            self.teardownConnectionLocked(sendVoiceClose: true, status: "已手动断开，点「连接」恢复")
        }
    }

    public func reconnect() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.userDisconnected = false
            self.sleeping = false
            self.teardownConnectionLocked(sendVoiceClose: true, status: "正在重新连接遥控器…")
            if self.manager == nil {
                self.stopped = false
                self.manager = CBCentralManager(delegate: self, queue: self.bleQueue)
            } else if self.bleState == .poweredOn {
                let gen = self.sessionGen
                self.scheduleOnBLE(after: 0.25, gen: gen) { [weak self] in
                    self?.discoverOrConnectLocked()
                }
            }
        }
    }

    public func willSleep() {
        let done = DispatchSemaphore(value: 0)
        bleQueue.async { [weak self] in
            defer { done.signal() }
            guard let self else { return }
            self.sleeping = true
            self.log?.info("ble", "系统即将休眠：关闭语音流并释放 FFmpeg")
            self.teardownConnectionLocked(sendVoiceClose: true, status: "系统休眠中")
        }
        _ = done.wait(timeout: .now() + .milliseconds(700))
    }

    public func didWake() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.sleeping = false
            guard !self.stopped && !self.userDisconnected else { return }
            self.log?.info("ble", "系统唤醒：自动恢复蓝牙连接")
            self.sessionGen &+= 1
            if self.bleState == .poweredOn {
                let gen = self.sessionGen
                self.scheduleOnBLE(after: 0.6, gen: gen) { [weak self] in
                    self?.discoverOrConnectLocked()
                }
            }
        }
    }

    public func stop() {
        let done = DispatchSemaphore(value: 0)
        bleQueue.async { [weak self] in
            defer { done.signal() }
            guard let self else { return }
            self.stopped = true
            self.userDisconnected = true
            self.teardownConnectionLocked(sendVoiceClose: true, status: "已停止")
            self.manager = nil
        }
        _ = done.wait(timeout: .now() + .milliseconds(1200))
        audio.stop()
    }

    public func telemetry() -> BLETelemetry {
        snapshotLock.lock()
        let t = BLETelemetry(
            bleState: N1BLEProtocol.stateName(bleState),
            connected: connected,
            deviceName: deviceName,
            rssi: rssiValue,
            batteryPct: batteryPct,
            stage: stage,
            voiceReady: voiceReady,
            reconnectAttempts: reconnectAttempts,
            statusMessage: statusMessage
        )
        snapshotLock.unlock()
        return t
    }

    // MARK: - Internal Actor Helpers (always called on bleQueue)

    private func scheduleOnBLE(after delay: TimeInterval, gen: UInt64, block: @escaping () -> Void) {
        let item = DispatchWorkItem { [weak self] in
            guard let self, gen == self.sessionGen, !self.stopped else { return }
            block()
        }
        scheduledItems.removeAll { $0.isCancelled }
        scheduledItems.append(item)
        bleQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func cancelTimersLocked() {
        for item in scheduledItems {
            item.cancel()
        }
        scheduledItems.removeAll(keepingCapacity: false)
    }

    private func isCurrentPeripheral(_ p: CBPeripheral?) -> Bool {
        guard let p, let cur = peripheral else { return false }
        return p.identifier == cur.identifier
    }

    private func emitTelemetryLocked() {
        let snap = telemetry()
        onTelemetryChanged?(snap)
    }

    private func resetSessionFieldsLocked(status: String) {
        sessionGen &+= 1
        cancelTimersLocked()
        snapshotLock.lock()
        let wasReady = voiceReady
        connected = false
        notifyReady = false
        voiceReady = false
        stage = 0
        rssiValue = nil
        statusMessage = status
        snapshotLock.unlock()

        pendingAck = nil
        rxChar = nil
        txChar = nil
        batteryChar = nil

        if wasReady {
            onVoiceReadyChanged?(false)
        }
        onDisconnected?()
    }

    private func teardownConnectionLocked(sendVoiceClose: Bool, status: String) {
        if let cm = manager, scanning {
            cm.stopScan()
            scanning = false
        }
        let target = peripheral
        let tx = txChar
        let rx = rxChar

        if sendVoiceClose, let p = target, let tx, connected {
            pendingAck = "voice-close"
            sendPayloadLocked(N1BLEProtocol.buildVoiceClosePayload(), tag: "voice-close", to: p, char: tx)
            // Brief flush window so CoreBluetooth XPC dispatches voice-close before cancel.
            usleep(120_000)
        }
        if let p = target, let rx {
            p.setNotifyValue(false, for: rx)
        }
        if let cm = manager, let p = target {
            cm.cancelPeripheralConnection(p)
        }
        peripheral = nil
        resetSessionFieldsLocked(status: status)
        audio.stop()
        emitTelemetryLocked()
    }

    private func discoverOrConnectLocked() {
        guard let cm = manager, !stopped, !userDisconnected, !sleeping, bleState == .poweredOn else {
            return
        }
        if connected { return }
        if let existing = peripheral, existing.state == .connected || existing.state == .connecting {
            return
        }
        let connectedCands = cm.retrieveConnectedPeripherals(withServices: [N1BLEProtocol.voiceServiceUUID])
        if let first = connectedCands.first {
            log?.info("ble", "找到系统已连接遥控器: \(first.name ?? first.identifier.uuidString)")
            connectPeripheralLocked(first)
            return
        }

        if let uuidStr = lastUUID, let uuid = UUID(uuidString: uuidStr) {
            let known = cm.retrievePeripherals(withIdentifiers: [uuid])
            if let first = known.first {
                log?.info("ble", "使用已记录 UUID 发起零功耗待机自动重连: \(first.name ?? uuidStr)")
                snapshotLock.lock()
                statusMessage = "等待遥控器唤醒自动重连…"
                snapshotLock.unlock()
                connectPeripheralLocked(first)
                emitTelemetryLocked()
                return
            }
        }

        log?.info("ble", "开始扫描带 0x1920 服务的斐讯遥控器（按任意键唤醒）")
        snapshotLock.lock()
        statusMessage = "正在搜索斐讯遥控器，请按遥控器任意键唤醒…"
        snapshotLock.unlock()
        scanning = true
        cm.scanForPeripherals(withServices: [N1BLEProtocol.voiceServiceUUID], options: nil)
        emitTelemetryLocked()

        let gen = sessionGen
        scheduleOnBLE(after: 15.0, gen: gen) { [weak self] in
            guard let self, self.scanning, !self.connected, let cm = self.manager else { return }
            cm.stopScan()
            self.scanning = false
            self.log?.info("ble", "扫描超时，3 秒后重试检测")
            if !self.stopped && !self.userDisconnected && !self.sleeping {
                self.scheduleOnBLE(after: 3.0, gen: self.sessionGen) { [weak self] in
                    self?.discoverOrConnectLocked()
                }
            }
        }
    }

    private func connectPeripheralLocked(_ p: CBPeripheral) {
        guard let cm = manager else { return }
        if scanning {
            cm.stopScan()
            scanning = false
        }
        peripheral = p
        p.delegate = self
        cm.connect(p, options: nil)
    }

    private func scheduleReconnectLocked(_ p: CBPeripheral?) {
        guard autoReconnectEnabled, !stopped, !userDisconnected, !sleeping,
              bleState == .poweredOn, let cm = manager else {
            return
        }
        snapshotLock.lock()
        reconnectAttempts += 1
        let attempt = reconnectAttempts
        statusMessage = "遥控器休眠/断开，等待唤醒自动重连…"
        snapshotLock.unlock()

        if let target = p ?? peripheral {
            log?.info("ble", "已挂起 CoreBluetooth 零功耗待机重连 (attempt=\(attempt))")
            peripheral = target
            target.delegate = self
            cm.connect(target, options: nil)
        } else {
            let delay = min(10.0, 0.5 * pow(2.0, Double(min(attempt, 4))))
            scheduleOnBLE(after: delay, gen: sessionGen) { [weak self] in
                self?.discoverOrConnectLocked()
            }
        }
        emitTelemetryLocked()
    }

    // MARK: - Handshake Steps

    private func sendPayloadLocked(_ payload: Data, tag: String, to p: CBPeripheral, char: CBCharacteristic) {
        p.writeValue(payload, for: char, type: .withResponse)
        log?.info("ble", "TX \(tag)")
    }

    private func sendHS1Locked(gen: UInt64) {
        guard gen == sessionGen, connected, let p = peripheral, let tx = txChar else { return }
        // Start AudioEngine lazily only when BLE is actually connected & handshaking!
        audio.start()
        pendingAck = "hs1"
        sendPayloadLocked(N1BLEProtocol.buildHS1Payload(), tag: "hs1", to: p, char: tx)
        scheduleOnBLE(after: 0.8, gen: gen) { [weak self] in
            self?.fallbackAdvanceLocked(expectedTag: "hs1", gen: gen)
        }
    }

    private func sendHS2Locked(gen: UInt64) {
        guard gen == sessionGen, connected, let p = peripheral, let tx = txChar else { return }
        pendingAck = "hs2"
        sendPayloadLocked(N1BLEProtocol.buildHS2Payload(), tag: "hs2", to: p, char: tx)
        scheduleOnBLE(after: 0.8, gen: gen) { [weak self] in
            self?.fallbackAdvanceLocked(expectedTag: "hs2", gen: gen)
        }
    }

    private func sendVoiceOpenLocked(gen: UInt64) {
        guard gen == sessionGen, connected, let p = peripheral, let tx = txChar else { return }
        pendingAck = "voice-open"
        sendPayloadLocked(N1BLEProtocol.buildVoiceOpenPayload(), tag: "voice-open", to: p, char: tx)
        scheduleOnBLE(after: 0.8, gen: gen) { [weak self] in
            self?.fallbackAdvanceLocked(expectedTag: "voice-open", gen: gen)
        }
    }

    private func fallbackAdvanceLocked(expectedTag: String, gen: UInt64) {
        guard gen == sessionGen, pendingAck == expectedTag else { return }
        log?.warn("ble", "TX \(expectedTag) 未收到回执，按兜底时序继续")
        pendingAck = nil
        switch expectedTag {
        case "hs1":
            snapshotLock.lock(); stage = 2; snapshotLock.unlock()
            sendHS2Locked(gen: gen)
        case "hs2":
            sendVoiceOpenLocked(gen: gen)
        case "voice-open":
            markVoiceReadyLocked(gen: gen)
        default:
            break
        }
    }

    private func markVoiceReadyLocked(gen: UInt64) {
        guard gen == sessionGen, !voiceReady else { return }
        snapshotLock.lock()
        stage = 3
        voiceReady = true
        statusMessage = "已连接，按住遥控器语音键说话"
        snapshotLock.unlock()

        log?.info("ble", "语音流已就绪 (hs1 -> hs2 -> voice-open 完成)")
        onVoiceReadyChanged?(true)
        emitTelemetryLocked()
        pollRSSILocked(gen: gen)
    }

    private func pollRSSILocked(gen: UInt64) {
        guard gen == sessionGen, connected, let p = peripheral else { return }
        p.readRSSI()
        scheduleOnBLE(after: 15.0, gen: gen) { [weak self] in
            self?.pollRSSILocked(gen: gen)
        }
    }

    // MARK: - CBCentralManagerDelegate

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let st = central.state
        snapshotLock.lock()
        bleState = st
        snapshotLock.unlock()
        let name = N1BLEProtocol.stateName(st)
        log?.info("ble", "蓝牙适配器状态变更: \(name) (\(st.rawValue))")

        if st == .poweredOff || st == .resetting {
            peripheral = nil
            resetSessionFieldsLocked(status: st == .poweredOff ? "系统蓝牙已关闭" : "蓝牙正在重置…")
            audio.stop()
            emitTelemetryLocked()
            return
        }

        if st == .poweredOn {
            snapshotLock.lock()
            statusMessage = "蓝牙已就绪"
            snapshotLock.unlock()
            emitTelemetryLocked()
            if !stopped && !userDisconnected && !sleeping {
                discoverOrConnectLocked()
            }
            return
        }

        snapshotLock.lock()
        statusMessage = st == .unauthorized ? "缺少蓝牙权限，请在系统设置中授权" : "蓝牙不可用 (\(name))"
        snapshotLock.unlock()
        emitTelemetryLocked()
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard N1BLEProtocol.isPhicommCandidate(name: peripheral.name) else { return }
        let rssiInt = RSSI.intValue
        log?.info("ble", "扫描发现斐讯遥控器: \(peripheral.name ?? "") (\(peripheral.identifier)) RSSI=\(rssiInt)")
        if (-120...0).contains(rssiInt) {
            snapshotLock.lock()
            rssiValue = rssiInt
            snapshotLock.unlock()
        }
        connectPeripheralLocked(peripheral)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard isCurrentPeripheral(peripheral) else {
            log?.warn("ble", "忽略过期外设的 didConnect 回调")
            return
        }
        sessionGen &+= 1
        cancelTimersLocked()
        let cleanName = (peripheral.name ?? "斐讯遥控器").replacingOccurrences(of: "\u{200B}", with: "")
        let uuidStr = peripheral.identifier.uuidString

        snapshotLock.lock()
        connected = true
        notifyReady = false
        voiceReady = false
        stage = 0
        reconnectAttempts = 0
        deviceName = cleanName
        statusMessage = "已连接 \(cleanName)，正在开启语音流…"
        snapshotLock.unlock()

        pendingAck = nil
        rxChar = nil
        txChar = nil
        batteryChar = nil
        lastUUID = uuidStr
        onSavePeripheralUUID?(uuidStr)

        log?.info("ble", "已连接: \(cleanName) (\(uuidStr))")
        emitTelemetryLocked()
        peripheral.discoverServices([N1BLEProtocol.voiceServiceUUID, N1BLEProtocol.batteryServiceUUID])
    }

    public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        guard isCurrentPeripheral(peripheral) else { return }
        log?.error("ble", "BLE 连接失败: \(error?.localizedDescription ?? "unknown")")
        resetSessionFieldsLocked(status: "连接失败，等待自动重试…")
        audio.stop()
        emitTelemetryLocked()
        scheduleReconnectLocked(peripheral)
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard isCurrentPeripheral(peripheral) else {
            log?.debug("ble", "忽略已释放/过期外设的 didDisconnect 回调")
            return
        }
        log?.info("ble", "蓝牙已断开 (err=\(error?.localizedDescription ?? "none"))")
        resetSessionFieldsLocked(status: "蓝牙已断开，按遥控器任意键自动重连")
        audio.stop()
        emitTelemetryLocked()
        scheduleReconnectLocked(peripheral)
    }

    // MARK: - CBPeripheralDelegate

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard isCurrentPeripheral(peripheral) else { return }
        if let error {
            log?.error("ble", "服务发现失败: \(error.localizedDescription)")
            return
        }
        var foundVoice = false
        for svc in peripheral.services ?? [] {
            let norm = N1BLEProtocol.normalizeUUID(svc.uuid.uuidString)
            if norm == "1920" {
                foundVoice = true
                peripheral.discoverCharacteristics(nil, for: svc)
            } else if norm == "180f" {
                peripheral.discoverCharacteristics([N1BLEProtocol.batteryCharUUID], for: svc)
            }
        }
        if !foundVoice {
            log?.error("ble", "遥控器未暴露 0x1920 语音服务")
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard isCurrentPeripheral(peripheral) else { return }
        if let error {
            log?.error("ble", "特征发现失败: \(error.localizedDescription)")
            return
        }
        let svcNorm = N1BLEProtocol.normalizeUUID(service.uuid.uuidString)
        for ch in service.characteristics ?? [] {
            let norm = N1BLEProtocol.normalizeUUID(ch.uuid.uuidString)
            if svcNorm == "1920" {
                if norm == "2b00" { rxChar = ch }
                else if norm == "2b01" { txChar = ch }
            } else if svcNorm == "180f" && norm == "2a19" {
                batteryChar = ch
                peripheral.readValue(for: ch)
            }
        }
        if svcNorm == "1920", let rx = rxChar, txChar != nil, !notifyReady {
            peripheral.setNotifyValue(true, for: rx)
            if rx.isNotifying {
                beginHandshakeIfNeededLocked()
            }
        }
    }

    private func beginHandshakeIfNeededLocked() {
        guard !notifyReady else { return }
        notifyReady = true
        snapshotLock.lock()
        stage = 1
        snapshotLock.unlock()
        let gen = sessionGen
        log?.info("ble", "2B00 通知已开启，开始 ACK 驱动握手")
        scheduleOnBLE(after: 0.2, gen: gen) { [weak self] in
            self?.sendHS1Locked(gen: gen)
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard isCurrentPeripheral(peripheral) else { return }
        if let error {
            log?.error("ble", "开启 2B00 通知失败: \(error.localizedDescription)")
            return
        }
        guard N1BLEProtocol.normalizeUUID(characteristic.uuid.uuidString) == "2b00" else { return }
        if characteristic.isNotifying && !notifyReady {
            beginHandshakeIfNeededLocked()
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard isCurrentPeripheral(peripheral) else { return }
        if let error {
            log?.warn("ble", "特征读取错误: \(error.localizedDescription)")
            return
        }
        guard let value = characteristic.value else { return }
        let norm = N1BLEProtocol.normalizeUUID(characteristic.uuid.uuidString)
        if norm == "2a19" {
            if let first = value.first {
                let pct = max(0, min(100, Int(first)))
                snapshotLock.lock()
                batteryPct = pct
                snapshotLock.unlock()
                log?.info("ble", "遥控器电量: \(pct)%")
                emitTelemetryLocked()
            }
            return
        }
        if norm == "2b00" {
            audio.feed(value)
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard isCurrentPeripheral(peripheral) else { return }
        let tag = pendingAck
        if let error {
            log?.warn("ble", "写入回执错误 (\(tag ?? "nil")): \(error.localizedDescription)")
        }
        if tag == "voice-close" {
            pendingAck = nil
            return
        }
        let gen = sessionGen
        if tag == "hs1" {
            pendingAck = nil
            snapshotLock.lock(); stage = 2; snapshotLock.unlock()
            // Kehwin protocol requires >= 300ms delay between hs1 and hs2
            scheduleOnBLE(after: 0.35, gen: gen) { [weak self] in
                self?.sendHS2Locked(gen: gen)
            }
        } else if tag == "hs2" {
            pendingAck = nil
            sendVoiceOpenLocked(gen: gen)
        } else if tag == "voice-open" {
            pendingAck = nil
            markVoiceReadyLocked(gen: gen)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard isCurrentPeripheral(peripheral), error == nil else { return }
        let val = RSSI.intValue
        guard (-120...0).contains(val) else { return }
        snapshotLock.lock()
        rssiValue = val
        snapshotLock.unlock()
        emitTelemetryLocked()
    }
}
