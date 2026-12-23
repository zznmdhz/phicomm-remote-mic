import AppKit
import Foundation
import N1Core
import SwiftUI

struct ToastNotice: Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
}

struct RecordingVerdict: Equatable {
    let ok: Bool
    let message: String
}

enum StageViewMode: String, CaseIterable {
    case remote = "遥控器图"
    case table = "全键总览"
}

enum GestureTab: String, CaseIterable, Identifiable {
    case tap = "短按"
    case longPress = "长按"
    case doubleTap = "双击"
    var id: String { rawValue }
}

@MainActor
final class AppState: ObservableObject {
    // MARK: - Core Controllers
    let logBus: LogBus
    let store: ConfigStore
    let profileEngine: ProfileEngine
    let actionRunner: ActionRunner
    let audioEngine: AudioEngine
    let dictationController: DictationController
    let bleController: BLEController
    let hidEngine: HIDEngine

    // MARK: - Published UI State
    @Published var selectedTab: MainTab = .studio
    @Published var theme: AppThemePreference = .auto

    @Published var micConfig: MicConfig
    @Published var profilesConfig: ProfilesConfig
    @Published var presets: [PresetInfo]
    @Published var focus: N1Core.FocusState

    // View-level UI State (kept in ObservableObject to avoid SwiftUIMacros.StateMacro in CLT SDK 27.2)
    @Published var selectedButtonId: String = "up"
    @Published var editingProfileId: String = "global"
    @Published var stageViewMode: StageViewMode = .remote
    @Published var useVectorAsset: Bool = (RemoteAssetLoader.cachedWebP == nil)
    @Published var hoveredButtonId: String? = nil
    @Published var gestureTab: GestureTab = .tap
    @Published var draftBinding: KeyBinding = KeyBinding()
    @Published var savedBindingSnapshot: KeyBinding = KeyBinding()
    @Published var newMacroText: String = ""
    @Published var isRecordingShortcut: Bool = false
    @Published var showAdvancedVoice: Bool = false
    @Published var showingNewProfileForm: Bool = false
    @Published var newProfileName: String = ""
    @Published var pickingAppsProfileId: String? = nil
    @Published var appSearchQuery: String = ""
    @Published var showingResetConfirm: Bool = false
    @Published var logFilter: String = "all"
    @Published var logSearchQuery: String = ""
    @Published var logsPaused: Bool = false

    @Published var ble: BLETelemetry = BLETelemetry()
    @Published var audio: AudioTelemetry = AudioTelemetry()
    @Published var dictation: DictationTelemetry = DictationTelemetry()
    @Published var hid: HIDTelemetry = HIDTelemetry()
    @Published var diagnostics: [DiagnosticItem] = []
    @Published var logs: [LogEntry] = []
    @Published var recordings: [RecordingItem] = []
    @Published var installedApps: [InstalledAppInfo] = []

    // Interactive feedback state
    @Published var vuDisplayDb: Double = -60.0
    @Published var vuPeakDb: Double = -60.0
    @Published var livePressedButtonId: String? = nil
    @Published var liveKeyBanner: String? = nil
    @Published var testingDictationTap: Bool = false
    @Published var playingRecordingName: String? = nil
    @Published var lastRecordingVerdict: RecordingVerdict? = nil
    @Published var toastMessage: ToastNotice? = nil

    var onMenuBarNeedsUpdate: (() -> Void)?
    var onThemeChanged: ((AppThemePreference) -> Void)?

    private let hardwareEnabled: Bool
    private var windowVisible: Bool = false
    private var vuTimer: Timer?
    private var vuPeakHoldUntil: TimeInterval = 0
    private var liveKeyClearWork: DispatchWorkItem?
    private var bannerClearWork: DispatchWorkItem?
    private var toastClearWork: DispatchWorkItem?
    private var unsubscribeLogs: (() -> Void)?
    private var started = false

    init(enableHardware: Bool = true) {
        self.hardwareEnabled = enableHardware
        try? N1Paths.ensureRuntimeDirs()

        let logBus = LogBus(logPath: N1Paths.logPath, ringCapacity: 200)
        self.logBus = logBus

        let makeLogForward: (String) -> (String, String) -> Void = { subsystem in
            { level, msg in
                _ = logBus.log(subsystem, msg, level: level.uppercased())
            }
        }

        let store = ConfigStore(logHandler: makeLogForward("app"))
        self.store = store
        let loadedMic = store.getMicConfig()
        let loadedProfiles = store.getProfilesConfig()

        let profileEngine = ProfileEngine(store: store, logHandler: makeLogForward("hid"))
        self.profileEngine = profileEngine

        let audioEngine = AudioEngine(
            logBus: logBus,
            recordingsDir: N1Paths.recordingsDir,
            ffmpegPath: N1Paths.resolveFFmpegPath(),
            vadRmsThreshold: loadedMic.vadRmsThreshold
        )
        self.audioEngine = audioEngine

        let dictationController = DictationController(
            audio: audioEngine,
            config: loadedMic,
            logBus: logBus
        )
        self.dictationController = dictationController

        let actionRunner = ActionRunner(
            profileEngine: profileEngine,
            isDictating: { [weak dictationController] in dictationController?.isDictating ?? false },
            logHandler: makeLogForward("hid")
        )
        self.actionRunner = actionRunner

        let bleController = BLEController(
            audio: audioEngine,
            logBus: logBus,
            peripheralUuid: loadedMic.peripheralUuid,
            autoReconnect: loadedMic.autoReconnect
        )
        self.bleController = bleController

        let hidEngine = HIDEngine(
            store: store,
            profileEngine: profileEngine,
            actionRunner: actionRunner,
            dictationConfigProvider: { [weak dictationController] in
                dictationController?.currentConfig() ?? store.getMicConfig()
            },
            logHandler: makeLogForward("hid")
        )
        self.hidEngine = hidEngine

        self.micConfig = loadedMic
        self.profilesConfig = loadedProfiles
        self.presets = store.listPresets()
        self.focus = profileEngine.focusState()

        if let rawTheme = UserDefaults.standard.string(forKey: "n1_theme_pref"),
           let parsed = AppThemePreference(rawValue: rawTheme) {
            self.theme = parsed
        }

        wireCallbacks()
        self.logs = logBus.recent(limit: 200)
        self.recordings = audioEngine.listRecordings()

        if enableHardware {
            startServices()
        }
        refreshDiagnostics()
    }

    private func wireCallbacks() {
        unsubscribeLogs = logBus.subscribe { [weak self] entry in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.logs.append(entry)
                if self.logs.count > 200 {
                    self.logs.removeFirst(self.logs.count - 200)
                }
            }
        }

        audioEngine.onPacket = { [weak dictationController] ts, frames, vad in
            dictationController?.onAudioPacket(timestamp: ts, frameCount: frames, vadActive: vad)
        }

        audioEngine.onRecordingFinished = { [weak self] item in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.recordings = self.audioEngine.listRecordings()
                self.audio = self.audioEngine.telemetry()
                let ok = item.verdict == "ok"
                let msg = ok
                    ? "收音正常 · 时长 \(String(format: "%.1fs", item.durationSec)) · 峰值 \(String(format: "%.1f dB", item.peakDb))，可点击下方播放试听。"
                    : item.verdict == "short"
                        ? "录音偏短 (\(String(format: "%.1fs", item.durationSec)))，请按住语音键完整说话。"
                        : "音量偏低 (\(String(format: "%.1f dB", item.peakDb)))，请确认按住语音键说话并检查 BlackHole 2ch。"
                self.lastRecordingVerdict = RecordingVerdict(ok: ok, message: msg)
                self.showToast(ok ? "5 秒收音测试通过" : "录音音量偏低，请检查麦克风", isError: !ok)
            }
        }

        audioEngine.onPlaybackChanged = { [weak self] name in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.playingRecordingName != name {
                    self.playingRecordingName = name
                }
            }
        }

        bleController.onSavePeripheralUUID = { [weak self] uuid in
            guard let self else { return }
            _ = self.dictationController.updateConfig { $0.peripheralUuid = uuid }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.micConfig.peripheralUuid != uuid {
                    self.micConfig.peripheralUuid = uuid
                }
            }
        }

        bleController.onVoiceReadyChanged = { [weak dictationController] ready in
            dictationController?.setBLEVoiceReady(ready)
        }

        bleController.onDisconnected = { [weak dictationController] in
            dictationController?.setBLEVoiceReady(false)
            dictationController?.forceRelease()
        }

        bleController.onTelemetryChanged = { [weak self] tel in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changedHealth = self.ble.connected != tel.connected
                    || self.ble.voiceReady != tel.voiceReady
                    || self.ble.bleState != tel.bleState
                let changed = self.ble != tel
                if changed { self.ble = tel }
                if changedHealth {
                    self.diagnostics = DiagnosticsEngine.evaluate(
                        ble: self.ble, audio: self.audio, dictation: self.dictation, hid: self.hid
                    )
                }
                if changed || changedHealth {
                    self.onMenuBarNeedsUpdate?()
                }
            }
        }

        dictationController.onSaveConfig = { [weak self] cfg in
            guard let self else { return }
            _ = try? self.store.updateMicConfig { existing in
                let savedUuid = cfg.peripheralUuid ?? existing.peripheralUuid
                existing = cfg
                existing.peripheralUuid = savedUuid
            }
        }

        dictationController.onHidResyncNeeded = { [weak hidEngine] in
            hidEngine?.resyncHIDAsync(reason: "dictation_config", force: true)
        }

        dictationController.onTelemetryChanged = { [weak self] tel in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changedHealth = self.dictation.dictationEnabled != tel.dictationEnabled
                    || self.dictation.dictationMode != tel.dictationMode
                    || self.dictation.guardRemoteF5 != tel.guardRemoteF5
                    || self.dictation.tapActive != tel.tapActive
                let changed = self.dictation != tel
                if changed { self.dictation = tel }
                if changedHealth {
                    self.diagnostics = DiagnosticsEngine.evaluate(
                        ble: self.ble, audio: self.audio, dictation: self.dictation, hid: self.hid
                    )
                }
                if changed || changedHealth {
                    self.onMenuBarNeedsUpdate?()
                }
            }
        }

        hidEngine.onVoiceKeyEdge = { [weak dictationController] down in
            dictationController?.onVoiceKeyEdge(down)
        }

        hidEngine.onDeviceConnectedChange = { [weak dictationController] connected in
            dictationController?.setHIDConnected(connected)
        }

        hidEngine.onTelemetryChange = { [weak self] tel in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changedHealth = self.hid.deviceConnected != tel.deviceConnected
                    || self.hid.hidReady != tel.hidReady
                    || self.hid.hidSyncStatus != tel.hidSyncStatus
                    || self.hid.inputMonitoringOk != tel.inputMonitoringOk
                let changed = self.hid != tel
                if changed { self.hid = tel }
                if changedHealth {
                    self.diagnostics = DiagnosticsEngine.evaluate(
                        ble: self.ble, audio: self.audio, dictation: self.dictation, hid: self.hid
                    )
                }
                if changed || changedHealth {
                    self.onMenuBarNeedsUpdate?()
                }
            }
        }

        hidEngine.onLearnUpdate = { [weak self] learn in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.hid.learn != learn {
                    self.hid.learn = learn
                }
                if let captured = learn.capturedHid {
                    self.profilesConfig = self.store.getProfilesConfig()
                    self.showToast("已识别实体键：\(captured)")
                } else if let err = learn.error, !err.isEmpty {
                    self.showToast(err, isError: true)
                }
            }
        }

        hidEngine.onKeyEvent = { [weak self] payload in
            Task { @MainActor [weak self] in
                self?.handleLiveKeyEvent(payload)
            }
        }

        profileEngine.addChangeListener { [weak self] nextFocus in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.focus != nextFocus {
                    self.focus = nextFocus
                    self.onMenuBarNeedsUpdate?()
                }
            }
        }
    }

    // MARK: - Lifecycle

    func startServices() {
        guard !started else { return }
        started = true
        _ = logBus.info("app", "斐讯 N1 原生控制中心 v\(N1AppVersion) 启动")
        dictationController.start()
        hidEngine.start()
        bleController.start()
        syncAllTelemetryNow()
    }

    func shutdown() {
        stopVUTimer()
        setHoveredButton(nil)
        isRecordingShortcut = false
        liveKeyClearWork?.cancel()
        liveKeyClearWork = nil
        bannerClearWork?.cancel()
        bannerClearWork = nil
        toastClearWork?.cancel()
        toastClearWork = nil
        unsubscribeLogs?()
        unsubscribeLogs = nil

        // Detach cross-controller callbacks so teardown never triggers late hidutil writes.
        audioEngine.onPacket = nil
        bleController.onVoiceReadyChanged = nil
        bleController.onDisconnected = nil
        dictationController.onHidResyncNeeded = nil
        hidEngine.onVoiceKeyEdge = nil
        hidEngine.onDeviceConnectedChange = nil

        _ = logBus.info("app", "正在优雅退出，释放蓝牙与 HID 映射…")
        bleController.stop()
        dictationController.stop()
        hidEngine.stop()
        audioEngine.stopPlayback()
        audioEngine.stop()
        logBus.close()
    }

    func setWindowVisible(_ visible: Bool) {
        windowVisible = visible
        if visible {
            syncAllTelemetryNow()
            recordings = audioEngine.listRecordings()
            refreshDiagnostics()
            startVUTimer()
        } else {
            stopVUTimer()
        }
    }

    func handleWorkspaceFocus(bundleId: String?, appName: String?, pid: pid_t?) {
        _ = profileEngine.updateFocus(bundleId: bundleId, appName: appName, pid: pid)
    }

    func handleSystemWillSleep() {
        dictationController.forceRelease()
        bleController.willSleep()
    }

    func handleSystemDidWake() {
        bleController.didWake()
        hidEngine.resyncHIDAsync(reason: "system_wake", force: true)
    }

    // MARK: - Zero-CPU-When-Hidden / Low-CPU-When-Idle Telemetry & VU Timer

    private var vuTickCounter: Int = 0

    private func startVUTimer() {
        guard vuTimer == nil else { return }
        vuTickCounter = 0
        // 20 Hz tick; while idle/silent or off the Voice tab, only check every ~0.5s (0% CPU!)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickUI()
            }
        }
        timer.tolerance = 0.015
        RunLoop.main.add(timer, forMode: .common)
        vuTimer = timer
    }

    private func stopVUTimer() {
        vuTimer?.invalidate()
        vuTimer = nil
    }

    private func tickUI() {
        guard windowVisible else { return }
        vuTickCounter &+= 1

        let highRate = (selectedTab == .voice) && (audio.vadActive || audio.recording || vuDisplayDb > -59.5 || vuPeakDb > -59.5)
        if !highRate && (vuTickCounter % 10 != 0) {
            return
        }

        let nextAudio = audioEngine.telemetry()
        let nextDict = dictationController.telemetry()
        let audioHealthChanged = nextAudio.blackholeReady != audio.blackholeReady
            || nextAudio.ffmpegRunning != audio.ffmpegRunning
        if nextAudio != audio { audio = nextAudio }
        if nextDict != dictation { dictation = nextDict }
        if audioHealthChanged {
            let nextDiag = DiagnosticsEngine.evaluate(ble: ble, audio: audio, dictation: dictation, hid: hid)
            if nextDiag != diagnostics { diagnostics = nextDiag }
        }

        let targetDb = max(-60.0, min(0.0, nextAudio.peakDb))
        let isSilent = targetDb <= -59.5 && vuDisplayDb <= -59.5 && vuPeakDb <= -59.5
        if isSilent {
            return
        }

        let alpha = targetDb > vuDisplayDb ? 0.42 : 0.18
        var nextDisplay = vuDisplayDb + (targetDb - vuDisplayDb) * alpha
        if nextDisplay < -59.5 { nextDisplay = -60.0 }

        let now = ProcessInfo.processInfo.systemUptime
        var nextPeak = vuPeakDb
        if nextDisplay >= nextPeak {
            nextPeak = nextDisplay
            vuPeakHoldUntil = now + 0.9
        } else if now > vuPeakHoldUntil {
            nextPeak = max(nextDisplay, nextPeak - 1.0)
        }
        if nextPeak < -59.5 { nextPeak = -60.0 }

        if abs(nextDisplay - vuDisplayDb) > 0.05 {
            vuDisplayDb = nextDisplay
        }
        if abs(nextPeak - vuPeakDb) > 0.05 {
            vuPeakDb = nextPeak
        }
    }

    private func syncAllTelemetryNow() {
        let nextBle = bleController.telemetry()
        let nextAudio = audioEngine.telemetry()
        let nextDict = dictationController.telemetry()
        let nextHid = hidEngine.telemetry()
        let nextFocus = profileEngine.focusState()
        if ble != nextBle { ble = nextBle }
        if audio != nextAudio { audio = nextAudio }
        if dictation != nextDict { dictation = nextDict }
        if hid != nextHid { hid = nextHid }
        if focus != nextFocus { focus = nextFocus }
        onMenuBarNeedsUpdate?()
    }

    func setHoveredButton(_ id: String?) {
        if let id {
            if hoveredButtonId == nil {
                NSCursor.pointingHand.push()
            }
            if hoveredButtonId != id {
                hoveredButtonId = id
            }
        } else if hoveredButtonId != nil {
            hoveredButtonId = nil
            NSCursor.pop()
        }
    }

    private func handleLiveKeyEvent(_ payload: KeyEventPayload) {
        guard windowVisible, let btnId = payload.buttonId else { return }
        livePressedButtonId = btnId
        liveKeyClearWork?.cancel()
        let clearBtn = DispatchWorkItem { [weak self] in
            self?.livePressedButtonId = nil
        }
        liveKeyClearWork = clearBtn
        DispatchQueue.main.asyncAfter(deadline: .now() + (payload.phase == "down" ? 0.42 : 0.22), execute: clearBtn)

        if payload.phase != "up" {
            let label = PhysicalButtonSpec.byId[btnId]?.label ?? btnId
            let lat = payload.latencyMs > 0 ? String(format: " · %.0fms", payload.latencyMs) : ""
            liveKeyBanner = "\(label) → \(payload.actionLabel)\(lat)"
            bannerClearWork?.cancel()
            let clearBanner = DispatchWorkItem { [weak self] in
                self?.liveKeyBanner = nil
            }
            bannerClearWork = clearBanner
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: clearBanner)
        }
    }

    // MARK: - Theme & Toast

    func cycleTheme() {
        let all = AppThemePreference.allCases
        let idx = all.firstIndex(of: theme) ?? 0
        setTheme(all[(idx + 1) % all.count])
    }

    func setTheme(_ pref: AppThemePreference) {
        theme = pref
        UserDefaults.standard.set(pref.rawValue, forKey: "n1_theme_pref")
        onThemeChanged?(pref)
    }

    func showToast(_ text: String, isError: Bool = false) {
        toastMessage = ToastNotice(text: text, isError: isError)
        toastClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.toastMessage = nil
        }
        toastClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    // MARK: - Key Studio Actions

    @discardableResult
    func saveBinding(profileId: String, buttonId: String, binding: KeyBinding) -> Bool {
        do {
            try store.updateBinding(profileId: profileId, buttonId: buttonId, binding: binding.isEmptyOrDefault ? nil : binding)
            profilesConfig = store.getProfilesConfig()
            profileEngine.notifyConfigUpdated(reason: "binding_save")
            hidEngine.resyncHIDAsync(reason: "binding_saved", force: true)
            let name = PhysicalButtonSpec.byId[buttonId]?.label ?? buttonId
            showToast("已保存「\(name)」映射")
            return true
        } catch {
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    func startLearn(buttonId: String) {
        hid.learn = hidEngine.startLearn(buttonId: buttonId, timeoutSec: 15.0)
    }

    func cancelLearn() {
        hidEngine.cancelLearn()
        hid.learn = hidEngine.telemetry().learn
    }

    func testAction(_ action: ActionSpec) {
        let res = actionRunner.testAction(action)
        if res.ok {
            showToast("已测试触发：\(res.label)")
        } else {
            let reason: String
            if res.detail == "post_failed_or_dictating" || res.detail == "post_failed" {
                reason = "缺少辅助功能权限或正在听写，请到「诊断与日志」检查"
            } else {
                reason = res.detail
            }
            showToast("触发失败：\(reason)", isError: true)
        }
    }

    // MARK: - BLE & Voice Actions

    func connectBLE() {
        bleController.connect()
        showToast("正在搜索并连接遥控器…")
    }

    func disconnectBLE() {
        bleController.disconnect()
        showToast("已断开遥控器连接")
    }

    func reconnectBLE() {
        bleController.reconnect()
        showToast("正在重新连接蓝牙遥控器…")
    }

    func updateMicConfig(_ mutate: (inout MicConfig) -> Void) {
        let updated = dictationController.updateConfig(mutate)
        micConfig = updated
        audioEngine.vadRmsThreshold = updated.vadRmsThreshold
        bleController.setAutoReconnect(updated.autoReconnect)
        dictation = dictationController.telemetry()
        onMenuBarNeedsUpdate?()
    }

    func testDictationTap() {
        guard !testingDictationTap else { return }
        testingDictationTap = true
        let started = dictationController.testTap(duration: 1.2) { [weak self] ok in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.testingDictationTap = false
                self.showToast(ok ? "已完成 1.2 秒听写键长按测试" : "听写键测试跳过（当前正在听写中）", isError: !ok)
            }
        }
        if !started {
            testingDictationTap = false
            showToast("当前正在听写，无法执行试触发", isError: true)
        }
    }

    func startRecordingTest(seconds: Double = 5.0) {
        lastRecordingVerdict = nil
        if audioEngine.startRecording(seconds: seconds) {
            audio = audioEngine.telemetry()
            showToast("开始 \(Int(seconds)) 秒录音测试，请按住语音键说话")
        } else {
            showToast("录音测试正在进行中", isError: true)
        }
    }

    func playRecording(name: String) {
        if !audioEngine.playRecording(name: name) {
            showToast("无法播放录音文件", isError: true)
        }
    }

    func stopRecordingPlayback() {
        audioEngine.stopPlayback()
    }

    func revealRecording(name: String) {
        audioEngine.revealRecording(name: name)
    }

    func deleteRecording(name: String) {
        if playingRecordingName == name {
            audioEngine.stopPlayback()
        }
        if audioEngine.deleteRecording(name: name) {
            recordings = audioEngine.listRecordings()
            showToast("已删除录音文件")
        }
    }

    // MARK: - Profile Actions

    func createProfile(name: String) {
        do {
            let created = try store.createProfile(name: name)
            profilesConfig = store.getProfilesConfig()
            profileEngine.notifyConfigUpdated(reason: "create_profile")
            showToast("已创建方案「\(created.name)」")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func applyPreset(presetId: String) {
        do {
            let created = try store.createProfile(name: "", presetId: presetId)
            profilesConfig = store.getProfilesConfig()
            profileEngine.notifyConfigUpdated(reason: "apply_preset")
            showToast("已导入模板「\(created.name)」")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func setProfileEnabled(id: String, enabled: Bool) {
        do {
            _ = try store.updateProfile(id: id, enabled: enabled)
            if !enabled && focus.overrideProfileId == id {
                try? store.setOverrideProfile(id: nil)
            }
            profilesConfig = store.getProfilesConfig()
            profileEngine.notifyConfigUpdated(reason: "toggle_profile")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func setProfileOverride(_ profileId: String?) {
        do {
            try store.setOverrideProfile(id: profileId)
            profilesConfig = store.getProfilesConfig()
            profileEngine.notifyConfigUpdated(reason: "override")
            showToast(profileId == nil ? "已恢复前台应用自动切换" : "已固定使用该方案")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func addBundleId(_ bundleId: String, to profileId: String) {
        guard let prof = profilesConfig.profiles.first(where: { $0.id == profileId }) else { return }
        var list = prof.matchBundleIds
        if !list.contains(bundleId) { list.append(bundleId) }
        do {
            _ = try store.updateProfile(id: profileId, matchBundleIds: list)
            profilesConfig = store.getProfilesConfig()
            profileEngine.notifyConfigUpdated(reason: "add_bundle")
            showToast("已关联应用 \(bundleId)")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func removeBundleId(_ bundleId: String, from profileId: String) {
        guard let prof = profilesConfig.profiles.first(where: { $0.id == profileId }) else { return }
        let list = prof.matchBundleIds.filter { $0 != bundleId }
        do {
            _ = try store.updateProfile(id: profileId, matchBundleIds: list)
            profilesConfig = store.getProfilesConfig()
            profileEngine.notifyConfigUpdated(reason: "remove_bundle")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func deleteProfile(id: String) {
        do {
            try store.deleteProfile(id: id)
            profilesConfig = store.getProfilesConfig()
            if editingProfileId == id {
                editingProfileId = profilesConfig.profiles.first(where: { $0.isGlobal })?.id ?? "global"
            }
            if pickingAppsProfileId == id {
                pickingAppsProfileId = nil
            }
            profileEngine.notifyConfigUpdated(reason: "delete_profile")
            hidEngine.resyncHIDAsync(reason: "delete_profile", force: true)
            showToast("方案已删除")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func refreshInstalledApps() {
        installedApps = profileEngine.listMacOSApps()
    }

    func exportProfiles(to url: URL) {
        do {
            let data = try store.exportProfilesData()
            try data.write(to: url, options: .atomic)
            showToast("配置已导出至 \(url.lastPathComponent)")
        } catch {
            showToast("导出失败：\(error.localizedDescription)", isError: true)
        }
    }

    func importProfiles(from url: URL) {
        do {
            let data = try Data(contentsOf: url)
            profilesConfig = try store.importProfilesData(data, merge: false)
            if !profilesConfig.profiles.contains(where: { $0.id == editingProfileId }) {
                editingProfileId = profilesConfig.profiles.first(where: { $0.isGlobal })?.id ?? "global"
            }
            pickingAppsProfileId = nil
            profileEngine.notifyConfigUpdated(reason: "import")
            hidEngine.resyncHIDAsync(reason: "import_profiles", force: true)
            showToast("配置导入成功")
        } catch {
            showToast("导入失败：\(error.localizedDescription)", isError: true)
        }
    }

    func resetAllProfiles() {
        do {
            profilesConfig = try store.resetFactory()
            if !profilesConfig.profiles.contains(where: { $0.id == editingProfileId }) {
                editingProfileId = profilesConfig.profiles.first(where: { $0.isGlobal })?.id ?? "global"
            }
            pickingAppsProfileId = nil
            profileEngine.notifyConfigUpdated(reason: "factory_reset")
            hidEngine.resyncHIDAsync(reason: "factory_reset", force: true)
            showToast("已恢复出厂默认配置")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Diagnostics

    func refreshDiagnostics() {
        if hardwareEnabled {
            _ = hidEngine.retryOpenIfNeeded()
            _ = dictationController.retryGuardIfNeeded()
        }
        let nextBle = bleController.telemetry()
        let nextAudio = audioEngine.telemetry()
        let nextDict = dictationController.telemetry()
        let nextHid = hidEngine.telemetry()
        if ble != nextBle { ble = nextBle }
        if audio != nextAudio { audio = nextAudio }
        if dictation != nextDict { dictation = nextDict }
        if hid != nextHid { hid = nextHid }
        let nextDiag = DiagnosticsEngine.evaluate(ble: ble, audio: audio, dictation: dictation, hid: hid)
        if diagnostics != nextDiag { diagnostics = nextDiag }
        onMenuBarNeedsUpdate?()
    }

    func performDiagnosticAction(_ pane: String) {
        switch pane {
        case "reconnect":
            reconnectBLE()
        case "resync":
            if hardwareEnabled {
                _ = hidEngine.retryOpenIfNeeded()
            }
            hid = hidEngine.resyncHID(reason: "diag_manual", force: true)
            refreshDiagnostics()
            showToast("已重新同步 HID 映射")
        default:
            DiagnosticsEngine.openSystemSettings(pane: pane)
            showToast("正在打开 macOS 系统设置…")
        }
    }

    func clearDisplayedLogs() {
        logs.removeAll()
    }

    var hasDiagnosticWarning: Bool {
        diagnostics.contains { $0.status == .error }
    }
}
