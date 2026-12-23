# Changelog

## [v3.0.0] - 2026-12-07

### Added — 纯 Swift 6 / SwiftUI 原生 macOS App 重构（`mac-swift/`）
- **零 Python / 零 Web / 零外部 HID 子进程全原生架构**：
  - 新增独立 Swift Package 工程 `mac-swift/`（`N1Core` 核心库 + `N1RemoteApp` 原生菜单栏与 4 标签页控制中心，兼容 macOS 14+ ARM64，单二进制 ~3.9 MB）。
  - **`N1Core` 核心模块**：
    - `BLEController.swift`：单队列 CoreBluetooth 驱动，完成 Kehwin 私有协议握手、断连/休眠零 CPU 自动重连、电量与 RSSI 实时遥测。
    - `AudioEngine.swift`：原生 CoreAudio HALOutput 直写虚拟声卡（如 `BlackHole 2ch`）+ 64 KB 零分配环形缓冲 + 惰性单线程 FFmpeg mSBC 解码（断开/休眠即退出，0 MB 占用）。
    - `HIDEngine.swift` & `ActionRunner.swift` & `ProfileEngine.swift`：进程内 `IOKit.hid` `IOHIDManager`，支持全部 12 颗蓝牙键、短按/长按/双击/长按连发手势、12 类系统/快捷动作、多应用自动切换方案与零轮询事件驱动映射。
    - `DictationController.swift`：三模式听写联动与加固版 `F5KeyGuard`（过滤遥控器 F5 自动重复同时保留真实按放）。
    - `DiagnosticsEngine.swift` & `LogBus.swift`：6 项实时权限与链路诊断（蓝牙、音频设备、FFmpeg、辅助功能、输入监控、配置状态）与实时日志总线。
  - **`N1RemoteApp` 原生桌面界面**：
    - 4 态菜单栏图标（`NSStatusItem`）+ 4 标签页控制中心（按键映射与原生快捷键录制器、语音控制台含实时 VU 与 5 秒录音回放、多应用方案与导入导出、6 项诊断与实时日志）；关闭窗口自动收至菜单栏，后台占用仅 ~18–21 MB 物理内存、0.0% CPU（较旧版 Python/py2app 降低 ~86%）。
  - **Hermes 联动插件（`plugins/hermes/n1-remote-draft/plugin.js`）**：保留 `F17–F19` 会话与草稿控制，新增 `F20` 排队引导与命令面板支持。
  - **通用环境路径设计（`Paths.swift`）**：公开版默认使用 `~/Library/Application Support/PhicommRemoteMic` 与 `~/Library/Logs/PhicommRemoteMic`，并支持通过 `N1_RUNTIME_ROOT`、`N1_DATA_DIR`、`N1_LOG_DIR`、`N1_FFMPEG` 环境变量灵活自定义。

## [v2.0.0] - 2026-11-30 (Branch `sync/mini-2026-11-30`)
- macOS 按键配置器、Hermes 上下键直接换会话与语音短缺包保护（过渡期 Python/Web 方案，已由 v3.0.0 原生 Swift 版取代）。

## [v1.0.0] - 2026-11-03
- Windows 无线麦克风（Bleak + FFmpeg mSBC -> VB-CABLE）与初代 macOS Python/Tkinter 自动连接版。
