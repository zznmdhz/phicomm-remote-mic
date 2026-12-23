import N1Core
import SwiftUI

enum MainTab: String, CaseIterable, Identifiable {
    case studio = "按键映射"
    case voice = "语音与麦克风"
    case profiles = "方案与场景"
    case diagnostics = "诊断与日志"

    var id: String { rawValue }
}

struct ContentView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()

            ZStack(alignment: .bottomTrailing) {
                Group {
                    switch appState.selectedTab {
                    case .studio:
                        KeyStudioView(
                            appState: appState,
                            selectedButtonId: $appState.selectedButtonId,
                            editingProfileId: $appState.editingProfileId
                        )
                    case .voice:
                        VoiceConsoleView(appState: appState)
                    case .profiles:
                        ProfilesView(appState: appState) { profileId in
                            appState.editingProfileId = profileId
                            appState.selectedTab = .studio
                        }
                    case .diagnostics:
                        DiagnosticsView(appState: appState)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let toast = appState.toastMessage {
                    Text(toast.text)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(toast.isError ? Color(red: 0.65, green: 0.14, blue: 0.14) : Color.black.opacity(0.84))
                        )
                        .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
                        .padding(16)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeOut(duration: 0.18), value: appState.toastMessage)
        }
        .background(N1Palette.canvas)
        .preferredColorScheme(appState.theme.colorScheme)
        .onAppear {
            if appState.profilesConfig.profiles.contains(where: { $0.id == appState.focus.activeProfileId }) {
                appState.editingProfileId = appState.focus.activeProfileId
            }
        }
        .onChange(of: appState.selectedTab) { _, tab in
            if tab != .studio {
                appState.isRecordingShortcut = false
                appState.setHoveredButton(nil)
            }
        }
    }

    // MARK: - Persistent Native Top Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            // Left: Brand + BLE Pill (guaranteed single-line, zero wrap)
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(N1Palette.accent.opacity(0.15))
                        Image(systemName: "appletvremote.gen3.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(N1Palette.accent)
                    }
                    .frame(width: 26, height: 26)

                    Text("斐讯 N1")
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                bleStatusPill
            }
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 6)

            // Center: 4-Tab Segmented Navigation
            Picker("功能分区", selection: $appState.selectedTab) {
                ForEach(MainTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 332)

            Spacer(minLength: 6)

            // Right: Live Context Badge + Mini VU + Theme Switcher
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(appState.audio.vadActive ? N1Palette.green : N1Palette.tertiary)
                        .frame(width: 7, height: 7)
                        .scaleEffect(appState.audio.vadActive ? 1.35 : 1.0)
                        .animation(.easeOut(duration: 0.1), value: appState.audio.vadActive)

                    Text(contextLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(N1Palette.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: 155, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.primary.opacity(0.055)))
                .help("当前前台应用与生效按键方案")

                Button {
                    appState.cycleTheme()
                } label: {
                    Image(systemName: appState.theme.symbol)
                        .font(.system(size: 12.5))
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.055)))
                }
                .buttonStyle(.plain)
                .help("外观：\(appState.theme.label)（点击切换）")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(.bar)
    }

    private var bleStatusPill: some View {
        let tone: PillTone = appState.ble.connected
            ? (appState.audio.vadActive ? .amber : .green)
            : .amber
        let label: String = appState.ble.connected
            ? (appState.audio.vadActive ? "语音输入中" : "已连接")
            : (appState.ble.bleState == "scanning" ? "搜索中…" : "休眠未连")

        return HStack(spacing: 5) {
            Circle().fill(tone.fg).frame(width: 6.5, height: 6.5)
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
            if appState.ble.connected, let rssi = appState.ble.rssi {
                Text("\(rssi) dBm")
                    .font(.system(size: 10.5, design: .monospaced))
                    .lineLimit(1)
                    .opacity(0.85)
            }
            if !appState.ble.connected {
                Button {
                    appState.reconnectBLE()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .bold))
                }
                .buttonStyle(.plain)
                .help("重新连接蓝牙")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(tone.fg)
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(tone.bg))
    }

    private var contextLabel: String {
        if appState.focus.overrideProfileId != nil {
            return "固定：\(appState.focus.activeProfileName)"
        }
        if let app = appState.focus.appName, !app.isEmpty {
            return "\(app) → \(appState.focus.activeProfileName)"
        }
        return appState.focus.activeProfileName
    }
}
