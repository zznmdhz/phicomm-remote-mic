import AppKit
import N1Core
import SwiftUI

struct DiagnosticsView: View {
    @ObservedObject var appState: AppState

    private let filters: [(id: String, label: String)] = [
        ("all", "全部"),
        ("ble", "BLE"),
        ("audio", "音频"),
        ("hid", "按键"),
        ("dictation", "听写"),
        ("app", "应用"),
        ("error", "错误"),
    ]

    private var filteredLogs: [LogEntry] {
        let q = appState.logSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appState.logs.filter { entry in
            let sub = entry.subsystem.lowercased()
            let lvl = entry.level.uppercased()
            if appState.logFilter == "error" {
                if lvl != "ERROR" && lvl != "WARN" && lvl != "WARNING" { return false }
            } else if appState.logFilter != "all" && sub != appState.logFilter {
                return false
            }
            if !q.isEmpty {
                return entry.msg.lowercased().contains(q)
                    || sub.contains(q)
                    || entry.ts.lowercased().contains(q)
            }
            return true
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                healthSection
                logsSection
            }
            .padding(.bottom, 8)
        }
        .onAppear {
            appState.refreshDiagnostics()
        }
    }

    // MARK: - 6-Point Health Checklist

    private var healthSection: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("系统权限与 6 项健康检查")
                            .font(.system(size: 14.5, weight: .semibold))
                        Text("权限均应授予「斐讯遥控器麦克风.app」（com.mini.phicomm.remotemic），而非终端")
                            .font(.system(size: 11.5))
                            .foregroundStyle(N1Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("重新检查") {
                        appState.refreshDiagnostics()
                        appState.showToast("已刷新系统诊断状态")
                    }
                    .controlSize(.small)
                }

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(appState.diagnostics) { item in
                        healthCard(item)
                    }
                }
            }
        }
    }

    private func healthCard(_ item: DiagnosticItem) -> some View {
        let tone: PillTone = item.status == .ok ? .green : item.status == .warn ? .amber : .red
        let badgeText = item.status == .ok ? "正常" : item.status == .warn ? "待处理" : "异常"

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(2)
                Spacer(minLength: 4)
                StatusPill(text: badgeText, tone: tone)
            }

            Text(item.detail.isEmpty ? item.summary : item.detail)
                .font(.system(size: 11.5))
                .foregroundStyle(N1Palette.secondary)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            if let label = item.actionLabel, let pane = item.actionPane {
                HStack {
                    Spacer()
                    Button(label) {
                        appState.performDiagnosticAction(pane)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, minHeight: 114, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(item.status == .ok ? N1Palette.border.opacity(0.6) : tone.fg.opacity(0.42), lineWidth: 1)
        )
    }

    // MARK: - Live Searchable Log Viewer

    private var logsSection: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("实时运行日志")
                            .font(.system(size: 14.5, weight: .semibold))
                        Text("内存紧凑环形缓冲（最多 200 条） · 自动脱敏")
                            .font(.system(size: 11.5))
                            .foregroundStyle(N1Palette.secondary)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        Button(appState.logsPaused ? "恢复滚动" : "暂停滚动") {
                            appState.logsPaused.toggle()
                        }
                        .controlSize(.small)

                        Button("清空显示") {
                            appState.clearDisplayedLogs()
                        }
                        .controlSize(.small)

                        Button("复制诊断摘要") {
                            copyDiagnosticSummary()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        ForEach(filters, id: \.id) { f in
                            let active = appState.logFilter == f.id
                            Button(f.label) {
                                appState.logFilter = f.id
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .foregroundStyle(active ? N1Palette.accent : N1Palette.secondary)
                            .background(
                                Capsule().fill(active ? N1Palette.accent.opacity(0.14) : Color.primary.opacity(0.05))
                            )
                        }
                    }
                    Spacer()
                    TextField("搜索关键字…", text: $appState.logSearchQuery)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 210)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            if filteredLogs.isEmpty {
                                Text("暂无匹配的日志记录。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.gray)
                                    .frame(maxWidth: .infinity)
                                    .padding(24)
                            } else {
                                ForEach(filteredLogs) { entry in
                                    HStack(alignment: .top, spacing: 7) {
                                        Text(shortTime(entry.ts))
                                            .foregroundStyle(Color(red: 0.45, green: 0.52, blue: 0.62))
                                        Text("[\(entry.subsystem)]")
                                            .foregroundStyle(Color(red: 0.38, green: 0.65, blue: 0.98))
                                            .fontWeight(.semibold)
                                        Text(entry.msg)
                                            .foregroundStyle(logColor(entry.level))
                                            .textSelection(.enabled)
                                    }
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .id(entry.id)
                                }
                            }
                        }
                        .padding(10)
                    }
                    .frame(height: 250)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(red: 0.06, green: 0.075, blue: 0.10)))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(N1Palette.border.opacity(0.7), lineWidth: 1))
                    .onChange(of: filteredLogs.last?.id) { _, lastId in
                        if !appState.logsPaused, let id = lastId {
                            proxy.scrollTo(id, anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    private func shortTime(_ ts: String) -> String {
        if let range = ts.range(of: " ") ?? ts.range(of: "T") {
            return String(ts[range.upperBound...].prefix(12))
        }
        return String(ts.prefix(12))
    }

    private func logColor(_ level: String) -> Color {
        switch level.uppercased() {
        case "ERROR": return Color(red: 0.98, green: 0.48, blue: 0.48)
        case "WARN", "WARNING": return Color(red: 0.98, green: 0.78, blue: 0.30)
        default: return Color(red: 0.86, green: 0.90, blue: 0.95)
        }
    }

    private func copyDiagnosticSummary() {
        var lines: [String] = [
            "=== 斐讯 N1 遥控器控制中心 v\(N1AppVersion) 诊断摘要 ===",
            "BLE: connected=\(appState.ble.connected) state=\(appState.ble.bleState) rssi=\(appState.ble.rssi.map(String.init) ?? "-") stage=\(appState.ble.stage)",
            "Audio: blackhole=\(appState.audio.blackholeReady) ffmpeg=\(appState.audio.ffmpegRunning) frames=\(appState.audio.frames)",
            "HID: connected=\(appState.hid.deviceConnected) sync=\(appState.hid.hidSyncStatus) inputMonitoring=\(appState.hid.inputMonitoringOk)",
            "Focus: app=\(appState.focus.appName ?? "-") profile=\(appState.focus.activeProfileName)",
            "--- Health ---",
        ]
        for d in appState.diagnostics {
            lines.append("[\(d.status.rawValue.uppercased())] \(d.title): \(d.summary) \(d.detail)")
        }
        lines.append("--- Recent Logs ---")
        for l in appState.logs.suffix(40) {
            lines.append("\(l.ts) [\(l.level)] [\(l.subsystem)] \(l.msg)")
        }

        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(lines.joined(separator: "\n"), forType: .string)
        appState.showToast("已复制脱敏诊断摘要到剪贴板")
    }
}
