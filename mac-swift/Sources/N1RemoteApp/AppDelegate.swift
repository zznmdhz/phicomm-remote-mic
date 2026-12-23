import AppKit
import Darwin
import N1Core
import SwiftUI

extension Notification.Name {
    static let n1ActivateWindow = Notification.Name("com.mini.phicomm.remotemic.activateWindow")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var lockFd: Int32 = -1
    private var appState: AppState!
    private var mainWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?

    private var sigTermSource: DispatchSourceSignal?
    private var sigIntSource: DispatchSourceSignal?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedWakeObserver: NSObjectProtocol?
    private var shuttingDown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 1. S500 UUID Guard (skip only if explicit test env override is active)
        let env = ProcessInfo.processInfo.environment
        if env["N1_SKIP_S500_GUARD"] != "1" && env["N1_RUNTIME_ROOT"] == nil {
            if !N1Paths.verifyS500Volume() {
                let alert = NSAlert()
                alert.messageText = "S500 外置卷未挂载"
                alert.informativeText = "未检测到已配置的运行卷（UUID: \(N1Paths.s500UUID)），已停止启动。"
                alert.alertStyle = .critical
                alert.runModal()
                NSApp.terminate(nil)
                return
            }
        }

        // 2. Single-instance flock; 2nd launch wakes existing window and exits cleanly
        if !acquireSingleInstanceLock() {
            DistributedNotificationCenter.default().post(name: .n1ActivateWindow, object: nil)
            NSRunningApplication.runningApplications(withBundleIdentifier: N1BundleIdentifier)
                .first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }?
                .activate(options: [.activateAllWindows])
            NSApp.terminate(nil)
            return
        }

        // Parse launch flags
        let args = CommandLine.arguments
        let startInBackground = args.contains("--background")
        let noHardware = args.contains("--no-hardware")

        // 3. Initialize Core State
        appState = AppState(enableHardware: !noHardware)
        applyCLIOverrides(args: args)

        appState.onMenuBarNeedsUpdate = { [weak self] in
            self?.updateStatusItemAppearance()
        }
        appState.onThemeChanged = { [weak self] pref in
            self?.mainWindow?.appearance = pref.nsAppearance
        }

        // 4. Setup Native Menu Bar Item + Main Menu
        setupApplicationMainMenu()
        setupStatusItem()
        installWorkspaceObservers()
        installDistributedWakeObserver()
        installSignalHandlers()

        // 5. Open Native Control Center Window unless --background
        if startInBackground {
            NSApp.setActivationPolicy(.accessory)
        } else {
            showControlCenterWindow()
        }

        // Initial frontmost app seed
        if let front = NSWorkspace.shared.frontmostApplication {
            appState.handleWorkspaceFocus(
                bundleId: front.bundleIdentifier,
                appName: front.localizedName,
                pid: front.processIdentifier
            )
        }
        updateStatusItemAppearance()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showControlCenterWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        performGracefulShutdown()
    }

    // MARK: - Single Instance Lock

    private func acquireSingleInstanceLock() -> Bool {
        try? N1Paths.ensureRuntimeDirs()
        let path = N1Paths.lockPath.path
        let fd = open(path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }
        lockFd = fd
        return true
    }

    // MARK: - Native Control Center Window

    func showControlCenterWindow() {
        if mainWindow == nil {
            let hosting = NSHostingController(rootView: ContentView(appState: appState))
            hosting.sizingOptions = []
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1020, height: 690),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.title = "斐讯 N1 控制中心"
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = false
            win.contentViewController = hosting
            win.minSize = NSSize(width: 840, height: 580)
            win.setContentSize(NSSize(width: 1020, height: 690))
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.appearance = appState.theme.nsAppearance
            win.center()
            mainWindow = win
        }

        NSApp.setActivationPolicy(.regular)
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        appState.setWindowVisible(true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing the window hides it to the Menu Bar without stopping BLE/Mic/HID!
        appState.isRecordingShortcut = false
        appState.setHoveredButton(nil)
        sender.orderOut(nil)
        appState.setWindowVisible(false)
        NSApp.setActivationPolicy(.accessory)
        return false
    }

    // MARK: - Native Menu Bar NSStatusItem

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        statusMenu = menu
        updateStatusItemAppearance()
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }

        let symbolName: String
        let tint: NSColor?
        if appState.ble.connected && appState.audio.vadActive {
            symbolName = "waveform.circle.fill"
            tint = .systemOrange
        } else if appState.ble.connected {
            symbolName = "appletvremote.gen3.fill"
            tint = nil
        } else if appState.hasDiagnosticWarning {
            symbolName = "exclamationmark.triangle.fill"
            tint = .systemOrange
        } else {
            symbolName = "appletvremote.gen3"
            tint = nil
        }

        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "斐讯遥控器")?.withSymbolConfiguration(cfg) {
            img.isTemplate = (tint == nil)
            button.image = img
            button.contentTintColor = tint
        } else {
            button.title = "N1"
        }
        button.appearsDisabled = (!appState.ble.connected && tint == nil)
        button.toolTip = appState.ble.connected
            ? "斐讯 N1 已连接 · 方案：\(appState.focus.activeProfileName)"
            : "斐讯 N1 未连接 / 休眠"
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildStatusMenu(menu)
    }

    private func rebuildStatusMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        // Status header
        let rssiText = appState.ble.rssi.map { " (\($0) dBm)" } ?? ""
        let bleLine = appState.ble.connected ? "斐讯 N1 · 已连接\(rssiText)" : "斐讯 N1 · 未连接 / 休眠"
        let headerItem = NSMenuItem(title: bleLine, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        let profileLine = NSMenuItem(
            title: "当前方案：\(appState.focus.activeProfileName)\(appState.focus.overrideProfileId != nil ? "（固定）" : "")",
            action: nil,
            keyEquivalent: ""
        )
        profileLine.isEnabled = false
        menu.addItem(profileLine)

        menu.addItem(.separator())

        // Quick toggles
        let dictItem = NSMenuItem(title: "语音键听写联动", action: #selector(toggleDictationFromMenu), keyEquivalent: "")
        dictItem.target = self
        dictItem.state = appState.micConfig.dictationEnabled ? .on : .off
        menu.addItem(dictItem)

        let f5Item = NSMenuItem(title: "F5 连发守卫", action: #selector(toggleF5GuardFromMenu), keyEquivalent: "")
        f5Item.target = self
        f5Item.state = appState.micConfig.guardRemoteF5 ? .on : .off
        menu.addItem(f5Item)

        // Profile Switcher submenu
        let switcherRoot = NSMenuItem(title: "切换按键方案", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let autoItem = NSMenuItem(title: "自动跟随前台应用", action: #selector(selectProfileOverrideFromMenu(_:)), keyEquivalent: "")
        autoItem.target = self
        autoItem.representedObject = nil
        autoItem.state = appState.focus.overrideProfileId == nil ? .on : .off
        sub.addItem(autoItem)
        sub.addItem(.separator())

        for prof in appState.profilesConfig.profiles {
            let isPinned = appState.focus.overrideProfileId == prof.id
            let title = prof.enabled ? prof.name : "\(prof.name)（已停用）"
            let pItem = NSMenuItem(title: title, action: #selector(selectProfileOverrideFromMenu(_:)), keyEquivalent: "")
            pItem.target = self
            pItem.representedObject = prof.id
            pItem.state = isPinned ? .on : .off
            pItem.isEnabled = prof.enabled || isPinned
            sub.addItem(pItem)
        }
        switcherRoot.submenu = sub
        menu.addItem(switcherRoot)

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "打开控制中心…", action: #selector(openControlCenterFromMenu), keyEquivalent: ",")
        openItem.target = self
        menu.addItem(openItem)

        let recItem = NSMenuItem(title: "5 秒录音测试", action: #selector(startRecordingFromMenu), keyEquivalent: "")
        recItem.target = self
        recItem.isEnabled = appState.ble.connected && !appState.audio.recording
        menu.addItem(recItem)

        let reconItem = NSMenuItem(title: "重新连接蓝牙", action: #selector(reconnectBLEFromMenu), keyEquivalent: "")
        reconItem.target = self
        menu.addItem(reconItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出斐讯遥控器", action: #selector(quitFromMenu), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func toggleDictationFromMenu() {
        appState.updateMicConfig { $0.dictationEnabled.toggle() }
    }

    @objc private func toggleF5GuardFromMenu() {
        appState.updateMicConfig { $0.guardRemoteF5.toggle() }
    }

    @objc private func selectProfileOverrideFromMenu(_ sender: NSMenuItem) {
        let targetId = sender.representedObject as? String
        appState.setProfileOverride(targetId)
    }

    @objc private func openControlCenterFromMenu() {
        showControlCenterWindow()
    }

    @objc private func startRecordingFromMenu() {
        appState.selectedTab = .voice
        showControlCenterWindow()
        appState.startRecordingTest(seconds: 5)
    }

    @objc private func reconnectBLEFromMenu() {
        appState.reconnectBLE()
    }

    @objc private func quitFromMenu() {
        performGracefulShutdown()
        NSApp.terminate(nil)
    }

    // MARK: - Standard macOS App Menu (supports ⌘C/⌘V/⌘W/⌘Q)

    private func setupApplicationMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "斐讯遥控器麦克风")
        appMenu.addItem(withTitle: "打开控制中心", action: #selector(openControlCenterFromMenu), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏到菜单栏", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "退出斐讯遥控器", action: #selector(quitFromMenu), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Workspace, Sleep/Wake, Distributed Wake & Signals

    private func installWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        let focusObs = nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor [weak self] in
                self?.appState.handleWorkspaceFocus(
                    bundleId: app.bundleIdentifier,
                    appName: app.localizedName,
                    pid: app.processIdentifier
                )
            }
        }

        let sleepObs = nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appState.handleSystemWillSleep()
            }
        }

        let wakeObs = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appState.handleSystemDidWake()
            }
        }

        workspaceObservers = [focusObs, sleepObs, wakeObs]
    }

    private func installDistributedWakeObserver() {
        distributedWakeObserver = DistributedNotificationCenter.default().addObserver(
            forName: .n1ActivateWindow,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.showControlCenterWindow()
            }
        }
    }

    private func installSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { [weak self] in
            self?.quitFromMenu()
        }
        term.resume()
        sigTermSource = term

        let intr = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intr.setEventHandler { [weak self] in
            self?.quitFromMenu()
        }
        intr.resume()
        sigIntSource = intr
    }

    private func performGracefulShutdown() {
        guard !shuttingDown else { return }
        shuttingDown = true

        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()

        if let distObs = distributedWakeObserver {
            DistributedNotificationCenter.default().removeObserver(distObs)
            distributedWakeObserver = nil
        }

        appState?.shutdown()

        if lockFd >= 0 {
            flock(lockFd, LOCK_UN)
            close(lockFd)
            lockFd = -1
        }
    }

    private func applyCLIOverrides(args: [String]) {
        for arg in args {
            if arg.hasPrefix("--tab=") {
                let raw = String(arg.dropFirst("--tab=".count))
                switch raw {
                case "studio": appState.selectedTab = .studio
                case "voice": appState.selectedTab = .voice
                case "profiles": appState.selectedTab = .profiles
                case "diagnostics": appState.selectedTab = .diagnostics
                default: break
                }
            } else if arg.hasPrefix("--theme=") {
                let raw = String(arg.dropFirst("--theme=".count))
                if let pref = AppThemePreference(rawValue: raw) {
                    appState.setTheme(pref)
                }
            }
        }
    }
}
