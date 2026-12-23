import N1Core
import SwiftUI

struct KeyStudioView: View {
    @ObservedObject var appState: AppState
    @Binding var selectedButtonId: String
    @Binding var editingProfileId: String

    enum ActionModeTab: String, CaseIterable, Identifiable {
        case standard = "默认 / 继承"
        case key = "快捷键"
        case media = "系统与媒体"
        case hermes = "Hermes 专属"
        case advanced = "高级动作"
        var id: String { rawValue }
    }

    private var spec: PhysicalButtonSpec {
        PhysicalButtonSpec.byId[selectedButtonId] ?? PhysicalButtonSpec.all[2]
    }

    private var buttonMeta: ButtonSpec? {
        appState.profilesConfig.buttons[selectedButtonId]
    }

    private var editingProfile: Profile? {
        appState.profilesConfig.profiles.first(where: { $0.id == editingProfileId })
            ?? appState.profilesConfig.profiles.first
    }

    private var isGlobalProfile: Bool {
        editingProfile?.isGlobal ?? (editingProfileId == "global")
    }

    private var isDirty: Bool {
        appState.draftBinding != appState.savedBindingSnapshot
    }

    private var currentAction: ActionSpec {
        switch appState.gestureTab {
        case .tap: return appState.draftBinding.tap ?? .passthrough()
        case .longPress: return appState.draftBinding.longPress ?? .passthrough()
        case .doubleTap: return appState.draftBinding.doubleTap ?? .passthrough()
        }
    }

    private var currentMode: ActionModeTab {
        switch currentAction.type {
        case "passthrough", "disabled": return .standard
        case "key": return .key
        case "media": return .media
        case "hermes": return .hermes
        default: return .advanced
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            RemoteVisualView(
                appState: appState,
                selectedButtonId: $selectedButtonId,
                editingProfileId: $editingProfileId
            )
            .frame(width: 326)
            .frame(maxHeight: .infinity)

            inspectorCard
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { reloadDraft() }
        .onDisappear { appState.isRecordingShortcut = false }
        .onChange(of: selectedButtonId) { _, _ in reloadDraft() }
        .onChange(of: editingProfileId) { _, _ in reloadDraft() }
        .onChange(of: appState.profilesConfig) { _, _ in
            if !isDirty { reloadDraft() }
        }
    }

    // MARK: - Inspector Card

    private var inspectorCard: some View {
        SectionCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                inspectorHeader

                let learningThis = appState.hid.learn.active && appState.hid.learn.buttonId == selectedButtonId
                if learningThis {
                    InlineBanner(
                        icon: "antenna.radiowaves.left.and.right",
                        text: "正在等待遥控器信号：请短按实体「\(spec.label)」一次…（剩余 \(max(0, Int(ceil(appState.hid.learn.remainingSec)))) 秒）",
                        tone: .accent
                    )
                }

                if selectedButtonId == VoiceButtonID && appState.dictation.dictationEnabled {
                    InlineBanner(
                        icon: "exclamationmark.triangle.fill",
                        text: "语音听写联动已开启：语音键 (F5) 正用于按住听写。如需自定义此键，请先在「语音与麦克风」调整听写模式或关闭保护。",
                        tone: .amber
                    )
                }

                if spec.isIROnly {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "dot.radiowaves.right")
                            .font(.system(size: 28))
                            .foregroundStyle(N1Palette.secondary)
                        Text("此按键仅发射红外 (IR) 信号")
                            .font(.system(size: 14, weight: .semibold))
                        Text("斐讯 N1 遥控器的「TV 电源」键仅用于电视红外开关，不会向 Mac 发送蓝牙 HID 报告，因此无法重映射。")
                            .font(.system(size: 12))
                            .foregroundStyle(N1Palette.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    gestureBar
                    actionModeBar

                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            modeEditorBody
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Divider()
                    inspectorFooter
                }
            }
        }
    }

    private var inspectorHeader: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(N1Palette.border, lineWidth: 1)
                    )
                if spec.isSystemMicIcon {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(N1Palette.amber)
                } else {
                    Text(spec.glyph)
                        .font(.system(size: 17, weight: .bold))
                }
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(spec.group)
                        .font(.system(size: 11.5))
                        .foregroundStyle(N1Palette.secondary)

                    if spec.isIROnly {
                        StatusPill(text: "仅红外 · 无蓝牙信号", tone: .neutral)
                    } else if let meta = buttonMeta, meta.observed {
                        StatusPill(text: "已实测 · \(meta.hid ?? "—")", tone: .green, mono: true)
                    } else {
                        StatusPill(text: "参考值 · \(buttonMeta?.hid ?? spec.defaultHid ?? "待识别")", tone: .amber, mono: true)
                    }
                }
                Text(spec.label)
                    .font(.system(size: 19, weight: .bold))
            }

            Spacer()

            if !spec.isIROnly {
                let learningThis = appState.hid.learn.active && appState.hid.learn.buttonId == selectedButtonId
                Button(learningThis ? "取消识别 (\(max(0, Int(ceil(appState.hid.learn.remainingSec))))s)" : "识别实体键") {
                    if learningThis {
                        appState.cancelLearn()
                    } else {
                        appState.startLearn(buttonId: selectedButtonId)
                    }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .tint(learningThis ? .red : .accentColor)
            }
        }
    }

    private var gestureBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 3) {
                ForEach(GestureTab.allCases) { tab in
                    let hasBound = hasCustomAction(for: tab)
                    let active = appState.gestureTab == tab
                    Button {
                        appState.isRecordingShortcut = false
                        appState.gestureTab = tab
                    } label: {
                        HStack(spacing: 5) {
                            Text(tab.rawValue)
                                .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                            if hasBound {
                                Circle().fill(N1Palette.accent).frame(width: 5, height: 5)
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(active ? N1Palette.card : Color.clear)
                                .shadow(color: active ? .black.opacity(0.08) : .clear, radius: 1, y: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.055)))

            Spacer()

            if appState.gestureTab == .tap {
                Toggle("长按连发", isOn: $appState.draftBinding.holdRepeat)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12))
                    .help("按住此键时自动连续重复触发短按动作（适合方向键、退格、音量等）")
            }
        }
    }

    private var actionModeBar: some View {
        HStack(spacing: 5) {
            ForEach(ActionModeTab.allCases) { mode in
                let active = currentMode == mode
                Button {
                    switchActionMode(to: mode)
                } label: {
                    Text(mode.rawValue)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .foregroundStyle(active ? N1Palette.accent : N1Palette.secondary)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(active ? N1Palette.accent.opacity(0.14) : Color.primary.opacity(0.05))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(active ? N1Palette.accent : Color.clear, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - 5 Action Mode Editors

    @ViewBuilder
    private var modeEditorBody: some View {
        switch currentMode {
        case .standard:
            standardModeEditor
        case .key:
            keyModeEditor
        case .media:
            mediaModeEditor
        case .hermes:
            hermesModeEditor
        case .advanced:
            advancedModeEditor
        }
    }

    private var standardModeEditor: some View {
        let isDisabled = currentAction.type == "disabled"
        return VStack(spacing: 8) {
            radioOptionCard(
                title: isGlobalProfile ? "保持原始按键行为" : "继承「全局默认」方案",
                subtitle: isGlobalProfile ? "不拦截此按键，按遥控器原生 HID 键码输出。" : "当前方案不单独覆盖此键，自动沿用全局默认配置。",
                selected: !isDisabled
            ) {
                setCurrentAction(.passthrough())
            }
            radioOptionCard(
                title: "禁用此按键",
                subtitle: "拦截按键且不输出任何动作（防止误触）。",
                selected: isDisabled
            ) {
                setCurrentAction(.disabled())
            }
        }
    }

    private var keyModeEditor: some View {
        let keyBinding = Binding<Int>(
            get: { currentAction.keycode ?? 36 },
            set: { newCode in
                var act = currentAction
                act.type = "key"
                act.keycode = newCode
                act.mods = act.mods ?? []
                act.label = KeyCatalog.formatCombo(keycode: newCode, mods: act.mods ?? [])
                setCurrentAction(act)
            }
        )
        let modsBinding = Binding<[String]>(
            get: { currentAction.mods ?? [] },
            set: { newMods in
                var act = currentAction
                act.type = "key"
                act.keycode = act.keycode ?? 36
                act.mods = newMods
                act.label = KeyCatalog.formatCombo(keycode: act.keycode ?? 36, mods: newMods)
                setCurrentAction(act)
            }
        )
        let aliasBinding = Binding<String>(
            get: { currentAction.label ?? "" },
            set: { newVal in
                var act = currentAction
                act.label = newVal.isEmpty ? nil : newVal
                setCurrentAction(act)
            }
        )

        return VStack(alignment: .leading, spacing: 12) {
            ShortcutRecorderView(keycode: keyBinding, mods: modsBinding, isRecording: $appState.isRecordingShortcut)

            VStack(alignment: .leading, spacing: 5) {
                Text("显示别名（可选）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(N1Palette.secondary)
                TextField("例如：复制、下一标签", text: aliasBinding)
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private var mediaModeEditor: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ForEach(KeyCatalog.mediaChoices) { choice in
                let active = currentAction.control == choice.control
                Button {
                    setCurrentAction(.media(choice.control, label: choice.label))
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: choice.symbol)
                            .font(.system(size: 16))
                        Text(choice.label)
                            .font(.system(size: 12, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .foregroundStyle(active ? N1Palette.accent : N1Palette.ink)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(active ? N1Palette.accent.opacity(0.14) : Color.primary.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(active ? N1Palette.accent : N1Palette.border.opacity(0.5), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var hermesModeEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(KeyCatalog.hermesChoices) { choice in
                let active = currentAction.cmd == choice.cmd
                Button {
                    setCurrentAction(.hermes(choice.cmd, label: choice.label))
                } label: {
                    HStack {
                        Text(choice.label)
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        Text(choice.desc)
                            .font(.system(size: 11.5))
                            .foregroundStyle(N1Palette.secondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(active ? N1Palette.accent.opacity(0.14) : Color.primary.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(active ? N1Palette.accent : N1Palette.border.opacity(0.45), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            Text("Hermes 专属动作需配合 Hermes 桌面端插件 n1-remote-draft 使用。")
                .font(.system(size: 11))
                .foregroundStyle(N1Palette.secondary)
                .padding(.top, 4)
        }
    }

    private var advancedModeEditor: some View {
        let advTypeBinding = Binding<String>(
            get: {
                let valid = ["text", "app_launch", "url", "mouse", "script", "macro", "switch_profile"]
                return valid.contains(currentAction.type) ? currentAction.type : "text"
            },
            set: { newType in
                switch newType {
                case "text": setCurrentAction(ActionSpec(type: "text", label: "输入文本", text: ""))
                case "app_launch": setCurrentAction(ActionSpec(type: "app_launch", label: "打开应用", bundleId: ""))
                case "url": setCurrentAction(ActionSpec(type: "url", label: "打开网址", url: "https://"))
                case "mouse": setCurrentAction(.mouseScroll(dx: 0, dy: -5))
                case "script": setCurrentAction(ActionSpec(type: "script", label: "快捷指令", kind: "shortcut", code: ""))
                case "macro": setCurrentAction(ActionSpec(type: "macro", label: "多步宏", steps: []))
                case "switch_profile": setCurrentAction(ActionSpec(type: "switch_profile", label: "轮换方案", profileId: nil))
                default: break
                }
            }
        )

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("动作类型")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(N1Palette.secondary)
                Picker("高级动作类型", selection: advTypeBinding) {
                    Text("文本片段").tag("text")
                    Text("打开应用").tag("app_launch")
                    Text("打开网址").tag("url")
                    Text("鼠标滚轮 / 点击").tag("mouse")
                    Text("脚本 / 快捷指令").tag("script")
                    Text("多步宏序列").tag("macro")
                    Text("切换配置方案").tag("switch_profile")
                }
                .labelsHidden()
                .frame(width: 210)
            }

            advancedDetailFields(type: advTypeBinding.wrappedValue)
        }
    }

    @ViewBuilder
    private func advancedDetailFields(type: String) -> some View {
        switch type {
        case "text":
            TextEditor(text: Binding(
                get: { currentAction.text ?? "" },
                set: { var a = currentAction; a.text = $0; setCurrentAction(a) }
            ))
            .font(.system(size: 12.5))
            .frame(height: 82)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(N1Palette.field))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(N1Palette.border))

        case "app_launch":
            TextField("目标应用 Bundle ID 或名称（例如 com.nousresearch.hermes）", text: Binding(
                get: { currentAction.bundleId ?? currentAction.appName ?? "" },
                set: {
                    var a = currentAction
                    a.bundleId = $0
                    a.appName = $0
                    a.label = $0.isEmpty ? "打开应用" : "打开 \($0)"
                    setCurrentAction(a)
                }
            ))
            .textFieldStyle(.roundedBorder)

        case "url":
            TextField("https://example.com", text: Binding(
                get: { currentAction.url ?? "" },
                set: { var a = currentAction; a.url = $0; setCurrentAction(a) }
            ))
            .textFieldStyle(.roundedBorder)

        case "mouse":
            let mAct = Binding<String>(
                get: { currentAction.action ?? "scroll" },
                set: {
                    if $0 == "scroll" { setCurrentAction(.mouseScroll(dx: 0, dy: -5)) }
                    else { setCurrentAction(ActionSpec(type: "mouse", label: $0 == "right_click" ? "鼠标右键" : "鼠标左键", action: $0)) }
                }
            )
            HStack(spacing: 12) {
                Picker("鼠标操作", selection: mAct) {
                    Text("滚轮滚动").tag("scroll")
                    Text("左键单击").tag("click")
                    Text("右键单击").tag("right_click")
                }
                .frame(width: 190)

                if mAct.wrappedValue == "scroll" {
                    Stepper("垂直步长：\(currentAction.dy ?? -5)", value: Binding(
                        get: { currentAction.dy ?? -5 },
                        set: { var a = currentAction; a.dy = $0; a.label = $0 >= 0 ? "向上滚动" : "向下滚动"; setCurrentAction(a) }
                    ), in: -30...30)
                }
            }

        case "script":
            let kindBinding = Binding<String>(
                get: { currentAction.kind ?? "shortcut" },
                set: { var a = currentAction; a.kind = $0; a.code = ""; setCurrentAction(a) }
            )
            VStack(alignment: .leading, spacing: 8) {
                Picker("执行引擎", selection: kindBinding) {
                    Text("macOS 快捷指令 (shortcuts run)").tag("shortcut")
                    Text("AppleScript").tag("applescript")
                    Text("Shell 命令（5 秒超时）").tag("shell")
                }
                .frame(width: 280)

                if kindBinding.wrappedValue == "shortcut" {
                    TextField("快捷指令精确名称", text: Binding(
                        get: { currentAction.code ?? "" },
                        set: { var a = currentAction; a.code = $0; a.label = "快捷指令：\($0)"; setCurrentAction(a) }
                    ))
                    .textFieldStyle(.roundedBorder)
                } else {
                    TextEditor(text: Binding(
                        get: { currentAction.code ?? "" },
                        set: { var a = currentAction; a.code = $0; setCurrentAction(a) }
                    ))
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 76)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(N1Palette.field))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(N1Palette.border))
                }
            }

        case "switch_profile":
            Picker("目标方案", selection: Binding<String>(
                get: { currentAction.profileId ?? "" },
                set: { newId in
                    var a = currentAction
                    a.profileId = newId.isEmpty ? nil : newId
                    if newId.isEmpty {
                        a.label = "轮换方案"
                    } else if let pName = appState.profilesConfig.profiles.first(where: { $0.id == newId })?.name {
                        a.label = "切换：\(pName)"
                    } else {
                        a.label = "切换方案"
                    }
                    setCurrentAction(a)
                }
            )) {
                Text("循环切换所有方案").tag("")
                ForEach(appState.profilesConfig.profiles) { p in
                    Text("切换到：\(p.name)").tag(p.id)
                }
            }
            .frame(width: 260)

        case "macro":
            macroBuilder

        default:
            EmptyView()
        }
    }

    private var macroBuilder: some View {
        let steps = currentAction.steps ?? []
        return VStack(alignment: .leading, spacing: 8) {
            if steps.isEmpty {
                Text("暂无步骤，点击下方按钮添加宏步骤。")
                    .font(.system(size: 12))
                    .foregroundStyle(N1Palette.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            } else {
                ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                    HStack(spacing: 8) {
                        Text("\(idx + 1)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Color.primary.opacity(0.08)))

                        Text(step.action.displayLabel)
                            .font(.system(size: 12, weight: .medium))
                        Spacer()

                        Stepper("\(step.delayMs) ms", value: Binding(
                            get: { step.delayMs },
                            set: { val in
                                var next = steps
                                guard idx < next.count else { return }
                                next[idx].delayMs = val
                                var act = currentAction
                                act.steps = next
                                setCurrentAction(act)
                            }
                        ), in: 0...3000, step: 20)
                        .font(.system(size: 11, design: .monospaced))
                        .controlSize(.small)

                        Button {
                            var next = steps
                            guard idx < next.count else { return }
                            next.remove(at: idx)
                            var act = currentAction
                            act.steps = next
                            setCurrentAction(act)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(N1Palette.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.045)))
                }
            }

            HStack(spacing: 6) {
                Button("+ 添加按键 (⌘C)") {
                    appendMacroStep(MacroStep(action: .key(8, mods: ["cmd"], label: "⌘ C"), delayMs: 80))
                }
                .controlSize(.small)
                Button("+ 添加媒体键") {
                    appendMacroStep(MacroStep(action: .media("play_pause", label: "播放 / 暂停"), delayMs: 80))
                }
                .controlSize(.small)

                TextField("输入文本后回车添加", text: $appState.newMacroText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit {
                        let t = appState.newMacroText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !t.isEmpty else { return }
                        appendMacroStep(MacroStep(action: ActionSpec(type: "text", label: "文本：\(t.prefix(10))", text: t), delayMs: 80))
                        appState.newMacroText = ""
                    }
            }
        }
    }

    // MARK: - Footer

    private var inspectorFooter: some View {
        HStack(spacing: 8) {
            Button("测试触发") {
                appState.testAction(currentAction)
            }
            .disabled(currentAction.type == "passthrough" || currentAction.type == "disabled")

            Button("恢复默认") {
                appState.isRecordingShortcut = false
                appState.draftBinding = KeyBinding()
                saveDraft()
            }

            Spacer()

            if isDirty {
                Text("未保存更改")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(N1Palette.amber)
            }

            Button("保存生效 (⌘S)") {
                saveDraft()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!isDirty || appState.isRecordingShortcut)
        }
    }

    // MARK: - Helpers

    private func reloadDraft() {
        appState.isRecordingShortcut = false
        let stored = editingProfile?.bindings[selectedButtonId] ?? KeyBinding()
        appState.draftBinding = stored
        appState.savedBindingSnapshot = stored
    }

    private func saveDraft() {
        appState.isRecordingShortcut = false
        var cleaned = appState.draftBinding
        if cleaned.tap?.type == "passthrough" { cleaned.tap = nil }
        if cleaned.longPress?.type == "passthrough" { cleaned.longPress = nil }
        if cleaned.doubleTap?.type == "passthrough" { cleaned.doubleTap = nil }
        if appState.saveBinding(profileId: editingProfileId, buttonId: selectedButtonId, binding: cleaned) {
            appState.draftBinding = cleaned
            appState.savedBindingSnapshot = cleaned
        }
    }

    private func setCurrentAction(_ action: ActionSpec) {
        let val: ActionSpec? = action.type == "passthrough" ? nil : action
        switch appState.gestureTab {
        case .tap: appState.draftBinding.tap = val
        case .longPress: appState.draftBinding.longPress = val
        case .doubleTap: appState.draftBinding.doubleTap = val
        }
    }

    private func hasCustomAction(for tab: GestureTab) -> Bool {
        let a: ActionSpec?
        switch tab {
        case .tap: a = appState.draftBinding.tap
        case .longPress: a = appState.draftBinding.longPress
        case .doubleTap: a = appState.draftBinding.doubleTap
        }
        return a != nil && a?.type != "passthrough"
    }

    private func switchActionMode(to mode: ActionModeTab) {
        guard mode != currentMode else { return }
        appState.isRecordingShortcut = false
        switch mode {
        case .standard: setCurrentAction(.passthrough())
        case .key: setCurrentAction(.key(36, mods: [], label: "↩"))
        case .media: setCurrentAction(.media("play_pause", label: "播放 / 暂停"))
        case .hermes: setCurrentAction(.hermes("session.prev", label: "上一个对话"))
        case .advanced: setCurrentAction(ActionSpec(type: "text", label: "文本片段", text: ""))
        }
    }

    private func appendMacroStep(_ step: MacroStep) {
        var act = currentAction
        act.type = "macro"
        var steps = act.steps ?? []
        steps.append(step)
        act.steps = steps
        setCurrentAction(act)
    }

    private func radioOptionCard(title: String, subtitle: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(selected ? N1Palette.accent : N1Palette.secondary)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(N1Palette.ink)
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(N1Palette.secondary)
                }
                Spacer()
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? N1Palette.accent.opacity(0.11) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? N1Palette.accent : N1Palette.border.opacity(0.55), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
