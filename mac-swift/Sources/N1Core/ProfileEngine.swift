import AppKit
import Foundation

public final class ProfileEngine {
    public let store: ConfigStore

    private let lock = NSRecursiveLock()
    private var bundleId: String?
    private var appName: String?
    private var frontmostPid: pid_t?
    private var changeListeners: [(FocusState) -> Void] = []
    private var appsCache: (timestamp: Date, items: [InstalledAppInfo])?
    private let logHandler: ((String, String) -> Void)?

    public init(store: ConfigStore, logHandler: ((String, String) -> Void)? = nil) {
        self.store = store
        self.logHandler = logHandler
        self.store.addProfilesChangeListener { [weak self] reason in
            self?.notifyListeners(reason: reason)
        }
    }

    public func addChangeListener(_ listener: @escaping (FocusState) -> Void) {
        lock.lock()
        changeListeners.append(listener)
        lock.unlock()
    }

    private func notifyListeners(reason: String) {
        let state = focusState()
        lock.lock()
        let listeners = changeListeners
        lock.unlock()
        for cb in listeners {
            cb(state)
        }
    }

    @discardableResult
    public func updateFocus(bundleId: String?, appName: String? = nil, pid: pid_t? = nil) -> Bool {
        var changed = false
        let prevActive: String
        let nextActive: String

        lock.lock()
        prevActive = resolveActiveProfileId()
        let cleanBid = (bundleId?.isEmpty == false) ? bundleId : nil
        let cleanName = (appName?.isEmpty == false) ? appName : nil
        if cleanBid != self.bundleId || cleanName != self.appName || pid != self.frontmostPid {
            self.bundleId = cleanBid
            self.appName = cleanName
            self.frontmostPid = pid
            changed = true
        }
        nextActive = resolveActiveProfileId()
        lock.unlock()

        if changed {
            if nextActive != prevActive {
                logHandler?("INFO", "焦点切换: \(cleanName ?? cleanBid ?? "unknown") -> 方案 \(nextActive)")
            }
            notifyListeners(reason: "focus")
        }
        return changed
    }

    public func notifyConfigUpdated(reason: String = "config") {
        notifyListeners(reason: reason)
    }

    public func resolveActiveProfileId() -> String {
        let cfg = store.getProfilesConfig()
        if let overrideId = cfg.activeOverrideProfileId,
           cfg.profiles.contains(where: { $0.id == overrideId && $0.enabled }) {
            return overrideId
        }
        lock.lock()
        let currentBid = bundleId
        lock.unlock()

        if let bid = currentBid {
            for prof in cfg.profiles where !prof.isGlobal && prof.enabled {
                if prof.matchBundleIds.contains(bid) {
                    return prof.id
                }
            }
        }
        if let global = cfg.profiles.first(where: { $0.isGlobal }) {
            return global.id
        }
        return cfg.profiles.first?.id ?? "global"
    }

    public func focusState() -> FocusState {
        let cfg = store.getProfilesConfig()
        let activeId = resolveActiveProfileId()
        let activeName = cfg.profiles.first(where: { $0.id == activeId })?.name ?? "全局默认"
        lock.lock()
        let bid = bundleId
        let name = appName
        let pid = frontmostPid
        lock.unlock()
        return FocusState(
            bundleId: bid,
            appName: name,
            pid: pid,
            activeProfileId: activeId,
            activeProfileName: activeName,
            overrideProfileId: cfg.activeOverrideProfileId
        )
    }

    public func effectiveBinding(buttonId: String, profileId: String? = nil) -> EffectiveBinding {
        let cfg = store.getProfilesConfig()
        let pid = profileId ?? resolveActiveProfileId()
        let target = cfg.profiles.first(where: { $0.id == pid })
        let global = cfg.profiles.first(where: { $0.isGlobal }) ?? cfg.profiles.first

        if let t = target, let b = t.bindings[buttonId] {
            return EffectiveBinding(
                buttonId: buttonId,
                tap: b.tap ?? .passthrough(),
                longPress: b.longPress,
                doubleTap: b.doubleTap,
                holdRepeat: b.holdRepeat,
                inherited: false,
                sourceProfileId: t.id
            )
        }
        if let g = global, let b = g.bindings[buttonId] {
            return EffectiveBinding(
                buttonId: buttonId,
                tap: b.tap ?? .passthrough(),
                longPress: b.longPress,
                doubleTap: b.doubleTap,
                holdRepeat: b.holdRepeat,
                inherited: target != nil && target?.id != g.id,
                sourceProfileId: g.id
            )
        }
        return EffectiveBinding(
            buttonId: buttonId,
            tap: .passthrough(),
            longPress: nil,
            doubleTap: nil,
            holdRepeat: false,
            inherited: target != nil && target?.id != (global?.id ?? "global"),
            sourceProfileId: global?.id ?? "global"
        )
    }

    public func computeHidUtilMap(
        dictationMode: DictationMode,
        hotkeyKeycode: Int,
        dictationEnabled: Bool,
        hidReady: Bool = true
    ) -> [UInt64: UInt64] {
        let cfg = store.getProfilesConfig()
        let activeId = resolveActiveProfileId()
        var mapping: [UInt64: UInt64] = [:]

        for (bid, btn) in cfg.buttons {
            guard btn.kind == "bt", let src = btn.usageCode else { continue }
            if bid == VoiceButtonID {
                if dictationEnabled {
                    switch dictationMode {
                    case .hardwareRemap:
                        if let dst = MacKeycodeToHIDUsage[hotkeyKeycode] {
                            mapping[src] = dst
                        }
                    case .hidEventHotkey:
                        if hidReady {
                            mapping[src] = HIDNoopUsage
                        }
                    case .compatF5Hotkey:
                        break
                    }
                } else if !cfg.settings.protectVoiceKey && hidReady {
                    let eff = effectiveBinding(buttonId: bid, profileId: activeId)
                    if eff.isCustom { mapping[src] = HIDNoopUsage }
                }
                continue
            }

            guard hidReady else { continue }
            let eff = effectiveBinding(buttonId: bid, profileId: activeId)
            if eff.isCustom {
                mapping[src] = HIDNoopUsage
            }
        }
        return mapping
    }

    @discardableResult
    public func cycleOverrideProfile(targetProfileId: String? = nil) -> FocusState {
        let cfg = store.getProfilesConfig()
        if let target = targetProfileId {
            if target == "__auto__" {
                try? store.setOverrideProfile(id: nil)
            } else {
                try? store.setOverrideProfile(id: target)
            }
        } else {
            let enabledIds = cfg.profiles.filter(\.enabled).map(\.id)
            if let cur = cfg.activeOverrideProfileId, let idx = enabledIds.firstIndex(of: cur) {
                let next: String? = (idx + 1 < enabledIds.count) ? enabledIds[idx + 1] : nil
                try? store.setOverrideProfile(id: next)
            } else {
                try? store.setOverrideProfile(id: enabledIds.first)
            }
        }
        notifyListeners(reason: "switch_profile")
        return focusState()
    }

    public func listMacOSApps() -> [InstalledAppInfo] {
        lock.lock()
        if let cached = appsCache, Date().timeIntervalSince(cached.timestamp) < 30.0 {
            let items = cached.items
            lock.unlock()
            return items
        }
        lock.unlock()

        var byBundle: [String: InstalledAppInfo] = [:]
        let fm = FileManager.default
        let dirs = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]

        for dir in dirs {
            guard let contents = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for entry in contents where entry.pathExtension == "app" {
                let plistURL = entry.appendingPathComponent("Contents/Info.plist")
                guard let data = try? Data(contentsOf: plistURL),
                      let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                      let bid = plist["CFBundleIdentifier"] as? String,
                      !bid.isEmpty else { continue }
                let displayName = (plist["CFBundleDisplayName"] as? String)
                    ?? (plist["CFBundleName"] as? String)
                    ?? entry.deletingPathExtension().lastPathComponent
                byBundle[bid] = InstalledAppInfo(
                    bundleId: bid,
                    name: displayName,
                    path: entry.path,
                    running: false
                )
            }
        }

        for app in NSWorkspace.shared.runningApplications {
            guard let bid = app.bundleIdentifier, !bid.isEmpty else { continue }
            let name = app.localizedName ?? bid
            if let existing = byBundle[bid] {
                byBundle[bid] = InstalledAppInfo(
                    bundleId: bid,
                    name: existing.name,
                    path: existing.path,
                    running: true
                )
            } else if app.activationPolicy == .regular {
                byBundle[bid] = InstalledAppInfo(
                    bundleId: bid,
                    name: name,
                    path: app.bundleURL?.path ?? "",
                    running: true
                )
            }
        }

        let sorted = byBundle.values.sorted { a, b in
            if a.running != b.running { return a.running && !b.running }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        lock.lock()
        appsCache = (Date(), sorted)
        lock.unlock()
        return sorted
    }
}
