import CoreGraphics
import Foundation
import Testing
@testable import N1Core

@Suite("N1Core Automated Verification Suite")
struct N1CoreTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("N1CoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. LogBus

    @Test("LogBus ring cap, subsystem filtering, and subscribers")
    func logBusRingCapAndSubsystemFiltering() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logURL = tempDir.appendingPathComponent("test.log")
        let bus = LogBus(logPath: logURL, ringCapacity: 50)
        var received: [LogEntry] = []
        let unsub = bus.subscribe { entry in
            received.append(entry)
        }

        for i in 0..<80 {
            bus.info("ble", "msg-\(i)")
        }
        bus.warn("hid", "warn-1")
        bus.error("audio", "err-1")
        unsub()

        #expect(bus.recent(limit: 200).count == 50)
        #expect(received.count == 82)
        #expect(bus.recent(limit: 50, subsystem: "hid").count == 1)
        #expect(bus.recent(limit: 50, subsystem: "error").count == 2)
    }

    // MARK: - 2. BLE Protocol

    @Test("BLE UUID normalization, strict discovery filter, and handshake payloads")
    func bleProtocolUUIDNormalizationAndPayloads() {
        #expect(N1BLEProtocol.normalizeUUID("00001920-0000-1000-8000-00805F9B34FB") == "1920")
        #expect(N1BLEProtocol.normalizeUUID("1920") == "1920")
        #expect(N1BLEProtocol.normalizeUUID("00002B00-0000-1000-8000-00805f9b34fb") == "2b00")
        #expect(N1BLEProtocol.normalizeUUID("2b01") == "2b01")
        #expect(N1BLEProtocol.normalizeUUID("0000180f-0000-1000-8000-00805f9b34fb") == "180f")
        #expect(N1BLEProtocol.normalizeUUID("00002a19-0000-1000-8000-00805f9b34fb") == "2a19")

        #expect(!N1BLEProtocol.isPhicommCandidate(name: nil))
        #expect(!N1BLEProtocol.isPhicommCandidate(name: ""))
        #expect(!N1BLEProtocol.isPhicommCandidate(name: "Apple TV"))
        #expect(N1BLEProtocol.isPhicommCandidate(name: "斐讯遥控器"))
        #expect(N1BLEProtocol.isPhicommCandidate(name: "\u{200B}Phicomm N1"))
        #expect(N1BLEProtocol.isPhicommCandidate(name: "BD1"))

        let hs1 = N1BLEProtocol.buildHS1Payload()
        #expect(hs1.count == 20)
        #expect([hs1[0], hs1[1], hs1[6], hs1[7]] == [8, 1, 1, 3])

        let hs2 = N1BLEProtocol.buildHS2Payload()
        #expect(hs2.count == 20)
        #expect([hs2[0], hs2[1], hs2[6]] == [8, 12, 1])

        let open = N1BLEProtocol.buildVoiceOpenPayload()
        #expect(open.count == 20)
        #expect([open[0], open[1], open[2]] == [8, 6, 1])

        let close = N1BLEProtocol.buildVoiceClosePayload()
        #expect(close.count == 20)
        #expect([close[0], close[1], close[2]] == [8, 6, 0])
    }

    // MARK: - 3. AudioRingBuffer & AudioEngine

    @Test("AudioRingBuffer wrap-around, overflow drop-oldest, and RT read")
    func audioRingBufferWrapAroundOverflowAndRTRead() {
        let rb = AudioRingBuffer(capacity: 4096)
        #expect(rb.capacity == 4096)

        let d1 = Data((0..<3000).map { UInt8($0 % 251) })
        #expect(rb.write(d1) == 0)
        let r1 = rb.read(maxBytes: 2000)
        #expect(r1 == d1.prefix(2000))
        #expect(rb.bufferedBytes == 1000)

        let d2 = Data((0..<2500).map { UInt8(($0 * 3 + 7) % 251) })
        #expect(rb.write(d2) == 0)
        #expect(rb.bufferedBytes == 3500)
        let r2 = rb.read(maxBytes: 3500)
        #expect(r2 == Data(d1.dropFirst(2000)) + d2)
        #expect(rb.bufferedBytes == 0)

        // Exact capacity write into empty buffer MUST NOT falsely increment overflows
        let exact = Data(repeating: 0xAA, count: 4096)
        #expect(rb.write(exact) == 0)
        #expect(rb.overflows == 0)

        // Overflow drops oldest frame-aligned bytes and increments overflows
        let extra = Data(repeating: 0xBB, count: 256)
        let dropped = rb.write(extra)
        #expect(dropped % AudioRingBuffer.frameBytes == 0)
        #expect(dropped >= 256)
        #expect(rb.overflows == 1)

        // RT read fills trailing silence on partial read and tracks underflow
        let full = rb.read(maxBytes: 4096)
        #expect(full.suffix(256) == extra)
        let partial = Data(repeating: 0x55, count: 100)
        rb.write(partial)
        var out = [UInt8](repeating: 0xFF, count: 200)
        let copied = out.withUnsafeMutableBufferPointer { ptr in
            rb.readIntoRT(ptr.baseAddress!, byteCount: 200)
        }
        #expect(copied == 100)
        #expect(Array(out.prefix(100)) == [UInt8](repeating: 0x55, count: 100))
        #expect(Array(out.suffix(100)) == [UInt8](repeating: 0x00, count: 100))
        #expect(rb.underflows == 1)
    }

    @Test("AudioEngine FFmpeg -threads 1 args, RMS/dB, fragment reassembly, queue drop-oldest")
    func audioEngineFFmpegArgsRmsAndFragmentFeed() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let args = AudioEngine.buildFFmpegArguments()
        let idx = try #require(args.firstIndex(of: "-threads"))
        #expect(args[idx + 1] == "1")
        #expect(args.contains("low_delay"))
        #expect(args.contains("-probesize"))

        #expect(AudioEngine.rmsToDb(0) == -60.0)
        #expect(AudioEngine.rmsToDb(32768) == 0.0)

        var pcm = Data()
        for _ in 0..<480 {
            var s = Int16(5000).littleEndian
            withUnsafeBytes(of: &s) { pcm.append(contentsOf: $0) }
        }
        let (rms, peak) = AudioEngine.computeRmsAndPeak(pcm)
        #expect(peak == 5000)
        #expect(abs(rms - 5000.0) < 0.5)

        // Fragmented 20B x 7 mSBC frame reassembly + bounded queue overflow
        let engine = AudioEngine(recordingsDir: tempDir.appendingPathComponent("rec"))
        var blk = Data(count: 60)
        blk[0] = 1
        blk[1] = 2
        blk[2] = 0xAD
        let frame120 = blk + blk

        for i in 1...7 {
            let start = (i - 1) * 18
            let count = (i == 7) ? 12 : 18
            var pkt = Data([20, UInt8(i)])
            pkt.append(frame120.subdata(in: start..<(start + count)))
            if pkt.count < 20 {
                pkt.append(Data(count: 20 - pkt.count))
            }
            let accepted = engine.feed(pkt)
            #expect(accepted == (i == 7))
        }
        #expect(engine.telemetry().frames == 1)

        // Push 100 frames without consumer -> bounded queue (max 64) drops oldest cleanly without blocking
        let tStart = ProcessInfo.processInfo.systemUptime
        for _ in 0..<100 {
            #expect(engine.feed(frame120))
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - tStart
        #expect(engine.telemetry().frames == 101)
        #expect(elapsed < 0.2, "feed() must never block BLE queue")

        // WAV encoding & recordings list/delete
        let wav = AudioEngine.encodeWav(pcm: pcm, sampleRate: 48000, channels: 2)
        #expect(wav.prefix(4) == Data("RIFF".utf8))
        #expect(wav.count == 44 + pcm.count)
    }

    // MARK: - 4. F5KeyGuard & DictationController

    @Test("F5KeyGuard filters hardware F5 autorepeat only and tracks hold state")
    func f5KeyGuardDecisionLogic() {
        let g = F5KeyGuard()
        let t0: TimeInterval = 100.0

        #expect(!g.processKeyDecision(isKeyUp: false, keycode: 96, sourcePid: 0, isAutorepeat: false, now: t0))
        #expect(g.isF5Held(now: t0 + 0.1))
        #expect(g.droppedCount == 0)

        #expect(g.processKeyDecision(isKeyUp: false, keycode: 96, sourcePid: 0, isAutorepeat: true, now: t0 + 0.2))
        #expect(g.droppedCount == 1)

        #expect(!g.processKeyDecision(isKeyUp: false, keycode: 96, sourcePid: 999, isAutorepeat: true, now: t0 + 0.25))
        #expect(g.droppedCount == 1)

        #expect(!g.processKeyDecision(isKeyUp: true, keycode: 96, sourcePid: 0, isAutorepeat: false, now: t0 + 0.3))
        #expect(!g.isF5Held(now: t0 + 0.31))
    }

    @Test("DictationController 3 modes, phantom rejection, precise release, live update")
    func dictationThreeModesPhantomRejectionAndLiveUpdate() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let audio = AudioEngine(recordingsDir: tempDir.appendingPathComponent("rec"))
        var posted: [(Int, Bool)] = []
        let postLock = NSLock()
        var resyncCalls = 0
        var savedConfigs: [MicConfig] = []

        let cfg = MicConfig(
            dictationEnabled: true,
            dictationMode: .compatF5Hotkey,
            hotkeyKeycode: 60,
            guardRemoteF5: false,
            releaseDelaySec: 0.25,
            vadRmsThreshold: 300
        )
        let ctrl = DictationController(
            audio: audio,
            config: cfg,
            postFn: { kc, down in
                postLock.lock()
                posted.append((kc, down))
                postLock.unlock()
                return 0
            },
            stuckFn: { _ in false }
        )
        ctrl.onSaveConfig = { savedConfigs.append($0) }
        ctrl.onHidResyncNeeded = { resyncCalls += 1 }
        ctrl.setBLEVoiceReady(true)

        // 1. Single phantom packet (vadActive=false) MUST NOT trigger hotkey
        let now = ProcessInfo.processInfo.systemUptime
        ctrl.onAudioPacket(timestamp: now, frameCount: 1, vadActive: false)
        Thread.sleep(forTimeInterval: 0.18)
        postLock.lock()
        #expect(posted.isEmpty)
        postLock.unlock()

        // 2. Two rapid packets trigger press and release after ~0.25s
        let t1 = ProcessInfo.processInfo.systemUptime
        ctrl.onAudioPacket(timestamp: t1, frameCount: 2, vadActive: false)
        ctrl.onAudioPacket(timestamp: t1 + 0.03, frameCount: 3, vadActive: false)
        Thread.sleep(forTimeInterval: 0.45)
        postLock.lock()
        #expect(posted.count == 2)
        #expect(posted.first?.0 == 60)
        #expect(posted.first?.1 == true)
        #expect(posted.last?.1 == false)
        posted.removeAll()
        postLock.unlock()

        // 3. All 3 dictation modes via live updateConfig & physical HID edge
        #expect(ctrl.desiredVoiceHIDMapping() == nil)
        ctrl.onVoiceKeyEdge(true)
        #expect(ctrl.isDictating)
        ctrl.onVoiceKeyEdge(false)
        #expect(!ctrl.isDictating)
        #expect(posted.count == 2)

        posted.removeAll()
        ctrl.updateConfig {
            $0.dictationMode = .hidEventHotkey
            $0.hotkeyKeycode = 105 // F13
        }
        #expect(ctrl.desiredVoiceHIDMapping() == HIDNoopUsage)
        #expect(resyncCalls >= 1)
        ctrl.onVoiceKeyEdge(true)
        ctrl.onVoiceKeyEdge(false)
        #expect(posted.map(\.0) == [105, 105])

        posted.removeAll()
        ctrl.updateConfig {
            $0.dictationMode = .hardwareRemap
            $0.hotkeyKeycode = 60 // Right Shift
        }
        #expect(ctrl.desiredVoiceHIDMapping() == DictationModifierFlags[60]?.hidUsage)
        ctrl.onVoiceKeyEdge(true)
        #expect(ctrl.isDictating)
        ctrl.onVoiceKeyEdge(false)
        #expect(!ctrl.isDictating)
        #expect(posted.isEmpty)

        #expect(!savedConfigs.isEmpty)
        ctrl.stop()
    }

    // MARK: - 5. ConfigStore & ProfileEngine

    @Test("ConfigStore Schema v2, live config compatibility, precedence, inheritance, export/import")
    func configStoreSchemaV2AndProfilePrecedence() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let profilesURL = tempDir.appendingPathComponent("profiles.json")
        let micURL = tempDir.appendingPathComponent("config.json")
        let backupsDir = tempDir.appendingPathComponent("backups")

        let store = ConfigStore(profilesURL: profilesURL, micConfigURL: micURL, backupsDir: backupsDir)
        let cfg = store.getProfilesConfig()
        #expect(cfg.schema == 2)
        #expect(cfg.buttons.count == 13)
        #expect(cfg.buttons["power_tv"]?.kind == "ir_only")

        // IR-only button cannot be bound
        #expect(throws: Error.self) {
            try store.updateBinding(profileId: "global", buttonId: "power_tv", binding: KeyBinding(tap: .key(36)))
        }

        // Bind power -> Backspace in global
        _ = try store.updateBinding(profileId: "global", buttonId: "power", binding: KeyBinding(tap: .key(51, label: "退格")))

        // Create app-specific profile for Music
        let music = try store.createProfile(name: "Music", matchBundleIds: ["com.apple.Music"])
        let pe = ProfileEngine(store: store)
        #expect(pe.resolveActiveProfileId() == "global")

        pe.updateFocus(bundleId: "com.apple.Music", appName: "Music", pid: 42)
        #expect(pe.resolveActiveProfileId() == music.id)

        // Inherited binding from global
        let effPower = pe.effectiveBinding(buttonId: "power")
        #expect(effPower.inherited)
        #expect(effPower.sourceProfileId == "global")
        #expect(effPower.tap.keycode == 51)

        // Override beats bundleId match
        try store.setOverrideProfile(id: "hermes")
        #expect(pe.resolveActiveProfileId() == "hermes")
        try store.setOverrideProfile(id: nil)
        #expect(pe.resolveActiveProfileId() == music.id)

        // computeHidUtilMap for all 3 dictation modes
        let mapCompat = pe.computeHidUtilMap(dictationMode: .compatF5Hotkey, hotkeyKeycode: 60, dictationEnabled: true)
        #expect(mapCompat[hidUsageCode(page: 7, usage: 0x66)] == HIDNoopUsage)
        #expect(mapCompat[VoiceHIDUsage] == nil)

        let mapHid = pe.computeHidUtilMap(dictationMode: .hidEventHotkey, hotkeyKeycode: 105, dictationEnabled: true)
        #expect(mapHid[VoiceHIDUsage] == HIDNoopUsage)

        let mapHw = pe.computeHidUtilMap(dictationMode: .hardwareRemap, hotkeyKeycode: 60, dictationEnabled: true)
        #expect(mapHw[VoiceHIDUsage] == MacKeycodeToHIDUsage[60])

        // Export -> Reset -> Import round-trip
        let exported = try store.exportProfilesData()
        _ = try store.resetFactory()
        #expect(!store.getProfilesConfig().profiles.contains { $0.id == music.id })
        _ = try store.importProfilesData(exported, merge: false)
        #expect(store.getProfilesConfig().profiles.contains { $0.id == music.id })

        // Verify real live runtime data/profiles.json decodes losslessly if present
        let liveProfiles = N1Paths.profilesPath
        if FileManager.default.fileExists(atPath: liveProfiles.path) {
            let raw = try Data(contentsOf: liveProfiles)
            let decoded = try JSONDecoder().decode(ProfilesConfig.self, from: raw)
            #expect(decoded.schema == 2)
            #expect(decoded.profiles.contains { $0.id == "global" })
        }
    }

    // MARK: - 6. HIDUtilDriver & HIDEngine Gestures + Zero Polling

    @Test("HIDUtilDriver parser, gesture state machine (tap/long/double/repeat), zero-polling, voice protection")
    func hidUtilParserAndHIDEngineGesturesAndZeroPolling() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        #expect(throws: Error.self) {
            try HIDUtilDriver.parseMapping("RegistryID\tKey\tValue\n")
        }
        #expect(try HIDUtilDriver.parseMapping("RegistryID Key Value\n100000123 UserKeyMapping (null)\n").isEmpty)
        let parsed = try HIDUtilDriver.parseMapping("""
        RegistryID Key Value
        100000123 UserKeyMapping (
            {
                HIDKeyboardModifierMappingDst = 30064771072;
                HIDKeyboardModifierMappingSrc = 0x700000066;
            }
        )
        """)
        #expect(parsed[0x7_0000_0066] == HIDNoopUsage)

        let stateLock = NSLock()
        var currentMap: [UInt64: UInt64] = [:]
        let formatMap: ([UInt64: UInt64]) -> String = { m in
            if m.isEmpty {
                return "RegistryID Key Value\n100000123 UserKeyMapping ()\n"
            }
            let rows = m.keys.sorted().map { src in
                "    {\n        HIDKeyboardModifierMappingSrc = \(src);\n        HIDKeyboardModifierMappingDst = \(m[src]!);\n    }"
            }.joined(separator: ",\n")
            return "RegistryID Key Value\n100000123 UserKeyMapping (\n\(rows)\n)\n"
        }

        let driver = HIDUtilDriver { args in
            stateLock.lock()
            defer { stateLock.unlock() }
            if let setIdx = args.firstIndex(of: "--set"), setIdx + 1 < args.count {
                let raw = Data(args[setIdx + 1].utf8)
                if let obj = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
                   let arr = obj["UserKeyMapping"] as? [[String: Any]] {
                    var next: [UInt64: UInt64] = [:]
                    for item in arr {
                        if let s = item[HIDUtilDriver.srcKey] as? NSNumber,
                           let d = item[HIDUtilDriver.dstKey] as? NSNumber {
                            next[s.uint64Value] = d.uint64Value
                        }
                    }
                    currentMap = next
                }
            }
            return (0, formatMap(currentMap))
        }

        let store = ConfigStore(
            profilesURL: tempDir.appendingPathComponent("profiles.json"),
            micConfigURL: tempDir.appendingPathComponent("config.json"),
            backupsDir: tempDir.appendingPathComponent("backups")
        )
        _ = try store.updateSettings {
            $0.longPressMs = 200
            $0.doubleTapMs = 140
            $0.repeatDelayMs = 120
            $0.repeatIntervalMs = 50
            $0.protectVoiceKey = true
        }

        let pe = ProfileEngine(store: store)
        var firedEvents: [KeyEventPayload] = []
        let evtLock = NSLock()
        let runner = ActionRunner(profileEngine: pe, isDictating: { false })
        let engine = HIDEngine(store: store, profileEngine: pe, actionRunner: runner, hidDriver: driver)

        var voiceEdges: [Bool] = []
        engine.onVoiceKeyEdge = { voiceEdges.append($0) }
        engine.onKeyEvent = { evt in
            evtLock.lock()
            firedEvents.append(evt)
            evtLock.unlock()
        }

        try store.updateBinding(profileId: "global", buttonId: "ok", binding: KeyBinding(tap: .disabled()))
        try store.updateBinding(profileId: "global", buttonId: "menu", binding: KeyBinding(
            tap: .disabled(),
            longPress: .disabled()
        ))
        try store.updateBinding(profileId: "global", buttonId: "home", binding: KeyBinding(
            tap: .disabled(),
            doubleTap: .disabled()
        ))
        try store.updateBinding(profileId: "global", buttonId: "up", binding: KeyBinding(
            tap: .disabled(),
            holdRepeat: true
        ))

        // Allow async ConfigStore-triggered resyncHIDAsync to settle, then verify ZERO polling while idle
        Thread.sleep(forTimeInterval: 0.15)
        _ = engine.resyncHID(reason: "startup", force: true)
        let callsAfterSync = driver.callCount
        #expect(callsAfterSync > 0)
        Thread.sleep(forTimeInterval: 0.6)
        #expect(driver.callCount == callsAfterSync)
        _ = engine.resyncHID(reason: "noop", force: false)
        #expect(driver.callCount == callsAfterSync)

        // Stray UP without prior DOWN must NOT trigger a phantom tap
        evtLock.lock()
        firedEvents.removeAll()
        evtLock.unlock()
        engine.handleRawKey(page: 7, usage: 0x28, down: false)
        Thread.sleep(forTimeInterval: 0.05)
        evtLock.lock()
        #expect(!firedEvents.contains { $0.buttonId == "ok" && $0.gesture == "tap" })
        evtLock.unlock()

        // 2. Tap
        engine.handleRawKey(page: 7, usage: 0x28, down: true)
        engine.handleRawKey(page: 7, usage: 0x28, down: false)
        Thread.sleep(forTimeInterval: 0.05)
        evtLock.lock()
        #expect(firedEvents.contains { $0.buttonId == "ok" && $0.gesture == "tap" })
        firedEvents.removeAll()
        evtLock.unlock()

        // 3. Long press cancels tap
        engine.handleRawKey(page: 12, usage: 0x40, down: true)
        Thread.sleep(forTimeInterval: 0.27)
        engine.handleRawKey(page: 12, usage: 0x40, down: false)
        Thread.sleep(forTimeInterval: 0.05)
        evtLock.lock()
        #expect(firedEvents.contains { $0.buttonId == "menu" && $0.gesture == "long_press" })
        #expect(!firedEvents.contains { $0.buttonId == "menu" && $0.gesture == "tap" })
        firedEvents.removeAll()
        evtLock.unlock()

        // 4. Double tap fires double_tap
        engine.handleRawKey(page: 12, usage: 0x223, down: true)
        engine.handleRawKey(page: 12, usage: 0x223, down: false)
        Thread.sleep(forTimeInterval: 0.04)
        engine.handleRawKey(page: 12, usage: 0x223, down: true)
        engine.handleRawKey(page: 12, usage: 0x223, down: false)
        Thread.sleep(forTimeInterval: 0.20)
        evtLock.lock()
        #expect(firedEvents.contains { $0.buttonId == "home" && $0.gesture == "double_tap" })
        #expect(!firedEvents.contains { $0.buttonId == "home" && $0.gesture == "tap" })
        firedEvents.removeAll()
        evtLock.unlock()

        // 5. Hold repeat
        engine.handleRawKey(page: 7, usage: 0x52, down: true)
        Thread.sleep(forTimeInterval: 0.27)
        engine.handleRawKey(page: 7, usage: 0x52, down: false)
        Thread.sleep(forTimeInterval: 0.05)
        evtLock.lock()
        let repCount = firedEvents.filter { $0.buttonId == "up" && ($0.gesture == "tap" || $0.gesture == "hold_repeat") }.count
        evtLock.unlock()
        #expect(repCount >= 3)

        // 6. Voice key protection
        try store.updateBinding(profileId: "global", buttonId: "voice", binding: KeyBinding(tap: .disabled()))
        evtLock.lock()
        firedEvents.removeAll()
        evtLock.unlock()
        engine.handleRawKey(page: 7, usage: 0x3E, down: true)
        engine.handleRawKey(page: 7, usage: 0x3E, down: false)
        Thread.sleep(forTimeInterval: 0.05)
        #expect(voiceEdges == [true, false])
        evtLock.lock()
        #expect(!firedEvents.contains { $0.buttonId == "voice" && $0.gesture == "tap" })
        evtLock.unlock()

        // 7. stop() restores hidutil to empty and blocks any late resyncHID/resyncHIDAsync writes
        Thread.sleep(forTimeInterval: 0.15)
        engine.stop()
        stateLock.lock()
        #expect(currentMap.isEmpty, "stop() must restore hidutil mapping to empty")
        stateLock.unlock()
        let callsAfterStop = driver.callCount
        _ = engine.resyncHID(reason: "late_after_stop", force: true)
        engine.resyncHIDAsync(reason: "late_async_after_stop", force: true)
        Thread.sleep(forTimeInterval: 0.15)
        #expect(driver.callCount == callsAfterStop, "No hidutil writes allowed after stop()")
        stateLock.lock()
        #expect(currentMap.isEmpty)
        stateLock.unlock()
    }

    // MARK: - 7. Proactive Audit Regression Tests (#40-#44)

    @Test("hardware_remap never double-fires CGEvent on BLE audio packets and supports F13-F18")
    func hardwareRemapNoDoubleFireAndNonModifierSupport() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let audio = AudioEngine(recordingsDir: tempDir.appendingPathComponent("rec"))
        var posted: [(Int, Bool)] = []
        let lock = NSLock()

        let cfg = MicConfig(
            dictationEnabled: true,
            dictationMode: .hardwareRemap,
            hotkeyKeycode: 60, // Right Shift
            guardRemoteF5: true,
            releaseDelaySec: 0.25,
            vadRmsThreshold: 300
        )
        let ctrl = DictationController(
            audio: audio,
            config: cfg,
            postFn: { kc, down in
                lock.lock()
                posted.append((kc, down))
                lock.unlock()
                return 0
            },
            stuckFn: { _ in false }
        )
        ctrl.setBLEVoiceReady(true)

        // Rapid BLE audio packets with VAD active MUST NOT synthesize any CGEvent hotkey in hardwareRemap!
        let t0 = ProcessInfo.processInfo.systemUptime
        for i in 0..<5 {
            ctrl.onAudioPacket(timestamp: t0 + Double(i) * 0.02, frameCount: i + 1, vadActive: true)
        }
        Thread.sleep(forTimeInterval: 0.15)
        lock.lock()
        #expect(posted.isEmpty, "hardwareRemap must never synthesize CGEvent hotkey on audio packets")
        lock.unlock()

        // Physical voice edge updates isDictating without posting duplicate CGEvent
        ctrl.onVoiceKeyEdge(true)
        #expect(ctrl.isDictating)
        ctrl.onVoiceKeyEdge(false)
        #expect(!ctrl.isDictating)
        lock.lock()
        #expect(posted.isEmpty)
        lock.unlock()

        // Non-modifier F13 (105) in hardwareRemap maps via MacKeycodeToHIDUsage cleanly
        ctrl.updateConfig { $0.hotkeyKeycode = 105 }
        #expect(ctrl.desiredVoiceHIDMapping() == MacKeycodeToHIDUsage[105])
        ctrl.onVoiceKeyEdge(true)
        #expect(ctrl.isDictating)
        ctrl.onVoiceKeyEdge(false)
        #expect(!ctrl.isDictating)
        lock.lock()
        #expect(posted.isEmpty)
        lock.unlock()

        ctrl.stop()
    }

    @Test("ConfigStore save auto-resyncs HIDEngine and hardware_remap hidutil has zero false conflict")
    func configStoreAutoResyncAndHardwareRemapNoFalseConflict() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let stateLock = NSLock()
        // Pre-seed hidutil with a live hardware_remap voice entry (07:3E -> 07:E5)
        var currentMap: [UInt64: UInt64] = [VoiceHIDUsage: MacKeycodeToHIDUsage[60]!]
        let formatMap: ([UInt64: UInt64]) -> String = { m in
            if m.isEmpty {
                return "RegistryID Key Value\n100000123 UserKeyMapping ()\n"
            }
            let rows = m.keys.sorted().map { src in
                "    {\n        HIDKeyboardModifierMappingSrc = \(src);\n        HIDKeyboardModifierMappingDst = \(m[src]!);\n    }"
            }.joined(separator: ",\n")
            return "RegistryID Key Value\n100000123 UserKeyMapping (\n\(rows)\n)\n"
        }

        let driver = HIDUtilDriver { args in
            stateLock.lock()
            defer { stateLock.unlock() }
            if let setIdx = args.firstIndex(of: "--set"), setIdx + 1 < args.count {
                let raw = Data(args[setIdx + 1].utf8)
                if let obj = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
                   let arr = obj["UserKeyMapping"] as? [[String: Any]] {
                    var next: [UInt64: UInt64] = [:]
                    for item in arr {
                        if let s = item[HIDUtilDriver.srcKey] as? NSNumber,
                           let d = item[HIDUtilDriver.dstKey] as? NSNumber {
                            next[s.uint64Value] = d.uint64Value
                        }
                    }
                    currentMap = next
                }
            }
            return (0, formatMap(currentMap))
        }

        let store = ConfigStore(
            profilesURL: tempDir.appendingPathComponent("profiles.json"),
            micConfigURL: tempDir.appendingPathComponent("config.json"),
            backupsDir: tempDir.appendingPathComponent("backups")
        )
        _ = try store.updateMicConfig {
            $0.dictationEnabled = true
            $0.dictationMode = .hardwareRemap
            $0.hotkeyKeycode = 60
        }

        let pe = ProfileEngine(store: store)
        let runner = ActionRunner(profileEngine: pe, isDictating: { false })
        let engine = HIDEngine(store: store, profileEngine: pe, actionRunner: runner, hidDriver: driver)

        var voiceEdges: [Bool] = []
        engine.onVoiceKeyEdge = { voiceEdges.append($0) }

        // Save binding right -> Shift+Return: MUST auto-resync without manual resyncHID and WITHOUT false conflict!
        try store.updateBinding(
            profileId: "global",
            buttonId: "right",
            binding: KeyBinding(tap: .key(36, mods: ["shift"], label: "⇧↩"))
        )
        Thread.sleep(forTimeInterval: 0.25)

        let tel = engine.telemetry()
        #expect(tel.hidSyncStatus == "synced", "Expected synced, got \(tel.hidSyncStatus): \(tel.hidSyncDetail)")
        stateLock.lock()
        #expect(currentMap[VoiceHIDUsage] == MacKeycodeToHIDUsage[60])
        stateLock.unlock()

        // Remapped voice usage (07:E5) received from IOHIDManager routes cleanly to onVoiceKeyEdge
        engine.handleRawKey(page: 7, usage: 0xE5, down: true)
        engine.handleRawKey(page: 7, usage: 0xE5, down: false)
        Thread.sleep(forTimeInterval: 0.05)
        #expect(voiceEdges == [true, false])
    }

    @Test("ActionRunner buildKeyEvents constructs balanced Shift+Return with zero stuck modifiers")
    func actionRunnerShiftReturnBalancedEvents() throws {
        let source = CGEventSource(stateID: .privateState)
        let events = try #require(ActionRunner.buildKeyEvents(
            keycode: 36,
            mods: ["shift"],
            includeModifierTransitions: true,
            source: source
        ))
        #expect(events.count == 4)
        #expect(events[0].type == .flagsChanged)
        #expect(events[0].flags.contains(.maskShift))
        #expect(events[1].type == .keyDown)
        #expect(events[1].getIntegerValueField(.keyboardEventKeycode) == 36)
        #expect(events[1].flags.contains(.maskShift))
        #expect(events[2].type == .keyUp)
        #expect(events[2].getIntegerValueField(.keyboardEventKeycode) == 36)
        #expect(events[2].flags.contains(.maskShift))
        #expect(events[3].type == .flagsChanged)
        #expect(!events[3].flags.contains(.maskShift))
    }

    @Test("DiagnosticsEngine reports accurate hardware_remap f5_guard and mid-handshake BLE states")
    func diagnosticsEngineHardwareRemapAndMidHandshakeStates() {
        let bleMid = BLETelemetry(bleState: "powered_on", connected: true, deviceName: "斐讯遥控器", stage: 1, voiceReady: false)
        let audio = AudioTelemetry(blackholeReady: true, ffmpegRunning: false)
        let dictHw = DictationTelemetry(dictationEnabled: true, dictationMode: .hardwareRemap, hotkeyKeycode: 60, guardRemoteF5: false, tapActive: false)
        let hidOk = HIDTelemetry(hidReady: true, inputMonitoringOk: true, deviceConnected: true, hidSyncStatus: "synced")

        let items = DiagnosticsEngine.evaluate(ble: bleMid, audio: audio, dictation: dictHw, hid: hidOk)
        let bleCard = items.first { $0.id == "ble" }
        let f5Card = items.first { $0.id == "f5_guard" }
        #expect(bleCard?.status == .warn)
        #expect(bleCard?.summary == "正在握手开流")
        #expect(f5Card?.status == .ok)
        #expect(f5Card?.summary.contains("硬件级接管") == true)
    }
}
