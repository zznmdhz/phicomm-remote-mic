# phicomm-remote-mic (`v3.0.0`)

把斐讯 N1 / DB1-R 蓝牙语音遥控器变成 Windows / macOS 无线麦克风与全键自定义控制中心，喂给 AI 应用（Codex / Claude / 微信语音输入、闪电说、系统听写等）——不用买麦克风，也不需要 N1 盒子或官方 App。

> **🆕 `v3.0.0` 原生 macOS SwiftUI 重构版已合入 [`mac-swift/`](mac-swift/)！**
> 纯 Swift 6 + SwiftUI / AppKit / CoreBluetooth / CoreAudio / IOKit HID 原生实现（零 Python、零外部 HID 子进程），支持全部 12 颗按键短按/长按/双击/连发与多应用方案、实时 VU 与 5 秒回放、6 项权限诊断；菜单栏后台常驻内存由 ~130 MB 降至 **~18–21 MB / 0.0% CPU**。同时附带 Hermes 联动插件 [`plugins/hermes/n1-remote-draft/plugin.js`](plugins/hermes/n1-remote-draft/plugin.js)。详细变更见 [CHANGELOG.md](CHANGELOG.md)。

### macOS 原生 Swift 版快速构建（`mac-swift/`）

需要 macOS 14+、Swift 6（Command Line Tools 或 Xcode）、`BlackHole 2ch` 与 `ffmpeg`：

```bash
cd mac-swift
swift test
swift build -c release
```

数据与日志默认存放在 `~/Library/Application Support/PhicommRemoteMic`（可通过 `N1_RUNTIME_ROOT`、`N1_DATA_DIR`、`N1_LOG_DIR`、`N1_FFMPEG` 覆盖）。旧版 Python 实现保留在 `mac/` 与 `app/`（Windows）。

---

## 效果

连接成功后，在任意 AI 应用的麦克风列表里选 **CABLE Output**，按住遥控器上的语音键说话，声音即进入该应用；松开即停。真人语音实测可被离线 ASR（Vosk）清晰识别，链路环回重建相关度 0.998、零丢包。

## 工作原理

```
┌────────────────┐  BLE   ┌─────────────────────┐ 120B 通知包 ┌────────────┐
│ 斐讯语音遥控器   │ ─────► │ phicomm-remote-mic   │ ─────────► │  FFmpeg    │
│ DB1-R / N1     │ Kehwin │ (Python)             │  2×60B     │  -f sbc    │
│ 语音键 + 麦克风 │ 私有协议│ 握手 / 开流 / 帧重组   │  mSBC 帧   │  解码 PCM  │
└────────────────┘        └──────────┬───────────┘            └─────┬──────┘
                                     │ WASAPI                       │ pcm_s16le
                                     ▼                              ▼
                          ┌──────────────────────┐  PCM   ┌─────────────────┐
                          │ VB-CABLE             │ ◄───── │ sounddevice     │
                          │ CABLE Input（声卡输入）│        │ 音频桥接线程     │
                          └──────────┬───────────┘        └─────────────────┘
                                     │ 系统内部环回
                                     ▼
                          ┌──────────────────────────────┐
                          │ AI 应用：麦克风选 CABLE Output │
                          └──────────────────────────────┘
```

一句话链路：**遥控器 → BLE → Kehwin 协议 → mSBC → FFmpeg → VB-CABLE → AI 应用**。

## 快速开始

1. **安装 VB-CABLE**：<https://vb-audio.com/Cable/>（官方签名安装包，装完系统会出现 `CABLE Input` / `CABLE Output` 两个音频端点）。
2. **安装 Python 3.9+**。
3. **安装依赖**：`pip install -r requirements.txt`
4. **确认 FFmpeg 在系统 PATH 中**：命令行执行 `ffmpeg -version` 能出版本号即可（本项目用 `ffmpeg -f sbc` 解码 mSBC）。
5. **启动 app**：运行仓库 `app/` 下的主程序。

## 使用

1. **连接**：遥控器闲置会休眠，先按一下任意**方向键**唤醒它，再在程序里点「连接」。
2. **验证**：用「测试输入」功能确认链路通了（有音频数据进来）。
3. **选麦克风**：在 AI 应用的音频设置里，把麦克风选成 **CABLE Output**（注意不是 CABLE Input）。
4. **说话**：**按住**遥控器上的语音键说话，松开即停止发送。
5. **退出**：关闭程序会自动发送停止命令并断开连接，不会把遥控器留在开流状态。

### 闪电说语音键联动

在闪电说里把模式设为「按一次开始、再按一次结束」，快捷键绑定为 **左 Alt**，
麦克风选择 **CABLE Output**。本工具勾选「语音键联动」，听写快捷键保持「左Alt」。
检测到首个有效音频包时自动点按开始；松开遥控器后约 0.35 秒再点按结束。
关闭联动、停止或断连时，已开始的听写会使用原快捷键补发结束点按。

左右修饰键必须完全一致，例如闪电说设「右Shift」时，本工具也必须显示「右Shift」。
旧版曾把左右 Shift 都录成通用 Shift（实际发出左 Shift），已修复；旧配置请重新录制。
断开连接后点「联动自检」会发送开始/结束两次点按，并用 `GetAsyncKeyState`
检查系统是否能观察到配置的全部按键。系统可见不等于听写工具已响应，
系统不可见也不代表未响应：听写工具的键盘钩子可能先处理按键，再阻止系统传播。
请以听写工具实际开始/结束及其日志为准；无反应时核对两边绑定、切换模式和权限。
「直接选键」可明确选择左右 Shift/Alt/Ctrl 或 F9，无需录制；
「自定义…」支持其他单键和组合键；录制时若提示输入法处理键，请切换英文输入法重试。
应用日志现在记录带时间的 `LINKAGE start/stop`、实际 VK、停止原因和音频包/解码字节数，
可与听写工具日志交叉核对。

离线回归检查：`app\python\python.exe tools\test_linkage.py`。

## macOS 版

`mac/` 目录是 macOS 端口，协议层与 Windows 完全一致，只换了传输与虚拟声卡：

| 环节 | Windows | macOS |
| --- | --- | --- |
| BLE | WinRT GATT | CoreBluetooth（PyObjC），必须用 `retrieveConnectedPeripheralsWithServices` 才能拿到「已连接但不广播」的遥控器 |
| 回调线程 | asyncio | GCD 队列（走主 RunLoop 会和界面抢线程，导致音频断续） |
| 解码 | 系统 ffmpeg | `imageio-ffmpeg` 自带静态 ffmpeg，免安装 |
| 虚拟声卡 | VB-CABLE → `CABLE Output` | BlackHole 2ch（仓库内附 `BlackHole2ch-0.7.1.pkg`） |
| 听写按键 | Windows VK → `SendInput` | macOS 键码 → `CGEventPost`（需辅助功能权限） |

安装与用法见 [mac/使用说明.md](mac/使用说明.md)，一句话：

```bash
cd mac
python3 -m venv venv && ./venv/bin/pip install -r requirements.txt
./启动遥控器麦克风.command
```

无界面自检（会弹系统对话框提示你按语音键，录完自动回放）：

```bash
./venv/bin/python remote_mic_mac.py --selftest 5 --prompt
```

macOS 实测结果：`retrieveConnectedPeripheralsWithServices` 直连已配对遥控器成功，
握手三连全部应答，连续收到 120 字节 mSBC 音频包，解码后 16 kHz 转写可辨认
（「一二三 开始 说话 五秒钟 你 听到 了」）。真实使用时按住语音键说话即入
BlackHole，语音输入法选 `BlackHole 2ch` 即可听写。

### macOS 排错速查

- **`BLE is not authorized`**：通过 SSH 跑 BLE 会被 TCC 拦；必须在图形界面的「终端」里运行并允许蓝牙权限。
- **`bleak` 扫不到遥控器**：设备已被系统连接、不广播；用本程序的 CoreBluetooth 路径，别用扫描。
- **音频一卡一卡**：说明蓝牙回调被放在主线程/界面循环里，改 GCD 队列。
- **合成按键没反应**：系统设置 → 隐私与安全性 → 辅助功能，允许运行程序的「终端」。
- **听写工具收不到声音**：麦克风必须选 `BlackHole 2ch`；设备名要一字不差。

## 项目结构

| 路径 | 说明 |
| --- | --- |
| `app/` | 主程序：BLE 直连、握手开流、mSBC 帧重组、FFmpeg 解码、WASAPI 桥接到 VB-CABLE（协议实现核心见 `app/remote_mic.py`） |
| `tools/` | 辅助脚本（抓包、环回/实录测试等） |
| `docs/PROTOCOL.md` | Kehwin 私有语音协议完整文档（服务表、命令表、帧格式） |
| `docs/RESEARCH.md` | 协议逆向的研究过程、负结果与复盘 |
| `mac/` | macOS 版：CoreBluetooth 采集 + BlackHole 虚拟声卡 + tkinter 界面 + 自检脚本 |
| `requirements.txt` | Python 依赖（另需系统级 ffmpeg 与 VB-CABLE） |
| `LICENSE` | MIT |

## 协议摘要

遥控器的语音通道是自定义 GATT 服务 `0x1920`：特征 `2B00` 负责下行（音频 + 控制，notify），特征 `2B01` 负责上行（20 字节命令，write with response）。

关键事实：**语音键按下时遥控器不会主动发任何音频**——必须主机先完成握手（随机数挑战 + 应答）再发开流命令，音频才会开始推送。音频以 120 字节通知包下发，内含 2 帧 60 字节的 mSBC（16 kHz 单声道，7.5 ms/帧）。完整命令表与帧格式见 [docs/PROTOCOL.md](docs/PROTOCOL.md)。

## 兼容性（诚实声明）

- 仅在 **DB1-R**（斐讯 N1 语音遥控器，固件 `RTL_618_V0001`，软件版本 `100011_201908241450`）上完成真机端到端验证。
- 其他使用 Kehwin 方案（同一 APK `KehwinBLE.apk` + `libmbleRuntime.so`）的遥控器**理论上兼容，但未验证**，本仓库不承诺任何未列出的型号。
- 支持 **Windows**（VB-CABLE + WASAPI）与 **macOS**（BlackHole 2ch + CoreAudio，已在 macOS 27.0.1 / Apple Silicon 实测）。
- macOS 端同样只在这台 DB1-R（固件 `RTL_618_V0001`）上做过真机验证。

## 致谢

- 协议逆向：**Codex CLI** —— 对官方驱动包内 `KehwinBLE.apk` 做 JADX 静态反编译、对 `libmbleRuntime.so` 做 capstone/pyelftools 分析，全程未执行任何第三方 APK 或 native 库。
- 工程化与文档：**Hermes Agent**。
- 真机验证记录与完整研究过程：见 [docs/RESEARCH.md](docs/RESEARCH.md)。

## License

[MIT](LICENSE) © 2026 zznmdhz。本仓库**不包含**任何 Kehwin APK / .so 或 VB-CABLE 驱动文件，请从官方或原分享渠道获取。
