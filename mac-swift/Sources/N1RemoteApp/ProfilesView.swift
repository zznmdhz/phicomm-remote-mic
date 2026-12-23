import AppKit
import N1Core
import SwiftUI
import UniformTypeIdentifiers

struct ProfilesView: View {
    @ObservedObject var appState: AppState
    let onEditProfile: (String) -> Void

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 14) {
                profilesMainColumn
                    .frame(maxWidth: .infinity)

                VStack(spacing: 14) {
                    presetsCard
                    backupCard
                }
                .frame(width: 292)
            }
            .padding(.bottom, 8)
        }
        .alert("恢复出厂默认配置？", isPresented: $appState.showingResetConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认恢复", role: .destructive) {
                appState.resetAllProfiles()
            }
        } message: {
            Text("所有自定义按键映射和应用方案将被重置为初始默认状态。")
        }
    }

    // MARK: - Profile Cards

    private var profilesMainColumn: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("按键方案与前台应用规则")
                            .font(.system(size: 14.5, weight: .semibold))
                        Text("优先级：手动固定方案 > 匹配前台应用方案 > 全局默认（未覆盖键自动继承全局）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(N1Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        if appState.focus.overrideProfileId != nil {
                            Button("恢复自动切换") {
                                appState.setProfileOverride(nil)
                            }
                            .controlSize(.small)
                        }
                        Button("+ 新建方案") {
                            appState.showingNewProfileForm.toggle()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                if appState.showingNewProfileForm {
                    HStack(spacing: 8) {
                        TextField("方案名称，例如：Keynote 演示", text: $appState.newProfileName)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { createProfileSubmit() }
                        Button("创建") { createProfileSubmit() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(appState.newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("取消") {
                            appState.showingNewProfileForm = false
                            appState.newProfileName = ""
                        }
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.035)))
                }

                VStack(spacing: 10) {
                    ForEach(appState.profilesConfig.profiles) { profile in
                        profileRowCard(profile)
                    }
                }
            }
        }
    }

    private func profileRowCard(_ profile: Profile) -> some View {
        let isActive = profile.id == appState.focus.activeProfileId
        let isPinned = profile.id == appState.focus.overrideProfileId

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(profile.name)
                            .font(.system(size: 14, weight: .semibold))
                        if profile.isGlobal {
                            StatusPill(text: "全局兜底", tone: .neutral)
                        }
                        if isPinned {
                            StatusPill(text: "已手动固定", tone: .accent)
                        } else if isActive {
                            StatusPill(text: "当前生效", tone: .green, dot: true)
                        }
                    }
                    Text("已自定义 \(profile.bindings.count) 颗按键\(profile.isGlobal ? " · 未匹配特定应用时自动生效" : "")")
                        .font(.system(size: 11.5))
                        .foregroundStyle(N1Palette.secondary)
                }
                Spacer()
                if !profile.isGlobal {
                    Toggle("", isOn: Binding(
                        get: { profile.enabled },
                        set: { enabled in appState.setProfileEnabled(id: profile.id, enabled: enabled) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }

            if !profile.isGlobal {
                VStack(alignment: .leading, spacing: 6) {
                    Text("关联前台应用 (Bundle ID)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(N1Palette.secondary)

                    FlowHStack(spacing: 6) {
                        ForEach(profile.matchBundleIds, id: \.self) { bid in
                            HStack(spacing: 4) {
                                Text(bid)
                                    .font(.system(size: 11, design: .monospaced))
                                Button {
                                    appState.removeBundleId(bid, from: profile.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(N1Palette.secondary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6).fill(N1Palette.field))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(N1Palette.border, lineWidth: 1))
                        }

                        Button("+ 添加应用") {
                            if appState.pickingAppsProfileId == profile.id {
                                appState.pickingAppsProfileId = nil
                            } else {
                                appState.pickingAppsProfileId = profile.id
                                appState.appSearchQuery = ""
                                appState.refreshInstalledApps()
                            }
                        }
                        .controlSize(.small)
                    }
                }

                if appState.pickingAppsProfileId == profile.id {
                    appPickerPanel(for: profile)
                }
            }

            Divider()

            HStack(spacing: 8) {
                Button("配置按键") {
                    onEditProfile(profile.id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button(isPinned ? "取消固定" : "固定生效") {
                    appState.setProfileOverride(isPinned ? nil : profile.id)
                }
                .controlSize(.small)
                .disabled(!profile.enabled && !isPinned)

                Spacer()

                if !profile.isGlobal {
                    Button("删除", role: .destructive) {
                        appState.deleteProfile(id: profile.id)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isActive ? N1Palette.accent : N1Palette.border.opacity(0.65), lineWidth: isActive ? 1.4 : 1)
        )
    }

    private func appPickerPanel(for profile: Profile) -> some View {
        let existing = Set(profile.matchBundleIds)
        let q = appState.appSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = appState.installedApps
            .filter { !existing.contains($0.bundleId) }
            .filter { q.isEmpty || $0.name.lowercased().contains(q) || $0.bundleId.lowercased().contains(q) }
            .prefix(16)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("搜索本机应用或输入 Bundle ID（如 com.apple.Safari）", text: $appState.appSearchQuery)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit {
                        let raw = appState.appSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !raw.isEmpty {
                            appState.addBundleId(raw, to: profile.id)
                            appState.appSearchQuery = ""
                        }
                    }
                Button("添加") {
                    let raw = appState.appSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !raw.isEmpty {
                        appState.addBundleId(raw, to: profile.id)
                        appState.appSearchQuery = ""
                    }
                }
                .controlSize(.small)
                Button("完成") {
                    appState.pickingAppsProfileId = nil
                }
                .controlSize(.small)
            }

            ScrollView {
                VStack(spacing: 3) {
                    ForEach(Array(filtered)) { app in
                        Button {
                            appState.addBundleId(app.bundleId, to: profile.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                                    .resizable()
                                    .frame(width: 18, height: 18)
                                Text(app.name)
                                    .font(.system(size: 12, weight: .medium))
                                if app.running {
                                    StatusPill(text: "运行中", tone: .green)
                                }
                                Spacer()
                                Text(app.bundleId)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(N1Palette.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.03)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 165)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(N1Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(N1Palette.border, lineWidth: 1))
    }

    // MARK: - Sidebar: Presets & Backup

    private var presetsCard: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("一键场景模板")
                        .font(.system(size: 14, weight: .semibold))
                    Text("快速导入常用遥控场景，导入后可任意微调")
                        .font(.system(size: 11.5))
                        .foregroundStyle(N1Palette.secondary)
                }

                VStack(spacing: 8) {
                    ForEach(appState.presets) { preset in
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text(preset.description)
                                    .font(.system(size: 11))
                                    .foregroundStyle(N1Palette.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Button("添加") {
                                appState.applyPreset(presetId: preset.id)
                            }
                            .controlSize(.small)
                        }
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.035)))
                    }
                }
            }
        }
    }

    private var backupCard: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("配置备份与迁移")
                        .font(.system(size: 14, weight: .semibold))
                    Text("使用原生 macOS 文件面板导入/导出 JSON 配置")
                        .font(.system(size: 11.5))
                        .foregroundStyle(N1Palette.secondary)
                }

                VStack(spacing: 7) {
                    Button {
                        exportWithSavePanel()
                    } label: {
                        Label("导出全部配置 (.json)", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.regular)

                    Button {
                        importWithOpenPanel()
                    } label: {
                        Label("导入配置文件 (.json)", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.regular)

                    Button(role: .destructive) {
                        appState.showingResetConfirm = true
                    } label: {
                        Label("恢复出厂默认", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.regular)
                }
            }
        }
    }

    private func createProfileSubmit() {
        let trimmed = appState.newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appState.createProfile(name: trimmed)
        appState.newProfileName = ""
        appState.showingNewProfileForm = false
    }

    private func exportWithSavePanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "n1-remote-profiles.json"
        if panel.runModal() == .OK, let url = panel.url {
            appState.exportProfiles(to: url)
        }
    }

    private func importWithOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            appState.importProfiles(from: url)
        }
    }
}

// Simple wrapping horizontal stack for tags (macOS 14 Layout API)
struct FlowHStack: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 400
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x + s.width > maxW && x > 0 {
                x = 0
                y += rowH + spacing
                rowH = 0
            }
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowH: CGFloat = 0
        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowH + spacing
                rowH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}
