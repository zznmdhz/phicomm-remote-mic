import AppKit
import N1Core
import SwiftUI

struct RemoteVisualView: View {
    @ObservedObject var appState: AppState
    @Binding var selectedButtonId: String
    @Binding var editingProfileId: String

    private var activeProfileId: String { appState.focus.activeProfileId }
    private var overrideProfileId: String? { appState.focus.overrideProfileId }

    var body: some View {
        SectionCard(padding: 12) {
            VStack(spacing: 10) {
                // Stage Topbar: Profile Selector + View Switcher
                HStack(spacing: 8) {
                    Picker("方案", selection: $editingProfileId) {
                        ForEach(appState.profilesConfig.profiles) { profile in
                            Text(profile.id == activeProfileId ? "\(profile.name)（生效中）" : profile.name)
                                .tag(profile.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: 165)

                    if editingProfileId == activeProfileId {
                        StatusPill(
                            text: overrideProfileId != nil ? "已固定" : "生效中",
                            tone: overrideProfileId != nil ? .accent : .green
                        )
                    }

                    Spacer(minLength: 4)

                    Picker("视图", selection: $appState.stageViewMode) {
                        ForEach(StageViewMode.allCases, id: \.self) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 126)
                }

                Divider()

                if appState.stageViewMode == .remote {
                    remoteCanvas
                } else {
                    overviewTable
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Interactive Remote Canvas

    private var remoteCanvas: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .top) {
                // Live key press floating pill
                if let banner = appState.liveKeyBanner {
                    Text(banner)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.black.opacity(0.84)))
                        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .zIndex(10)
                }

                // Remote figure (269 × 950 aspect ratio)
                GeometryReader { geo in
                    let scale = max(0.01, min(geo.size.width / 269.0, geo.size.height / 950.0))
                    let w = 269.0 * scale
                    let h = 950.0 * scale

                    ZStack {
                        if !appState.useVectorAsset, let img = RemoteAssetLoader.cachedWebP {
                            Image(nsImage: img)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: w, height: h)
                                .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 8)
                                .allowsHitTesting(false)
                        } else {
                            N1VectorRemoteBody()
                                .frame(width: w, height: h)
                                .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 8)
                                .allowsHitTesting(false)
                        }

                        // Visual-only overlay (all hit-testing handled by single math hit-tester below)
                        ZStack {
                            ForEach(PhysicalButtonSpec.all) { spec in
                                buttonHotspot(spec: spec, scale: scale)
                            }
                        }
                        .frame(width: w, height: h)
                        .allowsHitTesting(false)
                    }
                    .frame(width: w, height: h)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            let hit = hitTestButton(at: location, scale: scale)
                            appState.setHoveredButton(hit?.id)
                        case .ended:
                            appState.setHoveredButton(nil)
                        }
                    }
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { value in
                                if let hit = hitTestButton(at: value.location, scale: scale) {
                                    selectedButtonId = hit.id
                                }
                            }
                    )
                    .help(hoveredHelpText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minHeight: 240, maxHeight: .infinity)
                .padding(.top, 16)
            }
            .frame(maxHeight: .infinity)
            .animation(.easeOut(duration: 0.16), value: appState.liveKeyBanner)

            Divider()

            // Legend + Asset toggle
            HStack(spacing: 12) {
                legendDot(color: N1Palette.amber, filled: true, label: "已自定义")
                legendDot(color: N1Palette.accent, filled: false, label: "继承全局")
                legendDot(color: N1Palette.secondary, filled: true, label: "仅红外")
                Spacer()
                if RemoteAssetLoader.cachedWebP != nil {
                    Button(appState.useVectorAsset ? "实拍视图" : "矢量视图") {
                        appState.useVectorAsset.toggle()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(maxHeight: .infinity)
        .onDisappear {
            appState.setHoveredButton(nil)
        }
    }

    @ViewBuilder
    private func buttonHotspot(spec: PhysicalButtonSpec, scale: CGFloat) -> some View {
        let state = bindingState(for: spec.id)
        let isSelected = selectedButtonId == spec.id
        let isHovered = appState.hoveredButtonId == spec.id
        let isLive = appState.livePressedButtonId == spec.id
        let isLearning = appState.hid.learn.active && appState.hid.learn.buttonId == spec.id

        let strokeColor: Color = isLive
            ? N1Palette.green
            : isLearning
                ? N1Palette.amber
                : isSelected
                    ? Color(red: 0.38, green: 0.65, blue: 0.98)
                    : isHovered
                        ? Color.white.opacity(0.75)
                        : Color.clear

        let fillColor: Color = isLive
            ? N1Palette.green.opacity(0.42)
            : isLearning
                ? N1Palette.amber.opacity(0.26)
                : isSelected
                    ? Color(red: 0.25, green: 0.52, blue: 0.96).opacity(0.24)
                    : isHovered
                        ? Color.white.opacity(0.14)
                        : Color.clear

        ZStack {
            switch spec.geometry {
            case let .circle(cx, cy, r):
                Circle()
                    .fill(fillColor)
                    .overlay(Circle().strokeBorder(strokeColor, lineWidth: isSelected || isLive ? 2.4 : 1.5))
                    .frame(width: r * 2 * scale, height: r * 2 * scale)
                    .position(x: cx * scale, y: cy * scale)

            case let .dpad(startDeg, endDeg, glyphX, glyphY):
                let wedge = AnnularWedge(
                    innerRatio: 60.0 / 108.0,
                    outerRatio: 1.0,
                    startAngle: .degrees(startDeg),
                    endAngle: .degrees(endDeg)
                )
                ZStack {
                    wedge
                        .fill(fillColor)
                        .overlay(wedge.stroke(strokeColor, lineWidth: isSelected || isLive ? 2.2 : 1.3))
                        .frame(width: 216 * scale, height: 216 * scale)
                        .position(x: 133 * scale, y: 292 * scale)

                    Text(spec.glyph)
                        .font(.system(size: max(10, 16 * scale), weight: .bold))
                        .foregroundStyle(Color.white.opacity(isSelected ? 0.98 : 0.72))
                        .position(x: glyphX * scale, y: glyphY * scale)
                }
            }

            // Micro-badge overlay
            if state.kind == .custom {
                Circle()
                    .fill(N1Palette.amber)
                    .overlay(Circle().strokeBorder(Color(red: 0.1, green: 0.11, blue: 0.14), lineWidth: 1.2))
                    .frame(width: max(7, 10 * scale), height: max(7, 10 * scale))
                    .position(x: spec.badgeX * scale, y: spec.badgeY * scale)
            } else if state.kind == .inherited {
                Circle()
                    .fill(Color(red: 0.1, green: 0.11, blue: 0.14))
                    .overlay(Circle().strokeBorder(N1Palette.accent, lineWidth: 1.6))
                    .frame(width: max(7, 9.5 * scale), height: max(7, 9.5 * scale))
                    .position(x: spec.badgeX * scale, y: spec.badgeY * scale)
            } else if state.kind == .irOnly {
                Text("IR")
                    .font(.system(size: max(7.5, 9.5 * scale), weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.82))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.black.opacity(0.76)))
                    .position(x: 209 * scale, y: 166 * scale)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Full-Key Overview Table

    private var overviewTable: some View {
        ScrollView {
            VStack(spacing: 3) {
                HStack(spacing: 6) {
                    Text("按键").frame(width: 72, alignment: .leading)
                    Text("短按").frame(maxWidth: .infinity, alignment: .leading)
                    Text("长按").frame(width: 58, alignment: .leading)
                    Text("双击").frame(width: 58, alignment: .leading)
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(N1Palette.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)

                ForEach(PhysicalButtonSpec.all) { spec in
                    let info = bindingState(for: spec.id)
                    let selected = selectedButtonId == spec.id
                    let isLive = appState.livePressedButtonId == spec.id

                    Button {
                        selectedButtonId = spec.id
                    } label: {
                        HStack(spacing: 6) {
                            HStack(spacing: 4) {
                                Text(spec.label)
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                if info.binding?.holdRepeat == true {
                                    Text("连")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(N1Palette.accent)
                                        .padding(.horizontal, 3)
                                        .background(Capsule().fill(N1Palette.accent.opacity(0.14)))
                                }
                            }
                            .frame(width: 72, alignment: .leading)

                            Text(spec.isIROnly ? "仅红外" : (info.tapLabel))
                                .font(.system(size: 11.5))
                                .foregroundStyle(info.kind == .custom ? N1Palette.ink : N1Palette.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Text(info.longLabel)
                                .font(.system(size: 11))
                                .foregroundStyle(N1Palette.secondary)
                                .lineLimit(1)
                                .frame(width: 58, alignment: .leading)

                            Text(info.doubleLabel)
                                .font(.system(size: 11))
                                .foregroundStyle(N1Palette.secondary)
                                .lineLimit(1)
                                .frame(width: 58, alignment: .leading)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isLive ? N1Palette.green.opacity(0.18) : selected ? N1Palette.accent.opacity(0.14) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(minHeight: 200, maxHeight: .infinity)
    }

    // MARK: - Helpers

    private var hoveredHelpText: String {
        guard let id = appState.hoveredButtonId,
              let spec = PhysicalButtonSpec.byId[id] else {
            return ""
        }
        return "\(spec.label) — \(bindingState(for: id).summary)"
    }

    private func hitTestButton(at pt: CGPoint, scale: CGFloat) -> PhysicalButtonSpec? {
        guard scale > 0 else { return nil }
        let rx = pt.x / scale
        let ry = pt.y / scale

        // 1. Check all circular buttons first (includes OK center inside D-pad ring)
        for spec in PhysicalButtonSpec.all {
            if case let .circle(cx, cy, r) = spec.geometry {
                if hypot(rx - cx, ry - cy) <= r {
                    return spec
                }
            }
        }

        // 2. Check D-pad annular ring (center 133, 292; r in 60...108)
        let dx = rx - 133.0
        let dy = ry - 292.0
        let dist = hypot(dx, dy)
        if dist >= 60.0 && dist <= 108.0 {
            let deg = atan2(dy, dx) * 180.0 / .pi
            let id: String
            if deg >= -135.0 && deg < -45.0 {
                id = "up"
            } else if deg >= -45.0 && deg < 45.0 {
                id = "right"
            } else if deg >= 45.0 && deg < 135.0 {
                id = "down"
            } else {
                id = "left"
            }
            return PhysicalButtonSpec.byId[id]
        }

        return nil
    }

    private enum BindingKind { case custom, inherited, irOnly, raw }

    private struct ButtonVisualState {
        let kind: BindingKind
        let binding: KeyBinding?
        let tapLabel: String
        let longLabel: String
        let doubleLabel: String
        let summary: String
    }

    private func bindingState(for buttonId: String) -> ButtonVisualState {
        if PhysicalButtonSpec.byId[buttonId]?.isIROnly == true {
            return .init(kind: .irOnly, binding: nil, tapLabel: "仅红外", longLabel: "—", doubleLabel: "—", summary: "仅红外 (IR)")
        }
        let profiles = appState.profilesConfig.profiles
        let profile = profiles.first(where: { $0.id == editingProfileId }) ?? profiles.first
        let global = profiles.first(where: { $0.isGlobal || $0.id == "global" })

        if let own = profile?.bindings[buttonId], !own.isEmptyOrDefault {
            let tap = own.tap.map { summarize($0) } ?? "原始按键"
            let lp = own.longPress.map { summarize($0) } ?? "—"
            let dt = own.doubleTap.map { summarize($0) } ?? "—"
            return .init(kind: .custom, binding: own, tapLabel: tap, longLabel: lp, doubleLabel: dt, summary: tap)
        }
        if let p = profile, !p.isGlobal, let inh = global?.bindings[buttonId], !inh.isEmptyOrDefault {
            let tap = inh.tap.map { summarize($0) } ?? "原始按键"
            let lp = inh.longPress.map { summarize($0) } ?? "—"
            let dt = inh.doubleTap.map { summarize($0) } ?? "—"
            return .init(kind: .inherited, binding: inh, tapLabel: "\(tap) (继承)", longLabel: lp, doubleLabel: dt, summary: "继承：\(tap)")
        }
        return .init(kind: .raw, binding: nil, tapLabel: "原始按键", longLabel: "—", doubleLabel: "—", summary: "原始按键")
    }

    private func summarize(_ action: ActionSpec) -> String {
        if action.type == "key", let kc = action.keycode {
            if let l = action.label, !l.isEmpty, !l.hasPrefix("键码 ") { return l }
            return KeyCatalog.formatCombo(keycode: kc, mods: action.mods ?? [])
        }
        return action.displayLabel
    }

    private func legendDot(color: Color, filled: Bool, label: String) -> some View {
        HStack(spacing: 4) {
            if filled {
                Circle().fill(color).frame(width: 6.5, height: 6.5)
            } else {
                Circle().strokeBorder(color, lineWidth: 1.5).frame(width: 6.5, height: 6.5)
            }
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(N1Palette.secondary)
        }
    }
}

// MARK: - Crisp Pure-SwiftUI Vector Fallback of Phicomm N1 Remote

struct N1VectorRemoteBody: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / 269.0, geo.size.height / 950.0)
            ZStack {
                RoundedRectangle(cornerRadius: 52 * s, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.21, green: 0.23, blue: 0.26), Color(red: 0.11, green: 0.12, blue: 0.15)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 52 * s, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 1.5)
                    )

                // Top labels
                Text("OTT")
                    .font(.system(size: 16 * s, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .position(x: 58 * s, y: 88 * s)
                Text("TV")
                    .font(.system(size: 16 * s, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .position(x: 209 * s, y: 88 * s)

                // Power buttons
                vectorCircleBtn(cx: 58, cy: 141, r: 29, scale: s, icon: "power", color: Color(red: 0.90, green: 0.34, blue: 0.30))
                vectorCircleBtn(cx: 209, cy: 141, r: 29, scale: s, icon: "power", color: .white.opacity(0.88))

                // D-Pad ring + OK
                Circle()
                    .fill(Color(red: 0.16, green: 0.18, blue: 0.21))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.15), lineWidth: 1.2))
                    .frame(width: 214 * s, height: 214 * s)
                    .position(x: 133 * s, y: 292 * s)

                Circle()
                    .fill(Color(red: 0.20, green: 0.22, blue: 0.26))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.20), lineWidth: 1.2))
                    .frame(width: 110 * s, height: 110 * s)
                    .position(x: 133 * s, y: 292 * s)
                Text("OK")
                    .font(.system(size: 24 * s, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .position(x: 133 * s, y: 292 * s)

                // Function rows
                vectorCircleBtn(cx: 56, cy: 454, r: 29.5, scale: s, icon: "arrow.uturn.backward", color: .white.opacity(0.88))
                vectorCircleBtn(cx: 132, cy: 454, r: 29.5, scale: s, icon: "mic.fill", color: Color(red: 0.96, green: 0.65, blue: 0.14))
                vectorCircleBtn(cx: 210, cy: 454, r: 29.5, scale: s, icon: "plus", color: .white.opacity(0.88))

                vectorCircleBtn(cx: 56, cy: 540, r: 29.5, scale: s, icon: "house.fill", color: .white.opacity(0.88))
                vectorCircleBtn(cx: 132, cy: 540, r: 29.5, scale: s, icon: "line.3.horizontal", color: .white.opacity(0.88))
                vectorCircleBtn(cx: 210, cy: 540, r: 29.5, scale: s, icon: "minus", color: .white.opacity(0.88))

                Text("PHICOMM")
                    .font(.system(size: 19 * s, weight: .bold))
                    .tracking(2 * s)
                    .foregroundStyle(Color.white.opacity(0.75))
                    .position(x: 134 * s, y: 836 * s)
            }
        }
    }

    private func vectorCircleBtn(cx: CGFloat, cy: CGFloat, r: CGFloat, scale s: CGFloat, icon: String, color: Color) -> some View {
        ZStack {
            Circle()
                .fill(Color(red: 0.15, green: 0.17, blue: 0.20))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                .frame(width: r * 2 * s, height: r * 2 * s)
            Image(systemName: icon)
                .font(.system(size: 20 * s, weight: .semibold))
                .foregroundStyle(color)
        }
        .position(x: cx * s, y: cy * s)
    }
}
