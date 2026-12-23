import AppKit
import SwiftUI

// MARK: - Theme & Colors

enum AppThemePreference: String, CaseIterable, Identifiable {
    case auto
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var symbol: String {
        switch self {
        case .auto: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .auto: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum N1Palette {
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let card = Color(nsColor: .controlBackgroundColor)
    static let field = Color(nsColor: .textBackgroundColor)
    static let border = Color(nsColor: .separatorColor)
    static let ink = Color(nsColor: .labelColor)
    static let secondary = Color(nsColor: .secondaryLabelColor)
    static let tertiary = Color(nsColor: .tertiaryLabelColor)

    static let accent = Color.accentColor
    static let green = Color(red: 0.13, green: 0.72, blue: 0.36)
    static let amber = Color(red: 0.90, green: 0.56, blue: 0.08)
    static let red = Color(red: 0.88, green: 0.25, blue: 0.25)
}

// MARK: - Reusable Native macOS Components

enum PillTone {
    case neutral, accent, green, amber, red

    var fg: Color {
        switch self {
        case .neutral: return N1Palette.secondary
        case .accent: return N1Palette.accent
        case .green: return N1Palette.green
        case .amber: return N1Palette.amber
        case .red: return N1Palette.red
        }
    }

    var bg: Color {
        switch self {
        case .neutral: return Color.primary.opacity(0.06)
        case .accent: return N1Palette.accent.opacity(0.14)
        case .green: return N1Palette.green.opacity(0.15)
        case .amber: return N1Palette.amber.opacity(0.15)
        case .red: return N1Palette.red.opacity(0.15)
        }
    }
}

struct StatusPill: View {
    let text: String
    var tone: PillTone = .neutral
    var dot: Bool = false
    var mono: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            if dot {
                Circle()
                    .fill(tone.fg)
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .font(mono ? .system(size: 11, weight: .semibold, design: .monospaced) : .system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tone.fg)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(tone.bg))
    }
}

struct SectionCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(N1Palette.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(N1Palette.border.opacity(0.7), lineWidth: 1)
            )
    }
}

struct InlineBanner: View {
    let icon: String
    let text: String
    var tone: PillTone = .accent

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(tone.fg)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(N1Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tone.bg))
    }
}

struct KeycapBadge: View {
    let text: String
    var isModifier: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(isModifier ? N1Palette.accent : N1Palette.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minWidth: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(N1Palette.field)
                    .shadow(color: Color.black.opacity(0.12), radius: 0.5, x: 0, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(N1Palette.border, lineWidth: 1)
            )
    }
}

// MARK: - Precision Annular Wedge Shape for D-Pad Hit Targets

struct AnnularWedge: Shape {
    let innerRatio: CGFloat
    let outerRatio: CGFloat
    let startAngle: Angle
    let endAngle: Angle

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        let rIn = radius * innerRatio
        let rOut = radius * outerRatio

        var path = Path()
        path.addArc(center: center, radius: rOut, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        path.addArc(center: center, radius: rIn, startAngle: endAngle, endAngle: startAngle, clockwise: true)
        path.closeSubpath()
        return path
    }
}

// MARK: - Remote Image Loader & Vector Fallback

enum RemoteAssetLoader {
    static let cachedWebP: NSImage? = {
        let candidates: [URL?] = [
            Bundle.main.url(forResource: "remote-front", withExtension: "webp"),
            Bundle.main.resourceURL?.appendingPathComponent("remote-front.webp"),
            N1Paths.projectRoot.appendingPathComponent("Resources/remote-front.webp"),
        ]
        for url in candidates.compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: url.path),
               let img = NSImage(contentsOf: url) {
                return img
            }
        }
        return nil
    }()
}

// MARK: - Physical Button Geometry (269 × 950 Coordinate System)

struct PhysicalButtonSpec: Identifiable {
    enum Geometry {
        case circle(cx: CGFloat, cy: CGFloat, r: CGFloat)
        case dpad(startDeg: Double, endDeg: Double, glyphX: CGFloat, glyphY: CGFloat)
    }

    let id: String
    let label: String
    let group: String
    let glyph: String
    let isSystemMicIcon: Bool
    let isIROnly: Bool
    let defaultHid: String?
    let geometry: Geometry
    let badgeX: CGFloat
    let badgeY: CGFloat

    static let all: [PhysicalButtonSpec] = [
        .init(id: "power", label: "OTT 电源", group: "电源", glyph: "⏻", isSystemMicIcon: false, isIROnly: false, defaultHid: "07:66",
              geometry: .circle(cx: 58, cy: 141, r: 30), badgeX: 83, badgeY: 117),
        .init(id: "power_tv", label: "TV 电源", group: "电源", glyph: "TV", isSystemMicIcon: false, isIROnly: true, defaultHid: nil,
              geometry: .circle(cx: 209, cy: 141, r: 30), badgeX: 234, badgeY: 117),
        .init(id: "up", label: "方向上", group: "方向环", glyph: "↑", isSystemMicIcon: false, isIROnly: false, defaultHid: "07:52",
              geometry: .dpad(startDeg: -133, endDeg: -47, glyphX: 133, glyphY: 209), badgeX: 162, badgeY: 200),
        .init(id: "right", label: "方向右", group: "方向环", glyph: "→", isSystemMicIcon: false, isIROnly: false, defaultHid: "07:4F",
              geometry: .dpad(startDeg: -43, endDeg: 43, glyphX: 216, glyphY: 292), badgeX: 232, badgeY: 263),
        .init(id: "down", label: "方向下", group: "方向环", glyph: "↓", isSystemMicIcon: false, isIROnly: false, defaultHid: "07:51",
              geometry: .dpad(startDeg: 47, endDeg: 133, glyphX: 133, glyphY: 375), badgeX: 162, badgeY: 382),
        .init(id: "left", label: "方向左", group: "方向环", glyph: "←", isSystemMicIcon: false, isIROnly: false, defaultHid: "07:50",
              geometry: .dpad(startDeg: 137, endDeg: 223, glyphX: 50, glyphY: 292), badgeX: 35, badgeY: 263),
        .init(id: "ok", label: "确认 / OK", group: "方向环", glyph: "OK", isSystemMicIcon: false, isIROnly: false, defaultHid: "07:28",
              geometry: .circle(cx: 133, cy: 292, r: 56), badgeX: 171, badgeY: 254),
        .init(id: "back", label: "返回", group: "功能键", glyph: "↶", isSystemMicIcon: false, isIROnly: false, defaultHid: "0C:224",
              geometry: .circle(cx: 56, cy: 454, r: 30.5), badgeX: 82, badgeY: 430),
        .init(id: "voice", label: "语音键", group: "功能键", glyph: "mic", isSystemMicIcon: true, isIROnly: false, defaultHid: "07:3E",
              geometry: .circle(cx: 132, cy: 454, r: 30.5), badgeX: 158, badgeY: 430),
        .init(id: "volup", label: "音量加", group: "音量键", glyph: "+", isSystemMicIcon: false, isIROnly: false, defaultHid: "0C:E9",
              geometry: .circle(cx: 210, cy: 454, r: 30.5), badgeX: 236, badgeY: 430),
        .init(id: "home", label: "主页", group: "功能键", glyph: "⌂", isSystemMicIcon: false, isIROnly: false, defaultHid: "0C:223",
              geometry: .circle(cx: 56, cy: 540, r: 30.5), badgeX: 82, badgeY: 516),
        .init(id: "menu", label: "菜单", group: "功能键", glyph: "≡", isSystemMicIcon: false, isIROnly: false, defaultHid: "0C:40",
              geometry: .circle(cx: 132, cy: 540, r: 30.5), badgeX: 158, badgeY: 516),
        .init(id: "voldown", label: "音量减", group: "音量键", glyph: "−", isSystemMicIcon: false, isIROnly: false, defaultHid: "0C:EA",
              geometry: .circle(cx: 210, cy: 540, r: 30.5), badgeX: 236, badgeY: 516),
    ]

    static let byId: [String: PhysicalButtonSpec] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
}

// MARK: - Keycode & Action Catalogs

enum KeyCatalog {
    static let modOrder = ["ctrl", "opt", "shift", "cmd"]
    static let modSymbols: [String: String] = ["cmd": "⌘", "shift": "⇧", "opt": "⌥", "ctrl": "⌃"]

    static let keycodeLabels: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[",
        34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
        42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "空格",
        50: "`", 51: "⌫", 53: "Esc", 54: "右 ⌘", 55: "左 ⌘", 56: "左 ⇧",
        58: "左 ⌥", 59: "左 ⌃", 60: "右 ⇧", 61: "右 ⌥", 62: "右 ⌃",
        64: "F17", 79: "F18", 80: "F19", 90: "F20",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11",
        105: "F13", 106: "F16", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
        115: "Home", 116: "PgUp", 117: "⌦", 118: "F4", 119: "End", 120: "F2",
        121: "PgDn", 122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    static let specialKeyChips: [(keycode: Int, label: String)] = [
        (53, "Esc"), (36, "↩ 回车"), (48, "⇥ Tab"), (49, "空格"), (51, "⌫ 退格"),
        (117, "⌦ Delete"), (126, "↑"), (125, "↓"), (123, "←"), (124, "→"),
        (116, "PgUp"), (121, "PgDn"),
        (105, "F13"), (107, "F14"), (113, "F15"), (106, "F16"),
        (64, "F17"), (79, "F18"), (80, "F19"), (90, "F20"),
    ]

    static let dictationHotkeys: [(code: Int, label: String)] = [
        (60, "右 Shift (⇧)"), (56, "左 Shift (⇧)"),
        (61, "右 Option (⌥)"), (58, "左 Option (⌥)"),
        (62, "右 Control (⌃)"), (59, "左 Control (⌃)"),
        (105, "F13"), (107, "F14"), (113, "F15"),
        (106, "F16"), (64, "F17"), (79, "F18"),
    ]

    struct MediaChoice: Identifiable {
        let control: String
        let label: String
        let symbol: String
        var id: String { control }
    }

    static let mediaChoices: [MediaChoice] = [
        .init(control: "play_pause", label: "播放 / 暂停", symbol: "playpause.fill"),
        .init(control: "next", label: "下一曲", symbol: "forward.end.fill"),
        .init(control: "prev", label: "上一曲", symbol: "backward.end.fill"),
        .init(control: "mute", label: "静音切换", symbol: "speaker.slash.fill"),
        .init(control: "vol_up", label: "系统音量 +", symbol: "speaker.wave.3.fill"),
        .init(control: "vol_down", label: "系统音量 −", symbol: "speaker.wave.1.fill"),
        .init(control: "brightness_up", label: "屏幕亮度 +", symbol: "sun.max.fill"),
        .init(control: "brightness_down", label: "屏幕亮度 −", symbol: "sun.min.fill"),
        .init(control: "mission_control", label: "调度中心", symbol: "rectangle.3.group"),
        .init(control: "lock_screen", label: "锁定屏幕", symbol: "lock.fill"),
        .init(control: "screenshot_area", label: "区域截图", symbol: "scissors"),
    ]

    struct HermesChoice: Identifiable {
        let cmd: String
        let label: String
        let desc: String
        var id: String { cmd }
    }

    static let hermesChoices: [HermesChoice] = [
        .init(cmd: "session.prev", label: "上一个对话", desc: "列表向上切换相邻会话"),
        .init(cmd: "session.next", label: "下一个对话", desc: "列表向下切换相邻会话"),
        .init(cmd: "session.new", label: "新建对话", desc: "创建新的 Hermes 会话 (⌘N)"),
        .init(cmd: "draft.clear", label: "清空未发送草稿", desc: "仅清理当前输入框草稿"),
        .init(cmd: "reply.stop", label: "停止当前回复", desc: "中断生成 (Esc)"),
        .init(cmd: "queue.steer", label: "引导最新排队消息", desc: "触发队列快捷引导"),
        .init(cmd: "palette.open", label: "打开命令面板", desc: "唤起 Hermes 命令面板"),
        .init(cmd: "newline", label: "输入框换行", desc: "插入换行符 (⇧↩)"),
        .init(cmd: "send", label: "发送消息", desc: "提交当前输入 (↩)"),
    ]

    struct DictationModeChoice: Identifiable {
        let mode: String
        let label: String
        let desc: String
        var id: String { mode }
    }

    static let dictationModes: [DictationModeChoice] = [
        .init(mode: "compat_f5_hotkey", label: "兼容模式 (F5 + 右 Shift)",
              desc: "保留语音键初始 F5 信号并拦截自动连发，完美兼容微信输入法「F5 + 右 Shift」听写。"),
        .init(mode: "hid_event_hotkey", label: "HID 事件直驱",
              desc: "仅拦截遥控器 F5，直接由语音键按下/松开精确驱动听写快捷键，适合闪电说等工具。"),
        .init(mode: "hardware_remap", label: "硬件级纯净映射",
              desc: "通过 macOS IOHID 层将语音键直接重映射为目标修饰键，零延迟且零 F5 泄漏。"),
    ]

    static func formatCombo(keycode: Int, mods: [String]) -> String {
        let ordered = modOrder.filter { mods.contains($0) }.compactMap { modSymbols[$0] }
        let key = keycodeLabels[keycode] ?? "Key#\(keycode)"
        return (ordered + [key]).joined(separator: " ")
    }
}
