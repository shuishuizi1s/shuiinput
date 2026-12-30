# 睡睡输入法 · Antigravity 开发交接

更新于 2026-12-28。项目目录为 `/Volumes/数据/shaninput`，用 Antigravity 打开整个目录。睡睡输入法面向 iOS 17 及以上，宿主 App 用 SwiftUI，键盘扩展用 UIKit，中文输入由 Rime 驱动。

## 1. 接手先看

**先读 [Codex 的 iOS 键盘工作记录](DEVELOPMENT.md#codex-ios)。** 已完成按下提交、独立退格和回车、符号格复用、无界透明区修复与局部液态玻璃。下一步优先在真机复测玻璃开关、数字及符号候选区、快捷设置和边角高速连点。第 2 节给出复现方法，第 4 节给出命令。

**透明按钮防回归。** 无界的非字母控件要在自身完整矩形上绘制 `#808080`、1% 不透明度的底色。复用 `theme.controlUnderlay`，已有 `.function` 底色时只绘制一次。不要把控件的 `alpha` 设为 0.01。新控件要同时检查命中、边缘像素和实际文本变化。详见[修复步骤与排查顺序](DEVELOPMENT.md#transparent-key-fix)。

- **保留本地文件。** 交接前检查 `git status --short`。尤其注意 [SymbolGridView.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Drawers/SymbolGridView.swift)，仅复制 `git diff` 可能遗漏未跟踪的新文件。不要用 `git clean` 清理工作区。换机器时需带上整个项目，尤其是 `Frameworks/`、`Resources/RimeData/build/` 和两个 Swift 包里的资源。
- **直接使用现有工程。** 打开 [ShuiShuiInput.xcodeproj](ShuiShuiInput.xcodeproj)，选 `ShuiShuiInputApp`。两个 Target 已配置签名团队。[工程生成脚本](Scripts/generate_xcodeproj.py) 会重写工程和共享 scheme，模板未写入当前的 `DEVELOPMENT_TEAM`。无需为普通构建或 Swift 包内的源码调整重新生成工程。
- **构建缓存放在本机 APFS 卷。** 当前项目在外置卷上。命令使用 `/tmp` 存放 SwiftPM 和 Xcode 构建产物，避免 Swift index-store 重命名失败。

可直接粘贴给 Antigravity 的第一条消息

> 请先读根目录 HANDOFF.md，保留现有工作区和签名配置。结合我接下来给的需求，先找对应代码和回归测试，再做最小范围的修改。完成后说明改了哪些文件、跑了哪些测试、还有哪些需要真机确认。不要自动清理未跟踪文件、重生成工程或提交 Git。

## 2. 优先回归的输入行为

下表是源码和测试用例描述的预期行为。用户已在真机确认最初的透明按钮修复，最终玻璃与配色仍需真机复测。排查手感问题时先记录机型、系统、输入模式、纠错和联想设置，以及按下与抬起的顺序。

| 场景 | 操作与预期 | 先看哪里 |
| --- | --- | --- |
| 无界编辑键 | 无编码时，回车 20 次再退格 20 次，检查实际行数和字符数。覆盖边角、同键双指、抬手前切换面板和长按中断。 | `BaseTouchKeyboardView`、`KeyboardTouchObserver` |
| 顶部方案与符号 | 按下方案立即显示对应键盘。打开面板后点当前方案应直接返回。轮换“常用、英文、数学、序号”并重复点同一分类，检查首行和实际插入字符。 | `switchMode(to:)`、`SymbolGridView` |
| 无界配色 | 核对空格、T9 左上标点、数字 0–9、符号候选格以及剪贴板/快捷短语内容区是否与字母同色。边栏、退格、回车与剪贴板“清空”不应被玻璃提亮。切回精工检查底色复原。 | `KeyCapView`、`LetterGlassBackdrop`、`TextListDrawerView` |
| 全拼连续选词 | 双指交替输入 `nihao`、空格、`jintian`、空格。故意在空格抬起前按下下一词的首字母。应得到“你好今天”，不丢首字母、不重复上屏。再试 `wojintianqubeijing` 加空格，应得到“我今天去北京”。 | `RapidTypingTests`、`OrderedTouchActionsTests` |
| 空格、标点与退格 | 字母、空格和标点按下即提交，移动到邻键不改选。退格按下先删一次，按住约 300 ms 后开始连删。标点键在 750 ms 内连按循环切换，中文为 `，。？！`，英文为 `,.?!`。 | `KeyboardLayouts.swift`、`RapidTypingTests` |
| 九宫格整句 | 输入数字后点左侧拼音锁定音节，继续输入并退格跨过锁定边界。检查侧栏、编码与候选同步。点选合成整句应只上屏一次，不把合成句写入用户词库。 | `T9PinyinSession.swift`、`T9SentenceDecoder.swift`、`T9SentenceCommitTests` |
| 纠错与其他模式 | 全拼标准档输入 `zhognguo`，空格试选“中国”，回车保留原编码。英文自动更正后立即退格应还原原词。86 五笔四码唯一时应自动上屏。 | `TypingCorrectionTests`、`EnglishTyping.swift`、`RimeEngineTests` |

**连打问题的排查顺序**

先看 [KeyboardLayouts.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Layouts/KeyboardLayouts.swift) 的 `touchTarget(at:)`、`commitsOnPress(for:kind:)`、`finishOverlappingTaps()` 以及统一后的退格/回车触点去重与连删定时器。固定控件查 `ImmediateControlTapRecognizer`。符号格和剪贴板“清空”保留抬起确认。随后检查 [ShuiShuiKeyboardRootView.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Controller/ShuiShuiKeyboardRootView.swift) 的组合串、选词和联想状态。可按[回归用例清单](DEVELOPMENT.md#ios-keyboard-checks)逐项复现。

## 3. 代码入口与约束

| 入口 | 维护范围 |
| --- | --- |
| [宿主 App](ShuiShuiInputApp/) | `ContentView.swift` 管理启动、词库状态、方案启停、试打和短语。`SettingsView.swift` 管理本地纠错、候选来源、联想与授权。九宫格、全拼、英文、五笔至少保留一个启用。 |
| [键盘入口](ShuiShuiKeyboard/KeyboardViewController.swift) | 向根视图传入文本代理和完全访问权限，处理键盘高度、显示隐藏和内存告警。在 `viewDidAppear` 后预热引擎。 |
| [ShuiShuiKeyboardUI](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/) | UIKit 键盘。根视图调度输入、候选与上屏。`Views/` 包括顶栏、侧栏、键帽和玻璃效果，`Drawers/` 放抽屉，`LanguageModel/` 放 Core ML 模型及推理代码。 |
| [ShuiShuiLogic](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/) | 保持独立于 UIKit 和 SwiftUI。含偏好、布局、手势、纠错、九宫格解码和本地联想。可在 macOS 单独测试。 |
| [Rime 引擎](Packages/ShuiShuiKit/Sources/ShuiShuiRimeEngine/) | `RimeDataProvisioner` 部署资源，`RimeEngineAdapter` 管理会话和候选。相邻的 [SSRimeBridge.m](Packages/ShuiShuiKit/Sources/ShuiShuiRimeObjC/SSRimeBridge.m) 只封装 librime C API。重排候选时保留原始 Rime 索引。 |
| [联网模块](Packages/ShuiShuiLogic/Sources/ShuiShuiCloudSuggestions/) | `CloudSuggestionSession.swift` 管理请求和过期结果。只有 `BaiduSuggestionClient.swift` 发起网络请求。 |

### 隐私与内存

- 新安装的“中文候选”和“选词后联想”均默认本地，两项独立设置。端侧 AI 使用内置 `ShuiNext.mlmodel`，内存紧张或模型不可用时回到本地。全拼和英文纠错可独立选择关闭、保守、标准、增强，默认标准。
- 云拼音与联网联想分别需要用户确认和系统“允许完全访问”。云拼音只发当前编码的 4 至 64 个小写字母，联网联想只发刚选中的 1 至 8 个汉字。不得附带文档上下文、剪贴板或记录查询。英文不触发上述请求。换输入框、删除、收起键盘后检查旧结果不会回填。
- 保持键盘扩展纯 UIKit，使用 `fullMaintenanceOnStart: false`，禁止在扩展内全量编译词库；剪贴板局域网/iCloud 同步与后台轮询仅在主 App 运行，键盘扩展仅在打开剪贴板抽屉时轻量读取本机历史并在关闭时释放。收到内存告警时释放抽屉、模型、T9/中英混输索引及 Rime 会话。项目目标为常驻低于 35 MB、连续试打 5 分钟峰值低于 40 MB。真机用 Instruments 附加到 `ShuiShuiKeyboard` 测量。

## 4. 验证与复跑命令

2026-12-28 复跑 `ShuiShuiKit-Package`，iPhone 17 Pro 模拟器上的 60 项键盘测试和 1 项 Rime 测试均通过。iOS 主 App 和扩展设备架构无签名构建通过。未执行签名安装。最终配色和手感仍待真机验收。

下表保留 2026-12-27 使用 Xcode 26.6（17F113）的历史结果。以下命令均从项目根目录开始。

| 检查项 | 2026-12-27 历史结果 |
| --- | --- |
| ShuiShuiLogic 单元测试 | 49 项通过，0 失败 |
| 联网边界静态审计 | PASS。检查源码中的网络调用和允许的域名，未实测第三方服务 |
| iOS 模拟器无签名构建 | 通过。确认主 App 嵌入键盘扩展并带有 Rime 预编译文件，扩展内有 `ShuiNext.mlmodelc`、`Mandarin.t9`、`English.symspell` 和 `Predictions.txt` |

```bash
cd "/Volumes/数据/shaninput"
git status --short --branch
swift test --package-path Packages/ShuiShuiLogic --scratch-path /tmp/shuishui-handoff-logic
bash Scripts/audit_zero_network.sh
xcodebuild -project ShuiShuiInput.xcodeproj -scheme ShuiShuiInputApp \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/shuishui-handoff-sim CODE_SIGNING_ALLOWED=NO build
```

改键盘或引擎时，另跑 [ShuiShuiKit 测试](Packages/ShuiShuiKit/Tests/)。先用 `xcrun simctl list devices available` 确认设备名。如果本机没有 iPhone 17，请替换为已安装的模拟器。只测连打时，在 `test` 前加 `-only-testing:ShuiShuiKeyboardUITests/RapidTypingTests`。

```bash
(
  cd Packages/ShuiShuiKit && \
  xcodebuild -scheme ShuiShuiKit-Package \
    -destination 'platform=iOS Simulator,name=iPhone 17' \
    -derivedDataPath /tmp/shuishui-kit-tests test
)

# 仅验证设备架构编译和链接，不能用于装机
xcodebuild -project ShuiShuiInput.xcodeproj -scheme ShuiShuiInputApp \
  -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/shuishui-derived-ios CODE_SIGNING_ALLOWED=NO build
```

真机安装前核对两个 Target 的签名。当前 Bundle ID 为 `com.shuishui.input` 和 `com.shuishui.input.keyboard`。若更换 App Group，需同步两份 `.entitlements` 与 [PreferencesStore.swift](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Models/PreferencesStore.swift) 的 `ShuiShuiAppGroup.suiteName`，现值为 `group.com.shuishui.input.shared`。安装后打开主 App，等“词库就绪”，再到系统设置 → 通用 → 键盘 → 键盘 → 添加新键盘。先在关闭完全访问时试打，再按需验证授权、断网和切换输入框。

## 5. 词库维护与待确认事项

- **词库部署版本为 `2026.1.10`**，以 [RimeDataProvisioner.swift](Packages/ShuiShuiKit/Sources/ShuiShuiRimeEngine/RimeDataProvisioner.swift) 为准。当前 iOS 与 macOS 统一使用单一静态 `Frameworks/librime.xcframework`（librime 1.18.0，内置 `librime-octagram` 与 OpenCC），但两平台词库已分离：
  - **iOS 专用包 [Resources/RimeDataIOS/](Resources/RimeDataIOS/)（约 73 MB）**：内置 Rime 官方简体词级八股文语法模型 `zh-hans-t-essay-bgw.gram`（39 MB，部署时以 symlink 指向只读包内文件 `mmap` 加载），保留全拼（含保守/邻键纠错）、九宫格、纯 86 五笔与 OpenCC Emoji/简繁配置；拼音词库由 `8105` + `base` + `ext` + `others` + 自定义口语词预编译（`shuishui_pinyin.table.bin` 约 28 MB），且包内不含 `.dict.yaml` 源文本。
  - **macOS 完整包 [Resources/RimeData/](Resources/RimeData/)**：保留全量雾凇词库、万象语法模型 `wanxiang-lts-zh-hans.gram`（部署时以 symlink 指向只读包内文件）以及小鹤/自然码/微软/搜狗四种双拼方案。
  扩展从父 App 包读取词库并写入各自私有的 `Application Support/Rime`（升级版本时自动清理旧共享数据与预编译产物并保留 `*.userdb`，不在 App Group 共享容器内持有 LevelDB 文件锁，避免截屏或挂起时触发 RunningBoard `0xdead10cc`）。
- **更新词库或规则时**，用匹配版本的 librime 重新部署，替换 `build/*.bin` 与 `build/*.yaml`，递增 `currentBundleVersion`，再用空白用户目录验证。改拼音词条后运行 `python3 Scripts/generate_predictions.py`，并按 [开发文档](DEVELOPMENT.md) 第 4 节检查是否需重建 `Mandarin.t9`。英文索引和模型重建分别见第 4.3、5.3 节。普通构建无需训练模型。
- **后续备选工作**包括固化宿主机 Rime 预编译脚本、用户词库与短语离线导入导出、根据实测调整热区。引入或更新词库、模型和二进制依赖时，同步核对 [第三方许可](THIRD_PARTY_LICENSES.md) 和 [Licenses](Licenses/)。
