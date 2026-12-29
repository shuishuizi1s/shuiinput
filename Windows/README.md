# 睡睡输入法 Windows 原生版（Phase 1）

面向 Windows 10 / 11（x64 & ARM64）的纯 C++20 原生输入法移植，采用 **TSF 薄前端 + 常驻后台引擎服务** 的双进程架构，零拷贝复用仓库内的 [Resources/RimeData/](../Resources/RimeData/) 词库与语法模型。

## 架构设计（为什么不是暴力移植）

```text
前台应用 (Chrome/Edge 沙盒、UWP、Office、终端、游戏)
  │  进程内注入（零重型依赖、兼容 AppContainer）
  ▼
ShuiShuiTSF.dll (Windows/TSF)
  │  二进制帧 Named Pipe (SDDL 放行 ALL APPLICATION PACKAGES)
  ▼
ShuiShuiServer.exe (Windows/Server)
  ├── ShuiShuiWinCore (Windows/Core)   ← 纯标准 C++20 状态机、智能标点、网址模式、中英混输
  ├── RimeEngine (动态加载 rime.dll)    ← 共享只读 RimeData，用户词库独立放 %APPDATA%\ShuiShuiInput\Rime
  ├── CandidateWindow (Direct2D/DWrite) ← 4 套候选栏外观 + Win11 Acrylic/圆角 + Per-Monitor V2 DPI
  └── TrayApp + SettingsWindow          ← 任务栏托盘、偏好设置、按应用记忆中英文状态
```

## 目录结构

- `Core/`：纯标准 C++20 核心模块（无 Win32 依赖，可在 macOS / Linux / Windows 独立编译跑单测）。
- `TSF/`：薄 TSF COM DLL（`ITfTextInputProcessorEx`、`ITfKeyEventSink`、`ITfCompositionSink`、`ITfLangBarItemButton`），注册 `GUID_TFCAT_TIPCAP_IMMERSIVESUPPORT` 以支持 UWP 与现代应用。
- `Server/`：单实例后台服务进程，承载 `RimeEngine`、`PipeServer`、`CandidateWindow`（悬浮胶囊 / 无界浮光 / 无界栅格 / 无界纵列）及 Direct2D 现代设置面板（`SettingsWindow`，支持「输入 / 外观」双标签、方案即点即生效、实时候选栏预览、托盘左键单击 / 语言栏右键 / 开始菜单 `--settings` 快捷唤起）。
- `Installer/`：Inno Setup 安装脚本（`ShuiShui.iss`，使用 `restartreplace` 处理升级时 TSF DLL 占用问题）与 PowerShell 构建脚本（`build_win.ps1`）。
- `Tests/`：核心逻辑单元测试（覆盖智能标点、全半角、URL/邮箱模式、中英混输、Shift 切中英、五笔四码自动上屏、配置 JSON 与 IPC 帧编解码）。

## 构建与测试

### 1. 在 Windows（VS 2022 + CMake）一键构建与打包

```powershell
# 基础构建并运行核心单测
.\Windows\Installer\build_win.ps1 -Arch x64 -Configuration Release

# 附带 librime 1.18.0+ (含 octagram) 的 rime.dll 一起打包安装包
.\Windows\Installer\build_win.ps1 -Arch x64 -Configuration Release -RimeDllDir "C:\path\to\librime\bin"
```

手动注册 / 卸载 TSF DLL（需管理员终端）：

```powershell
regsvr32 Windows\stage\ShuiShuiTSF.dll
regsvr32 /u Windows\stage\ShuiShuiTSF.dll
```

### 2. 在 macOS / Linux 快速验证核心 C++20 逻辑

```bash
clang++ -std=c++20 -Wall -Wextra -Werror \
  -IWindows/Core/include Windows/Core/src/*.cpp Windows/Tests/main.cpp \
  -o /tmp/shuishui_win_core_tests && /tmp/shuishui_win_core_tests
```

### 3. GitHub Actions 自动构建

工作流位于 [.github/workflows/windows.yml](../.github/workflows/windows.yml)，在 `windows-latest` 上自动完成 MSVC x64 编译、运行 `ShuiShuiWinCoreTests`、生成 Inno Setup 安装包并上传 Artifact。

## 分阶段路线图

- **Phase 1（当前）**：双进程 TSF + Named Pipe（含 AppContainer 权限）、Rime 引擎动态加载、全拼/四双拼/86 五笔（含 `z` 反查与四码自动上屏）、URL/邮箱模式、中英混输、智能标点、按应用记忆中英文、Direct2D 4 套候选窗、托盘设置页、Inno Setup 安装包与 CI。
- **Phase 2（规划）**：
  - 局域网剪贴板同步（复用 [LocalLink.swift](../Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Clipboard/LocalLink.swift) 协议，Windows 侧使用 DNS-SD + TLS-PSK + Windows Credential Manager 与 Mac/iPhone 互通）；
  - 端侧 AI 候选/联想（ONNX Runtime 替代 Core ML）与可选云拼音；
  - CI 自动拉取官方 `librime-octagram` Windows 预编译 DLL 并做代码签名。
