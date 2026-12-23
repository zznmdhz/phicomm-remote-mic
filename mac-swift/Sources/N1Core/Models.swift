import Foundation

public let N1AppVersion = "3.0.0"
public let N1BundleIdentifier = "com.mini.phicomm.remotemic"

// MARK: - HID Helpers

public func hidUsageCode(page: UInt32, usage: UInt32) -> UInt64 {
    (UInt64(page) << 32) | UInt64(usage)
}

public func formatHIDCode(page: UInt32, usage: UInt32) -> String {
    String(format: "%02X:%02X", page, usage)
}

public let HIDNoopUsage: UInt64 = (7 << 32) | 0x00
public let VoiceButtonID = "voice"
public let VoiceHIDUsage: UInt64 = (7 << 32) | 0x3E

// macOS virtual keycode -> USB HID Page 7 usage (for hardware_remap dictation mode)
public let MacKeycodeToHIDUsage: [Int: UInt64] = [
    56: (7 << 32) | 0xE1,   // Left Shift
    60: (7 << 32) | 0xE5,   // Right Shift
    58: (7 << 32) | 0xE2,   // Left Option
    61: (7 << 32) | 0xE6,   // Right Option
    59: (7 << 32) | 0xE0,   // Left Control
    62: (7 << 32) | 0xE4,   // Right Control
    55: (7 << 32) | 0xE3,   // Left Command
    54: (7 << 32) | 0xE7,   // Right Command
    105: (7 << 32) | 0x68,  // F13
    107: (7 << 32) | 0x69,  // F14
    113: (7 << 32) | 0x6A,  // F15
    106: (7 << 32) | 0x6B,  // F16
    64: (7 << 32) | 0x6C,   // F17
    79: (7 << 32) | 0x6D,   // F18
]

public struct HotkeyChoice: Equatable, Identifiable, Sendable {
    public var id: Int { keycode }
    public let label: String
    public let keycode: Int
    public let isModifier: Bool

    public init(label: String, keycode: Int, isModifier: Bool) {
        self.label = label
        self.keycode = keycode
        self.isModifier = isModifier
    }
}

public let HotkeyChoices: [HotkeyChoice] = [
    HotkeyChoice(label: "右 Shift", keycode: 60, isModifier: true),
    HotkeyChoice(label: "左 Shift", keycode: 56, isModifier: true),
    HotkeyChoice(label: "右 Option", keycode: 61, isModifier: true),
    HotkeyChoice(label: "左 Option", keycode: 58, isModifier: true),
    HotkeyChoice(label: "右 Control", keycode: 62, isModifier: true),
    HotkeyChoice(label: "左 Control", keycode: 59, isModifier: true),
    HotkeyChoice(label: "右 Command", keycode: 54, isModifier: true),
    HotkeyChoice(label: "左 Command", keycode: 55, isModifier: true),
    HotkeyChoice(label: "F13", keycode: 105, isModifier: false),
    HotkeyChoice(label: "F14", keycode: 107, isModifier: false),
    HotkeyChoice(label: "F15", keycode: 113, isModifier: false),
    HotkeyChoice(label: "F16", keycode: 106, isModifier: false),
    HotkeyChoice(label: "F17", keycode: 64, isModifier: false),
    HotkeyChoice(label: "F18", keycode: 79, isModifier: false),
]

// MARK: - Mic & Dictation Config (matches data/config.json)

public enum DictationMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case compatF5Hotkey = "compat_f5_hotkey"
    case hidEventHotkey = "hid_event_hotkey"
    case hardwareRemap = "hardware_remap"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compatF5Hotkey: return "兼容模式（F5 + 快捷键）"
        case .hidEventHotkey: return "HID 事件直驱（无 F5 泄漏）"
        case .hardwareRemap: return "硬件级纯净映射"
        }
    }

    public var subtitle: String {
        switch self {
        case .compatF5Hotkey: return "保留微信输入法 F5 + 右 Shift，仅滤除 F5 自动连发"
        case .hidEventHotkey: return "仅屏蔽遥控器 F5，直接按物理语音键按下/松开触发听写键"
        case .hardwareRemap: return "在系统 HID 层直接把遥控器语音键映射为目标修饰键，零延迟"
        }
    }
}

public struct MicConfig: Codable, Equatable, Sendable {
    public var dictationEnabled: Bool
    public var dictationMode: DictationMode
    public var hotkeyKeycode: Int
    public var guardRemoteF5: Bool
    public var releaseDelaySec: Double
    public var vadRmsThreshold: Int
    public var autoReconnect: Bool
    public var peripheralUuid: String?

    public init(
        dictationEnabled: Bool = true,
        dictationMode: DictationMode = .compatF5Hotkey,
        hotkeyKeycode: Int = 60,
        guardRemoteF5: Bool = true,
        releaseDelaySec: Double = 0.5,
        vadRmsThreshold: Int = 300,
        autoReconnect: Bool = true,
        peripheralUuid: String? = nil
    ) {
        self.dictationEnabled = dictationEnabled
        self.dictationMode = dictationMode
        self.hotkeyKeycode = hotkeyKeycode
        self.guardRemoteF5 = guardRemoteF5
        self.releaseDelaySec = releaseDelaySec
        self.vadRmsThreshold = vadRmsThreshold
        self.autoReconnect = autoReconnect
        self.peripheralUuid = peripheralUuid
    }

    enum CodingKeys: String, CodingKey {
        case dictationEnabled = "dictation_enabled"
        case dictationMode = "dictation_mode"
        case hotkeyKeycode = "hotkey_keycode"
        case guardRemoteF5 = "guard_remote_f5"
        case releaseDelaySec = "release_delay_sec"
        case vadRmsThreshold = "vad_rms_threshold"
        case autoReconnect = "auto_reconnect"
        case peripheralUuid = "peripheral_uuid"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.dictationEnabled = try c.decodeIfPresent(Bool.self, forKey: .dictationEnabled) ?? true
        if let rawMode = try c.decodeIfPresent(String.self, forKey: .dictationMode),
           let parsed = DictationMode(rawValue: rawMode) {
            self.dictationMode = parsed
        } else {
            self.dictationMode = .compatF5Hotkey
        }
        self.hotkeyKeycode = try c.decodeIfPresent(Int.self, forKey: .hotkeyKeycode) ?? 60
        self.guardRemoteF5 = try c.decodeIfPresent(Bool.self, forKey: .guardRemoteF5) ?? true
        self.releaseDelaySec = try c.decodeIfPresent(Double.self, forKey: .releaseDelaySec) ?? 0.5
        self.vadRmsThreshold = try c.decodeIfPresent(Int.self, forKey: .vadRmsThreshold) ?? 300
        self.autoReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? true
        self.peripheralUuid = try c.decodeIfPresent(String.self, forKey: .peripheralUuid)
    }
}

// MARK: - Profiles & Key Customization Schema v2 (matches data/profiles.json)

public struct GlobalSettings: Codable, Equatable, Sendable {
    public var longPressMs: Int
    public var doubleTapMs: Int
    public var repeatDelayMs: Int
    public var repeatIntervalMs: Int
    public var protectVoiceKey: Bool

    public init(
        longPressMs: Int = 450,
        doubleTapMs: Int = 280,
        repeatDelayMs: Int = 320,
        repeatIntervalMs: Int = 85,
        protectVoiceKey: Bool = true
    ) {
        self.longPressMs = longPressMs
        self.doubleTapMs = doubleTapMs
        self.repeatDelayMs = repeatDelayMs
        self.repeatIntervalMs = repeatIntervalMs
        self.protectVoiceKey = protectVoiceKey
    }

    enum CodingKeys: String, CodingKey {
        case longPressMs = "long_press_ms"
        case doubleTapMs = "double_tap_ms"
        case repeatDelayMs = "repeat_delay_ms"
        case repeatIntervalMs = "repeat_interval_ms"
        case protectVoiceKey = "protect_voice_key"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.longPressMs = try c.decodeIfPresent(Int.self, forKey: .longPressMs) ?? 450
        self.doubleTapMs = try c.decodeIfPresent(Int.self, forKey: .doubleTapMs) ?? 280
        self.repeatDelayMs = try c.decodeIfPresent(Int.self, forKey: .repeatDelayMs) ?? 320
        self.repeatIntervalMs = try c.decodeIfPresent(Int.self, forKey: .repeatIntervalMs) ?? 85
        self.protectVoiceKey = try c.decodeIfPresent(Bool.self, forKey: .protectVoiceKey) ?? true
    }
}

public struct ButtonSpec: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var group: String
    public var kind: String // "bt" | "ir_only"
    public var hid: String?
    public var page: UInt32?
    public var usage: UInt32?
    public var usageCode: UInt64?
    public var observed: Bool
    public var voiceProtected: Bool
    public var note: String?

    public init(
        id: String,
        label: String,
        group: String,
        kind: String,
        hid: String?,
        page: UInt32?,
        usage: UInt32?,
        usageCode: UInt64?,
        observed: Bool,
        voiceProtected: Bool = false,
        note: String? = nil
    ) {
        self.id = id
        self.label = label
        self.group = group
        self.kind = kind
        self.hid = hid
        self.page = page
        self.usage = usage
        self.usageCode = usageCode
        self.observed = observed
        self.voiceProtected = voiceProtected
        self.note = note
    }

    enum CodingKeys: String, CodingKey {
        case id, label, group, kind, hid, page, usage, observed, note
        case usageCode = "usage_code"
        case voiceProtected = "voice_protected"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? id
        self.group = try c.decodeIfPresent(String.self, forKey: .group) ?? "扩展键"
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "bt"
        self.hid = try c.decodeIfPresent(String.self, forKey: .hid)
        self.page = try c.decodeIfPresent(UInt32.self, forKey: .page)
        self.usage = try c.decodeIfPresent(UInt32.self, forKey: .usage)
        self.usageCode = try c.decodeIfPresent(UInt64.self, forKey: .usageCode)
        self.observed = try c.decodeIfPresent(Bool.self, forKey: .observed) ?? false
        self.voiceProtected = try c.decodeIfPresent(Bool.self, forKey: .voiceProtected) ?? false
        self.note = try c.decodeIfPresent(String.self, forKey: .note)
    }
}

public struct MacroStep: Codable, Equatable, Sendable {
    public var action: ActionSpec
    public var delayMs: Int

    public init(action: ActionSpec, delayMs: Int = 40) {
        self.action = action
        self.delayMs = delayMs
    }

    enum CodingKeys: String, CodingKey {
        case action
        case delayMs = "delay_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.action = try c.decode(ActionSpec.self, forKey: .action)
        self.delayMs = try c.decodeIfPresent(Int.self, forKey: .delayMs) ?? 40
    }
}

public struct ActionSpec: Codable, Equatable, Sendable {
    public var type: String // passthrough, disabled, key, media, text, mouse, app_launch, url, script, hermes, macro, switch_profile
    public var label: String?
    public var keycode: Int?
    public var mods: [String]?
    public var control: String?
    public var text: String?
    public var action: String? // mouse: scroll | click | right_click | double_click
    public var dx: Int?
    public var dy: Int?
    public var bundleId: String?
    public var appName: String?
    public var url: String?
    public var kind: String? // script: applescript | shortcut | shell
    public var code: String?
    public var cmd: String? // hermes command
    public var steps: [MacroStep]?
    public var profileId: String?

    public init(
        type: String,
        label: String? = nil,
        keycode: Int? = nil,
        mods: [String]? = nil,
        control: String? = nil,
        text: String? = nil,
        action: String? = nil,
        dx: Int? = nil,
        dy: Int? = nil,
        bundleId: String? = nil,
        appName: String? = nil,
        url: String? = nil,
        kind: String? = nil,
        code: String? = nil,
        cmd: String? = nil,
        steps: [MacroStep]? = nil,
        profileId: String? = nil
    ) {
        self.type = type
        self.label = label
        self.keycode = keycode
        self.mods = mods
        self.control = control
        self.text = text
        self.action = action
        self.dx = dx
        self.dy = dy
        self.bundleId = bundleId
        self.appName = appName
        self.url = url
        self.kind = kind
        self.code = code
        self.cmd = cmd
        self.steps = steps
        self.profileId = profileId
    }

    enum CodingKeys: String, CodingKey {
        case type, label, keycode, mods, control, text, action, dx, dy, url, kind, code, cmd, steps
        case bundleId = "bundle_id"
        case appName = "app_name"
        case profileId = "profile_id"
    }

    public static func passthrough() -> ActionSpec {
        ActionSpec(type: "passthrough", label: "保持原始行为")
    }

    public static func disabled() -> ActionSpec {
        ActionSpec(type: "disabled", label: "禁用按键")
    }

    public static func key(_ keycode: Int, mods: [String] = [], label: String? = nil) -> ActionSpec {
        ActionSpec(type: "key", label: label ?? "键码 \(keycode)", keycode: keycode, mods: mods)
    }

    public static func media(_ control: String, label: String? = nil) -> ActionSpec {
        ActionSpec(type: "media", label: label ?? control, control: control)
    }

    public static func hermes(_ cmd: String, label: String? = nil) -> ActionSpec {
        ActionSpec(type: "hermes", label: label ?? cmd, cmd: cmd)
    }

    public static func mouseScroll(dx: Int = 0, dy: Int = -5, label: String? = nil) -> ActionSpec {
        ActionSpec(type: "mouse", label: label ?? (dy >= 0 ? "向上滚动" : "向下滚动"), action: "scroll", dx: dx, dy: dy)
    }

    public var displayLabel: String {
        if let l = label, !l.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return l
        }
        switch type {
        case "passthrough": return "保持原始行为"
        case "disabled": return "禁用按键"
        case "key": return "键码 \(keycode ?? 0)"
        case "media": return control ?? "媒体控制"
        case "hermes": return cmd ?? "Hermes 动作"
        case "text": return "文本片段"
        case "mouse": return action == "scroll" ? "鼠标滚动" : "鼠标点击"
        case "app_launch": return "打开 \(appName ?? bundleId ?? "应用")"
        case "url": return url ?? "打开链接"
        case "script": return kind ?? "脚本"
        case "macro": return "多步宏 (\(steps?.count ?? 0)步)"
        case "switch_profile": return profileId == nil ? "轮换方案" : "切换方案"
        default: return type
        }
    }
}

public struct KeyBinding: Codable, Equatable, Sendable {
    public var tap: ActionSpec?
    public var longPress: ActionSpec?
    public var doubleTap: ActionSpec?
    public var holdRepeat: Bool

    public init(
        tap: ActionSpec? = nil,
        longPress: ActionSpec? = nil,
        doubleTap: ActionSpec? = nil,
        holdRepeat: Bool = false
    ) {
        self.tap = tap
        self.longPress = longPress
        self.doubleTap = doubleTap
        self.holdRepeat = holdRepeat
    }

    enum CodingKeys: String, CodingKey {
        case tap
        case longPress = "long_press"
        case doubleTap = "double_tap"
        case holdRepeat = "hold_repeat"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tap = try c.decodeIfPresent(ActionSpec.self, forKey: .tap)
        self.longPress = try c.decodeIfPresent(ActionSpec.self, forKey: .longPress)
        self.doubleTap = try c.decodeIfPresent(ActionSpec.self, forKey: .doubleTap)
        self.holdRepeat = try c.decodeIfPresent(Bool.self, forKey: .holdRepeat) ?? false
    }

    public var isEmptyOrDefault: Bool {
        let tapIsDefault = (tap == nil || tap?.type == "passthrough")
        return tapIsDefault && longPress == nil && doubleTap == nil && !holdRepeat
    }
}

public struct EffectiveBinding: Equatable, Sendable {
    public var buttonId: String
    public var tap: ActionSpec
    public var longPress: ActionSpec?
    public var doubleTap: ActionSpec?
    public var holdRepeat: Bool
    public var inherited: Bool
    public var sourceProfileId: String

    public init(
        buttonId: String,
        tap: ActionSpec,
        longPress: ActionSpec? = nil,
        doubleTap: ActionSpec? = nil,
        holdRepeat: Bool = false,
        inherited: Bool = false,
        sourceProfileId: String = "global"
    ) {
        self.buttonId = buttonId
        self.tap = tap
        self.longPress = longPress
        self.doubleTap = doubleTap
        self.holdRepeat = holdRepeat
        self.inherited = inherited
        self.sourceProfileId = sourceProfileId
    }

    public var isCustom: Bool {
        tap.type != "passthrough" || longPress != nil || doubleTap != nil
    }
}

public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var isGlobal: Bool
    public var enabled: Bool
    public var matchBundleIds: [String]
    public var bindings: [String: KeyBinding]

    public init(
        id: String,
        name: String,
        description: String = "",
        isGlobal: Bool = false,
        enabled: Bool = true,
        matchBundleIds: [String] = [],
        bindings: [String: KeyBinding] = [:]
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.isGlobal = isGlobal
        self.enabled = enabled
        self.matchBundleIds = matchBundleIds
        self.bindings = bindings
    }

    enum CodingKeys: String, CodingKey {
        case id, name, description, enabled, bindings
        case isGlobal = "is_global"
        case matchBundleIds = "match_bundle_ids"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.isGlobal = try c.decodeIfPresent(Bool.self, forKey: .isGlobal) ?? (id == "global")
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.matchBundleIds = try c.decodeIfPresent([String].self, forKey: .matchBundleIds) ?? []
        self.bindings = try c.decodeIfPresent([String: KeyBinding].self, forKey: .bindings) ?? [:]
    }
}

public struct ProfilesConfig: Codable, Equatable, Sendable {
    public var schema: Int
    public var activeOverrideProfileId: String?
    public var settings: GlobalSettings
    public var buttons: [String: ButtonSpec]
    public var profiles: [Profile]

    public init(
        schema: Int = 2,
        activeOverrideProfileId: String? = nil,
        settings: GlobalSettings = GlobalSettings(),
        buttons: [String: ButtonSpec] = [:],
        profiles: [Profile] = []
    ) {
        self.schema = schema
        self.activeOverrideProfileId = activeOverrideProfileId
        self.settings = settings
        self.buttons = buttons
        self.profiles = profiles
    }

    enum CodingKeys: String, CodingKey {
        case schema, settings, buttons, profiles
        case activeOverrideProfileId = "active_override_profile_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 2
        self.activeOverrideProfileId = try c.decodeIfPresent(String.self, forKey: .activeOverrideProfileId)
        self.settings = try c.decodeIfPresent(GlobalSettings.self, forKey: .settings) ?? GlobalSettings()
        self.buttons = try c.decodeIfPresent([String: ButtonSpec].self, forKey: .buttons) ?? [:]
        self.profiles = try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? []
    }
}

public struct PresetInfo: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public let matchBundleIds: [String]
    public let bindingCount: Int

    public init(id: String, name: String, description: String, matchBundleIds: [String], bindingCount: Int) {
        self.id = id
        self.name = name
        self.description = description
        self.matchBundleIds = matchBundleIds
        self.bindingCount = bindingCount
    }
}

// MARK: - Telemetry & UI State Models

public struct BLETelemetry: Equatable, Sendable {
    public var bleState: String
    public var connected: Bool
    public var deviceName: String?
    public var rssi: Int?
    public var batteryPct: Int?
    public var stage: Int
    public var voiceReady: Bool
    public var reconnectAttempts: Int
    public var statusMessage: String

    public init(
        bleState: String = "unknown",
        connected: Bool = false,
        deviceName: String? = nil,
        rssi: Int? = nil,
        batteryPct: Int? = nil,
        stage: Int = 0,
        voiceReady: Bool = false,
        reconnectAttempts: Int = 0,
        statusMessage: String = "等待蓝牙初始化"
    ) {
        self.bleState = bleState
        self.connected = connected
        self.deviceName = deviceName
        self.rssi = rssi
        self.batteryPct = batteryPct
        self.stage = stage
        self.voiceReady = voiceReady
        self.reconnectAttempts = reconnectAttempts
        self.statusMessage = statusMessage
    }
}

public struct AudioTelemetry: Equatable, Sendable {
    public var rms: Double
    public var peakDb: Double
    public var vadActive: Bool
    public var utteranceSec: Double
    public var frames: Int
    public var underflows: Int
    public var overflows: Int
    public var blackholeReady: Bool
    public var ffmpegRunning: Bool
    public var recording: Bool
    public var recordingRemainingSec: Double
    public var lastError: String?

    public init(
        rms: Double = 0,
        peakDb: Double = -60.0,
        vadActive: Bool = false,
        utteranceSec: Double = 0,
        frames: Int = 0,
        underflows: Int = 0,
        overflows: Int = 0,
        blackholeReady: Bool = false,
        ffmpegRunning: Bool = false,
        recording: Bool = false,
        recordingRemainingSec: Double = 0,
        lastError: String? = nil
    ) {
        self.rms = rms
        self.peakDb = peakDb
        self.vadActive = vadActive
        self.utteranceSec = utteranceSec
        self.frames = frames
        self.underflows = underflows
        self.overflows = overflows
        self.blackholeReady = blackholeReady
        self.ffmpegRunning = ffmpegRunning
        self.recording = recording
        self.recordingRemainingSec = recordingRemainingSec
        self.lastError = lastError
    }
}

public struct DictationTelemetry: Equatable, Sendable {
    public var dictationEnabled: Bool
    public var dictationMode: DictationMode
    public var hotkeyKeycode: Int
    public var guardRemoteF5: Bool
    public var releaseDelaySec: Double
    public var vadRmsThreshold: Int
    public var hotkeyHeld: Bool
    public var f5Dropped: Int
    public var tapActive: Bool
    public var lastError: String?

    public init(
        dictationEnabled: Bool = true,
        dictationMode: DictationMode = .compatF5Hotkey,
        hotkeyKeycode: Int = 60,
        guardRemoteF5: Bool = true,
        releaseDelaySec: Double = 0.5,
        vadRmsThreshold: Int = 300,
        hotkeyHeld: Bool = false,
        f5Dropped: Int = 0,
        tapActive: Bool = false,
        lastError: String? = nil
    ) {
        self.dictationEnabled = dictationEnabled
        self.dictationMode = dictationMode
        self.hotkeyKeycode = hotkeyKeycode
        self.guardRemoteF5 = guardRemoteF5
        self.releaseDelaySec = releaseDelaySec
        self.vadRmsThreshold = vadRmsThreshold
        self.hotkeyHeld = hotkeyHeld
        self.f5Dropped = f5Dropped
        self.tapActive = tapActive
        self.lastError = lastError
    }
}

public struct LearnStatus: Equatable, Sendable {
    public var active: Bool
    public var buttonId: String?
    public var remainingSec: Double
    public var capturedHid: String?
    public var error: String?

    public init(
        active: Bool = false,
        buttonId: String? = nil,
        remainingSec: Double = 0,
        capturedHid: String? = nil,
        error: String? = nil
    ) {
        self.active = active
        self.buttonId = buttonId
        self.remainingSec = remainingSec
        self.capturedHid = capturedHid
        self.error = error
    }
}

public struct HIDTelemetry: Equatable, Sendable {
    public var hidReady: Bool
    public var inputMonitoringOk: Bool
    public var deviceConnected: Bool
    public var deviceProduct: String
    public var hidSyncStatus: String // idle | synced | offline | conflict | error
    public var hidSyncDetail: String
    public var suppressedCount: Int
    public var hidutilCalls: Int
    public var lastError: String?
    public var learn: LearnStatus

    public init(
        hidReady: Bool = false,
        inputMonitoringOk: Bool = false,
        deviceConnected: Bool = false,
        deviceProduct: String = "",
        hidSyncStatus: String = "idle",
        hidSyncDetail: String = "",
        suppressedCount: Int = 0,
        hidutilCalls: Int = 0,
        lastError: String? = nil,
        learn: LearnStatus = LearnStatus()
    ) {
        self.hidReady = hidReady
        self.inputMonitoringOk = inputMonitoringOk
        self.deviceConnected = deviceConnected
        self.deviceProduct = deviceProduct
        self.hidSyncStatus = hidSyncStatus
        self.hidSyncDetail = hidSyncDetail
        self.suppressedCount = suppressedCount
        self.hidutilCalls = hidutilCalls
        self.lastError = lastError
        self.learn = learn
    }
}

public struct FocusState: Equatable, Sendable {
    public var bundleId: String?
    public var appName: String?
    public var pid: pid_t?
    public var activeProfileId: String
    public var activeProfileName: String
    public var overrideProfileId: String?

    public init(
        bundleId: String? = nil,
        appName: String? = nil,
        pid: pid_t? = nil,
        activeProfileId: String = "global",
        activeProfileName: String = "全局默认",
        overrideProfileId: String? = nil
    ) {
        self.bundleId = bundleId
        self.appName = appName
        self.pid = pid
        self.activeProfileId = activeProfileId
        self.activeProfileName = activeProfileName
        self.overrideProfileId = overrideProfileId
    }
}

public struct KeyEventPayload: Equatable, Sendable {
    public var buttonId: String?
    public var hidCode: String
    public var gesture: String // raw | tap | long_press | double_tap | hold_repeat | voice_hold | unknown
    public var phase: String   // down | up | trigger
    public var profileId: String
    public var actionLabel: String
    public var ok: Bool
    public var latencyMs: Double
    public var timestamp: Date

    public init(
        buttonId: String?,
        hidCode: String,
        gesture: String,
        phase: String,
        profileId: String,
        actionLabel: String,
        ok: Bool = true,
        latencyMs: Double = 0,
        timestamp: Date = Date()
    ) {
        self.buttonId = buttonId
        self.hidCode = hidCode
        self.gesture = gesture
        self.phase = phase
        self.profileId = profileId
        self.actionLabel = actionLabel
        self.ok = ok
        self.latencyMs = latencyMs
        self.timestamp = timestamp
    }
}

public struct ActionResult: Equatable, Sendable {
    public var ok: Bool
    public var label: String
    public var detail: String

    public init(ok: Bool, label: String, detail: String) {
        self.ok = ok
        self.label = label
        self.detail = detail
    }
}

public struct RecordingItem: Equatable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var path: URL
    public var sizeBytes: Int64
    public var durationSec: Double
    public var peakDb: Double
    public var createdAt: Date
    public var verdict: String

    public init(
        name: String,
        path: URL,
        sizeBytes: Int64,
        durationSec: Double,
        peakDb: Double,
        createdAt: Date,
        verdict: String
    ) {
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
        self.durationSec = durationSec
        self.peakDb = peakDb
        self.createdAt = createdAt
        self.verdict = verdict
    }
}

public enum HealthStatus: String, Equatable, Sendable {
    case ok
    case warn
    case error
}

public struct DiagnosticItem: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var status: HealthStatus
    public var summary: String
    public var detail: String
    public var actionLabel: String?
    public var actionPane: String? // Privacy_Accessibility | Privacy_ListenEvent | Sound | reconnect | resync

    public init(
        id: String,
        title: String,
        status: HealthStatus,
        summary: String,
        detail: String,
        actionLabel: String? = nil,
        actionPane: String? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.summary = summary
        self.detail = detail
        self.actionLabel = actionLabel
        self.actionPane = actionPane
    }
}

public struct LogEntry: Equatable, Identifiable, Sendable {
    public let id: UInt64
    public let ts: String
    public let epochMs: Int64
    public let level: String
    public let subsystem: String
    public let msg: String

    public init(id: UInt64, ts: String, epochMs: Int64, level: String, subsystem: String, msg: String) {
        self.id = id
        self.ts = ts
        self.epochMs = epochMs
        self.level = level
        self.subsystem = subsystem
        self.msg = msg
    }
}

public struct InstalledAppInfo: Equatable, Identifiable, Sendable {
    public var id: String { bundleId }
    public let bundleId: String
    public let name: String
    public let path: String
    public let running: Bool

    public init(bundleId: String, name: String, path: String, running: Bool) {
        self.bundleId = bundleId
        self.name = name
        self.path = path
        self.running = running
    }
}
