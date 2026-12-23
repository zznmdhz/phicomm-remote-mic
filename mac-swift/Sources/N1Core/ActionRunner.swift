import AppKit
import CoreGraphics
import Foundation

public final class ActionRunner {
    public static let hermesActions: [String: (keycode: Int, mods: [String], label: String)] = [
        "session.prev": (64, ["cmd", "ctrl", "opt", "shift"], "上一个对话"),
        "session.next": (79, ["cmd", "ctrl", "opt", "shift"], "下一个对话"),
        "draft.clear": (80, ["cmd", "ctrl", "opt", "shift"], "清空未发送草稿"),
        "queue.steer": (90, ["cmd", "ctrl", "opt", "shift"], "引导最新排队消息"),
        "palette.open": (106, ["cmd", "ctrl", "opt", "shift"], "打开命令面板"),
        "session.new": (45, ["cmd"], "新建对话"),
        "reply.stop": (53, [], "停止当前回复"),
        "send": (36, [], "发送消息"),
        "newline": (36, ["shift"], "换行"),
    ]

    public static let nxMediaKeytypes: [String: Int32] = [
        "vol_up": 0,          // NX_KEYTYPE_SOUND_UP
        "vol_down": 1,        // NX_KEYTYPE_SOUND_DOWN
        "brightness_up": 2,   // NX_KEYTYPE_BRIGHTNESS_UP
        "brightness_down": 3, // NX_KEYTYPE_BRIGHTNESS_DOWN
        "mute": 7,            // NX_KEYTYPE_MUTE
        "play_pause": 16,     // NX_KEYTYPE_PLAY
        "next": 17,           // NX_KEYTYPE_NEXT
        "prev": 18,           // NX_KEYTYPE_PREVIOUS
    ]

    private weak var profileEngine: ProfileEngine?
    private let isDictatingProvider: () -> Bool
    private let logHandler: ((String, String) -> Void)?
    private let execQueue = DispatchQueue(label: "com.mini.phicomm.remotemic.actions", qos: .userInteractive, attributes: .concurrent)

    public init(
        profileEngine: ProfileEngine? = nil,
        isDictating: @escaping () -> Bool = { false },
        logHandler: ((String, String) -> Void)? = nil
    ) {
        self.profileEngine = profileEngine
        self.isDictatingProvider = isDictating
        self.logHandler = logHandler
    }

    public func canPostEvents() -> Bool {
        CGPreflightPostEventAccess()
    }

    @discardableResult
    public func testAction(_ action: ActionSpec) -> ActionResult {
        execute(action, targetPid: nil, dryRun: false)
    }

    @discardableResult
    public func execute(_ action: ActionSpec?, targetPid: pid_t? = nil, dryRun: Bool = false) -> ActionResult {
        guard let action = action else {
            return ActionResult(ok: true, label: "无动作", detail: "noop")
        }
        let label = action.displayLabel
        if action.type == "passthrough" {
            return ActionResult(ok: true, label: label, detail: "原始按键直通")
        }
        if action.type == "disabled" {
            return ActionResult(ok: true, label: label, detail: "按键已禁用")
        }
        if dryRun {
            return ActionResult(ok: true, label: label, detail: "dry_run:\(action.type)")
        }

        switch action.type {
        case "key":
            guard let kc = action.keycode else {
                return ActionResult(ok: false, label: label, detail: "missing_keycode")
            }
            let ok = postKey(keycode: kc, mods: action.mods ?? [], targetPid: targetPid)
            return ActionResult(ok: ok, label: label, detail: ok ? "ok" : "post_failed_or_dictating")

        case "hermes":
            guard let cmd = action.cmd, let spec = ActionRunner.hermesActions[cmd] else {
                return ActionResult(ok: false, label: label, detail: "unknown_hermes_cmd")
            }
            let ok = postKey(keycode: spec.keycode, mods: spec.mods, targetPid: targetPid)
            return ActionResult(ok: ok, label: label.isEmpty ? spec.label : label, detail: ok ? "ok" : "post_failed")

        case "media":
            let ok = execMedia(control: action.control ?? "")
            return ActionResult(ok: ok, label: label, detail: ok ? "ok" : "media_failed")

        case "text":
            let ok = postUnicodeText(action.text ?? "")
            return ActionResult(ok: ok, label: label, detail: ok ? "ok" : "text_failed")

        case "mouse":
            let ok = execMouse(action)
            return ActionResult(ok: ok, label: label, detail: ok ? "ok" : "mouse_failed")

        case "app_launch":
            let ok = execAppLaunch(bundleId: action.bundleId, appName: action.appName)
            return ActionResult(ok: ok, label: label, detail: ok ? "ok" : "launch_failed")

        case "url":
            let ok = execURL(action.url ?? "")
            return ActionResult(ok: ok, label: label, detail: ok ? "ok" : "url_failed")

        case "script":
            execScriptAsync(kind: action.kind ?? "applescript", code: action.code ?? "")
            return ActionResult(ok: true, label: label, detail: "dispatched_async")

        case "macro":
            let steps = Array((action.steps ?? []).prefix(16))
            execQueue.async { [weak self] in
                guard let self = self else { return }
                for (idx, step) in steps.enumerated() {
                    _ = self.execute(step.action, targetPid: targetPid, dryRun: false)
                    if idx + 1 < steps.count && step.delayMs > 0 {
                        Thread.sleep(forTimeInterval: min(5.0, Double(step.delayMs) / 1000.0))
                    }
                }
            }
            return ActionResult(ok: true, label: label, detail: "macro:\(steps.count)")

        case "switch_profile":
            guard let pe = profileEngine else {
                return ActionResult(ok: false, label: label, detail: "no_profile_engine")
            }
            let next = pe.cycleOverrideProfile(targetProfileId: action.profileId)
            return ActionResult(ok: true, label: label, detail: "active:\(next.activeProfileId)")

        default:
            return ActionResult(ok: false, label: label, detail: "unsupported:\(action.type)")
        }
    }

    // MARK: - CoreGraphics / AppKit Executors

    private static let modifierSpecs: [(name: String, keycode: CGKeyCode, mask: CGEventFlags, deviceMask: UInt64)] = [
        ("ctrl", 59, .maskControl, 0x0000_0001),     // Left Control + NX_DEVICELCTLKEYMASK
        ("opt", 58, .maskAlternate, 0x0000_0020),    // Left Option + NX_DEVICELALTKEYMASK
        ("shift", 56, .maskShift, 0x0000_0002),      // Left Shift + NX_DEVICELSHIFTKEYMASK
        ("cmd", 55, .maskCommand, 0x0000_0008),      // Left Command + NX_DEVICELCMDKEYMASK
    ]

    public static func buildKeyEvents(
        keycode: Int,
        mods: [String],
        includeModifierTransitions: Bool,
        source: CGEventSource? = CGEventSource(stateID: .privateState)
    ) -> [CGEvent]? {
        let modSet = Set(mods)
        let activeSpecs = modifierSpecs.filter { modSet.contains($0.name) }
        var combinedRaw: UInt64 = 0
        for spec in activeSpecs {
            combinedRaw |= spec.mask.rawValue | spec.deviceMask
        }
        let combinedFlags = CGEventFlags(rawValue: combinedRaw)

        guard let evDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keycode), keyDown: true),
              let evUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keycode), keyDown: false) else {
            return nil
        }
        evDown.flags = combinedFlags
        evUp.flags = combinedFlags

        if !includeModifierTransitions || activeSpecs.isEmpty {
            return [evDown, evUp]
        }

        var seq: [CGEvent] = []
        var runningRaw: UInt64 = 0
        for spec in activeSpecs {
            runningRaw |= spec.mask.rawValue | spec.deviceMask
            if let modDown = CGEvent(keyboardEventSource: source, virtualKey: spec.keycode, keyDown: true) {
                modDown.type = .flagsChanged
                modDown.flags = CGEventFlags(rawValue: runningRaw)
                seq.append(modDown)
            }
        }
        seq.append(evDown)
        seq.append(evUp)
        for spec in activeSpecs.reversed() {
            runningRaw &= ~(spec.mask.rawValue | spec.deviceMask)
            if let modUp = CGEvent(keyboardEventSource: source, virtualKey: spec.keycode, keyDown: false) {
                modUp.type = .flagsChanged
                modUp.flags = CGEventFlags(rawValue: runningRaw)
                seq.append(modUp)
            }
        }
        return seq
    }

    private func postKey(keycode: Int, mods: [String], targetPid: pid_t?) -> Bool {
        if isDictatingProvider() && !mods.isEmpty {
            logHandler?("INFO", "听写按住期间跳过组合键注入 keycode=\(keycode)")
            return false
        }
        guard CGPreflightPostEventAccess() else {
            logHandler?("WARN", "缺少系统事件发送权限 (CGPreflightPostEventAccess=false)")
            return false
        }
        // For global HID injection (WeChat/Chrome/Notes/Electron), wrap non-empty modifiers with
        // explicit flagsChanged press/release so apps checking live modifier state (e.g. Shift+Return)
        // never misread it as bare Return, and release cleanly in the same FIFO batch.
        let includeTransitions = (targetPid == nil && !mods.isEmpty)
        let source = CGEventSource(stateID: .privateState)
        guard let events = ActionRunner.buildKeyEvents(
            keycode: keycode,
            mods: mods,
            includeModifierTransitions: includeTransitions,
            source: source
        ) else {
            return false
        }

        if let pid = targetPid {
            for ev in events {
                ev.postToPid(pid)
            }
        } else {
            for ev in events {
                ev.post(tap: .cghidEventTap)
            }
        }
        return true
    }

    private func execMedia(control: String) -> Bool {
        switch control {
        case "mission_control":
            spawnDetached(executable: "/usr/bin/open", args: ["-a", "Mission Control"])
            return true
        case "lock_screen":
            return postKey(keycode: 12, mods: ["ctrl", "cmd"], targetPid: nil)
        case "screenshot_area":
            return postKey(keycode: 21, mods: ["cmd", "shift"], targetPid: nil)
        default:
            break
        }
        guard let nxKey = ActionRunner.nxMediaKeytypes[control] else { return false }
        guard CGPreflightPostEventAccess() else {
            logHandler?("WARN", "缺少系统事件发送权限 (media: \(control))")
            return false
        }
        var postedCount = 0
        for stateFlag in [0x0A, 0x0B] {
            let data1 = (Int(nxKey) << 16) | (stateFlag << 8)
            let mods = NSEvent.ModifierFlags(rawValue: stateFlag == 0x0A ? 0xA00 : 0xB00)
            if let nsEvent = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: mods,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ), let cgEvent = nsEvent.cgEvent {
                cgEvent.post(tap: .cghidEventTap)
                postedCount += 1
            }
        }
        return postedCount == 2
    }

    private func postUnicodeText(_ text: String) -> Bool {
        if text.isEmpty { return true }
        guard CGPreflightPostEventAccess() else { return false }
        let source = CGEventSource(stateID: .privateState)
        let lines = text.components(separatedBy: "\n")
        for (lineIdx, line) in lines.enumerated() {
            let utf16 = Array(line.utf16)
            let chunkSize = 16
            var idx = 0
            while idx < utf16.count {
                let end = min(utf16.count, idx + chunkSize)
                var slice = Array(utf16[idx..<end])
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                    return false
                }
                down.flags = []
                up.flags = []
                slice.withUnsafeMutableBufferPointer { buf in
                    if let ptr = buf.baseAddress {
                        down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: ptr)
                        up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: ptr)
                    }
                }
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
                idx = end
                if idx < utf16.count {
                    Thread.sleep(forTimeInterval: 0.005)
                }
            }
            if lineIdx + 1 < lines.count {
                _ = postKey(keycode: 36, mods: [], targetPid: nil)
            }
        }
        return true
    }

    private func execMouse(_ action: ActionSpec) -> Bool {
        guard CGPreflightPostEventAccess() else {
            logHandler?("WARN", "缺少系统事件发送权限 (mouse)")
            return false
        }
        let source = CGEventSource(stateID: .privateState)
        let kind = action.action ?? "scroll"
        if kind == "scroll" {
            let dx = Int32(action.dx ?? 0)
            let dy = Int32(action.dy ?? -4)
            guard let ev = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else {
                return false
            }
            ev.post(tap: .cghidEventTap)
            return true
        }
        guard let cur = CGEvent(source: nil) else { return false }
        let pos = cur.location
        if kind == "right_click" {
            guard let d = CGEvent(mouseEventSource: source, mouseType: .rightMouseDown, mouseCursorPosition: pos, mouseButton: .right),
                  let u = CGEvent(mouseEventSource: source, mouseType: .rightMouseUp, mouseCursorPosition: pos, mouseButton: .right) else {
                return false
            }
            d.post(tap: .cghidEventTap)
            u.post(tap: .cghidEventTap)
            return true
        }
        let clicks = (kind == "double_click") ? 2 : 1
        for n in 1...clicks {
            guard let d = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: pos, mouseButton: .left),
                  let u = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: pos, mouseButton: .left) else {
                return false
            }
            d.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            u.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            d.post(tap: .cghidEventTap)
            u.post(tap: .cghidEventTap)
        }
        return true
    }

    private func execAppLaunch(bundleId: String?, appName: String?) -> Bool {
        if let bid = bundleId, !bid.isEmpty {
            spawnDetached(executable: "/usr/bin/open", args: ["-b", bid])
            return true
        }
        if let name = appName, !name.isEmpty {
            spawnDetached(executable: "/usr/bin/open", args: ["-a", name])
            return true
        }
        return false
    }

    private func execURL(_ urlStr: String) -> Bool {
        guard urlStr.hasPrefix("https://") || urlStr.hasPrefix("http://") || urlStr.hasPrefix("file://") else {
            return false
        }
        spawnDetached(executable: "/usr/bin/open", args: [urlStr])
        return true
    }

    private func execScriptAsync(kind: String, code: String) {
        execQueue.async { [weak self] in
            let proc = Process()
            switch kind {
            case "applescript":
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                proc.arguments = ["-e", code]
            case "shortcut":
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                proc.arguments = ["run", code]
            case "shell":
                proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
                proc.arguments = ["-lc", code]
            default:
                return
            }
            let errPipe = Pipe()
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = errPipe
            do {
                try proc.run()
                let timer = DispatchSource.makeTimerSource(queue: self?.execQueue)
                timer.schedule(deadline: .now() + 5.0)
                timer.setEventHandler {
                    if proc.isRunning {
                        proc.terminate()
                        self?.logHandler?("WARN", "脚本执行超时 (5s): \(kind)")
                    }
                }
                timer.resume()
                // Drain stderr BEFORE waitUntilExit to avoid 64 KB pipe deadlock on noisy scripts.
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                timer.cancel()
                if proc.terminationStatus != 0 {
                    let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    self?.logHandler?("WARN", "脚本返回非零 (\(kind), rc=\(proc.terminationStatus)): \(errText.prefix(160))")
                }
            } catch {
                self?.logHandler?("WARN", "脚本执行异常 (\(kind)): \(error.localizedDescription)")
            }
        }
    }

    private func spawnDetached(executable: String, args: [String]) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }
}
