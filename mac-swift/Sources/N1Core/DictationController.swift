import CoreGraphics
import Foundation

/// Modifier flag entry: (CGEventFlags base mask, NX_DEVICE*KEYMASK, USB HID Page 7 usage)
public struct ModifierFlagSpec: Sendable {
    public let baseMask: UInt64
    public let deviceMask: UInt64
    public let hidUsage: UInt64
}

public let DictationModifierFlags: [Int: ModifierFlagSpec] = [
    56: ModifierFlagSpec(baseMask: 0x0002_0000, deviceMask: 0x0000_0002, hidUsage: (7 << 32) | 0xE1), // Left Shift
    60: ModifierFlagSpec(baseMask: 0x0002_0000, deviceMask: 0x0000_0004, hidUsage: (7 << 32) | 0xE5), // Right Shift
    59: ModifierFlagSpec(baseMask: 0x0004_0000, deviceMask: 0x0000_0001, hidUsage: (7 << 32) | 0xE0), // Left Control
    62: ModifierFlagSpec(baseMask: 0x0004_0000, deviceMask: 0x0000_2000, hidUsage: (7 << 32) | 0xE4), // Right Control
    58: ModifierFlagSpec(baseMask: 0x0008_0000, deviceMask: 0x0000_0020, hidUsage: (7 << 32) | 0xE2), // Left Option
    61: ModifierFlagSpec(baseMask: 0x0008_0000, deviceMask: 0x0000_0040, hidUsage: (7 << 32) | 0xE6), // Right Option
    55: ModifierFlagSpec(baseMask: 0x0010_0000, deviceMask: 0x0000_0008, hidUsage: (7 << 32) | 0xE3), // Left Command
    54: ModifierFlagSpec(baseMask: 0x0010_0000, deviceMask: 0x0000_0010, hidUsage: (7 << 32) | 0xE7), // Right Command
]

public func defaultPostHotkeyEvent(keycode: Int, down: Bool) -> UInt64 {
    guard let src = CGEventSource(stateID: .hidSystemState),
          let ev = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(keycode), keyDown: down) else {
        return 0
    }
    var mask: UInt64 = 0
    if let spec = DictationModifierFlags[keycode] {
        mask = down ? (spec.baseMask | spec.deviceMask) : 0
        ev.flags = CGEventFlags(rawValue: mask)
        ev.type = .flagsChanged
    } else {
        ev.flags = []
        ev.type = down ? .keyDown : .keyUp
    }
    ev.post(tap: .cghidEventTap)
    return mask
}

public func defaultIsModifierStuck(keycode: Int) -> Bool {
    guard let spec = DictationModifierFlags[keycode] else { return false }
    let flags = CGEventSource.flagsState(.hidSystemState).rawValue
    return (flags & spec.baseMask) != 0
}

// MARK: - Native CGEventTap F5 Guard (Fixes timeout & userInput re-enable!)

private let f5TapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let guardObj = Unmanaged<F5KeyGuard>.fromOpaque(userInfo).takeUnretainedValue()
    return guardObj.handleEvent(type: type, event: event)
}

public final class F5KeyGuard: @unchecked Sendable {
    public static let f5Keycode: Int64 = 96

    private let log: LogBus?
    private let lock = NSLock()
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var thread: Thread?

    private var _active = false
    private var _dropped = 0
    private var _f5PhysicalDown = false
    private var _lastF5Event: TimeInterval = -.infinity
    private var _lastError: String?

    public init(logBus: LogBus? = nil) {
        self.log = logBus
    }

    deinit {
        stop()
    }

    public var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return _active
    }

    public var droppedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _dropped
    }

    public var lastError: String? {
        lock.lock(); defer { lock.unlock() }
        return _lastError
    }

    public func isF5Held(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard _f5PhysicalDown else { return false }
        return (now - _lastF5Event) < 0.6
    }

    /// Pure decision helper (also unit-testable without live CGEventTap).
    public func processKeyDecision(
        isKeyUp: Bool,
        keycode: Int64,
        sourcePid: Int64,
        isAutorepeat: Bool,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard keycode == Self.f5Keycode && sourcePid == 0 else {
            return false // pass through
        }
        if isKeyUp {
            lock.lock()
            _f5PhysicalDown = false
            _lastF5Event = -.infinity
            lock.unlock()
            return false
        }
        lock.lock()
        _f5PhysicalDown = true
        _lastF5Event = now
        var count = 0
        if isAutorepeat {
            _dropped += 1
            count = _dropped
        }
        lock.unlock()

        if isAutorepeat {
            if count == 1 || count == 30 || count % 200 == 0 {
                log?.info("dictation", "已拦截硬件 F5 自动连发 ×\(count)")
            }
            return true // swallow autorepeat
        }
        return false
    }

    fileprivate func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let tap = tapPort
            lock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                log?.warn("dictation", "F5 CGEventTap 被系统暂停 (type=\(type.rawValue))，已自动重新启用")
            }
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown || type == .keyUp {
            let kc = event.getIntegerValueField(.keyboardEventKeycode)
            let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let shouldDrop = processKeyDecision(
                isKeyUp: type == .keyUp,
                keycode: kc,
                sourcePid: pid,
                isAutorepeat: isRepeat
            )
            if shouldDrop {
                return nil
            }
        }
        return Unmanaged.passUnretained(event)
    }

    @discardableResult
    public func start() -> Bool {
        lock.lock()
        if _active {
            lock.unlock()
            return true
        }
        lock.unlock()

        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        let refCon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: f5TapCallback,
            userInfo: refCon
        ) else {
            lock.lock()
            _lastError = "创建 CGEventTap 失败（请检查辅助功能权限）"
            _active = false
            lock.unlock()
            log?.warn("dictation", "创建 F5 CGEventTap 失败（可能缺少辅助功能权限）")
            return false
        }

        let ready = DispatchSemaphore(value: 0)
        lock.lock()
        tapPort = tap
        _lastError = nil
        lock.unlock()

        let th = Thread { [weak self] in
            guard let self else {
                ready.signal()
                return
            }
            let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            let rl = CFRunLoopGetCurrent()
            self.lock.lock()
            guard self.tapPort === tap else {
                self.lock.unlock()
                ready.signal()
                return
            }
            self.runLoopSource = src
            self.runLoop = rl
            self._active = true
            self.lock.unlock()

            CFRunLoopAddSource(rl, src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()

            self.lock.lock()
            self._active = false
            self.runLoop = nil
            self.runLoopSource = nil
            self.lock.unlock()
        }
        th.name = "n1-f5-guard"
        lock.lock()
        thread = th
        lock.unlock()
        th.start()
        _ = ready.wait(timeout: .now() + .seconds(1))
        log?.info("dictation", "F5 自动连发守卫已启用（支持 timeout/userInput 自动恢复）")
        return isActive
    }

    public func stop() {
        lock.lock()
        let tap = tapPort
        let rl = runLoop
        let src = runLoopSource
        tapPort = nil
        runLoop = nil
        runLoopSource = nil
        _active = false
        _f5PhysicalDown = false
        _lastF5Event = -.infinity
        lock.unlock()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let rl {
            if let src {
                CFRunLoopRemoveSource(rl, src, .commonModes)
            }
            CFRunLoopStop(rl)
        }
        thread = nil
    }
}

// MARK: - Unified Dictation Controller

public final class DictationController: @unchecked Sendable {
    public typealias PostHotkeyFn = (Int, Bool) -> UInt64
    public typealias ModifierStuckFn = (Int) -> Bool

    private let audio: AudioEngine
    private let log: LogBus?
    private let postFn: PostHotkeyFn
    private let stuckFn: ModifierStuckFn
    public let guardTap: F5KeyGuard

    private let lock = NSLock()
    private let fallbackQueue = DispatchQueue(label: "com.mini.phicomm.remotemic.dictation.fb")
    private var config: MicConfig
    private var hkDown = false
    private var hkOwner: String?
    private var hwDictating = false
    private var bleVoiceReady = false
    private var hidVoiceActive = false
    private var physicalVoiceDown = false
    private var testBusy = false

    // Hardened packet-fallback state (protected by fallbackQueue)
    private var fbSpeaking = false
    private var fbReleasedPacket: TimeInterval = -1.0
    private var fbBurstCount = 0
    private var fbBurstFirstTs: TimeInterval = 0
    private var fbReleaseTimer: DispatchSourceTimer?
    private var safetyTimer: DispatchWorkItem?

    public var onSaveConfig: ((MicConfig) -> Void)?
    public var onHidResyncNeeded: (() -> Void)?
    public var onTelemetryChanged: ((DictationTelemetry) -> Void)?

    public init(
        audio: AudioEngine,
        config: MicConfig = MicConfig(),
        logBus: LogBus? = nil,
        postFn: @escaping PostHotkeyFn = defaultPostHotkeyEvent,
        stuckFn: @escaping ModifierStuckFn = defaultIsModifierStuck
    ) {
        self.audio = audio
        self.config = config
        self.log = logBus
        self.postFn = postFn
        self.stuckFn = stuckFn
        self.guardTap = F5KeyGuard(logBus: logBus)
        self.audio.vadRmsThreshold = config.vadRmsThreshold
    }

    public func start() {
        syncGuard()
    }

    public func stop() {
        cancelSafetyTimer()
        fallbackQueue.sync {
            fbReleaseTimer?.cancel()
            fbReleaseTimer = nil
            fbSpeaking = false
        }
        forceRelease()
        guardTap.stop()
    }

    public var isDictating: Bool {
        lock.lock(); defer { lock.unlock() }
        return hkDown || hwDictating
    }

    public func currentConfig() -> MicConfig {
        lock.lock(); defer { lock.unlock() }
        return config
    }

    public func setBLEVoiceReady(_ ready: Bool) {
        lock.lock()
        let prev = bleVoiceReady
        bleVoiceReady = ready
        if !ready {
            hwDictating = false
        }
        lock.unlock()

        if !ready {
            cancelFallbackTimer()
            forceRelease()
        }
        if prev != ready {
            onHidResyncNeeded?()
        }
    }

    public func setHIDConnected(_ connected: Bool) {
        lock.lock()
        if !connected {
            hidVoiceActive = false
            let wasDown = physicalVoiceDown
            physicalVoiceDown = false
            hwDictating = false
            lock.unlock()
            if wasDown {
                releaseHotkey(owner: "hid")
            }
            return
        }
        lock.unlock()
    }

    public func desiredVoiceHIDMapping() -> UInt64? {
        lock.lock()
        let enabled = config.dictationEnabled
        let mode = config.dictationMode
        let kc = config.hotkeyKeycode
        let ready = bleVoiceReady
        lock.unlock()

        guard enabled && ready else { return nil }
        switch mode {
        case .compatF5Hotkey:
            return nil
        case .hidEventHotkey:
            return HIDNoopUsage
        case .hardwareRemap:
            return MacKeycodeToHIDUsage[kc] ?? DictationModifierFlags[kc]?.hidUsage ?? HIDNoopUsage
        }
    }

    /// Retry starting F5KeyGuard if Accessibility was granted after app launch.
    @discardableResult
    public func retryGuardIfNeeded() -> Bool {
        lock.lock()
        let need = config.dictationEnabled && config.guardRemoteF5 && config.dictationMode == .compatF5Hotkey
        lock.unlock()
        if need {
            let ok = guardTap.isActive || guardTap.start()
            onTelemetryChanged?(telemetry())
            return ok
        } else {
            if guardTap.isActive {
                guardTap.stop()
                onTelemetryChanged?(telemetry())
            }
            return false
        }
    }

    @discardableResult
    public func updateConfig(_ transform: (inout MicConfig) -> Void) -> MicConfig {
        var needGuardSync = false
        var needHidResync = false
        var needForceRelease = false

        lock.lock()
        let old = config
        transform(&config)
        config.releaseDelaySec = max(0.25, min(1.2, (config.releaseDelaySec * 100.0).rounded() / 100.0))
        config.vadRmsThreshold = max(20, min(5000, config.vadRmsThreshold))
        let updated = config

        if old.dictationEnabled != updated.dictationEnabled {
            if !updated.dictationEnabled { needForceRelease = true }
            needGuardSync = true
            needHidResync = true
        }
        if old.dictationMode != updated.dictationMode {
            needForceRelease = true
            needGuardSync = true
            needHidResync = true
        }
        if old.hotkeyKeycode != updated.hotkeyKeycode {
            needForceRelease = true
            needHidResync = true
        }
        if old.guardRemoteF5 != updated.guardRemoteF5 {
            needGuardSync = true
        }
        lock.unlock()

        audio.vadRmsThreshold = updated.vadRmsThreshold
        if needForceRelease {
            cancelFallbackTimer()
            forceRelease()
        }
        onSaveConfig?(updated)
        if needGuardSync {
            syncGuard()
        }
        if needHidResync {
            onHidResyncNeeded?()
        }
        onTelemetryChanged?(telemetry())
        return updated
    }

    private func syncGuard() {
        lock.lock()
        let need = config.dictationEnabled && config.guardRemoteF5 && config.dictationMode == .compatF5Hotkey
        lock.unlock()
        if need {
            guardTap.start()
        } else {
            guardTap.stop()
        }
    }

    private func cancelFallbackTimer() {
        fallbackQueue.async { [weak self] in
            guard let self else { return }
            self.fbReleaseTimer?.cancel()
            self.fbReleaseTimer = nil
            self.fbSpeaking = false
            self.fbBurstCount = 0
        }
    }

    // MARK: - Hotkey Synthesis

    @discardableResult
    public func pressHotkey(owner: String = "link", keycode: Int? = nil) -> Bool {
        lock.lock()
        let kc = keycode ?? config.hotkeyKeycode
        if hkDown {
            lock.unlock()
            return false
        }
        lock.unlock()

        if DictationModifierFlags[kc] != nil && stuckFn(kc) {
            log?.warn("dictation", "检测到修饰键 \(kc) 残留按下，先复位")
            _ = postFn(kc, false)
            usleep(30_000)
        }

        let mask = postFn(kc, true)
        lock.lock()
        hkDown = true
        hkOwner = owner
        lock.unlock()

        log?.info("dictation", String(format: "press keycode=%d flags=0x%08llx owner=%@", kc, mask, owner))
        armSafetyTimer(owner: owner)
        onTelemetryChanged?(telemetry())
        return true
    }

    @discardableResult
    public func releaseHotkey(owner: String = "link", keycode: Int? = nil) -> Bool {
        lock.lock()
        guard hkDown else {
            lock.unlock()
            return false
        }
        if owner != "*" && hkOwner != owner {
            lock.unlock()
            return false
        }
        let kc = keycode ?? config.hotkeyKeycode
        hkDown = false
        hkOwner = nil
        lock.unlock()

        _ = postFn(kc, false)
        log?.info("dictation", "release keycode=\(kc) owner=\(owner)")
        cancelSafetyTimer()
        onTelemetryChanged?(telemetry())
        return true
    }

    public func forceRelease() {
        releaseHotkey(owner: "*")
        lock.lock()
        hwDictating = false
        lock.unlock()
    }

    private func armSafetyTimer(owner: String) {
        cancelSafetyTimer()
        let item = DispatchWorkItem { [weak self] in
            self?.releaseHotkey(owner: owner)
        }
        lock.lock()
        safetyTimer = item
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 120.0, execute: item)
    }

    private func cancelSafetyTimer() {
        lock.lock()
        let item = safetyTimer
        safetyTimer = nil
        lock.unlock()
        item?.cancel()
    }

    // MARK: - Physical HID Voice Key Edge (Primary Path)

    public func onVoiceKeyEdge(_ down: Bool) {
        lock.lock()
        let wasHidActive = hidVoiceActive
        hidVoiceActive = true
        physicalVoiceDown = down
        let enabled = config.dictationEnabled
        let mode = config.dictationMode
        let ready = bleVoiceReady
        lock.unlock()

        if !wasHidActive {
            cancelFallbackTimer()
        }

        guard enabled && ready else {
            if !down { forceRelease() }
            return
        }

        // In hardware_remap mode, hidutil maps N1 F5 directly to the target HID usage
        // inside IOHIDEventSystem — NEVER double-synthesize CGEvent!
        if mode == .hardwareRemap {
            lock.lock()
            hwDictating = down
            lock.unlock()
            onTelemetryChanged?(telemetry())
            return
        }

        if down {
            pressHotkey(owner: "hid")
        } else {
            releaseHotkey(owner: "hid")
        }
    }

    // MARK: - Hardened Packet Fallback (Exact Deadline + Phantom Single-Packet Rejection)

    public func onAudioPacket(timestamp now: TimeInterval, frameCount: Int, vadActive: Bool) {
        // Fast-path skip: ZERO queue dispatch in hardware_remap / hid_event_hotkey / HID-active / disabled!
        lock.lock()
        let shouldCheck = config.dictationEnabled
            && bleVoiceReady
            && config.dictationMode == .compatF5Hotkey
            && !hidVoiceActive
        lock.unlock()
        guard shouldCheck else { return }

        fallbackQueue.async { [weak self] in
            self?.handlePacketOnFallbackQueue(now: now, vadActive: vadActive)
        }
    }

    private func handlePacketOnFallbackQueue(now: TimeInterval, vadActive: Bool) {
        lock.lock()
        let allowFallback = config.dictationEnabled
            && bleVoiceReady
            && config.dictationMode == .compatF5Hotkey
            && !hidVoiceActive
        let releaseDelay = config.releaseDelaySec
        lock.unlock()

        guard allowFallback else {
            if fbSpeaking {
                releaseHotkey(owner: "link")
                fbSpeaking = false
            }
            fbReleaseTimer?.cancel()
            fbReleaseTimer = nil
            fbBurstCount = 0
            return
        }

        if !fbSpeaking {
            guard now > fbReleasedPacket else { return }
            // Require >= 2 packets within 0.15s OR active voice energy -> rejects phantom single-packet re-triggers!
            if fbBurstCount == 0 || (now - fbBurstFirstTs) > 0.15 {
                fbBurstCount = 1
                fbBurstFirstTs = now
            } else {
                fbBurstCount += 1
            }
            if fbBurstCount >= 2 || vadActive {
                fbSpeaking = pressHotkey(owner: "link")
                fbBurstCount = 0
            }
        }

        if fbSpeaking {
            scheduleExactReleaseCheck(lastPacket: now, releaseDelay: releaseDelay)
        }
    }

    private func scheduleExactReleaseCheck(lastPacket: TimeInterval, releaseDelay: TimeInterval) {
        fbReleaseTimer?.cancel()
        let held = guardTap.isF5Held(now: lastPacket)
        let targetLimit = held ? 1.2 : releaseDelay
        let timer = DispatchSource.makeTimerSource(queue: fallbackQueue)
        timer.schedule(deadline: .now() + targetLimit)
        timer.setEventHandler { [weak self] in
            guard let self, self.fbSpeaking else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let latest = max(lastPacket, self.audio.lastPacketTime)
            let stillHeld = self.guardTap.isF5Held(now: now)
            let limit = stillHeld ? 1.2 : self.currentConfig().releaseDelaySec
            let gap = now - latest
            if gap >= limit - 0.005 {
                self.releaseHotkey(owner: "link")
                self.log?.info(
                    "dictation",
                    String(format: "packet-gap release idle=%.3fs f5_held=%@", gap, stillHeld ? "true" : "false")
                )
                self.fbReleasedPacket = latest
                self.fbSpeaking = false
                self.fbBurstCount = 0
                self.fbReleaseTimer?.cancel()
                self.fbReleaseTimer = nil
            } else {
                self.scheduleExactReleaseCheck(lastPacket: latest, releaseDelay: max(0.02, limit - gap))
            }
        }
        fbReleaseTimer = timer
        timer.resume()
    }

    // MARK: - Async Non-Blocking Test Tap

    @discardableResult
    public func testTap(duration: Double = 1.2, completion: ((Bool) -> Void)? = nil) -> Bool {
        let dur = max(0.15, min(duration, 5.0))
        lock.lock()
        if testBusy || hkDown || hwDictating {
            lock.unlock()
            completion?(false)
            return false
        }
        testBusy = true
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let ok = self.pressHotkey(owner: "test")
            if ok {
                Thread.sleep(forTimeInterval: dur)
                self.releaseHotkey(owner: "test")
            }
            self.lock.lock()
            self.testBusy = false
            self.lock.unlock()
            completion?(ok)
        }
        return true
    }

    // MARK: - Telemetry

    public func telemetry() -> DictationTelemetry {
        lock.lock()
        let cfg = config
        let held = hkDown || hwDictating
        lock.unlock()
        return DictationTelemetry(
            dictationEnabled: cfg.dictationEnabled,
            dictationMode: cfg.dictationMode,
            hotkeyKeycode: cfg.hotkeyKeycode,
            guardRemoteF5: cfg.guardRemoteF5,
            releaseDelaySec: cfg.releaseDelaySec,
            vadRmsThreshold: cfg.vadRmsThreshold,
            hotkeyHeld: held,
            f5Dropped: guardTap.droppedCount,
            tapActive: guardTap.isActive,
            lastError: guardTap.lastError
        )
    }
}
