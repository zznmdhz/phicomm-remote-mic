import Foundation

public enum ConfigStoreError: LocalizedError {
    case invalidSchema(Int)
    case invalidAction(String)
    case profileNotFound(String)
    case buttonNotFound(String)
    case cannotDeleteGlobal
    case irOnlyButton(String)
    case invalidData(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSchema(let v): return "不支持的配置文件版本: \(v)"
        case .invalidAction(let m): return "动作配置无效: \(m)"
        case .profileNotFound(let id): return "方案不存在: \(id)"
        case .buttonNotFound(let id): return "未知按键: \(id)"
        case .cannotDeleteGlobal: return "全局默认方案不可删除"
        case .irOnlyButton(let label): return "\(label) 仅支持红外发射，无法配置蓝牙映射"
        case .invalidData(let m): return m
        }
    }
}

public final class ConfigStore {
    public static let schemaVersion = 2

    public static let validActionTypes: Set<String> = [
        "passthrough", "disabled", "key", "media", "text", "mouse",
        "app_launch", "url", "script", "hermes", "macro", "switch_profile",
    ]
    public static let validMods: Set<String> = ["cmd", "ctrl", "opt", "shift"]
    public static let validMediaControls: Set<String> = [
        "play_pause", "next", "prev", "vol_up", "vol_down", "mute",
        "brightness_up", "brightness_down", "mission_control", "lock_screen", "screenshot_area",
    ]
    public static let validHermesCommands: Set<String> = [
        "session.prev", "session.next", "session.new", "draft.clear",
        "reply.stop", "queue.steer", "palette.open", "send", "newline",
    ]
    public static let hermesCommandLabels: [String: String] = [
        "session.prev": "上一个对话",
        "session.next": "下一个对话",
        "session.new": "新建对话",
        "draft.clear": "清空未发送草稿",
        "reply.stop": "停止当前回复",
        "queue.steer": "引导最新排队消息",
        "palette.open": "打开命令面板",
        "send": "发送消息",
        "newline": "换行",
    ]

    public let profilesURL: URL
    public let micConfigURL: URL
    public let backupsDir: URL

    private let lock = NSRecursiveLock()
    private var profilesConfig: ProfilesConfig
    private var micConfig: MicConfig
    private let logHandler: ((String, String) -> Void)?
    private var profileChangeListeners: [(String) -> Void] = []

    public func addProfilesChangeListener(_ listener: @escaping (String) -> Void) {
        lock.lock()
        profileChangeListeners.append(listener)
        lock.unlock()
    }

    private func notifyProfilesChanged(_ reason: String) {
        lock.lock()
        let listeners = profileChangeListeners
        lock.unlock()
        for cb in listeners {
            cb(reason)
        }
    }

    public init(
        profilesURL: URL = N1Paths.profilesPath,
        micConfigURL: URL = N1Paths.configPath,
        backupsDir: URL = N1Paths.backupsDir,
        logHandler: ((String, String) -> Void)? = nil
    ) {
        self.profilesURL = profilesURL
        self.micConfigURL = micConfigURL
        self.backupsDir = backupsDir
        self.logHandler = logHandler
        self.profilesConfig = ConfigStore.defaultProfilesConfig()
        self.micConfig = MicConfig()
        loadAll()
    }

    // MARK: - Defaults & Presets

    public static func defaultButtons() -> [String: ButtonSpec] {
        let specs: [(String, String, String, UInt32?, UInt32?, String, Bool, Bool, String?)] = [
            ("power", "OTT 电源", "电源", 7, 0x66, "bt", true, false, nil),
            ("power_tv", "TV 电源", "电源", nil, nil, "ir_only", false, false, "仅红外学习按键，不发送蓝牙 HID 报告"),
            ("up", "方向上", "方向环", 7, 0x52, "bt", true, false, nil),
            ("down", "方向下", "方向环", 7, 0x51, "bt", true, false, nil),
            ("left", "方向左", "方向环", 7, 0x50, "bt", true, false, nil),
            ("right", "方向右", "方向环", 7, 0x4F, "bt", true, false, nil),
            ("ok", "确认 / OK", "方向环", 7, 0x28, "bt", true, false, nil),
            ("back", "返回", "功能键", 12, 0x224, "bt", true, false, nil),
            ("voice", "语音键", "功能键", 7, 0x3E, "bt", true, true, nil),
            ("volup", "音量加", "音量键", 12, 0xE9, "bt", true, false, nil),
            ("home", "主页", "功能键", 12, 0x223, "bt", true, false, nil),
            ("menu", "菜单", "功能键", 12, 0x40, "bt", true, false, nil),
            ("voldown", "音量减", "音量键", 12, 0xEA, "bt", true, false, nil),
        ]
        var dict: [String: ButtonSpec] = [:]
        for (id, label, group, page, usage, kind, observed, voiceProt, note) in specs {
            let hidStr: String? = (page != nil && usage != nil) ? formatHIDCode(page: page!, usage: usage!) : nil
            let code: UInt64? = (page != nil && usage != nil) ? hidUsageCode(page: page!, usage: usage!) : nil
            dict[id] = ButtonSpec(
                id: id,
                label: label,
                group: group,
                kind: kind,
                hid: hidStr,
                page: page,
                usage: usage,
                usageCode: code,
                observed: observed,
                voiceProtected: voiceProt,
                note: note
            )
        }
        return dict
    }

    public static func presetProfile(for presetId: String) -> Profile? {
        switch presetId {
        case "global_default":
            return Profile(
                id: "global_default",
                name: "全局默认",
                description: "保留遥控器原生方向与音量键行为，适合日常通用控制",
                isGlobal: false,
                enabled: true,
                matchBundleIds: [],
                bindings: [:]
            )
        case "hermes":
            return Profile(
                id: "hermes",
                name: "Hermes 助手",
                description: "专为 Hermes 桌面端优化：上下切会话、左右退格/换行、返回清草稿、菜单引导排队",
                isGlobal: false,
                enabled: true,
                matchBundleIds: ["com.nousresearch.hermes"],
                bindings: [
                    "up": KeyBinding(tap: .hermes("session.prev", label: "上一个对话"), holdRepeat: true),
                    "down": KeyBinding(tap: .hermes("session.next", label: "下一个对话"), holdRepeat: true),
                    "left": KeyBinding(tap: .key(51, mods: [], label: "退格"), holdRepeat: true),
                    "right": KeyBinding(tap: .hermes("newline", label: "换行"), holdRepeat: false),
                    "ok": KeyBinding(tap: .hermes("send", label: "发送消息"), holdRepeat: false),
                    "home": KeyBinding(tap: .hermes("session.new", label: "新建对话"), holdRepeat: false),
                    "back": KeyBinding(tap: .hermes("draft.clear", label: "清空未发送草稿"), holdRepeat: false),
                    "menu": KeyBinding(
                        tap: .hermes("queue.steer", label: "引导最新排队消息"),
                        longPress: .hermes("palette.open", label: "打开命令面板"),
                        holdRepeat: false
                    ),
                    "volup": KeyBinding(tap: .key(8, mods: ["cmd"], label: "复制"), holdRepeat: false),
                    "voldown": KeyBinding(tap: .key(9, mods: ["cmd"], label: "粘贴"), holdRepeat: false),
                    "power": KeyBinding(tap: .hermes("reply.stop", label: "停止当前回复"), holdRepeat: false),
                ]
            )
        case "media_control":
            return Profile(
                id: "media_control",
                name: "媒体播放",
                description: "适用于 IINA / QuickTime / Spotify / 音乐：播放暂停、快进快退、音量与静音",
                isGlobal: false,
                enabled: true,
                matchBundleIds: [
                    "com.colliderli.iina",
                    "com.apple.QuickTimePlayerX",
                    "com.spotify.client",
                    "com.apple.Music",
                ],
                bindings: [
                    "ok": KeyBinding(tap: .media("play_pause", label: "播放 / 暂停")),
                    "left": KeyBinding(tap: .key(123, label: "快退"), holdRepeat: true),
                    "right": KeyBinding(tap: .key(124, label: "快进"), holdRepeat: true),
                    "up": KeyBinding(tap: .media("vol_up", label: "音量加"), holdRepeat: true),
                    "down": KeyBinding(tap: .media("vol_down", label: "音量减"), holdRepeat: true),
                    "volup": KeyBinding(tap: .media("vol_up", label: "音量加"), holdRepeat: true),
                    "voldown": KeyBinding(tap: .media("vol_down", label: "音量减"), holdRepeat: true),
                    "menu": KeyBinding(tap: .media("mute", label: "静音")),
                    "home": KeyBinding(tap: .key(3, label: "全屏 (F)")),
                    "back": KeyBinding(tap: .key(53, label: "Esc")),
                    "power": KeyBinding(
                        tap: .media("play_pause", label: "播放 / 暂停"),
                        longPress: .media("lock_screen", label: "锁屏")
                    ),
                ]
            )
        case "presentation":
            return Profile(
                id: "presentation",
                name: "演讲翻页",
                description: "适用于 Keynote / PowerPoint / 预览：上下页、黑屏与退出演示",
                isGlobal: false,
                enabled: true,
                matchBundleIds: [
                    "com.apple.iWork.Keynote",
                    "com.microsoft.Powerpoint",
                    "com.apple.Preview",
                ],
                bindings: [
                    "right": KeyBinding(tap: .key(124, label: "下一页")),
                    "down": KeyBinding(tap: .key(124, label: "下一页")),
                    "ok": KeyBinding(tap: .key(49, label: "下一页 (空格)")),
                    "left": KeyBinding(tap: .key(123, label: "上一页")),
                    "up": KeyBinding(tap: .key(123, label: "上一页")),
                    "menu": KeyBinding(tap: .key(11, label: "黑屏 (B)")),
                    "back": KeyBinding(tap: .key(53, label: "退出演示 (Esc)")),
                    "home": KeyBinding(tap: .key(35, mods: ["cmd", "opt"], label: "开始播放")),
                ]
            )
        case "browser_reading":
            return Profile(
                id: "browser_reading",
                name: "浏览器阅读",
                description: "适用于 Chrome / Arc / Safari：平滑滚屏、前进后退、切换与关闭标签页",
                isGlobal: false,
                enabled: true,
                matchBundleIds: [
                    "com.google.Chrome",
                    "company.thebrowser.Browser",
                    "com.apple.Safari",
                ],
                bindings: [
                    "up": KeyBinding(tap: .mouseScroll(dx: 0, dy: 5, label: "向上滚动"), holdRepeat: true),
                    "down": KeyBinding(tap: .mouseScroll(dx: 0, dy: -5, label: "向下滚动"), holdRepeat: true),
                    "left": KeyBinding(tap: .key(33, mods: ["cmd"], label: "后退 (⌘[)")),
                    "right": KeyBinding(tap: .key(30, mods: ["cmd"], label: "前进 (⌘])")),
                    "ok": KeyBinding(tap: .key(49, label: "向下翻页 (空格)")),
                    "volup": KeyBinding(tap: .key(124, mods: ["cmd", "opt"], label: "下一个标签")),
                    "voldown": KeyBinding(tap: .key(123, mods: ["cmd", "opt"], label: "上一个标签")),
                    "home": KeyBinding(tap: .key(17, mods: ["cmd"], label: "新建标签 (⌘T)")),
                    "back": KeyBinding(tap: .key(13, mods: ["cmd"], label: "关闭标签 (⌘W)")),
                    "menu": KeyBinding(tap: .key(15, mods: ["cmd"], label: "刷新 (⌘R)")),
                ]
            )
        default:
            return nil
        }
    }

    public static func allPresets() -> [PresetInfo] {
        let ids = ["global_default", "hermes", "media_control", "presentation", "browser_reading"]
        return ids.compactMap { pid in
            guard let prof = presetProfile(for: pid) else { return nil }
            return PresetInfo(
                id: pid,
                name: prof.name,
                description: prof.description,
                matchBundleIds: prof.matchBundleIds,
                bindingCount: prof.bindings.count
            )
        }
    }

    public static func defaultProfilesConfig() -> ProfilesConfig {
        let global = Profile(
            id: "global",
            name: "全局默认",
            description: "所有未匹配专属方案的应用默认使用此配置",
            isGlobal: true,
            enabled: true,
            matchBundleIds: [],
            bindings: [:]
        )
        let hermes = presetProfile(for: "hermes")!
        return ProfilesConfig(
            schema: schemaVersion,
            activeOverrideProfileId: nil,
            settings: GlobalSettings(),
            buttons: defaultButtons(),
            profiles: [global, hermes]
        )
    }

    // MARK: - Persistence

    private func loadAll() {
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        if fm.fileExists(atPath: profilesURL.path) {
            do {
                let data = try Data(contentsOf: profilesURL)
                let decoded = try JSONDecoder().decode(ProfilesConfig.self, from: data)
                self.profilesConfig = try normalizeProfilesConfig(decoded)
            } catch {
                logHandler?("WARN", "profiles.json 加载失败，使用默认并备份: \(error.localizedDescription)")
                backupFile(profilesURL, tag: "corrupt-profiles")
                self.profilesConfig = ConfigStore.defaultProfilesConfig()
                try? saveProfilesLocked()
            }
        } else {
            self.profilesConfig = ConfigStore.defaultProfilesConfig()
            try? saveProfilesLocked()
        }

        if fm.fileExists(atPath: micConfigURL.path) {
            do {
                let data = try Data(contentsOf: micConfigURL)
                self.micConfig = try JSONDecoder().decode(MicConfig.self, from: data)
            } catch {
                logHandler?("WARN", "config.json 加载失败，使用默认: \(error.localizedDescription)")
                self.micConfig = MicConfig()
            }
        } else {
            self.micConfig = MicConfig()
            try? saveMicConfigLocked()
        }
    }

    private func atomicWrite(data: Data, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        try data.write(to: tmp, options: .atomic)
        _ = try fm.replaceItemAt(url, withItemAt: tmp)
    }

    private func saveProfilesLocked() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profilesConfig)
        try atomicWrite(data: data, to: profilesURL)
    }

    private func saveMicConfigLocked() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(micConfig)
        try atomicWrite(data: data, to: micConfigURL)
    }

    private func backupFile(_ url: URL, tag: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        try? fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let dst = backupsDir.appendingPathComponent("\(tag)-\(formatter.string(from: Date()))-\(url.lastPathComponent)")
        try? fm.copyItem(at: url, to: dst)
    }

    // MARK: - Validation

    public static func validateAction(_ raw: ActionSpec, depth: Int = 0) throws -> ActionSpec {
        guard validActionTypes.contains(raw.type) else {
            throw ConfigStoreError.invalidAction("不支持的类型 \(raw.type)")
        }
        var out = raw
        if let l = out.label {
            let trimmed = l.trimmingCharacters(in: .whitespacesAndNewlines)
            out.label = trimmed.isEmpty ? nil : String(trimmed.prefix(60))
        }
        switch out.type {
        case "passthrough", "disabled":
            out.label = out.label ?? (out.type == "passthrough" ? "保持原始行为" : "禁用按键")
        case "key":
            guard let kc = out.keycode, (0...127).contains(kc) else {
                throw ConfigStoreError.invalidAction("快捷键 keycode 必须在 0–127 之间")
            }
            let rawMods = Set((out.mods ?? []).filter { validMods.contains($0) })
            out.mods = ["ctrl", "opt", "shift", "cmd"].filter { rawMods.contains($0) }
            out.label = out.label ?? "键码 \(kc)"
        case "media":
            guard let ctrl = out.control, validMediaControls.contains(ctrl) else {
                throw ConfigStoreError.invalidAction("不支持的媒体控制")
            }
        case "text":
            let t = out.text ?? ""
            guard t.count <= 2000 else {
                throw ConfigStoreError.invalidAction("文本片段超过 2000 字符")
            }
            out.text = t
        case "mouse":
            let act = out.action ?? "scroll"
            guard ["scroll", "click", "right_click", "double_click"].contains(act) else {
                throw ConfigStoreError.invalidAction("不支持的鼠标动作 \(act)")
            }
            out.action = act
            if act == "scroll" {
                out.dx = max(-50, min(50, out.dx ?? 0))
                out.dy = max(-50, min(50, out.dy ?? -4))
            }
        case "app_launch":
            let bid = (out.bundleId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (out.appName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bid.isEmpty || !name.isEmpty else {
                throw ConfigStoreError.invalidAction("打开应用需提供 Bundle ID 或名称")
            }
            out.bundleId = bid.isEmpty ? nil : String(bid.prefix(160))
            out.appName = name.isEmpty ? nil : String(name.prefix(120))
        case "url":
            let u = (out.url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard u.hasPrefix("https://") || u.hasPrefix("http://") || u.hasPrefix("file://") else {
                throw ConfigStoreError.invalidAction("URL 需以 https://、http:// 或 file:// 开头")
            }
            out.url = String(u.prefix(1000))
        case "script":
            let k = out.kind ?? "applescript"
            guard ["applescript", "shortcut", "shell"].contains(k) else {
                throw ConfigStoreError.invalidAction("不支持的脚本类型 \(k)")
            }
            let code = (out.code ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !code.isEmpty, code.count <= 4000 else {
                throw ConfigStoreError.invalidAction("脚本内容不能为空且不超过 4000 字符")
            }
            out.kind = k
            out.code = code
        case "hermes":
            guard let cmd = out.cmd, validHermesCommands.contains(cmd) else {
                throw ConfigStoreError.invalidAction("不支持的 Hermes 动作")
            }
            out.label = out.label ?? hermesCommandLabels[cmd] ?? cmd
        case "macro":
            guard depth == 0 else {
                throw ConfigStoreError.invalidAction("宏不支持嵌套")
            }
            guard let steps = out.steps, (1...16).contains(steps.count) else {
                throw ConfigStoreError.invalidAction("宏步骤数需在 1–16 之间")
            }
            out.steps = try steps.map { step in
                MacroStep(
                    action: try validateAction(step.action, depth: depth + 1),
                    delayMs: max(0, min(5000, step.delayMs))
                )
            }
        case "switch_profile":
            if let pid = out.profileId?.trimmingCharacters(in: .whitespacesAndNewlines), !pid.isEmpty {
                out.profileId = pid
            } else {
                out.profileId = nil
            }
        default:
            break
        }
        return out
    }

    public static func validateBinding(_ binding: KeyBinding) throws -> KeyBinding {
        var out = KeyBinding(holdRepeat: binding.holdRepeat)
        if let tap = binding.tap {
            out.tap = try validateAction(tap)
        }
        if let lp = binding.longPress {
            let v = try validateAction(lp)
            if v.type != "passthrough" { out.longPress = v }
        }
        if let dt = binding.doubleTap {
            let v = try validateAction(dt)
            if v.type != "passthrough" { out.doubleTap = v }
        }
        return out
    }

    private func normalizeProfilesConfig(_ raw: ProfilesConfig) throws -> ProfilesConfig {
        guard raw.schema == ConfigStore.schemaVersion else {
            throw ConfigStoreError.invalidSchema(raw.schema)
        }
        var cfg = raw
        cfg.settings.longPressMs = max(200, min(2000, cfg.settings.longPressMs))
        cfg.settings.doubleTapMs = max(120, min(800, cfg.settings.doubleTapMs))
        cfg.settings.repeatDelayMs = max(120, min(1500, cfg.settings.repeatDelayMs))
        cfg.settings.repeatIntervalMs = max(30, min(500, cfg.settings.repeatIntervalMs))

        var buttons = ConfigStore.defaultButtons()
        for (bid, incoming) in cfg.buttons {
            if var base = buttons[bid] {
                if !incoming.label.isEmpty { base.label = incoming.label }
                if let p = incoming.page, let u = incoming.usage {
                    base.page = p
                    base.usage = u
                    base.usageCode = hidUsageCode(page: p, usage: u)
                    base.hid = formatHIDCode(page: p, usage: u)
                }
                base.observed = incoming.observed
                buttons[bid] = base
            } else {
                buttons[bid] = incoming
            }
        }
        cfg.buttons = buttons

        var cleanProfiles: [Profile] = []
        var seen: Set<String> = []
        var hasGlobal = false
        for var prof in cfg.profiles {
            let pid = sanitizeProfileId(prof.id)
            if seen.contains(pid) { continue }
            seen.insert(pid)
            prof.id = pid
            if pid == "global" { prof.isGlobal = true }
            if prof.isGlobal {
                hasGlobal = true
                prof.enabled = true
                prof.matchBundleIds = []
            } else {
                var dedup: [String] = []
                for b in prof.matchBundleIds {
                    let t = b.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty && !dedup.contains(t) { dedup.append(t) }
                }
                prof.matchBundleIds = dedup
            }
            var cleanBindings: [String: KeyBinding] = [:]
            for (bid, b) in prof.bindings where buttons[bid] != nil {
                let vb = try ConfigStore.validateBinding(b)
                if !vb.isEmptyOrDefault {
                    cleanBindings[bid] = vb
                }
            }
            prof.bindings = cleanBindings
            cleanProfiles.append(prof)
        }

        if !hasGlobal {
            cleanProfiles.insert(
                Profile(
                    id: "global",
                    name: "全局默认",
                    description: "所有未匹配专属方案的应用默认使用此配置",
                    isGlobal: true,
                    enabled: true
                ),
                at: 0
            )
            seen.insert("global")
        }
        cfg.profiles = cleanProfiles
        if let ov = cfg.activeOverrideProfileId, !seen.contains(ov) {
            cfg.activeOverrideProfileId = nil
        }
        return cfg
    }

    private func sanitizeProfileId(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowed = lower.map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-")) ? ch : "_"
        }
        let collapsed = String(allowed).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return collapsed.isEmpty ? "profile_\(UUID().uuidString.prefix(6).lowercased())" : String(collapsed.prefix(48))
    }

    // MARK: - MicConfig Accessors

    public func getMicConfig() -> MicConfig {
        lock.lock()
        defer { lock.unlock() }
        return micConfig
    }

    @discardableResult
    public func updateMicConfig(_ mutate: (inout MicConfig) -> Void) throws -> MicConfig {
        lock.lock()
        defer { lock.unlock() }
        var next = micConfig
        mutate(&next)
        next.releaseDelaySec = max(0.2, min(2.0, next.releaseDelaySec))
        next.vadRmsThreshold = max(50, min(5000, next.vadRmsThreshold))
        micConfig = next
        try saveMicConfigLocked()
        return micConfig
    }

    @discardableResult
    public func updateMicConfig(_ nextConfig: MicConfig) throws -> MicConfig {
        try updateMicConfig { $0 = nextConfig }
    }

    // MARK: - ProfilesConfig Accessors & Mutations

    public func getProfilesConfig() -> ProfilesConfig {
        lock.lock()
        defer { lock.unlock() }
        return profilesConfig
    }

    public func getSettings() -> GlobalSettings {
        lock.lock()
        defer { lock.unlock() }
        return profilesConfig.settings
    }

    @discardableResult
    public func updateSettings(_ mutate: (inout GlobalSettings) -> Void) throws -> GlobalSettings {
        let updated: GlobalSettings = try {
            lock.lock()
            defer { lock.unlock() }
            var candidate = profilesConfig
            mutate(&candidate.settings)
            profilesConfig = try normalizeProfilesConfig(candidate)
            try saveProfilesLocked()
            return profilesConfig.settings
        }()
        notifyProfilesChanged("settings_updated")
        return updated
    }

    public func listPresets() -> [PresetInfo] {
        ConfigStore.allPresets()
    }

    @discardableResult
    public func createProfile(
        name: String,
        description: String = "",
        matchBundleIds: [String] = [],
        presetId: String? = nil,
        cloneFrom: String? = nil
    ) throws -> Profile {
        lock.lock()
        defer { lock.unlock() }
        let existing = Set(profilesConfig.profiles.map(\.id))
        var newProf: Profile

        if let presetId = presetId, let tpl = ConfigStore.presetProfile(for: presetId) {
            var pid = sanitizeProfileId(presetId)
            if existing.contains(pid) { pid += "_\(UUID().uuidString.prefix(4).lowercased())" }
            newProf = tpl
            newProf.id = pid
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanName.isEmpty { newProf.name = String(cleanName.prefix(48)) }
            if !matchBundleIds.isEmpty { newProf.matchBundleIds = matchBundleIds }
        } else if let cloneId = cloneFrom, let src = profilesConfig.profiles.first(where: { $0.id == cloneId }) {
            var pid = sanitizeProfileId("\(cloneId)_copy")
            if existing.contains(pid) { pid += "_\(UUID().uuidString.prefix(4).lowercased())" }
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            newProf = Profile(
                id: pid,
                name: cleanName.isEmpty ? "\(src.name) 副本" : String(cleanName.prefix(48)),
                description: description.isEmpty ? src.description : description,
                isGlobal: false,
                enabled: true,
                matchBundleIds: matchBundleIds.isEmpty ? src.matchBundleIds : matchBundleIds,
                bindings: src.bindings
            )
        } else {
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty else {
                throw ConfigStoreError.invalidData("请输入方案名称")
            }
            var pid = sanitizeProfileId(cleanName)
            if existing.contains(pid) { pid += "_\(UUID().uuidString.prefix(4).lowercased())" }
            newProf = Profile(
                id: pid,
                name: String(cleanName.prefix(48)),
                description: String(description.prefix(200)),
                isGlobal: false,
                enabled: true,
                matchBundleIds: matchBundleIds,
                bindings: [:]
            )
        }

        var candidate = profilesConfig
        candidate.profiles.append(newProf)
        profilesConfig = try normalizeProfilesConfig(candidate)
        try saveProfilesLocked()
        let result = profilesConfig.profiles.first(where: { $0.id == newProf.id }) ?? newProf
        lock.unlock()
        defer { lock.lock() }
        notifyProfilesChanged("profile_created")
        return result
    }

    @discardableResult
    public func updateProfile(
        id: String,
        name: String? = nil,
        description: String? = nil,
        enabled: Bool? = nil,
        matchBundleIds: [String]? = nil
    ) throws -> Profile {
        lock.lock()
        defer { lock.unlock() }
        var candidate = profilesConfig
        guard let idx = candidate.profiles.firstIndex(where: { $0.id == id }) else {
            throw ConfigStoreError.profileNotFound(id)
        }
        if let n = name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
            candidate.profiles[idx].name = String(n.prefix(48))
        }
        if let d = description {
            candidate.profiles[idx].description = String(d.prefix(200))
        }
        if !candidate.profiles[idx].isGlobal {
            if let e = enabled { candidate.profiles[idx].enabled = e }
            if let bids = matchBundleIds { candidate.profiles[idx].matchBundleIds = bids }
        }
        profilesConfig = try normalizeProfilesConfig(candidate)
        try saveProfilesLocked()
        let result = profilesConfig.profiles[idx]
        lock.unlock()
        defer { lock.lock() }
        notifyProfilesChanged("profile_updated")
        return result
    }

    public func deleteProfile(id: String) throws {
        try {
            lock.lock()
            defer { lock.unlock() }
            guard let target = profilesConfig.profiles.first(where: { $0.id == id }) else {
                throw ConfigStoreError.profileNotFound(id)
            }
            if target.isGlobal { throw ConfigStoreError.cannotDeleteGlobal }
            var candidate = profilesConfig
            candidate.profiles.removeAll { $0.id == id }
            if candidate.activeOverrideProfileId == id {
                candidate.activeOverrideProfileId = nil
            }
            profilesConfig = try normalizeProfilesConfig(candidate)
            try saveProfilesLocked()
        }()
        notifyProfilesChanged("profile_deleted")
    }

    public func setOverrideProfile(id: String?) throws {
        try {
            lock.lock()
            defer { lock.unlock() }
            if let pid = id, !profilesConfig.profiles.contains(where: { $0.id == pid }) {
                throw ConfigStoreError.profileNotFound(pid)
            }
            profilesConfig.activeOverrideProfileId = id
            try saveProfilesLocked()
        }()
        notifyProfilesChanged("override_changed")
    }

    public func updateBinding(profileId: String, buttonId: String, binding: KeyBinding?) throws {
        try {
            lock.lock()
            defer { lock.unlock() }
            guard let btn = profilesConfig.buttons[buttonId] else {
                throw ConfigStoreError.buttonNotFound(buttonId)
            }
            if btn.kind == "ir_only" {
                throw ConfigStoreError.irOnlyButton(btn.label)
            }
            var candidate = profilesConfig
            guard let idx = candidate.profiles.firstIndex(where: { $0.id == profileId }) else {
                throw ConfigStoreError.profileNotFound(profileId)
            }
            if let b = binding {
                let vb = try ConfigStore.validateBinding(b)
                if vb.isEmptyOrDefault {
                    candidate.profiles[idx].bindings.removeValue(forKey: buttonId)
                } else {
                    candidate.profiles[idx].bindings[buttonId] = vb
                }
            } else {
                candidate.profiles[idx].bindings.removeValue(forKey: buttonId)
            }
            profilesConfig = try normalizeProfilesConfig(candidate)
            try saveProfilesLocked()
        }()
        notifyProfilesChanged("binding_updated")
    }

    @discardableResult
    public func updateButtonHID(buttonId: String, page: UInt32, usage: UInt32) throws -> ButtonSpec {
        guard (page == 7 && (4...255).contains(usage)) || (page == 12 && (1...1023).contains(usage)) else {
            throw ConfigStoreError.invalidData("无效的 HID 键码")
        }
        let updated: ButtonSpec = try {
            lock.lock()
            defer { lock.unlock() }
            var candidate = profilesConfig
            guard var btn = candidate.buttons[buttonId] else {
                throw ConfigStoreError.buttonNotFound(buttonId)
            }
            btn.page = page
            btn.usage = usage
            btn.usageCode = hidUsageCode(page: page, usage: usage)
            btn.hid = formatHIDCode(page: page, usage: usage)
            btn.observed = true
            btn.kind = "bt"
            candidate.buttons[buttonId] = btn
            profilesConfig = try normalizeProfilesConfig(candidate)
            try saveProfilesLocked()
            return profilesConfig.buttons[buttonId]!
        }()
        notifyProfilesChanged("button_learned")
        return updated
    }

    public func findButtonId(page: UInt32, usage: UInt32) -> String? {
        let code = hidUsageCode(page: page, usage: usage)
        lock.lock()
        defer { lock.unlock() }
        for (bid, btn) in profilesConfig.buttons {
            if btn.usageCode == code { return bid }
        }
        return nil
    }

    // MARK: - Export / Import / Reset

    public func exportProfilesData() throws -> Data {
        lock.lock()
        let snapshot = profilesConfig
        lock.unlock()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot)
    }

    @discardableResult
    public func importProfilesData(_ data: Data, merge: Bool = false) throws -> ProfilesConfig {
        let incoming = try JSONDecoder().decode(ProfilesConfig.self, from: data)
        let updated: ProfilesConfig = try {
            lock.lock()
            defer { lock.unlock() }
            backupFile(profilesURL, tag: "before-import")
            if merge {
                var candidate = profilesConfig
                let normalizedIncoming = try normalizeProfilesConfig(incoming)
                for prof in normalizedIncoming.profiles {
                    if let idx = candidate.profiles.firstIndex(where: { $0.id == prof.id }) {
                        candidate.profiles[idx] = prof
                    } else {
                        candidate.profiles.append(prof)
                    }
                }
                candidate.settings = normalizedIncoming.settings
                profilesConfig = try normalizeProfilesConfig(candidate)
            } else {
                profilesConfig = try normalizeProfilesConfig(incoming)
            }
            try saveProfilesLocked()
            return profilesConfig
        }()
        notifyProfilesChanged("config_imported")
        return updated
    }

    @discardableResult
    public func resetFactory() throws -> ProfilesConfig {
        let updated: ProfilesConfig = try {
            lock.lock()
            defer { lock.unlock() }
            backupFile(profilesURL, tag: "before-reset")
            profilesConfig = ConfigStore.defaultProfilesConfig()
            try saveProfilesLocked()
            return profilesConfig
        }()
        notifyProfilesChanged("factory_reset")
        return updated
    }
}
