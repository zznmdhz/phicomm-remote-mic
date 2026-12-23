import N1Core
import SwiftUI

struct VoiceConsoleView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                signalMonitorCard

                HStack(alignment: .top, spacing: 14) {
                    dictationCard
                        .frame(maxWidth: .infinity)
                    recordingsCard
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 8)
        }
    }

    // MARK: - Live Audio & BLE Signal Card

    private var signalMonitorCard: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("实时语音信号与链路")
                            .font(.system(size: 14.5, weight: .semibold))
                        Text("蓝牙低功耗语音服务 0x1920 → mSBC 单线程解码 → BlackHole 2ch 虚拟声卡")
                            .font(.system(size: 12))
                            .foregroundStyle(N1Palette.secondary)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        if appState.ble.connected {
                            Button("重连蓝牙") { appState.reconnectBLE() }
                                .controlSize(.small)
                            Button("断开") { appState.disconnectBLE() }
                                .controlSize(.small)
                        } else {
                            Button("连接遥控器") { appState.connectBLE() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        }
                    }
                }

                // Pipeline status chips
                HStack(spacing: 6) {
                    StatusPill(
                        text: appState.ble.connected
                            ? "BLE 0x1920\(appState.ble.rssi.map { " (\($0) dBm)" } ?? "")"
                            : "BLE 未连接",
                        tone: appState.ble.connected ? .green : .amber,
                        dot: true
                    )
                    Text("→").foregroundStyle(N1Palette.tertiary).font(.system(size: 11))
                    StatusPill(
                        text: appState.audio.ffmpegRunning ? "mSBC 解码运行中" : "解码器休眠 (0 MB)",
                        tone: appState.audio.ffmpegRunning ? .green : .neutral
                    )
                    Text("→").foregroundStyle(N1Palette.tertiary).font(.system(size: 11))
                    StatusPill(
                        text: appState.audio.blackholeReady ? "BlackHole 2ch" : "未检测到 BlackHole 2ch",
                        tone: appState.audio.blackholeReady ? .green : .red
                    )
                    Text("→").foregroundStyle(N1Palette.tertiary).font(.system(size: 11))
                    StatusPill(
                        text: appState.dictation.hotkeyHeld ? "听写键：按住中" : "听写键：待机",
                        tone: appState.dictation.hotkeyHeld ? .accent : .neutral
                    )
                    Spacer()
                }

                // Live Segmented VU / dB Meter
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("实时输入电平 (VU / dB) · 虚线为语音激活阈值 (VAD)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(N1Palette.secondary)
                        Spacer()
                        HStack(spacing: 8) {
                            Text(String(format: "%.1f dB", appState.audio.peakDb))
                            Text("·").foregroundStyle(N1Palette.tertiary)
                            Text("本次说话 \(String(format: "%.1fs", appState.audio.utteranceSec))")
                            Text("·").foregroundStyle(N1Palette.tertiary)
                            Text("\(appState.audio.frames) 帧")
                        }
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(N1Palette.secondary)
                    }

                    SegmentedVUMeter(
                        db: appState.vuDisplayDb,
                        peakDb: appState.vuPeakDb,
                        vadRms: appState.micConfig.vadRmsThreshold,
                        vadActive: appState.audio.vadActive
                    )
                    .frame(height: 30)

                    HStack {
                        Text("-60 dB")
                        Spacer()
                        Text("-40")
                        Spacer()
                        Text("-24")
                        Spacer()
                        Text("-12")
                        Spacer()
                        Text("-6")
                        Spacer()
                        Text("0 dB")
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(N1Palette.tertiary)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(N1Palette.border.opacity(0.6), lineWidth: 1))
            }
        }
    }

    // MARK: - Dictation Linkage & F5 Guard Card

    private var dictationCard: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("语音键听写联动 & F5 守卫")
                            .font(.system(size: 14, weight: .semibold))
                        Text("按下语音键自动按住听写热键，松开即出字")
                            .font(.system(size: 11.5))
                            .foregroundStyle(N1Palette.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { appState.micConfig.dictationEnabled },
                        set: { enabled in appState.updateMicConfig { $0.dictationEnabled = enabled } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                // 3 Dictation Modes
                VStack(alignment: .leading, spacing: 6) {
                    Text("听写驱动模式")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(N1Palette.secondary)

                    ForEach(DictationMode.allCases) { mode in
                        let selected = appState.micConfig.dictationMode == mode
                        Button {
                            appState.updateMicConfig { $0.dictationMode = mode }
                        } label: {
                            HStack(alignment: .top, spacing: 9) {
                                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(selected ? N1Palette.accent : N1Palette.secondary)
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.displayName)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(N1Palette.ink)
                                    Text(mode.subtitle)
                                        .font(.system(size: 11))
                                        .foregroundStyle(N1Palette.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                            }
                            .padding(9)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(selected ? N1Palette.accent.opacity(0.11) : Color.primary.opacity(0.035))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(selected ? N1Palette.accent : N1Palette.border.opacity(0.5), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Hotkey + Async Test Tap
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("听写快捷键")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(N1Palette.secondary)
                        Picker("听写快捷键", selection: Binding(
                            get: { appState.micConfig.hotkeyKeycode },
                            set: { kc in appState.updateMicConfig { $0.hotkeyKeycode = kc } }
                        )) {
                            ForEach(HotkeyChoices) { choice in
                                Text(choice.label).tag(choice.keycode)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(" ").font(.system(size: 11.5))
                        Button(appState.testingDictationTap ? "按住试触发中…" : "试触发 1.2 秒") {
                            appState.testDictationTap()
                        }
                        .disabled(appState.testingDictationTap)
                    }
                }

                if appState.micConfig.dictationMode == .hardwareRemap {
                    let kc = appState.micConfig.hotkeyKeycode
                    let hasHIDMapping = MacKeycodeToHIDUsage[kc] != nil
                    let isModifierChoice = HotkeyChoices.first(where: { $0.keycode == kc })?.isModifier ?? false
                    if !hasHIDMapping {
                        InlineBanner(
                            icon: "exclamationmark.triangle.fill",
                            text: "当前所选快捷键暂无 USB HID 硬件映射，请改选修饰键（如右 Shift）或 F13–F18，或切换至「HID 事件直驱」。",
                            tone: .amber
                        )
                    } else if !isModifierChoice {
                        InlineBanner(
                            icon: "info.circle.fill",
                            text: "硬件级映射已将语音键直接重映射为该功能键（F13–F18）。若听写工具仅支持修饰键长按（如微信输入法），建议改选右 Shift / 右 Option。",
                            tone: .neutral
                        )
                    }
                }

                // F5 Guard Row
                let isHardwareRemap = appState.micConfig.dictationMode == .hardwareRemap
                let isHIDEventMode = appState.micConfig.dictationMode == .hidEventHotkey
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("F5 硬件连发守卫")
                                .font(.system(size: 12.5, weight: .semibold))
                            if isHardwareRemap {
                                StatusPill(text: "硬件映射下可选", tone: .neutral)
                            }
                        }
                        Text(
                            isHardwareRemap
                                ? "硬件级映射下已无 F5 信号输出，此开关可关闭。"
                                : isHIDEventMode
                                    ? "HID 事件直驱已在驱动层屏蔽遥控器 F5，此开关仅兼容模式生效。"
                                    : "拦截按住语音键时 ~12 次/秒 F5 连发，避免听写中途断句。"
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(N1Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    if !isHardwareRemap || appState.dictation.f5Dropped > 0 {
                        StatusPill(text: "已拦截 \(appState.dictation.f5Dropped) 次", tone: .neutral, mono: true)
                    }
                    Toggle("", isOn: Binding(
                        get: { appState.micConfig.guardRemoteF5 },
                        set: { val in appState.updateMicConfig { $0.guardRemoteF5 = val } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.035)))

                // Collapsible Advanced Tuning
                DisclosureGroup("高级微调（松手延迟 / VAD 灵敏度）", isExpanded: $appState.showAdvancedVoice) {
                    VStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("静音松手延迟").font(.system(size: 12))
                                Spacer()
                                Text(String(format: "%.2fs", appState.micConfig.releaseDelaySec))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(N1Palette.secondary)
                            }
                            Slider(
                                value: Binding(
                                    get: { appState.micConfig.releaseDelaySec },
                                    set: { v in appState.updateMicConfig { $0.releaseDelaySec = (v * 20).rounded() / 20 } }
                                ),
                                in: 0.25...1.2,
                                step: 0.05
                            )
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("VAD 语音触发阈值 (RMS)").font(.system(size: 12))
                                Spacer()
                                Text("\(appState.micConfig.vadRmsThreshold)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(N1Palette.secondary)
                            }
                            Slider(
                                value: Binding(
                                    get: { Double(appState.micConfig.vadRmsThreshold) },
                                    set: { v in appState.updateMicConfig { $0.vadRmsThreshold = Int(v.rounded()) } }
                                ),
                                in: 50...1500,
                                step: 25
                            )
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.system(size: 12, weight: .semibold))
            }
        }
    }

    // MARK: - 5-Second Loopback Test & Recordings Card

    private var recordingsCard: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("5 秒收音测试与录音回放")
                            .font(.system(size: 14, weight: .semibold))
                        Text("采集解码后的音频流，直接回放验证收音清晰度")
                            .font(.system(size: 11.5))
                            .foregroundStyle(N1Palette.secondary)
                    }
                    Spacer()
                    Button(appState.audio.recording
                           ? "录音中 (\(max(1, Int(ceil(appState.audio.recordingRemainingSec))))s)…"
                           : "开始 5 秒测试") {
                        appState.startRecordingTest(seconds: 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(appState.audio.recording || !appState.ble.connected)
                }

                if appState.audio.recording {
                    InlineBanner(
                        icon: "waveform",
                        text: "请按住遥控器语音键说话，剩余 \(max(1, Int(ceil(appState.audio.recordingRemainingSec)))) 秒…",
                        tone: .accent
                    )
                }

                if let verdict = appState.lastRecordingVerdict {
                    InlineBanner(
                        icon: verdict.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                        text: verdict.message,
                        tone: verdict.ok ? .green : .amber
                    )
                }

                if appState.recordings.isEmpty {
                    Text("暂无测试录音。连接遥控器后点击「开始 5 秒测试」即可验证收音。")
                        .font(.system(size: 12))
                        .foregroundStyle(N1Palette.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(18)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.035)))
                } else {
                    VStack(spacing: 8) {
                        ForEach(appState.recordings) { rec in
                            let playing = appState.playingRecordingName == rec.name
                            HStack(spacing: 10) {
                                Button {
                                    if playing {
                                        appState.stopRecordingPlayback()
                                    } else {
                                        appState.playRecording(name: rec.name)
                                    }
                                } label: {
                                    Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill")
                                        .font(.system(size: 22))
                                        .foregroundStyle(playing ? N1Palette.red : N1Palette.accent)
                                }
                                .buttonStyle(.plain)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rec.name)
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .lineLimit(1)
                                    Text("\(String(format: "%.1fs", rec.durationSec)) · 峰值 \(String(format: "%.1f dB", rec.peakDb))")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(N1Palette.secondary)
                                }

                                Spacer()

                                Button("Finder") {
                                    appState.revealRecording(name: rec.name)
                                }
                                .controlSize(.small)

                                Button {
                                    appState.deleteRecording(name: rec.name)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                }
                                .controlSize(.small)
                                .foregroundStyle(N1Palette.red)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.035)))
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Native SwiftUI Canvas Segmented VU Meter

struct SegmentedVUMeter: View {
    let db: Double
    let peakDb: Double
    let vadRms: Int
    let vadActive: Bool

    var body: some View {
        Canvas { ctx, size in
            let segCount = 44
            let gap: CGFloat = 2.5
            let segW = max(1, (size.width - gap * CGFloat(segCount - 1)) / CGFloat(segCount))
            let norm = max(0, min(1, (db + 60.0) / 60.0))
            let activeSegs = Int((norm * Double(segCount)).rounded())
            let peakNorm = max(0, min(1, (peakDb + 60.0) / 60.0))
            let peakIdx = min(segCount - 1, Int((peakNorm * Double(segCount)).rounded()))

            let inactiveColor = Color.primary.opacity(0.10)
            for i in 0..<segCount {
                let x = CGFloat(i) * (segW + gap)
                let ratio = Double(i) / Double(segCount)
                let litColor: Color = ratio > 0.85 ? N1Palette.red : ratio > 0.65 ? N1Palette.amber : N1Palette.green
                let rect = CGRect(x: x, y: 4, width: segW, height: size.height - 8)
                let path = Path(roundedRect: rect, cornerRadius: 2)
                ctx.fill(path, with: .color(i < activeSegs ? litColor : inactiveColor))
            }

            // Peak hold bar
            if peakDb > -58 {
                let px = CGFloat(peakIdx) * (segW + gap)
                let pRect = CGRect(x: px, y: 2, width: max(2.5, segW * 0.8), height: size.height - 4)
                ctx.fill(Path(roundedRect: pRect, cornerRadius: 1.5), with: .color(peakIdx > Int(Double(segCount) * 0.85) ? N1Palette.red : Color.primary.opacity(0.85)))
            }

            // VAD threshold dashed vertical marker
            let vadDb = 20.0 * log10(max(1.0, Double(vadRms)) / 32768.0)
            let vadNorm = max(0.02, min(0.98, (vadDb + 60.0) / 60.0))
            let vx = CGFloat(vadNorm) * size.width
            var line = Path()
            line.move(to: CGPoint(x: vx, y: 0))
            line.addLine(to: CGPoint(x: vx, y: size.height))
            ctx.stroke(
                line,
                with: .color(vadActive ? N1Palette.amber : Color.secondary.opacity(0.8)),
                style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])
            )
        }
    }
}
