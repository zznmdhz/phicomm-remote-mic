import Foundation
import IOKit
import IOKit.hid

// MARK: - Event-Driven hidutil Driver (Zero Polling)

public enum HIDUtilError: Error, LocalizedError {
    case offline(String)
    case conflict(String)

    public var errorDescription: String? {
        switch self {
        case .offline(let m): return m
        case .conflict(let m): return m
        }
    }
}

public final class HIDUtilDriver {
    public static let matchJSON = "{\"VendorID\":93,\"ProductID\":1,\"Product\":\"斐讯遥控器\",\"Transport\":\"Bluetooth Low Energy\"}"
    public static let srcKey = "HIDKeyboardModifierMappingSrc"
    public static let dstKey = "HIDKeyboardModifierMappingDst"

    public typealias CommandRunner = ([String]) throws -> (status: Int32, stdout: String)

    private let runner: CommandRunner
    private let lock = NSLock()
    private var _callCount: Int = 0

    public var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _callCount
    }

    public init(runner: CommandRunner? = nil) {
        self.runner = runner ?? HIDUtilDriver.defaultRunner
    }

    private static func defaultRunner(_ args: [String]) throws -> (status: Int32, stdout: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let out = String(decoding: data, as: UTF8.self)
        return (proc.terminationStatus, out)
    }

    public static func parseMapping(_ text: String) throws -> [UInt64: UInt64] {
        let rowRegex = try NSRegularExpression(pattern: "^\\s*([0-9a-fA-F]+)\\s+UserKeyMapping\\s+(.*)$", options: [.anchorsMatchLines])
        let ns = text as NSString
        let matches = rowRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if matches.isEmpty && trimmed.hasPrefix("RegistryID") && trimmed.split(separator: "\n").count == 1 {
            throw HIDUtilError.offline("未检测到已连接的斐讯遥控器 HID 服务")
        }
        guard matches.count == 1 else {
            throw HIDUtilError.conflict("系统返回了 \(matches.count) 个匹配设备，为避免误写已中止")
        }
        let valueRange = matches[0].range(at: 2)
        let value = ns.substring(from: valueRange.location).trimmingCharacters(in: .whitespacesAndNewlines)
        if value == "(null)" || value.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression) == "()" {
            return [:]
        }
        guard value.hasPrefix("(") && value.hasSuffix(")") else {
            throw HIDUtilError.conflict("无法解析当前系统 HID 映射格式")
        }

        let entryRegex = try NSRegularExpression(pattern: "\\{([^{}]*)\\}")
        let fieldRegex = try NSRegularExpression(pattern: "(\(srcKey)|\(dstKey))\\s*=\\s*(0x[0-9a-fA-F]+|[0-9]+)\\s*;")
        let vns = value as NSString
        let entries = entryRegex.matches(in: value, range: NSRange(location: 0, length: vns.length))
        if entries.isEmpty {
            throw HIDUtilError.conflict("无法解析当前系统 HID 映射条目")
        }

        var pairs: [UInt64: UInt64] = [:]
        for m in entries {
            let body = vns.substring(with: m.range(at: 1))
            let bns = body as NSString
            let fields = fieldRegex.matches(in: body, range: NSRange(location: 0, length: bns.length))
            guard fields.count == 2 else {
                throw HIDUtilError.conflict("存在无法识别的系统映射字段")
            }
            var parsed: [String: UInt64] = [:]
            for f in fields {
                let k = bns.substring(with: f.range(at: 1))
                let rawVal = bns.substring(with: f.range(at: 2))
                let num: UInt64?
                if rawVal.lowercased().hasPrefix("0x") {
                    num = UInt64(rawVal.dropFirst(2), radix: 16)
                } else {
                    num = UInt64(rawVal, radix: 10)
                }
                guard let n = num else {
                    throw HIDUtilError.conflict("系统映射数值无效")
                }
                parsed[k] = n
            }
            guard let src = parsed[srcKey], let dst = parsed[dstKey] else {
                throw HIDUtilError.conflict("系统映射缺少键字段")
            }
            pairs[src] = dst
        }
        return pairs
    }

    private func invoke(_ extraArgs: [String]) throws -> String {
        lock.lock()
        _callCount += 1
        lock.unlock()
        let res: (status: Int32, stdout: String)
        do {
            res = try runner(["property", "--matching", HIDUtilDriver.matchJSON] + extraArgs)
        } catch {
            throw HIDUtilError.conflict("hidutil 调用失败: \(error.localizedDescription)")
        }
        guard res.status == 0 else {
            throw HIDUtilError.conflict("hidutil 返回非零退出码: \(res.status)")
        }
        return res.stdout
    }

    public func read() throws -> [UInt64: UInt64] {
        try HIDUtilDriver.parseMapping(try invoke(["--get", "UserKeyMapping"]))
    }

    @discardableResult
    public func write(_ mapping: [UInt64: UInt64]) throws -> [UInt64: UInt64] {
        let items: [[String: UInt64]] = mapping.keys.sorted().map { src in
            [HIDUtilDriver.srcKey: src, HIDUtilDriver.dstKey: mapping[src]!]
        }
        let payloadObj: [String: Any] = ["UserKeyMapping": items]
        let data = try JSONSerialization.data(withJSONObject: payloadObj, options: [])
        let payloadStr = String(decoding: data, as: UTF8.self)
        let actual = try HIDUtilDriver.parseMapping(try invoke(["--set", payloadStr]))
        guard actual == mapping else {
            throw HIDUtilError.conflict("hidutil 写入回读不一致")
        }
        return actual
    }
}

// MARK: - In-Process IOHIDManager + Gesture State Machine

private final class KeyRuntimeState {
    var isDown: Bool = false
    var downMonoMs: Double = 0
    var longFired: Bool = false
    var repeatFired: Bool = false
    var longWork: DispatchWorkItem?
    var repeatTimer: DispatchSourceTimer?
    var tapWork: DispatchWorkItem?
}

public final class HIDEngine {
    public let store: ConfigStore
    public let profileEngine: ProfileEngine
    public let actionRunner: ActionRunner
    public let hidDriver: HIDUtilDriver

    public var onKeyEvent: ((KeyEventPayload) -> Void)?
    public var onVoiceKeyEdge: ((Bool) -> Void)?
    public var onLearnUpdate: ((LearnStatus) -> Void)?
    public var onTelemetryChange: ((HIDTelemetry) -> Void)?
    public var onDeviceConnectedChange: ((Bool) -> Void)?
    public var dictationConfigProvider: () -> MicConfig

    private let stateLock = NSRecursiveLock()
    private let gestureQueue = DispatchQueue(label: "com.mini.phicomm.remotemic.hid.gesture", qos: .userInteractive)
    private let syncQueue = DispatchQueue(label: "com.mini.phicomm.remotemic.hid.sync", qos: .utility)
    private let logHandler: ((String, String) -> Void)?

    // In-process IOHIDManager thread & state
    private var hidThread: Thread?
    private var hidRunLoop: CFRunLoop?
    private var hidManager: IOHIDManager?
    private var matchedDevices: Set<UnsafeRawPointer> = []
    private var depressedCodes: Set<UInt64> = []
    private var running: Bool = false
    private var isShuttingDown: Bool = false

    // Telemetry state
    private var hidReady: Bool = false
    private var inputMonitoringOk: Bool = false
    private var deviceConnected: Bool = false
    private var deviceProduct: String = ""
    private var hidSyncStatus: String = "idle"
    private var hidSyncDetail: String = ""
    private var lastAppliedMap: [UInt64: UInt64]?
    private var lastError: String?

    // Gesture & Learn state (accessed on gestureQueue)
    private var keyStates: [String: KeyRuntimeState] = [:]
    private var learnButtonId: String?
    private var learnDeadline: Date?
    private var learnWork: DispatchWorkItem?
    private var learnTickTimer: DispatchSourceTimer?

    public init(
        store: ConfigStore,
        profileEngine: ProfileEngine,
        actionRunner: ActionRunner,
        hidDriver: HIDUtilDriver = HIDUtilDriver(),
        dictationConfigProvider: (() -> MicConfig)? = nil,
        logHandler: ((String, String) -> Void)? = nil
    ) {
        self.store = store
        self.profileEngine = profileEngine
        self.actionRunner = actionRunner
        self.hidDriver = hidDriver
        self.dictationConfigProvider = dictationConfigProvider ?? { store.getMicConfig() }
        self.logHandler = logHandler

        self.profileEngine.addChangeListener { [weak self] _ in
            self?.resyncHIDAsync(reason: "profile_change", force: false)
        }
    }

    public static func checkInputMonitoringAccess() -> Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    // MARK: - Lifecycle

    public func start() {
        stateLock.lock()
        if running {
            stateLock.unlock()
            return
        }
        isShuttingDown = false
        running = true
        inputMonitoringOk = HIDEngine.checkInputMonitoringAccess()
        stateLock.unlock()

        let thread = Thread { [weak self] in
            self?.runHIDLoop()
        }
        thread.name = "com.mini.phicomm.remotemic.iohid"
        thread.qualityOfService = .userInteractive
        stateLock.lock()
        hidThread = thread
        stateLock.unlock()
        thread.start()

        // One-time startup sync to clean any stale NoOp overlays.
        resyncHIDAsync(reason: "startup", force: true)
    }

    @discardableResult
    public func retryOpenIfNeeded() -> Bool {
        let granted = HIDEngine.checkInputMonitoringAccess()
        stateLock.lock()
        inputMonitoringOk = granted
        let alreadyReady = hidReady
        let currentlyRunning = running
        stateLock.unlock()

        if alreadyReady {
            resyncHIDAsync(reason: "retry_check", force: true)
            emitTelemetry()
            return true
        }

        if !currentlyRunning && granted {
            logHandler?("INFO", "检测到输入监控已授权，正在重新启动进程内 IOHIDManager…")
            start()
            return true
        }
        emitTelemetry()
        return false
    }

    public func stop() {
        stateLock.lock()
        let wasRunning = running
        let hadApplied = !(lastAppliedMap ?? [:]).isEmpty
        isShuttingDown = true
        running = false
        let rl = hidRunLoop
        stateLock.unlock()

        if let rl = rl {
            CFRunLoopStop(rl)
        }

        cancelLearn()
        cancelAllGestures()

        guard wasRunning || hadApplied else { return }

        // Restore macOS hidutil cleanly on shutdown so no NoOp or hardware_remap keys remain stuck.
        syncQueue.sync {
            do {
                _ = try hidDriver.write([:])
                stateLock.lock()
                lastAppliedMap = [:]
                hidSyncStatus = "idle"
                hidSyncDetail = "已还原系统 HID 映射"
                stateLock.unlock()
                logHandler?("INFO", "退出时已还原系统 HID 映射")
            } catch {
                // Device may already be offline.
            }
        }
    }

    private func runHIDLoop() {
        guard let rl = CFRunLoopGetCurrent() else { return }
        stateLock.lock()
        hidRunLoop = rl
        stateLock.unlock()

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matchDict: [String: Any] = [
            kIOHIDVendorIDKey: 93,
            kIOHIDProductIDKey: 1,
        ]
        IOHIDManagerSetDeviceMatching(manager, matchDict as CFDictionary)

        let ctx = Unmanaged.passUnretained(self).toOpaque()

        let matchCallback: IOHIDDeviceCallback = { context, result, _, device in
            guard result == kIOReturnSuccess, let context = context else { return }
            let engine = Unmanaged<HIDEngine>.fromOpaque(context).takeUnretainedValue()
            engine.handleDeviceMatched(device)
        }
        let removeCallback: IOHIDDeviceCallback = { context, result, _, device in
            guard let context = context else { return }
            let engine = Unmanaged<HIDEngine>.fromOpaque(context).takeUnretainedValue()
            engine.handleDeviceRemoved(device)
        }
        let inputCallback: IOHIDValueCallback = { context, result, _, value in
            guard result == kIOReturnSuccess, let context = context else { return }
            let engine = Unmanaged<HIDEngine>.fromOpaque(context).takeUnretainedValue()
            engine.handleIOHIDValue(value)
        }

        IOHIDManagerRegisterDeviceMatchingCallback(manager, matchCallback, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, removeCallback, ctx)
        IOHIDManagerRegisterInputValueCallback(manager, inputCallback, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, rl, CFRunLoopMode.defaultMode.rawValue)

        let openRes = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        let granted = HIDEngine.checkInputMonitoringAccess()
        if openRes != kIOReturnSuccess {
            let hex = String(format: "0x%08x", UInt32(bitPattern: openRes))
            stateLock.lock()
            hidReady = false
            inputMonitoringOk = false
            running = false
            hidThread = nil
            hidRunLoop = nil
            lastError = "缺少输入监控权限 (\(hex))"
            stateLock.unlock()
            logHandler?("WARN", "IOHIDManagerOpen 失败: \(hex) (input_monitoring=\(granted))")
            IOHIDManagerUnscheduleFromRunLoop(manager, rl, CFRunLoopMode.defaultMode.rawValue)
            emitTelemetry()
            return
        }

        stateLock.lock()
        hidManager = manager
        hidReady = true
        inputMonitoringOk = true
        lastError = nil
        stateLock.unlock()
        logHandler?("INFO", "进程内 IOHIDManager 已就绪 (零外部子进程)")
        resyncHIDAsync(reason: "hid_ready", force: true)
        emitTelemetry()

        CFRunLoopRun()

        IOHIDManagerUnscheduleFromRunLoop(manager, rl, CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))

        stateLock.lock()
        hidManager = nil
        hidRunLoop = nil
        hidReady = false
        deviceConnected = false
        matchedDevices.removeAll()
        depressedCodes.removeAll()
        stateLock.unlock()
    }

    private func deviceProductName(_ device: IOHIDDevice) -> String {
        if let prop = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString),
           let str = prop as? String, !str.isEmpty {
            return str
        }
        return "斐讯遥控器"
    }

    private func handleDeviceMatched(_ device: IOHIDDevice) {
        let ptr = UnsafeRawPointer(Unmanaged.passUnretained(device).toOpaque())
        let product = deviceProductName(device)
        var newlyConnected = false

        stateLock.lock()
        if !matchedDevices.contains(ptr) {
            matchedDevices.insert(ptr)
            newlyConnected = !deviceConnected
            deviceConnected = true
            deviceProduct = product
        }
        stateLock.unlock()

        if newlyConnected {
            logHandler?("INFO", "HID 设备已连接: \(product)")
            onDeviceConnectedChange?(true)
            resyncHIDAsync(reason: "device_connected", force: true)
            emitTelemetry()
        }
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        let ptr = UnsafeRawPointer(Unmanaged.passUnretained(device).toOpaque())
        let product = deviceProductName(device)
        var releasedCodes: [UInt64] = []
        var nowDisconnected = false

        stateLock.lock()
        matchedDevices.remove(ptr)
        if matchedDevices.isEmpty {
            nowDisconnected = deviceConnected
            deviceConnected = false
            releasedCodes = Array(depressedCodes)
            depressedCodes.removeAll()
        }
        stateLock.unlock()

        // Emit synthetic key-up for any keys held during disconnect (cancels timers without firing phantom tap).
        let nowMs = HIDEngine.monotonicMs()
        for code in releasedCodes {
            let page = UInt32(code >> 32)
            let usage = UInt32(code & 0xFFFF_FFFF)
            handleRawKey(page: page, usage: usage, down: false, monoMs: nowMs, syntheticRelease: true)
        }

        if nowDisconnected {
            logHandler?("INFO", "HID 设备已断开: \(product)")
            onDeviceConnectedChange?(false)
            emitTelemetry()
        }
    }

    private func handleIOHIDValue(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let page = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        guard (page == 7 && (4...255).contains(usage)) || (page == 12 && (1...1023).contains(usage)) else {
            return
        }
        let intVal = IOHIDValueGetIntegerValue(value)
        let isDown = (intVal != 0)
        let code = hidUsageCode(page: page, usage: usage)

        stateLock.lock()
        if isDown {
            if depressedCodes.contains(code) {
                stateLock.unlock()
                return
            }
            depressedCodes.insert(code)
        } else {
            if !depressedCodes.contains(code) {
                stateLock.unlock()
                return
            }
            depressedCodes.remove(code)
        }
        stateLock.unlock()

        handleRawKey(page: page, usage: usage, down: isDown, monoMs: HIDEngine.monotonicMs())
    }

    public static func monotonicMs() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000.0
    }

    // MARK: - Event-Driven hidutil Sync (Zero Polling)

    public func resyncHIDAsync(reason: String = "manual", force: Bool = false) {
        stateLock.lock()
        let shuttingDown = isShuttingDown
        stateLock.unlock()
        if shuttingDown { return }

        syncQueue.async { [weak self] in
            _ = self?.resyncHID(reason: reason, force: force)
        }
    }

    @discardableResult
    public func resyncHID(reason: String = "manual", force: Bool = false) -> HIDTelemetry {
        stateLock.lock()
        if isShuttingDown {
            stateLock.unlock()
            return telemetry()
        }
        let ready = hidReady
        let prevApplied = lastAppliedMap
        stateLock.unlock()

        let micCfg = dictationConfigProvider()

        let desired = profileEngine.computeHidUtilMap(
            dictationMode: micCfg.dictationMode,
            hotkeyKeycode: micCfg.hotkeyKeycode,
            dictationEnabled: micCfg.dictationEnabled,
            hidReady: ready
        )
        if !force, let prev = prevApplied, prev == desired {
            return telemetry()
        }

        do {
            let current = try hidDriver.read()
            let knownVoiceTargets = Set(MacKeycodeToHIDUsage.values)
            let allManagedEntries = current.allSatisfy { src, dst in
                dst == HIDNoopUsage || (src == VoiceHIDUsage && knownVoiceTargets.contains(dst))
            }
            let isOurs = current.isEmpty
                || current == prevApplied
                || current == desired
                || allManagedEntries
            if !force && !isOurs {
                stateLock.lock()
                hidSyncStatus = "conflict"
                hidSyncDetail = "检测到外部工具设置了斐讯 HID 映射，未覆盖"
                stateLock.unlock()
                logHandler?("WARN", "检测到外部 HID 映射冲突，未覆盖")
                emitTelemetry()
                return telemetry()
            }

            if current != desired {
                _ = try hidDriver.write(desired)
            }
            stateLock.lock()
            lastAppliedMap = desired
            hidSyncStatus = "synced"
            hidSyncDetail = "已同步 \(desired.count) 项抑制/映射 (\(reason))"
            stateLock.unlock()
            logHandler?("INFO", "HID 映射同步完成 (\(reason)): \(desired.count) 项")
        } catch HIDUtilError.offline(let msg) {
            stateLock.lock()
            hidSyncStatus = "offline"
            hidSyncDetail = msg
            stateLock.unlock()
        } catch HIDUtilError.conflict(let msg) {
            stateLock.lock()
            hidSyncStatus = "conflict"
            hidSyncDetail = msg
            stateLock.unlock()
            logHandler?("WARN", "HID 映射冲突 (\(reason)): \(msg)")
        } catch {
            stateLock.lock()
            hidSyncStatus = "error"
            hidSyncDetail = error.localizedDescription
            stateLock.unlock()
            logHandler?("WARN", "HID 映射同步异常 (\(reason)): \(error.localizedDescription)")
        }
        emitTelemetry()
        return telemetry()
    }

    // MARK: - Live Learn Mode

    @discardableResult
    public func startLearn(buttonId: String, timeoutSec: Double = 15.0) -> LearnStatus {
        let clamped = max(3.0, min(30.0, timeoutSec))
        let status = LearnStatus(active: true, buttonId: buttonId, remainingSec: clamped)
        gestureQueue.async { [weak self] in
            guard let self = self else { return }
            self.cancelLearnLocked()
            self.learnButtonId = buttonId
            self.learnDeadline = Date().addingTimeInterval(clamped)

            let work = DispatchWorkItem { [weak self] in
                guard let self = self, self.learnButtonId == buttonId else { return }
                self.cancelLearnLocked()
                let expired = LearnStatus(
                    active: false,
                    buttonId: buttonId,
                    remainingSec: 0,
                    error: "等待实体按键超时，请唤醒遥控器后重试"
                )
                self.onLearnUpdate?(expired)
                self.emitTelemetry()
            }
            self.learnWork = work
            self.gestureQueue.asyncAfter(deadline: .now() + clamped, execute: work)

            let ticker = DispatchSource.makeTimerSource(queue: self.gestureQueue)
            ticker.schedule(deadline: .now() + 0.5, repeating: 0.5)
            ticker.setEventHandler { [weak self] in
                guard let self = self, let bid = self.learnButtonId, let deadline = self.learnDeadline else { return }
                let rem = max(0, deadline.timeIntervalSinceNow)
                self.onLearnUpdate?(LearnStatus(active: true, buttonId: bid, remainingSec: (rem * 10).rounded() / 10))
            }
            ticker.resume()
            self.learnTickTimer = ticker

            self.onLearnUpdate?(status)
            self.emitTelemetry()
        }
        return status
    }

    public func cancelLearn() {
        gestureQueue.async { [weak self] in
            guard let self = self else { return }
            let prev = self.learnButtonId
            self.cancelLearnLocked()
            if let bid = prev {
                self.onLearnUpdate?(LearnStatus(active: false, buttonId: bid, remainingSec: 0))
                self.emitTelemetry()
            }
        }
    }

    private func cancelLearnLocked() {
        learnButtonId = nil
        learnDeadline = nil
        learnWork?.cancel()
        learnWork = nil
        learnTickTimer?.cancel()
        learnTickTimer = nil
    }

    // MARK: - Gesture State Machine

    public func handleRawKey(
        page: UInt32,
        usage: UInt32,
        down: Bool,
        monoMs: Double? = nil,
        syntheticRelease: Bool = false
    ) {
        let nowMs = monoMs ?? HIDEngine.monotonicMs()
        let hidStr = formatHIDCode(page: page, usage: usage)

        gestureQueue.async { [weak self] in
            guard let self = self else { return }

            // 1. Capture for Learn Mode on key-down
            if let targetBtn = self.learnButtonId {
                if down {
                    self.cancelLearnLocked()
                    do {
                        let updated = try self.store.updateButtonHID(buttonId: targetBtn, page: page, usage: usage)
                        let done = LearnStatus(active: false, buttonId: targetBtn, remainingSec: 0, capturedHid: updated.hid)
                        self.onLearnUpdate?(done)
                        self.resyncHIDAsync(reason: "button_learned", force: false)
                        self.emitTelemetry()
                    } catch {
                        let failed = LearnStatus(active: false, buttonId: targetBtn, remainingSec: 0, error: error.localizedDescription)
                        self.onLearnUpdate?(failed)
                        self.emitTelemetry()
                    }
                }
                return
            }

            let focus = self.profileEngine.focusState()
            let profileId = focus.activeProfileId
            let targetPid: pid_t? = (focus.bundleId == "com.nousresearch.hermes") ? focus.pid : nil

            let micCfgNow = self.dictationConfigProvider()
            var resolvedButtonId = self.store.findButtonId(page: page, usage: usage)
            if resolvedButtonId == nil,
               micCfgNow.dictationMode == .hardwareRemap,
               let remappedUsage = MacKeycodeToHIDUsage[micCfgNow.hotkeyKeycode],
               hidUsageCode(page: page, usage: usage) == remappedUsage {
                resolvedButtonId = VoiceButtonID
            }

            guard let buttonId = resolvedButtonId else {
                self.onKeyEvent?(KeyEventPayload(
                    buttonId: nil,
                    hidCode: hidStr,
                    gesture: "unknown",
                    phase: down ? "down" : "up",
                    profileId: profileId,
                    actionLabel: "未登记键 \(hidStr)"
                ))
                return
            }

            // 2. Voice key edge notifications
            if buttonId == VoiceButtonID {
                self.onVoiceKeyEdge?(down)
                self.onKeyEvent?(KeyEventPayload(
                    buttonId: buttonId,
                    hidCode: hidStr,
                    gesture: "voice_hold",
                    phase: down ? "down" : "up",
                    profileId: profileId,
                    actionLabel: "语音听写"
                ))
                let settings = self.store.getSettings()
                let micCfg = self.dictationConfigProvider()
                if settings.protectVoiceKey || micCfg.dictationEnabled {
                    return
                }
            }

            let effective = self.profileEngine.effectiveBinding(buttonId: buttonId, profileId: profileId)

            // Instant UI highlight event
            self.onKeyEvent?(KeyEventPayload(
                buttonId: buttonId,
                hidCode: hidStr,
                gesture: "raw",
                phase: down ? "down" : "up",
                profileId: profileId,
                actionLabel: effective.tap.displayLabel
            ))

            guard effective.isCustom else { return }

            let settings = self.store.getSettings()
            let longSec = Double(settings.longPressMs) / 1000.0
            let doubleSec = Double(settings.doubleTapMs) / 1000.0
            let repeatDelaySec = Double(settings.repeatDelayMs) / 1000.0
            let repeatIntervalSec = Double(settings.repeatIntervalMs) / 1000.0

            let st = self.keyStates[buttonId] ?? KeyRuntimeState()
            self.keyStates[buttonId] = st

            if down {
                st.isDown = true
                st.downMonoMs = nowMs
                st.longFired = false
                st.repeatFired = false
                st.longWork?.cancel()
                st.longWork = nil
                st.repeatTimer?.cancel()
                st.repeatTimer = nil

                if let longAction = effective.longPress {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self = self, st.isDown else { return }
                        st.longFired = true
                        st.longWork = nil
                        st.tapWork?.cancel()
                        st.tapWork = nil
                        self.dispatchAction(
                            buttonId: buttonId,
                            hidCode: hidStr,
                            gesture: "long_press",
                            profileId: profileId,
                            action: longAction,
                            targetPid: targetPid,
                            startMonoMs: HIDEngine.monotonicMs()
                        )
                    }
                    st.longWork = work
                    self.gestureQueue.asyncAfter(deadline: .now() + longSec, execute: work)
                } else if effective.holdRepeat && effective.doubleTap == nil {
                    st.repeatFired = true
                    self.dispatchAction(
                        buttonId: buttonId,
                        hidCode: hidStr,
                        gesture: "tap",
                        profileId: profileId,
                        action: effective.tap,
                        targetPid: targetPid,
                        startMonoMs: nowMs
                    )
                    let timer = DispatchSource.makeTimerSource(queue: self.gestureQueue)
                    timer.schedule(deadline: .now() + repeatDelaySec, repeating: repeatIntervalSec)
                    timer.setEventHandler { [weak self] in
                        guard let self = self, st.isDown else { return }
                        self.dispatchAction(
                            buttonId: buttonId,
                            hidCode: hidStr,
                            gesture: "hold_repeat",
                            profileId: profileId,
                            action: effective.tap,
                            targetPid: targetPid,
                            startMonoMs: HIDEngine.monotonicMs()
                        )
                    }
                    st.repeatTimer = timer
                    timer.resume()
                }
            } else {
                guard st.isDown else { return }
                st.isDown = false
                st.longWork?.cancel()
                st.longWork = nil
                st.repeatTimer?.cancel()
                st.repeatTimer = nil

                if syntheticRelease {
                    st.tapWork?.cancel()
                    st.tapWork = nil
                    st.longFired = false
                    st.repeatFired = false
                    return
                }

                if st.longFired || st.repeatFired {
                    st.longFired = false
                    st.repeatFired = false
                    return
                }

                let resolvedTap = self.resolveSuppressedTapAction(buttonId: buttonId, tap: effective.tap)

                if let doubleAction = effective.doubleTap {
                    if let pendingTap = st.tapWork {
                        pendingTap.cancel()
                        st.tapWork = nil
                        self.dispatchAction(
                            buttonId: buttonId,
                            hidCode: hidStr,
                            gesture: "double_tap",
                            profileId: profileId,
                            action: doubleAction,
                            targetPid: targetPid,
                            startMonoMs: nowMs
                        )
                    } else {
                        let work = DispatchWorkItem { [weak self] in
                            guard let self = self else { return }
                            st.tapWork = nil
                            self.dispatchAction(
                                buttonId: buttonId,
                                hidCode: hidStr,
                                gesture: "tap",
                                profileId: profileId,
                                action: resolvedTap,
                                targetPid: targetPid,
                                startMonoMs: HIDEngine.monotonicMs()
                            )
                        }
                        st.tapWork = work
                        self.gestureQueue.asyncAfter(deadline: .now() + doubleSec, execute: work)
                    }
                } else {
                    self.dispatchAction(
                        buttonId: buttonId,
                        hidCode: hidStr,
                        gesture: "tap",
                        profileId: profileId,
                        action: resolvedTap,
                        targetPid: targetPid,
                        startMonoMs: nowMs
                    )
                }
            }
        }
    }

    /// When a button is suppressed by hidutil solely because a long_press or double_tap is configured
    /// while its tap action remains `passthrough`, re-emit the button's native key/media behavior on short tap.
    private func resolveSuppressedTapAction(buttonId: String, tap: ActionSpec) -> ActionSpec {
        guard tap.type == "passthrough" else { return tap }
        switch buttonId {
        case "up": return .key(126, label: "方向上")
        case "down": return .key(125, label: "方向下")
        case "left": return .key(123, label: "方向左")
        case "right": return .key(124, label: "方向右")
        case "ok": return .key(36, label: "回车")
        case "volup": return .media("vol_up", label: "音量加")
        case "voldown": return .media("vol_down", label: "音量减")
        default: return tap
        }
    }

    private func dispatchAction(
        buttonId: String,
        hidCode: String,
        gesture: String,
        profileId: String,
        action: ActionSpec,
        targetPid: pid_t?,
        startMonoMs: Double
    ) {
        let res = actionRunner.execute(action, targetPid: targetPid, dryRun: false)
        let latency = max(0, ((HIDEngine.monotonicMs() - startMonoMs) * 10).rounded() / 10)
        onKeyEvent?(KeyEventPayload(
            buttonId: buttonId,
            hidCode: hidCode,
            gesture: gesture,
            phase: "trigger",
            profileId: profileId,
            actionLabel: res.label,
            ok: res.ok,
            latencyMs: latency
        ))
    }

    private func cancelAllGestures() {
        gestureQueue.sync {
            for st in keyStates.values {
                st.longWork?.cancel()
                st.repeatTimer?.cancel()
                st.tapWork?.cancel()
            }
            keyStates.removeAll()
        }
    }

    // MARK: - Telemetry

    public func telemetry() -> HIDTelemetry {
        var learn = LearnStatus()
        gestureQueue.sync {
            if let bid = learnButtonId, let deadline = learnDeadline {
                let rem = max(0, (deadline.timeIntervalSinceNow * 10).rounded() / 10)
                learn = LearnStatus(active: true, buttonId: bid, remainingSec: rem)
            }
        }
        stateLock.lock()
        defer { stateLock.unlock() }
        return HIDTelemetry(
            hidReady: hidReady,
            inputMonitoringOk: inputMonitoringOk,
            deviceConnected: deviceConnected,
            deviceProduct: deviceProduct,
            hidSyncStatus: hidSyncStatus,
            hidSyncDetail: hidSyncDetail,
            suppressedCount: lastAppliedMap?.count ?? 0,
            hidutilCalls: hidDriver.callCount,
            lastError: lastError,
            learn: learn
        )
    }

    private func emitTelemetry() {
        onTelemetryChange?(telemetry())
    }
}
