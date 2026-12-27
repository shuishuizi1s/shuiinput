# 睡睡输入法 · Antigravity 开发交接

更新于 2026-12-27。项目目录为 `/Volumes/数据/shaninput`，用 Antigravity 打开整个目录。睡睡输入法面向 iOS 17 及以上，宿主 App 用 SwiftUI，键盘扩展用 UIKit，中文输入由 Rime 驱动。

## 1. 接手先看

**当前可直接构建。** 本次只更新交接文档，没有指定下一项功能。若继续优化输入体验，建议先复测全拼双指连打和九宫格长按。第 2 节给出复现方法，第 4 节给出命令。

- **保留本地文件。** `main` 尚无首次提交，项目源码、工程、词库和依赖都未跟踪。`git diff` 为空也不代表没有工作成果。不要用 `git clean` 清理工作区。换机器时需带上整个项目，尤其是 `Frameworks/`、`Resources/RimeData/build/` 和两个 Swift 包里的资源。
- **直接使用现有工程。** 打开 [ShuiShuiInput.xcodeproj](ShuiShuiInput.xcodeproj)，选 `ShuiShuiInputApp`。两个 Target 已配置签名团队。[工程生成脚本](Scripts/generate_xcodeproj.py) 会重写工程和共享 scheme，模板未写入当前的 `DEVELOPMENT_TEAM`。无需为普通构建或 Swift 包内的源码调整重新生成工程。
- **构建缓存放在本机 APFS 卷。** 当前项目在外置卷上。命令使用 `/tmp` 存放 SwiftPM 和 Xcode 构建产物，避免 Swift index-store 重命名失败。

可直接粘贴给 Antigravity 的第一条消息

> 请先读根目录 HANDOFF.md，保留现有工作区和签名配置。结合我接下来给的需求，先找对应代码和回归测试，再做最小范围的修改。完成后说明改了哪些文件、跑了哪些测试、还有哪些需要真机确认。不要自动清理未跟踪文件、重生成工程或提交 Git。

## 2. 优先回归的输入行为

下表是源码和测试用例描述的预期行为。本次未做真机试打。排查手感问题时先记录机型、系统、输入模式、纠错和联想设置，以及按下与抬起的顺序。

| 场景 | 操作与预期 | 先看哪里 |
| --- | --- | --- |
| 全拼连续选词 | 双指交替输入 `nihao`、空格、`jintian`、空格。故意在空格抬起前按下下一词的首字母。应得到“你好今天”，不丢首字母、不重复上屏。再试 `wojintianqubeijing` 加空格，应得到“我今天去北京”。 | `RapidTypingTests`、`OrderedTouchActionsTests` |
| 空格、标点、退格与指哪打哪 | 字母区、空格、标点区及退格键统一在 `touchesBegan` 按下瞬间直接提交（0 抬手延迟；退格按下即删第 1 字符，按住 300 ms 后加速连删），已砍掉字母/标点上滑、单指滑到邻键改选、空格横滑移光标及九宫格方向长按选词。26 键与九宫格标点键均在按下瞬间输出并在 750 ms 内连按循环切换（中文 `，。？！`、英文 `,.?!`）。 | `KeyboardLayouts.swift`、`ShuiShuiKeyboardRootView.swift`、`RapidTypingTests` |
| 九宫格整句 | 输入数字后点左侧拼音锁定音节，继续输入并退格跨过锁定边界。检查侧栏、编码与候选同步。点选合成整句应只上屏一次，不把合成句写入用户词库。 | `T9PinyinSession.swift`、`T9SentenceDecoder.swift`、`T9SentenceCommitTests` |
| 纠错与其他模式 | 全拼标准档输入 `zhognguo`，空格试选“中国”，回车保留原编码。英文自动更正后立即退格应还原原词。86 五笔四码唯一时应自动上屏。 | `TypingCorrectionTests`、`EnglishTyping.swift`、`RimeEngineTests` |

**连打问题的排查顺序**  
先看 [KeyboardLayouts.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Layouts/KeyboardLayouts.swift) 的 `touchesBegan`、`commitsOnPress(for:kind:)` 和 `finishOverlappingTaps()`。字母、空格与标点键按下即标记 `committedOnPress = true` 并同步提交，后续移动、抬起或取消只清理高亮与气泡，不会二次提交或滑键改选；其他控制键按下新键时会先结算前一个触点。再看 [ShuiShuiKeyboardRootView.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Controller/ShuiShuiKeyboardRootView.swift) 的 `selectCandidate(at:viaSpace:)`、`layoutDidTapMultiTapPunctuation()` 和 `schedulePredictionsAfterSpace`。检查联想结果是否在下一次输入后失效。连打测试的耗时只覆盖模拟触摸分发和布局，不代表屏幕显示或宿主上屏延迟。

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
- 保持键盘扩展纯 UIKit，使用 `fullMaintenanceOnStart: false`，禁止在扩展内全量编译词库。收到内存告警时释放抽屉、模型及 Rime 会话。项目目标为常驻低于 35 MB、连续试打 5 分钟峰值低于 40 MB。真机用 Instruments 附加到 `ShuiShuiKeyboard` 测量。

## 4. 本次验证与复跑命令

2026-12-27 使用 Xcode 26.6（17F113）验证。以下命令均从项目根目录开始。

| 检查项 | 本次结果 |
| --- | --- |
| ShuiShuiLogic 单元测试 | 49 项通过，0 失败 |
| 联网边界静态审计 | PASS。检查源码中的网络调用和允许的域名，未实测第三方服务 |
| iOS 模拟器无签名构建 | 通过。确认主 App 嵌入键盘扩展并带有 Rime 预编译文件，扩展内有 `ShuiNext.mlmodelc`、`Mandarin.t9`、`English.symspell` 和 `Predictions.txt` |
| ShuiShuiKit 模拟器测试、iOS 设备构建、签名安装与真机试打 | 本次未运行 |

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

- **词库部署版本为 `2026.1.4`**，以 [RimeDataProvisioner.swift](Packages/ShuiShuiKit/Sources/ShuiShuiRimeEngine/RimeDataProvisioner.swift) 为准。当前使用 librime 1.16.1 和共 10 个 XCFramework。预编译文件已在 [Resources/RimeData/build/](Resources/RimeData/build/) 中。扩展从父 App 包读取词库并写入各自私有的 `Application Support/Rime`（不在 App Group 共享容器内持有 LevelDB 文件锁，避免截屏或挂起时触发 RunningBoard `0xdead10cc`）。
- **更新词库或规则时**，用匹配版本的 librime 重新部署，替换 `build/*.bin` 与 `build/*.yaml`，递增 `currentBundleVersion`，再用空白用户目录验证。改拼音词条后运行 `python3 Scripts/generate_predictions.py`，并按 [开发文档](DEVELOPMENT.md) 第 4 节检查是否需重建 `Mandarin.t9`。英文索引和模型重建分别见第 4.3、5.3 节。普通构建无需训练模型。
- **顶部数字行待确认。** [README](README.md) 写有可开关数字行，偏好层也保留了 `showNumberRow`。当前 26 键布局固定四行，未找到键盘端读取该偏好的代码。数字抽屉可单独打开。先确认产品意图，再决定补功能还是改说明。
- **后续备选工作**包括固化宿主机 Rime 预编译脚本、用户词库与短语离线导入导出、根据实测调整热区。引入或更新词库、模型和二进制依赖时，同步核对 [第三方许可](THIRD_PARTY_LICENSES.md) 和 [Licenses](Licenses/)。
