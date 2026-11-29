# macOS 遥控器按键配置

本机网页用于识别斐讯 N1 蓝牙遥控器的按键、修改单键映射和还原。它与 [macOS 麦克风桥](../RECOVERY.md) 独立运行，只监听 `127.0.0.1`，不接收键盘原始内容，也不写遥控器固件。网页使用按键位置示意图，不含个人照片、映射、录音或运行日志。

## 运行

先配对遥控器。需要 macOS、Python 3.10+ 和 Xcode Command Line Tools。普通单键映射不需要安装 Hermes；如果已构建 `remote-watch`，包括保持禁用的情况，当前后端会加载 PyObjC 以提供可选的 Hermes 模式。建议使用独立 Python 环境并安装：

```sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install pyobjc-framework-Cocoa pyobjc-framework-Quartz
sh build-helpers.sh
state_dir="$HOME/Library/Application Support/N1 Remote Mapper"
umask 077
mkdir -p "$state_dir"
python web_mapper.py --state "$state_dir/mappings.json"
```

在本机浏览器访问 `http://127.0.0.1:18765/`。若只需普通模式，不需要构建 `remote-watch`（可只构建 `learn`：`xcrun clang -O2 -fobjc-arc learn.m -framework Foundation -framework IOKit -o learn`）。普通模式的设置保存在 `--state` 指定的位置。实体按键识别是设备专属、非独占的，macOS 可能要求实际执行该操作的应用拥有输入监控授权；不改全局键盘映射。碰到已存在的其他工具映射时，本工具拒绝覆盖。使用输入法的 F5 + 右 Shift 听写时，建议把语音键保留原始 F5。

## 可选：Hermes 会话导航

在支持 `SESSION_ROW_AREAS` 的 Hermes 桌面安装 [随附插件](hermes-plugin/n1-remote-draft/plugin.js)：将 `n1-remote-draft` 文件夹复制到该客户端实际 `$HERMES_HOME/desktop-plugins/`。构建辅助程序后，在网页打开 Hermes 模式；组合键需要实际按键进程可发送系统按键。不要为此扩大其他应用授权。当前仅支持 `/Applications/Hermes.app`，动作只在它位于前台时送达。

会话左侧列表展开时，↑ / ↓ 按列表顺序直接进入相邻会话，不打开选择框；到顶不回绕。隐藏、折叠、未加载或无法唯一识别当前会话时不猜测目标。对标准列表，向下可使用已有的加载更多按钮。若插件未加载，先在 Hermes 命令面板执行 `Reload desktop plugins`。↑ / ↓ 使用只供此插件识别的组合键，不修改 Hermes 自带键位。菜单键的队列动作尚未接入。

本分支是源码候选，不附签名 App、设备授权或本机部署文件。可在本目录执行 `python -m unittest -q test_web_mapper` 验证保存、重连、恢复和冲突处理，不用连接遥控器。
