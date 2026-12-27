# 睡睡输入法（ShuiShuiInput）开发文档

本文档面向开发者与协作智能体，说明 **睡睡输入法（`ShuiShuiInput`）** 的系统架构、模块职责、核心数据流、UI 与手势规范、Rime 词库维护、内存与隐私红线，以及日常开发调试与发布流程。

接续 ChatGPT 的开发工作时，先看[第 8 节的工作记录与验证结果](#chatgpt-work)。复跑命令见第 6 节。

---

## 1. 架构总览与模块边界

[Mac 原生输入源、剪贴板直连及 CloudKit 构建与验收](Mac/README.md)使用根目录 SwiftPM 和共用逻辑包。下图描述 iOS 目标，剪贴板历史已迁至 App Group 下的 SQLite 与图片文件。

项目采用 **「跨平台纯逻辑包 + iOS 引擎与纯 UIKit 前端包 + 极薄双 Target 壳」** 分层架构，确保核心算法可在 macOS 秒级跑单测，键盘扩展进程保持极低内存与亚帧级响应。

```mermaid
flowchart TB
    subgraph Targets["Xcode App & Extension Targets"]
        App["ShuiShuiInputApp\n(SwiftUI 宿主设置 / 试打 / 词库预编译)"]
        Ext["ShuiShuiKeyboard\n(UIInputViewController 纯 UIKit 扩展)"]
    end

    subgraph Kit["Local SPM: Packages/ShuiShuiKit (iOS 17+)"]
        UI["ShuiShuiKeyboardUI\n(纯 UIKit 视图 / 触摸路由 / 抽屉 / 主题)"]
        Engine["ShuiShuiRimeEngine\n(RimeEngineAdapter / RimeDataProvisioner)"]
        ObjC["ShuiShuiRimeObjC\n(SSRimeBridge ObjC 桥接 + rime_api.h)"]
        XC["Frameworks/*.xcframework\n(librime + 9 个依赖)"]
    end

    subgraph Logic["Local SPM: Packages/ShuiShuiLogic (iOS 17+ / macOS 14+)"]
        Core["Models / LayoutDefinitions / MultiTap / HitTestBias / TouchGestureStateMachine"]
    end

    subgraph Data["本地离线共享容器 (App Group)"]
        UD["UserDefaults (偏好 / 短语)"]
        RimeDir["Rime/{SharedData, UserData, Logs}"]
    end

    App --> Engine
    App --> Core
    Ext --> UI
    Ext --> Engine
    Ext --> Core
    UI --> Cloud["ShuiShuiCloudSuggestions 可选联网"]
    Cloud --> Core
    UI --> Engine
    UI --> Core
    Engine --> ObjC
    Engine --> Core
    ObjC --> XC
    App <--> Data
    Ext <--> Data
```

### 模块职责与依赖约束

| 模块 | 路径 | 平台 | 职责边界 | 禁止事项 |
| :--- | :--- | :--- | :--- | :--- |
| `ShuiShuiLogic` | [Packages/ShuiShuiLogic](file:///Volumes/数据/shaninput/Packages/ShuiShuiLogic) | macOS / iOS | 纯 Foundation 模型、布局表、状态机、热区算法、偏好与短语存储 | **禁止** `import UIKit` / `SwiftUI` / 网络框架 |
| `ShuiShuiRimeObjC` | [ShuiShuiRimeObjC](file:///Volumes/数据/shaninput/Packages/ShuiShuiKit/Sources/ShuiShuiRimeObjC) | iOS 17+ | `librime` C API 的最小 Objective-C 封装（`SSRimeBridge`） | 禁止承载业务逻辑或 UI 状态 |
| `ShuiShuiRimeEngine` | [ShuiShuiRimeEngine](file:///Volumes/数据/shaninput/Packages/ShuiShuiKit/Sources/ShuiShuiRimeEngine) | iOS 17+ | 实现 `InputEngineProtocol`、线程锁、App Group 词库分发与自造词重置 | 禁止在扩展启动时强制全量重编词库 |
| `ShuiShuiKeyboardUI` | [ShuiShuiKeyboardUI](file:///Volumes/数据/shaninput/Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI) | iOS 17+ | 纯 UIKit 键帽、单层触摸路由、工具栏、候选栏、五大懒加载抽屉 | **禁止引入 SwiftUI**（控制键盘扩展内存） |
| `ShuiShuiKeyboard` | [ShuiShuiKeyboard](file:///Volumes/数据/shaninput/ShuiShuiKeyboard) | iOS 17+ | 极薄 `UIInputViewController`，托管 `ShuiShuiKeyboardRootView`、高度与内存告警 | 禁止在 `viewDidLoad` 阻塞主线程做重型 I/O |
| `ShuiShuiInputApp` | [ShuiShuiInputApp](file:///Volumes/数据/shaninput/ShuiShuiInputApp) | iOS 17+ | SwiftUI 开启引导、沙盒试打区、偏好设置、短语管理、首次词库预编译 | 禁止添加任何网络请求或埋点 SDK |

---

## 2. 核心数据流与触摸响应链路

为了压低按键到上屏的延迟，键帽采用轻量 `UIView`（`isUserInteractionEnabled = false`），由父容器 `BaseTouchKeyboardView` 统一接管 `touchesBegan / Moved / Ended / Cancelled`：

```mermaid
sequenceDiagram
    participant Finger as 手指触摸
    participant View as BaseTouchKeyboardView
    participant Hit as HitTestBiasEngine
    participant SM as TouchGestureStateMachine
    participant Root as ShuiShuiKeyboardRootView
    participant Rime as RimeEngineAdapter
    participant Proxy as UITextDocumentProxy

    Finger->>View: touchesBegan
    View->>Hit: resolveKeyID(消除键帽间隙死区 + 热区偏移)
    View->>View: 立即高亮键帽 + 复用弹出气泡 + 触发 Haptic
    View->>SM: begin(kind, x, y)
    Finger->>View: touchesMoved
    View->>SM: move(x, y) -> 上划标点 / 空格移光标 / 删除左滑清空
    SM-->>Root: moveCursor / deleteClearAll
    Finger->>View: touchesEnded
    View->>SM: end() -> commitPrimary / commitFlick / deleteSingle
    SM-->>Root: 调度对应动作
    alt 中文方案 (t9 / pinyin26 / wubi86)
        Root->>Rime: processASCII / processBackspace / selectCandidate
        Rime-->>Root: CompositionState(preedit, committedText, candidates)
        Root->>Proxy: insertText(committedText)
        Root->>Root: 刷新 TopBarView 候选栏
    else 英文直出 / 26键数字行 / 标点连击
        Root->>Proxy: deleteBackward / insertText
    end
```

---

## 3. UI 视觉、布局与手势规范

### 3.1 视觉主题与分级曲率 Token（定义于 [KeyboardThemeTokens.swift](file:///Volumes/数据/shaninput/Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Models/KeyboardThemeTokens.swift)）

内置两套可选视觉风格（`KeyboardVisualStyle`，支持主 App 与键盘快捷设置实时切换，均自适应深浅色）：

| 风格 | 九宫格 / 26 键 / 数字行圆角（`.continuous`） | 侧栏同心内块 | 描边与微影 | 特色细节 |
| :--- | :--- | :--- | :--- | :--- |
| **`nativePrecision` 精工原生（默认）** | `13pt` / `8.5pt` / `7.5pt` | `9pt`（`13 - 4`） | 像素对齐 `0.67pt` 轻描边 + `1pt` 柔影（无高光） | 分段式方案栏、按压瞬沉 + `140ms` 柔和回弹；全键盘 `A` / `L` 向左右外缘扩展以增大触控区 |
| **`seamlessGrid` 无界一体（可选）** | `0pt` / `0pt` / `0pt` | `3pt` 内缩 | `1px` 细线网格分隔，无外边距与阴影 | 边到边无间隙矩阵、功能键色阶区分、扁平顶部栏 |

- **光学与图标规范**：功能键图标采用原生 SF Symbols，表情面板单独显示 Emoji，统一 `.center` 搭配精确 `SymbolConfiguration` 分级尺寸；删除键按下瞬切 `delete.left.fill`，工具栏激活态切 `.fill` + 玻璃底托；所有键帽坐标按屏幕物理像素对齐，杜绝不均 `1px` 缝隙。

### 3.2 顶部栏状态切换（[TopBarView.swift](file:///Volumes/数据/shaninput/Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Views/TopBarView.swift)）
- **空闲态（极简工具栏）**：
  - 左上角的分段控件只显示已启用的方案，全部启用时为 **`九 全 英 五`**。当前方案高亮，停用后其余按钮自动补位。旧版“睡”标识的变更见第 8.5 节。
  - 其余全部使用无文字矢量图标：剪贴板（`doc.on.clipboard`）、短语（`text.bubble`）、快捷设置（`gearshape`），最右侧独立收起键盘（`keyboard.chevron.compact.down`）。
- **编码态（候选词栏）**：左侧显示当前 `preedit`，中间为 42pt 高的横向候选栏，候选词 22pt 半粗体，首选词加粗，最右侧为展开多行候选抽屉按钮（`chevron.down` / `chevron.up`）。

### 3.3 定制 iOS 26 九宫格 5×4 网格（[LayoutDefinitions.swift](file:///Volumes/数据/shaninput/Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/LayoutDefinitions.swift)）

列宽比例 `0.86 : 1.0 : 1.0 : 1.0 : 0.86`，间距 `7pt`：

| 行 | Col 0 | Col 1 | Col 2 | Col 3 | Col 4 |
| :---: | :---: | :---: | :---: | :---: | :---: |
| Row 0 | `123`（数字抽屉） | `,。?!`（连击循环） | `ABC` (`2`) | `DEF` (`3`) | `delete.left` |
| Row 1 | `#@¥`（符号抽屉） | `GHI` (`4`) | `JKL` (`5`) | `MNO` (`6`) | **`分词`**（输入 `'`） |
| Row 2 | `ABC`（切英文） | `PQRS` (`7`) | `TUV` (`8`) | `WXYZ` (`9`) | **`return`**（跨 Row 2–3 双行高） |
| Row 3 | `face.smiling`（表情面板） | ←← **`空格`**（横跨 Col 1–3 拉长，支持滑移光标） →→ | ↑ | ↑ | ↑ |

- **首格 `,。?!` 连击规则**（[MultiTapPunctuationEngine.swift](file:///Volumes/数据/shaninput/Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/MultiTapPunctuationEngine.swift)）：`750ms` 内连续点击循环替换 `，` → `。` → `？` → `！` → `，`，超时或按下其他键自动定格。

### 3.4 手势阈值参数（[TouchGestureStateMachine.swift](file:///Volumes/数据/shaninput/Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/TouchGestureStateMachine.swift)）
- 单指输入时可以滑动改选。双指交替输入时，下一键按下即确认上一键当前的选择，旧手指随后移动、抬起或取消都不会再次输入。长按删除已经触发连删时，松手不再多删一次。
- 26 键的 Q、P、A、L 可从键盘左右留白处点按。滑动改选与纠错仍使用原键帽位置。
- 26 键上划触发标点：`dy <= -18pt`（回拉至 `dy > -12pt` 取消上划）
- 空格键光标滑动激活：`abs(dx) >= 10pt`，每移动 `12pt` 步进 1 字符
- 删除键左滑清空编码/整词：`dx <= -28pt`
- 删除键长按阶梯加速：触发延迟 `340ms`，按住 `<0.8s` 为 `110ms/次`，`0.8~1.8s` 为 `65ms/次`，`>1.8s` 为 `35ms/次`

---

## 4. Rime 引擎与词库维护

### 4.1 预编译二进制依赖（`Frameworks/`）
当前使用 [LibrimeKit-iOS v0.2.2](https://github.com/thomfang/LibrimeKit-iOS/releases/tag/v0.2.2) 的 iOS 静态库，内核版本为 1.16.1。共 10 个 XCFramework，包含 `librime`、Boost 的 filesystem、regex、system、thread，以及 glog、LevelDB、Marisa、OpenCC、yaml-cpp。升级时需同时更新 ObjC 桥接的 C 头文件和 SwiftPM 二进制依赖。
更新二进制依赖时，务必校验每个框架均同时包含：
- `ios-arm64`（真机）
- `ios-arm64_x86_64-simulator`（Intel 与 Apple Silicon 模拟器通用）

```bash
lipo -info Frameworks/librime.xcframework/ios-arm64_x86_64-simulator/librime_simulator.a
lipo -info Frameworks/librime.xcframework/ios-arm64/librime.a
```

### 4.2 词库与方案目录（`Resources/RimeData/`）
- `shuishui_pinyin.dict.yaml`：引用 `cn_dicts/8105.dict.yaml`（8,105 标准字表）与 `cn_dicts/base_mobile.dict.yaml`（从雾凇拼音按权重裁剪的前 10 万高频现代词条，控制体积约 2.7 MB）。
- `shuishui_pinyin.schema.yaml` & `shuishui_t9.schema.yaml`：零 Lua、零 OpenCC 依赖，共享同一 `shuishui_pinyin` 词典；九宫格通过 `xlit/abcdefghijklmnopqrstuvwxyz/22233344455566677778889999/` 单向映射压缩 `.prism.bin`。
- 全拼关闭纠错时使用原方案。保守档使用 `shuishui_pinyin_typo`，标准和增强使用 `shuishui_pinyin_smart`，开启 Rime 邻键纠错。它们共用词典，各有独立的 prism。前端按读音提示与触点重排候选，选词时使用原始 Rime 索引。
- `wubi86.schema.yaml` & `wubi86.dict.yaml`：纯 86 版五笔（`table_translator`，`max_code_length: 4`，`auto_select_unique_candidate: true`，无拼音反查）。
- **更新词库或规则后**，用相同版本 librime 对源文件执行完整部署，把生成的 `build/*.bin` 和 `build/*.yaml` 同步到 `Resources/RimeData/build/`，递增 [RimeDataProvisioner.swift](Packages/ShuiShuiKit/Sources/ShuiShuiRimeEngine/RimeDataProvisioner.swift) 中的 `currentBundleVersion`。用空白用户目录验证键盘可直接加载预编译产物。改动拼音词条后也要运行 `python3 Scripts/generate_predictions.py`。

#### 九宫格整句解码

九宫格用 Rime 的 `set_input` 一次查询整串按键。首选读音完整覆盖按键且为 3 至 24 字时，`T9SentenceDecoder` 用相邻两三个字的搭配分数和口语词频搜索其他整句。每个位置最多保留 24 条路径，手动分词和锁定读音限制可选路径。遇到简拼、未输入完整的音节、模型缺失或计算量超限时沿用 Rime 结果。完整命中的内置三至五字词优先保留。新生成的整句最多两条，保留原候选索引，点选合成句直接上屏，不写入用户词库。

SwiftPM 随包分发只读映射文件 `Mandarin.t9`。键盘不会下载数据或保存训练样本。更新拼音字表或词典后，从 [Cassotis Lexicon 固定版本](https://github.com/shenmin/cassotis-lexicon/tree/c8c7617dd66d9c8d253fe8eda63f5102f4e10f0a/data/generated) 取 `dict_char_lm_sc.txt` 和 `dict_conversation_frequency_sc.txt`，放在同一目录并运行以下命令。脚本校验输入摘要后生成索引。

```bash
python3 Scripts/build_t9.py /path/to/data/generated
```

`T9SentenceCases.swift` 用同一份空白用户词库和相同按键，对比 Rime 原始首选与整句解码后的首选、前三项命中数。50 句开发样例和 25 句验证样例都只用于测试。新增样例时把目标句和拼音放在测试文件，避免将评测句写进词库。

### 4.3 英文词频索引

`ShuiShuiLogic` 通过 SwiftPM 打包 `English.symspell`，首次查询时以只读方式映射。重建时从 [SymSpell 词库目录](https://github.com/wolfgarbe/SymSpell/tree/master/SymSpell) 取得以下两个原始文件，在仓库根目录运行

```bash
python3 Scripts/build_symspell.py frequency_dictionary_en_82_765.txt frequency_bigramdictionary_en_243_342.txt
```

脚本校验两份源文件的 SHA-256。索引使用前 7 个字母生成删除组合，常用长词额外生成二阶组合。只有增强档会对 7 个字母及以上的单词尝试两次编辑。更新二进制格式时同步修改 `SymSpell.swift` 的读取逻辑。

---

## 5. 性能、内存与隐私红线

### 5.1 键盘扩展内存红线（目标常驻 < 35 MB，iOS Jetsam 红线 ~48–60 MB）
1. **优先使用预编译词库**。主 App 在后台检查共享目录并按需复制 `Resources/RimeData/build`。文件齐全时跳过 Rime 初始化，仅在复制后仍缺文件或用户手动重编时启动引擎。键盘扩展始终使用 `fullMaintenanceOnStart: false`。
2. **单方案运行 + 内存告警释放**：切换模式时清理前序编码；收到 `didReceiveMemoryWarning()` 时立即销毁所有已打开抽屉视图，并调用 `RimeEngineAdapter.handleMemoryWarning()` 释放 Rime 活跃 Session 与陈旧缓存。
3. **视图零抖动**：`KeyPopupBubbleView` 单实例复用；五大抽屉（多行候选/数字/符号/剪贴板与短语/快捷设置）全部按需懒加载。

### 5.2 默认离线与可选联网

- 主 App 和键盘用 App Group 共享两个独立设置。默认关闭云拼音，选词后联想默认为本地。两项联网功能均需用户分别确认和系统完全访问权限。键盘不显示联网状态或候选来源标记。键盘检查输入框类型、当前文档和权限，隐藏、切换输入或清空时取消任务。
- `ShuiShuiCloudSuggestions` 是独立的 SwiftPM target，仅键盘 UI 依赖。联网代码集中在 `BaiduSuggestionClient.swift`。只允许 HTTPS 访问 `olimenew.baidu.com/py` 和 `suggestion.baidu.com/su`，禁用重定向、Cookie、凭据存储及 URL 缓存。不记录查询。请求延迟 280 ms，超时或解析失败时保留本地结果。
- 拼音仅允许当前编码的 4 至 64 个小写字母。联网联想仅允许刚选中的 1 至 8 个汉字，不附加文档前后文。过滤无关前缀、非汉字和超过 4 字的续词。云候选保留独立负索引，最多补充两条，不参与 Rime 分页或空格默认选词。
- `WordPrediction` 对按 UTF-8 排序的本地表执行二分查找，按已选词末尾最长 4 字查找后续词。词库变更后在根目录运行 `python3 Scripts/generate_predictions.py`，同步提交 `Predictions.txt`。此表源自内置词库的词频和常用口语搭配。
- `bash Scripts/audit_zero_network.sh` 检查网络符号和客户端域名。此脚本保留原名。运行 `swift test` 验证默认设置、请求过滤、取消、去重和本地联想。在 `Packages/ShuiShuiKit` 下运行 `xcodebuild -scheme ShuiShuiKit-Package -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath /tmp/shuishui-kit-tests test` 验证键盘交互与 Rime。
- 真机验证需分别组合两个设置和完全访问权限，检查断网、切换输入框、快速退格和中途关闭键盘。发布前复核第三方服务条款与隐私披露。

### 5.3 端侧 AI

- 中文候选与联想分别读取 `CandidateMode` 和 `PredictionMode`。旧的 `ss.baiduCloudPinyin` 布尔值仅在新设置缺失时用于迁移。两项可独立选择端侧模式。端侧推理不触发云查询，也不以联网方式兜底。
- `ShuiShuiKeyboardUI/LanguageModel/ShuiNext.mlmodel` 是随扩展打包的双字上下文神经网络。Xcode 构建时编译为 `.mlmodelc`。两个字各查一张 64 维向量表，向量相加并通过 tanh，16 个分块投影拼接后做一次 softmax，预测 2,048 个位置（含未知字占位）。词表随模型保存，FP16 权重，运行时仅输入两个字的编号。
- `DeviceLanguageModel` 在独立 actor 中串行推理，按需加载一个 CPU 模型并复用缓冲区。真机上进程物理占用达到 32 MiB，或系统报告剩余可用内存大于零但低于 10 MiB 时，停止推理并退避 15 秒。这是保守阈值，不保证整个扩展的内存上限。空闲 15 秒、隐藏键盘、切到英文或收到内存告警时释放模型。内存告警后本次键盘会话暂停 AI。
- 中文候选最多检查前 12 项，仅提升同长度且概率明显较高的一个候选，保留 Rime 索引和纠错首选。联想在本地表基础上最多补两个新字。新输入、换文档或取消操作使旧任务失效，候选滚动或触摸时不更改排序。
- 模型源数据为项目自带的 `base_mobile.dict.yaml`、`shuishui_pinyin.dict.yaml`、常用搭配和训练脚本内的短句。词条按固定种子留出 5% 用于检查，指标仅代表可识别词条末字预测，不代表实际输入准确率。正常构建不需要 Python 训练环境。
- 在根目录重新训练可使用以下命令，导出后提交模型文件和脚本。性能回归用 `DeviceLanguageModelTests` 观测冷加载、连续 1,000 次推理、本地与 AI 各 40 轮试打、内存压力降级和卸载。模拟器的进程占用包含 XCTest，真机仍要用 Instruments 验证。

```bash
python3.9 -m venv /tmp/shuishui-training
/tmp/shuishui-training/bin/python -m pip install numpy==1.26.4 coremltools==8.3.0 protobuf==4.25.8
OPENBLAS_NUM_THREADS=2 /tmp/shuishui-training/bin/python Scripts/train_keyboard_model.py
```


---

## 6. 日常开发、构建与测试命令

### 6.1 修改文件与刷新 Xcode 工程
当前工程的两个 Target 已配置签名团队。生成脚本会重写 `project.pbxproj` 和共享 scheme，模板未设置 `DEVELOPMENT_TEAM`。普通编译直接使用现有工程。确需重生成时先保存本地签名设置，生成后检查两个 Target。

- **在 `Packages/ShuiShuiLogic` 或 `Packages/ShuiShuiKit` 内增删 Swift 文件**：SwiftPM 自动发现，无需重新生成 `.xcodeproj`。
- **在 `ShuiShuiInputApp/` 或 `ShuiShuiKeyboard/` 内增删文件**：更新 [Scripts/generate_xcodeproj.py](file:///Volumes/数据/shaninput/Scripts/generate_xcodeproj.py) 后执行：
  ```bash
  python3 Scripts/generate_xcodeproj.py
  ```

### 6.2 验证命令清单
> **注意**：若工作区位于非 APFS 卷（如 `/Volumes/数据`），执行 `swift test` 与 `xcodebuild` 时请指定位于 APFS 盘的 `--scratch-path` / `-derivedDataPath`（如 `/tmp/...`），可避免 Swift index-store 原子重命名报错。

在 `Packages/ShuiShuiKit` 下运行第 5.2 节的模拟器测试命令，加上 `-only-testing:ShuiShuiKeyboardUITests/RapidTypingTests` 可单独验证连打。全拼测试记录模拟触摸分发和布局耗时的中位数及 P95，不包含屏幕显示和宿主 App 上屏耗时。

```bash
# 1. 核心逻辑单元测试（macOS 秒级运行）
swift test --package-path Packages/ShuiShuiLogic --scratch-path /tmp/shuishui-swift-build

# 2. 联网边界静态审计
bash Scripts/audit_zero_network.sh

# 3. iOS 模拟器完整构建（主 App + 嵌入键盘扩展）
xcodebuild -project ShuiShuiInput.xcodeproj \
  -scheme ShuiShuiInputApp \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/shuishui-derived \
  CODE_SIGNING_ALLOWED=NO \
  build

# 4. iOS 真机 arm64 链接验证（无签名检查）
xcodebuild -project ShuiShuiInput.xcodeproj \
  -scheme ShuiShuiInputApp \
  -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/shuishui-derived-ios \
  CODE_SIGNING_ALLOWED=NO \
  build
```

### 6.3 真机签名与调试清单
1. 用 Xcode 打开 `ShuiShuiInput.xcodeproj`，在 `ShuiShuiInputApp` 与 `ShuiShuiKeyboard` 两个 Target 中配置你的 **Apple Developer Team**。
2. 将占位 Bundle ID（`com.shuishui.input` / `com.shuishui.input.keyboard`）与 App Group（`group.com.shuishui.input.shared`）同步改为你名下的唯一 ID（同步修改 `.entitlements` 与 [PreferencesStore.swift](file:///Volumes/数据/shaninput/Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Models/PreferencesStore.swift) 中的 `ShuiShuiAppGroup.suiteName`）。
3. 装机后打开主 App，确认首页能在检查键盘和词库期间显示。看到「词库就绪」后，在 **系统设置 → 通用 → 键盘 → 键盘 → 添加新键盘** 启用「睡睡输入法」。返回主 App 检查启用状态是否刷新，再结束进程并重复冷启动，确认首页和试打框正常显示。
4. 调试键盘扩展断点或内存时，在 Xcode 菜单选择 **Debug → Attach to Process → `ShuiShuiKeyboard`**，并配合 **Instruments（Allocations / Activity Monitor）** 观测连续输入 5 分钟的常驻内存峰值（目标 `< 40 MB`）。

---

## 7. 后续演进建议（Backlog）

- [ ] **真机手感与出词调优**：基于真机实测微调 26 键/九宫格键帽高度、边缘热区偏移权重（按 Rime 下一步候选字母动态传入 `preferredKeyIDs`）与震动强度。
- [ ] **自动化词库预编译**。App 已打包 `Resources/RimeData/build/`。剩余工作是用宿主机脚本生成并校验这些产物，减少手工同步步骤。
- [ ] **用户词库本地导入导出**：通过系统文件选择器支持纯本地备份/恢复 `*.userdb` 与常用短语 JSON。
- [ ] **iOS 26 原生 Liquid Glass 可选皮肤**：保留当前经典浅灰底黑线默认主题，在设置里新增「iOS 26 液态玻璃（`UIGlassEffect`）」可选主题。

---

<a id="chatgpt-work"></a>

## 8. ChatGPT 开发工作记录（2026-12-27）

本节汇总本工作区 12 个 ChatGPT 开发会话，以 17:28 完成的连打优化为截止点。接手时已有 Rime 键盘、四种输入方案、九宫格拼音侧栏、预编译词库和宿主 App。以下记录这轮改动及其验证范围，便于后续定位问题。时间均为本机时间。

### 8.1 输入手感与候选交互

| 原问题 | 本轮改动 | 回归方法 |
| --- | --- | --- |
| 双指交替快打时漏字、乱序，旧手指移动还会误触标点 | 九宫格和 26 键按触点按下顺序处理。新键按下时确认上一键当时的选择，之后忽略旧触点的移动、抬起或取消。减少 Rime 候选重复读取和键帽刷新。 | 两指交替打字，让后一指先抬起。旧指再上划或取消，已提交字符应保持不变。 |
| 空格和标点后容易吞掉下一词的首字母 | 全拼有候选时，按下空格即选词。上屏后延迟 120 ms 再准备联想，继续输入时跳过。无候选时保留滑动光标，轻微移动未改变光标时仍输入空格。 | 连打 `nihao`、空格、`jintian`、空格。空格还没松开就按下一词首字母，应得到“你好今天”。 |
| 边缘按不到、误触难改、连删后多删一字 | 让 Q、P、A、L 接受左右留白处的点击。放大按键气泡，允许滑到相邻字母再松手，上划标点优先。已触发连删时，抬手不再追加删除。 | 从左右边缘点按，滑动改选，再长按删除并立即补字。确认新字保留。 |
| 候选栏滑动后第一次点击只能刹停 | 按下时截停惯性滚动，轻点即可选词，继续拖动则取消点选。 | 左右快速滑动后直接点词，再试按住继续拖动。两种操作应有不同结果。 |

排查时从 [KeyboardLayouts.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Layouts/KeyboardLayouts.swift) 的 `finishOverlappingTaps()` 和 [OrderedTouchActions.swift](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/OrderedTouchActions.swift) 开始。空格选词和联想调度在 [ShuiShuiKeyboardRootView.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Controller/ShuiShuiKeyboardRootView.swift)，候选栏滚动在 [TopBarView.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Views/TopBarView.swift)。对应回归用例见 [RapidTypingTests.swift](Packages/ShuiShuiKit/Tests/ShuiShuiKeyboardUITests/RapidTypingTests.swift)。

### 8.2 纠错、整句解码与选词后联想

- **全拼和英文纠错。** 将 librime 从 1.9.0 升至 1.16.1，替换早期的简单字母替换方案。全拼按档位选用原方案、雾凇错拼规则或邻键纠错，结合触点重排并保留 Rime 索引。英文引入 SymSpellSwift 和只读词频索引，结合前词和触点判断，自动更正后立即退格可还原。两种语言各有四档，默认标准。回归样例包括 `shuruaf` → “输入法”和 `wrold` → `world`。资源维护见第 4 节。
- **九宫格同码歧义。** 先补齐“太搞笑了吧”等口语词条并同步首选读音。输入 `82442694265322` 应首选“太搞笑了吧”，锁定 `hao` 后应能选到“太好笑了吧”。随后引入 [T9SentenceDecoder.swift](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/T9SentenceDecoder.swift) 和离线索引 `Mandarin.t9`，按音节切分、字间搭配与口语词频给整句评分。保留手动分词、锁音和原始候选。后续遇到同类问题，先将样例加入 [T9SentenceCases.swift](Packages/ShuiShuiKit/Tests/ShuiShuiRimeEngineTests/T9SentenceCases.swift) 做对照，避免把评测句写入词库。
- **本地与可选联网。** 在主 App 分开设置“中文候选”和“选词后联想”。新安装默认两项均为本地。新增本地联想表、百度云拼音和联网续词，可连续点选“今天”→“天气”→“真好”。两种联网功能单独确认，均需完全访问。退格、切换文档或收起键盘后丢弃过期响应。网络调用与审计范围见第 5.2 节。
- **端侧 AI。** 两项设置分别增加离线选项。内置约 780 KiB 的 `ShuiNext.mlmodel`，用最近两个汉字调整中文候选或补充续字。模型按需加载，空闲 15 秒后卸载，内存不足时回退本地。九宫格整句解码可独立运行，无需开启端侧 AI。训练、资源与内存策略见第 5.3 节。

### 8.3 界面、图标与主 App 启动

- **工具栏与键帽。** 统一输入键、功能键和面板按键的玻璃外观及按压反馈。调整窄屏对齐，让停用方案自动隐藏，移除键盘上的联网来源提示。交接时“睡”为不可点击的蓝底圆形标识，候选栏文字放大至 22 pt，首选加粗。后续顶栏改版见第 8.5 节。
- **切换动效与表情。** 键盘主体切换时淡入淡出 0.13 秒，新键盘从下方 4 pt 弹回，期间可继续输入。打开系统“减弱动态效果”时跳过弹起。九宫格左下角笑脸键改为打开表情面板，分笑脸、手势、爱心、日常四类，共 120 个，可连续插入后返回。顶部剪贴板和短语独立保留。
- **App 图标。** 制作四款方案，最终采用第 02 款“弯月键盘”。浅色和深色图标已接入 [AppIcon 资源目录](ShuiShuiInputApp/Assets.xcassets/AppIcon.appiconset/)。原稿与预览见[设计说明](Design/AppIcon/设计说明.md)。
- **安装后主 App 白屏。** 在 [ContentView.swift](ShuiShuiInputApp/ContentView.swift) 延后系统键盘状态检查，词库检查与复制转到后台。预编译文件齐全时跳过 Rime 初始化，避免启动时占用用户词库。此项调整限于宿主 App。原白屏在模拟器上未能稳定复现，仍需在出现过问题的 iPhone 上复查。

### 8.4 历史验证结果

**17:28 开发收尾时，76 项自动化测试通过**，包括 49 项纯 Swift 逻辑测试、26 项键盘 UI 测试和 1 项 Rime 集成测试。模拟器及 iOS 设备架构均构建成功。随后交接时使用 Xcode 26.6 复跑了其中 49 项逻辑测试、联网边界静态审计和模拟器无签名构建，均通过。两次测试有重叠，不能相加。

| 检查 | 当时结果 | 适用范围 |
| --- | --- | --- |
| 快速连打 | 英文连续输入 1,100 个字母，未丢字或乱序。全拼连续输入 48 个词，未缺码。全拼按键处理耗时中位数 1.88 ms，P95 为 3.98 ms。 | 模拟器触摸分发和布局耗时，不含屏幕显示及宿主 App 上屏。 |
| 九宫格整句 | 首选命中率从 53.3% 提升至 78.7%，前三项命中率为 89.3%。 | 同一空白用户词库，50 句开发样例和 25 句验证样例合计。不能据此推算日常输入准确率。 |
| 端侧 AI | 本地峰值 39.92 MiB，AI 峰值 41.34 MiB，相差 1.42 MiB。模型平均推理耗时 0.41 ms。 | 两种模式各试打 40 轮。模拟器数据包含 XCTest。内存告警后模型已卸载，进程占用未立即下降。 |
| 启动与打包 | 模拟器验证了全新安装、覆盖安装、连续 5 次冷启动和词库恢复。主 App 包含预编译 Rime 资源，键盘扩展包含模型、英文索引、九宫格索引与本地联想表。 | 设备架构构建未覆盖真机安装、实际白屏复现或扩展内存上限。 |

### 8.5 后续接手检查

1. **先核对顶栏改版。** 17:35 观察到 [ModeSwitcherView.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Views/ModeSwitcherView.swift) 已去掉“睡”标识，当时 [KeyboardLayoutTests.swift](Packages/ShuiShuiKit/Tests/ShuiShuiKeyboardUITests/KeyboardLayoutTests.swift) 的 `testModeSelectionAndAlignment` 仍查找该标签。按最终设计核对第 3.2 节与测试断言，重跑布局测试。上面的历史通过结果不覆盖这次改动。
2. **真机复查启动与连打。** 覆盖安装后多次冷启动，确认首页和试打框及时显示。再用双拇指连续输入，特别检查空格后首字母、连删后补字、九宫格锁音与候选栏滑动后点选。
3. **分别验证三种输入来源。** 关闭完全访问时验证离线和端侧模式。分别开启两项联网功能后测试断网、快速退格和切换输入框。按第 6.3 节测量键盘扩展连续输入 5 分钟的内存峰值。
