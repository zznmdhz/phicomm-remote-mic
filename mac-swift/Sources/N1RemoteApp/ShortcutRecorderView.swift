import AppKit
import SwiftUI

// MARK: - Native AppKit NSEvent Key Capture View

final class KeyCaptureNSView: NSView {
    var isRecording: Bool = false {
        didSet {
            if isRecording {
                window?.makeFirstResponder(self)
                installMonitor()
                installWindowResignObserver()
            } else {
                removeMonitor()
                removeWindowResignObserver()
            }
            needsDisplay = true
        }
    }
    var onCaptured: ((Int, [String]) -> Void)?
    var onCancel: (() -> Void)?

    private var localKeyMonitor: Any?
    private var windowResignObserver: NSObjectProtocol?

    deinit {
        removeMonitor()
        removeWindowResignObserver()
    }

    override var acceptsFirstResponder: Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && isRecording {
            cancelRecording()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && isRecording {
            window?.makeFirstResponder(self)
            installMonitor()
            installWindowResignObserver()
        }
    }

    override func becomeFirstResponder() -> Bool {
        true
    }

    override func resignFirstResponder() -> Bool {
        if isRecording {
            cancelRecording()
        }
        return true
    }

    private func cancelRecording() {
        guard isRecording else { return }
        isRecording = false
        onCancel?()
    }

    private func installMonitor() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            guard self.window?.isKeyWindow == true else {
                self.cancelRecording()
                return event
            }
            self.processCapturedEvent(event)
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }

    private func installWindowResignObserver() {
        removeWindowResignObserver()
        guard let win = window else { return }
        windowResignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            self?.cancelRecording()
        }
    }

    private func removeWindowResignObserver() {
        if let obs = windowResignObserver {
            NotificationCenter.default.removeObserver(obs)
            windowResignObserver = nil
        }
    }

    private func processCapturedEvent(_ event: NSEvent) {
        let code = Int(event.keyCode)
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Escape without modifiers cancels recording
        if code == 53 && flags.isEmpty {
            cancelRecording()
            return
        }

        var mods: [String] = []
        if flags.contains(.control) { mods.append("ctrl") }
        if flags.contains(.option) { mods.append("opt") }
        if flags.contains(.shift) { mods.append("shift") }
        if flags.contains(.command) { mods.append("cmd") }

        isRecording = false
        onCaptured?(code, mods)
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        processCapturedEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording else {
            return super.performKeyEquivalent(with: event)
        }
        processCapturedEvent(event)
        return true
    }
}

struct NativeKeyCaptureOverlay: NSViewRepresentable {
    @Binding var isRecording: Bool
    let onCaptured: (Int, [String]) -> Void

    func makeNSView(context: Context) -> KeyCaptureNSView {
        let view = KeyCaptureNSView()
        wireCallbacks(view)
        return view
    }

    func updateNSView(_ nsView: KeyCaptureNSView, context: Context) {
        wireCallbacks(nsView)
        if nsView.isRecording != isRecording {
            nsView.isRecording = isRecording
        }
    }

    private func wireCallbacks(_ view: KeyCaptureNSView) {
        let captured = onCaptured
        view.onCaptured = { code, mods in
            DispatchQueue.main.async {
                isRecording = false
                captured(code, mods)
            }
        }
        view.onCancel = {
            DispatchQueue.main.async {
                isRecording = false
            }
        }
    }
}

// MARK: - SwiftUI Shortcut Recorder Component

struct ShortcutRecorderView: View {
    @Binding var keycode: Int
    @Binding var mods: [String]
    @Binding var isRecording: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Recorder capture box
            ZStack {
                NativeKeyCaptureOverlay(isRecording: $isRecording) { newCode, newMods in
                    keycode = newCode
                    mods = KeyCatalog.modOrder.filter { newMods.contains($0) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: 10) {
                    if isRecording {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(N1Palette.accent)
                                .frame(width: 8, height: 8)
                            Text("请直接按下键盘组合键（如 ⌘⇧K），按 Esc 取消…")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(N1Palette.accent)
                        }
                    } else {
                        HStack(spacing: 5) {
                            ForEach(KeyCatalog.modOrder.filter { mods.contains($0) }, id: \.self) { m in
                                KeycapBadge(text: KeyCatalog.modSymbols[m] ?? m, isModifier: true)
                                Text("+")
                                    .font(.system(size: 11))
                                    .foregroundStyle(N1Palette.tertiary)
                            }
                            KeycapBadge(text: KeyCatalog.keycodeLabels[keycode] ?? "Key#\(keycode)")
                        }
                    }

                    Spacer()

                    Button(isRecording ? "取消" : "录制") {
                        isRecording.toggle()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .frame(minHeight: 46)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isRecording ? N1Palette.accent.opacity(0.10) : N1Palette.field)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isRecording ? N1Palette.accent : N1Palette.border,
                        style: StrokeStyle(lineWidth: isRecording ? 1.8 : 1.2, dash: isRecording ? [] : [5, 3])
                    )
            )
            .contentShape(Rectangle())
            .onTapGesture {
                if !isRecording { isRecording = true }
            }

            // Modifier toggles
            VStack(alignment: .leading, spacing: 6) {
                Text("修饰键微调")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(N1Palette.secondary)

                HStack(spacing: 6) {
                    ForEach(KeyCatalog.modOrder, id: \.self) { mod in
                        let active = mods.contains(mod)
                    Button {
                        toggleMod(mod)
                    } label: {
                            Text("\(KeyCatalog.modSymbols[mod] ?? "") \(mod.uppercased())")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .foregroundStyle(active ? N1Palette.accent : N1Palette.secondary)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(active ? N1Palette.accent.opacity(0.14) : Color.primary.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(active ? N1Palette.accent : Color.clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Special & F13-F20 chips
            VStack(alignment: .leading, spacing: 6) {
                Text("常用特殊键与功能键 (F13–F20)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(N1Palette.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 5)], spacing: 5) {
                    ForEach(KeyCatalog.specialKeyChips, id: \.keycode) { chip in
                        let active = keycode == chip.keycode
                        Button {
                            isRecording = false
                            keycode = chip.keycode
                        } label: {
                            Text(chip.label)
                                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .foregroundStyle(active ? Color.white : N1Palette.ink)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(active ? N1Palette.accent : Color.primary.opacity(0.055))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func toggleMod(_ mod: String) {
        isRecording = false
        var set = Set(mods)
        if set.contains(mod) {
            set.remove(mod)
        } else {
            set.insert(mod)
        }
        mods = KeyCatalog.modOrder.filter { set.contains($0) }
    }
}
