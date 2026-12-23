import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit.hid

public enum DiagnosticsEngine {
    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(opts)
        }
        return AXIsProcessTrusted()
    }

    public static func canPostEvents() -> Bool {
        CGPreflightPostEventAccess()
    }

    /// Returns `true` if granted, `false` if denied, `nil` if unknown.
    public static func inputMonitoringAccess() -> Bool? {
        let rc = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        switch rc {
        case kIOHIDAccessTypeGranted:
            return true
        case kIOHIDAccessTypeDenied:
            return false
        default:
            return nil
        }
    }

    @discardableResult
    public static func requestInputMonitoringAccess() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    public static func openSystemSettings(pane: String) {
        let urlString: String
        switch pane {
        case "Privacy_Accessibility", "accessibility":
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case "Privacy_ListenEvent", "input_monitoring":
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        case "Privacy_Bluetooth", "bluetooth":
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"
        case "Sound", "sound":
            urlString = "x-apple.systempreferences:com.apple.Sound-Settings.extension"
        default:
            return
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    /// Evaluate the 6-point live health checklist.
    public static func evaluate(
        ble: BLETelemetry,
        audio: AudioTelemetry,
        dictation: DictationTelemetry,
        hid: HIDTelemetry
    ) -> [DiagnosticItem] {
        var items: [DiagnosticItem] = []

        // 1. BLE Connection & Voice Stream
        if ble.connected && ble.voiceReady {
            var extras: [String] = []
            if let rssi = ble.rssi { extras.append("RSSI \(rssi) dBm") }
            if let bat = ble.batteryPct { extras.append("电量 \(bat)%") }
            let extraText = extras.isEmpty ? "" : " · " + extras.joined(separator: " · ")
            items.append(
                DiagnosticItem(
                    id: "ble",
                    title: "蓝牙连接与语音流",
                    status: .ok,
                    summary: "已连接并开流",
                    detail: "\(ble.deviceName ?? "斐讯遥控器") (0x1920 已开流\(extraText))",
                    actionLabel: "重连",
                    actionPane: "reconnect"
                )
            )
        } else if ble.bleState == "powered_off" || ble.bleState == "unauthorized" || ble.bleState == "unsupported" {
            items.append(
                DiagnosticItem(
                    id: "ble",
                    title: "蓝牙连接与语音流",
                    status: .error,
                    summary: "蓝牙不可用",
                    detail: "适配器状态: \(ble.bleState)，请打开蓝牙并授予蓝牙权限",
                    actionLabel: "蓝牙设置",
                    actionPane: "Privacy_Bluetooth"
                )
            )
        } else if ble.connected {
            items.append(
                DiagnosticItem(
                    id: "ble",
                    title: "蓝牙连接与语音流",
                    status: .warn,
                    summary: "正在握手开流",
                    detail: "已连接 \(ble.deviceName ?? "斐讯遥控器")，正在开启 0x1920 语音流 (阶段 \(ble.stage)/3)",
                    actionLabel: "重连",
                    actionPane: "reconnect"
                )
            )
        } else {
            items.append(
                DiagnosticItem(
                    id: "ble",
                    title: "蓝牙连接与语音流",
                    status: .warn,
                    summary: "待机等待唤醒",
                    detail: "按遥控器任意键即可自动重连",
                    actionLabel: "重连",
                    actionPane: "reconnect"
                )
            )
        }

        // 2. BlackHole 2ch
        if let bh = CoreAudioDeviceLookup.findBlackHole() {
            items.append(
                DiagnosticItem(
                    id: "blackhole",
                    title: "BlackHole 2ch 虚拟声卡",
                    status: .ok,
                    summary: "已就绪 (48kHz / 2ch)",
                    detail: "\(bh.name) (DeviceID #\(bh.deviceID), \(bh.outputChannels)ch)",
                    actionLabel: "声音设置",
                    actionPane: "Sound"
                )
            )
        } else {
            items.append(
                DiagnosticItem(
                    id: "blackhole",
                    title: "BlackHole 2ch 虚拟声卡",
                    status: .error,
                    summary: "未检测到设备",
                    detail: "未找到 BlackHole 2ch 输出设备，请先安装 BlackHole 2ch",
                    actionLabel: "声音设置",
                    actionPane: "Sound"
                )
            )
        }

        // 3. Accessibility (requires BOTH AXIsProcessTrusted and CGPreflightPostEventAccess)
        let axTrusted = isAccessibilityTrusted()
        let postOk = canPostEvents()
        let axOk = axTrusted && postOk
        let bid = Bundle.main.bundleIdentifier ?? N1BundleIdentifier
        let axDetail: String
        if axOk {
            axDetail = "已授予 \(bid)，快捷键注入与 F5 守卫可用"
        } else if axTrusted && !postOk {
            axDetail = "系统事件发送权限未生效 (CGPreflightPostEventAccess=false)，请在「隐私与安全性 → 辅助功能」取消勾选后重新开启，必要时重启应用"
        } else {
            axDetail = "未授予 \(bid) (CGPreflightPostEventAccess=\(postOk))，请在「隐私与安全性 → 辅助功能」勾选本应用"
        }
        items.append(
            DiagnosticItem(
                id: "accessibility",
                title: "辅助功能权限 (Accessibility)",
                status: axOk ? .ok : .error,
                summary: axOk ? "已授权" : (axTrusted ? "事件发送未生效" : "未授权"),
                detail: axDetail,
                actionLabel: axOk ? nil : "前往授权",
                actionPane: "Privacy_Accessibility"
            )
        )

        // 4. Input Monitoring
        let imSys = inputMonitoringAccess()
        let imOk = (imSys == true) || hid.inputMonitoringOk
        let imStatus: HealthStatus = imOk ? .ok : (imSys == false ? .error : .warn)
        items.append(
            DiagnosticItem(
                id: "input_monitoring",
                title: "输入监控权限 (Input Monitoring)",
                status: imStatus,
                summary: imOk ? "已授权" : (imSys == false ? "未授权" : "待确认"),
                detail: imOk
                    ? "IOHIDManager 进程内监听已就绪"
                    : "请在「隐私与安全性 → 输入监控」勾选本应用以监听实体遥控器按键",
                actionLabel: imOk ? nil : "前往授权",
                actionPane: "Privacy_ListenEvent"
            )
        )

        // 5. F5 Guard / Dictation
        if !dictation.dictationEnabled {
            items.append(
                DiagnosticItem(
                    id: "f5_guard",
                    title: "F5 语音键守卫",
                    status: .ok,
                    summary: "已停用",
                    detail: "语音键听写联动当前未开启",
                    actionLabel: nil,
                    actionPane: nil
                )
            )
        } else if dictation.dictationMode == .hardwareRemap {
            items.append(
                DiagnosticItem(
                    id: "f5_guard",
                    title: "F5 语音键守卫",
                    status: .ok,
                    summary: "硬件级接管（无需守卫）",
                    detail: "「硬件级纯净映射」已在 HID 驱动层替换 F5，无 F5 泄漏，不拦截实体键盘 F5",
                    actionLabel: nil,
                    actionPane: nil
                )
            )
        } else if dictation.dictationMode == .hidEventHotkey {
            items.append(
                DiagnosticItem(
                    id: "f5_guard",
                    title: "F5 语音键守卫",
                    status: .ok,
                    summary: "驱动层已屏蔽 F5",
                    detail: "「HID 事件直驱」已在驱动层屏蔽遥控器 F5，无需 CGEventTap",
                    actionLabel: nil,
                    actionPane: nil
                )
            )
        } else if !dictation.guardRemoteF5 {
            items.append(
                DiagnosticItem(
                    id: "f5_guard",
                    title: "F5 语音键守卫",
                    status: .warn,
                    summary: "已关闭",
                    detail: "F5 自动连发过滤未开启，长按语音键可能打断听写",
                    actionLabel: nil,
                    actionPane: nil
                )
            )
        } else if dictation.tapActive {
            items.append(
                DiagnosticItem(
                    id: "f5_guard",
                    title: "F5 语音键守卫",
                    status: .ok,
                    summary: "运行中（已拦截 \(dictation.f5Dropped) 次）",
                    detail: "CGEventTap 仅拦截 F5 自动连发并支持超时自动恢复",
                    actionLabel: nil,
                    actionPane: nil
                )
            )
        } else {
            items.append(
                DiagnosticItem(
                    id: "f5_guard",
                    title: "F5 语音键守卫",
                    status: .error,
                    summary: "未启用",
                    detail: dictation.lastError ?? "CGEventTap 创建失败，请先授予辅助功能权限",
                    actionLabel: "前往授权",
                    actionPane: "Privacy_Accessibility"
                )
            )
        }

        // 6. HID Sync
        let syncStatus: HealthStatus
        let syncSummary: String
        let syncDetail: String
        if !hid.hidReady && !imOk {
            syncStatus = .warn
            syncSummary = "等待输入监控权限"
            syncDetail = hid.lastError ?? "授予输入监控权限后点击「重新同步」启用实体键监听"
        } else {
            switch hid.hidSyncStatus {
            case "synced": syncStatus = .ok
            case "idle", "offline": syncStatus = .warn
            default: syncStatus = .error
            }
            syncSummary = hid.deviceConnected
                ? "设备在线 · 已同步 \(hid.suppressedCount) 项"
                : (hid.hidSyncStatus == "synced" ? "已就绪 (\(hid.suppressedCount) 项)" : "等待设备")
            syncDetail = hid.hidSyncDetail.isEmpty ? "事件驱动 hidutil（零轮询）" : hid.hidSyncDetail
        }
        items.append(
            DiagnosticItem(
                id: "hid_sync",
                title: "HID 按键映射同步",
                status: syncStatus,
                summary: syncSummary,
                detail: syncDetail,
                actionLabel: "重新同步",
                actionPane: "resync"
            )
        )

        return items
    }

    public static func buildDiagnosticSummary(
        items: [DiagnosticItem],
        ble: BLETelemetry,
        audio: AudioTelemetry,
        dictation: DictationTelemetry,
        hid: HIDTelemetry,
        recentLogs: [LogEntry]
    ) -> String {
        var lines: [String] = []
        lines.append("斐讯 N1 遥控器控制中心 v\(N1AppVersion) 诊断摘要")
        lines.append("Bundle: \(Bundle.main.bundleIdentifier ?? N1BundleIdentifier)")
        lines.append("BLE: connected=\(ble.connected) state=\(ble.bleState) stage=\(ble.stage) rssi=\(ble.rssi.map(String.init) ?? "-") battery=\(ble.batteryPct.map { "\($0)%" } ?? "-")")
        lines.append("Audio: blackhole=\(audio.blackholeReady) ffmpeg=\(audio.ffmpegRunning) frames=\(audio.frames) underflows=\(audio.underflows) overflows=\(audio.overflows)")
        lines.append("Dictation: enabled=\(dictation.dictationEnabled) mode=\(dictation.dictationMode.rawValue) keycode=\(dictation.hotkeyKeycode) tap=\(dictation.tapActive) dropped=\(dictation.f5Dropped)")
        lines.append("HID: ready=\(hid.hidReady) connected=\(hid.deviceConnected) sync=\(hid.hidSyncStatus) suppressed=\(hid.suppressedCount)")
        lines.append("")
        lines.append("健康检查:")
        for item in items {
            lines.append("- [\(item.status.rawValue.uppercased())] \(item.title): \(item.summary) — \(item.detail)")
        }
        if !recentLogs.isEmpty {
            lines.append("")
            lines.append("最近日志 (\(min(20, recentLogs.count)) 条):")
            for entry in recentLogs.suffix(20) {
                lines.append("\(entry.ts) [\(entry.level)] [\(entry.subsystem)] \(entry.msg)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
