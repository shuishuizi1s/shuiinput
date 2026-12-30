# 睡睡输入法（ShuiShuiInput）开发文档

本文档面向开发者与协作智能体，说明 **睡睡输入法（`ShuiShuiInput`）** 的系统架构、模块职责、核心数据流、UI 与手势规范、Rime 词库维护、性能与内存规范，以及日常开发调试与发布流程。

接手 iOS 键盘时先看[第 9 节 Codex 工作记录](#codex-ios)，排查漏点可直接看[透明按钮修复方法](#transparent-key-fix)。[第 8 节](#chatgpt-work)保留早期方案和测试结果。构建命令见第 6 节。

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

    subgraph Data["本地共享容器 (App Group)"]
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
| `ShuiShuiLogic` | [Packages/ShuiShuiLogic](Packages/ShuiShuiLogic) | macOS / iOS | 纯 Foundation 模型、布局表、状态机、热区算法、偏好与短语存储 | **禁止** `import UIKit` / `SwiftUI` |
| `ShuiShuiRimeObjC` | [ShuiShuiRimeObjC](Packages/ShuiShuiKit/Sources/ShuiShuiRimeObjC) | iOS 17+ | `librime` C API 的最小 Objective-C 封装（`SSRimeBridge`） | 禁止承载业务逻辑或 UI 状态 |
| `ShuiShuiRimeEngine` | [ShuiShuiRimeEngine](Packages/ShuiShuiKit/Sources/ShuiShuiRimeEngine) | iOS 17+ | 实现 `InputEngineProtocol`、线程锁、App Group 词库分发与自造词重置 | 禁止在扩展启动时强制全量重编词库 |
| `ShuiShuiKeyboardUI` | [ShuiShuiKeyboardUI](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI) | iOS 17+ | 纯 UIKit 键帽、触点分发、独立编辑键、工具栏、候选栏和懒加载抽屉 | **禁止引入 SwiftUI**（控制键盘扩展内存） |
| `ShuiShuiKeyboard` | [ShuiShuiKeyboard](ShuiShuiKeyboard) | iOS 17+ | 极薄 `UIInputViewController`，托管 `ShuiShuiKeyboardRootView`、高度与内存告警 | 禁止在 `viewDidLoad` 阻塞主线程做重型 I/O |
| `ShuiShuiInputApp` | [ShuiShuiInputApp](ShuiShuiInputApp) | iOS 17+ | SwiftUI 开启引导、沙盒试打区、偏好设置、短语管理、首次词库预编译 | — |

---

## 2. 核心数据流与触摸响应链路

[根视图](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Controller/ShuiShuiKeyboardRootView.swift)负责方案切换、面板显隐、输入状态和宿主文本代理。精工和无界共用命中与提交逻辑。触点由谁处理，取决于按键类型。

| 入口 | 触发时机 | 防止漏点或重复执行的做法 |
| --- | --- | --- |
| [KeyboardLayouts.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Layouts/KeyboardLayouts.swift) | 所有键帽统一为非交互 `KeyCapView`，由父布局 `BaseTouchKeyboardView` 与唯一 `KeyboardTouchObserver` 统一路由；字母、数字、空格、标点、退格、回车与固定功能键按下即提交 | 观察器和视图回调按触点指针去重，同批触点按时间戳处理，记录 `committedOnPress`。退格连删与左滑清空/右滑撤回统一由 `BaseTouchKeyboardView` 托管，抬起、取消或切面板时停止连删 |
| [GlassSurfaceView.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Views/GlassSurfaceView.swift) 中的 `installKeyboardPress` | 顶部方案、工具栏、符号分类、返回等固定控件按下执行 | `ImmediateControlTapRecognizer` 单独跟踪每根手指。触摸产生的 `touchUpInside` 不再执行第二次，保留非触摸激活入口 |
| [SymbolGridView.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Drawers/SymbolGridView.swift) 及滚动列表 | 符号格按下高亮，格内抬起才插入。列表和拼音侧栏保留滚动 | 拖动、换类和格子复用时取消旧触点。剪贴板“清空”也要求在键内抬起，滑出可取消 |

动作经布局或面板委托进入根视图。中文编码交给 Rime 和当前输入会话，刷新预编辑与候选。直出、选词和编辑通过 `UITextDocumentProxy` 写入宿主。回车在有编码时可先提交原编码，退格也可能先修改组合串或撤销英文纠错。统计实际换行或删除时，先排除这些状态。

---

## 3. UI 视觉、布局与手势规范

### 3.1 视觉主题与分级曲率 Token（定义于 [KeyboardThemeTokens.swift](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Models/KeyboardThemeTokens.swift)）

内置两套可选视觉风格（`KeyboardVisualStyle`，支持主 App 与键盘快捷设置实时切换，均自适应深浅色）：

| 风格 | 九宫格 / 26 键 / 数字行圆角（`.continuous`） | 侧栏同心内块 | 描边与微影 | 特色细节 |
| :--- | :--- | :--- | :--- | :--- |
| **`nativePrecision` 精工原生（默认）** | `13pt` / `8.5pt` / `7.5pt` | `9pt`（`13 - 4`） | 像素对齐 `0.67pt` 轻描边 + `1pt` 柔影（实色强分层灰阶） | 分段式方案栏、按压瞬沉 + `140ms` 柔和回弹；全键盘 `A` / `L` 向左右外缘扩展以增大触控区 |
| **`nativeFlat` 扁平原生（可选）** | `9pt` / `6pt` / `5.5pt` | `6pt`（`9 - 3`） | 纯平无描边、无阴影、无高光（同套实色强分层灰阶） | 零缩放纯色阶按压反馈，保留独立键帽间距 |
| **`seamlessGrid` 无界一体（可选）** | `0pt` / `0pt` / `0pt` | `3pt` 内缩 | `1px` 细线网格分隔，无外边距与阴影 | 顶栏与普通功能区透出系统底色，输入区可启用液态玻璃，详见[第 9 节](#codex-ios) |

退格按下时切换到预加载的 `delete.left.fill`。无界以底部短线标记当前方案或工具，精工保留独立圆角键帽。按键几何与玻璃裁切分开计算，切换主题不改变动作提交规则。

### 3.2 顶部栏状态切换（[TopBarView.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Views/TopBarView.swift)）
- **空闲态（极简工具栏）**：
  - 左上角的分段控件只显示已启用的方案，全部启用时为 **`九 全 英 五`**。当前方案高亮，停用后其余按钮自动补位。旧版“睡”标识的变更见第 8.5 节。
  - 其余全部使用无文字矢量图标：剪贴板（`doc.on.clipboard`）、短语（`text.bubble`）、快捷设置（`gearshape`），最右侧独立收起键盘（`keyboard.chevron.compact.down`）。
- **编码态（候选词栏）**：左侧显示当前 `preedit`，中间为 42pt 高的横向候选栏，字号跟随偏好设置，默认 20 pt，首选词加粗，最右侧为展开多行候选抽屉按钮（`chevron.down` / `chevron.up`）。

### 3.3 定制 iOS 26 九宫格 5×4 网格（[LayoutDefinitions.swift](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/LayoutDefinitions.swift)）

列宽比例为 `0.86 : 1.0 : 1.0 : 1.0 : 0.86`。精工间距为 7 pt，无界为 0 pt。

| 行 | Col 0 | Col 1 | Col 2 | Col 3 | Col 4 |
| :---: | :---: | :---: | :---: | :---: | :---: |
| Row 0 | `123`（数字抽屉） | `,。?!`（连击循环） | `ABC` (`2`) | `DEF` (`3`) | `delete.left` |
| Row 1 | `#@¥`（符号抽屉） | `GHI` (`4`) | `JKL` (`5`) | `MNO` (`6`) | **`分词`**（常驻；空闲置淡不可点，编码态启用） |
| Row 2 | `ABC`（切英文） | `PQRS` (`7`) | `TUV` (`8`) | `WXYZ` (`9`) | **动态回车**（跨 Row 2–3 双行高，随宿主 `returnKeyType` 显示发送/搜索/前往/完成/下一项/换行，编码态为 `return` 图标） |
| Row 3 | `face.smiling`（表情面板） | ←← **`空格`**（横跨 Col 1–3 拉长） →→ | ↑ | ↑ | ↑ |

- **首格 `,。?!` 连击规则**（[MultiTapPunctuationEngine.swift](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/MultiTapPunctuationEngine.swift)）：`750ms` 内连续点击循环替换 `，` → `。` → `？` → `！` → `，`，超时或按下其他键自动定格。

### 3.4 连打与长按

- 当前 iOS 26 键全键盘默认开启上划输入符号（[LayoutDefinitions.swift](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/LayoutDefinitions.swift) 的 `flickPunctuation`，显示于字母键帽右上角，可在设置页「全键盘上划输入符号」开关）：开启时字母键在抬手或下一键按下时提交，上划超过 18 pt 触发符号气泡并松手输入（双指滚指仍保序不丢字）；关闭开关时回退为零延迟按下即提交。九宫格与功能键保持按下即提交。Q、P、A、L 等边缘键可承接外侧留白。九宫格方向长按关闭。旧版实验见第 8 节。
- 退格按下先删一次，持续按住约 300 ms 后开始重复；按住期间向左滑动超过 28 pt（`TouchGestureStateMachine.Config.default.deleteSwipeLeftThreshold`）触发清空（有编码时清空全部编码，无编码时清空光标前输入栏文本）并立即停止连删。清空后支持双向撤回：手指不松开向右滑回超过 28 pt 可立即还原，松手后顶栏也会临时展示「撤回」条（继续输入、切输入框或点关闭即自动消失）。按住时间低于 0.8 秒、低于 1.8 秒和其后分别使用 110、65、35 ms 的间隔。首个定时器与滑动检测见 [KeyboardLayouts.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Layouts/KeyboardLayouts.swift) 的 `BaseTouchKeyboardView`，后续间隔见 [TouchGestureStateMachine.swift](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/TouchGestureStateMachine.swift) 的 `deleteRepeatInterval`。
- 回车没有长按重复。快速点同一个键时，不用固定的时间窗口过滤第二次按下。标点连击的 750 ms 只决定符号循环。

---

## 4. Rime 引擎与词库维护

### 4.1 预编译二进制依赖（`Frameworks/`）
当前使用 [librime-xcframework 1.18.0-pack.0.0.0](https://github.com/ghostflyby/librime-xcframework/releases/tag/1.18.0-pack.0.0.0) 的单一全合并静态 XCFramework（`Frameworks/librime.xcframework`），内核版本为 1.18.0，内置 `librime-octagram` 等插件及 Boost、glog、LevelDB、Marisa、OpenCC、yaml-cpp 静态依赖，同时供 iOS 和 macOS 使用。升级时需同步更新 ObjC 桥接的 C 头文件。
更新二进制依赖时，务必校验包含：
- `ios-arm64`（真机）
- `ios-arm64_x86_64-simulator`（Intel 与 Apple Silicon 模拟器通用）
- `macos-arm64_x86_64`（macOS 通用）

```bash
lipo -info Frameworks/librime.xcframework/ios-arm64_x86_64-simulator/librime.a
lipo -info Frameworks/librime.xcframework/ios-arm64/librime.a
lipo -info Frameworks/librime.xcframework/macos-arm64_x86_64/librime.a
```

### 4.2 词库与方案目录（`Resources/RimeData/`）
- `shuishui_pinyin.dict.yaml`：引用完整雾凇拼音词库（`cn_dicts/8105.dict.yaml`、`base.dict.yaml`、`ext.dict.yaml`、`tencent.dict.yaml`、`others.dict.yaml`，合计约 188 万词条，编译后 `shuishui_pinyin.table.bin` 约 58 MB，由 `librime` 通过只读 `mmap` 映射加载）。
- `wanxiang-lts-zh-hans.gram`：万象中文语法模型（约 366 MB，CC-BY-4.0），由 `librime-octagram` 只读 `mmap` 加载；[RimeDataProvisioner.swift](Packages/ShuiShuiKit/Sources/ShuiShuiRimeEngine/RimeDataProvisioner.swift) 部署时通过符号链接指向应用包内原文件，避免重复占用磁盘或拖慢首次启动。
- `shuishui_pinyin.schema.yaml` & `shuishui_t9.schema.yaml`：均启用 `wanxiang-lts-zh-hans` 语法模型与 `contextual_suggestions`，共享同一 `shuishui_pinyin` 词典；九宫格通过 `xlit/ABCDEFGHIJKLMNOPQRSTUVWXYZ/22233344455566677778889999/` 映射压缩 `.prism.bin`。
- 全拼关闭纠错时使用原方案。保守档使用 `shuishui_pinyin_typo`，标准和增强使用 `shuishui_pinyin_smart`，开启 Rime 邻键纠错。它们共用词典，各有独立的 prism。前端按读音提示与触点重排候选，选词时使用原始 Rime 索引。
- `wubi86.schema.yaml`、`wubi86.dict.yaml` & `wubi86_ext.dict.yaml`：纯 86 版五笔（`table_translator`，`max_code_length: 4`，`auto_select_unique_candidate: true`，无拼音反查）；`wubi86_ext.dict.yaml` 由 `Scripts/build_wubi_ext.py` 从 `cn_dicts/base.dict.yaml` 与现代高频词表生成，编译产物同步至 `Resources/RimeData/build/` 与 `Resources/RimeDataIOS/build/`。
- **更新词库或规则后**，用相同版本 librime 对源文件执行完整部署，把生成的 `build/*.bin` 和 `build/*.yaml` 同步到 `Resources/RimeData/build/`，递增 [RimeDataProvisioner.swift](Packages/ShuiShuiKit/Sources/ShuiShuiRimeEngine/RimeDataProvisioner.swift) 中的 `currentBundleVersion`。用空白用户目录验证键盘可直接加载预编译产物。改动拼音词条后也要运行 `python3 Scripts/generate_predictions.py`。

#### 九宫格整句解码与分词

九宫格用 Rime 的 `set_input` 一次查询整串按键。首选读音完整覆盖按键时：`1–2` 字短词由 `T9SentenceDecoder.rankShort` 按 `Mandarin.t9` 口语先验/二元分结合个人字词频（`T9PersonalFrequencyStore`）与个人词转移（`PersonalPredictionStore`）重排同长度 Rime 候选并保留原 Rime 索引；`3–24` 字整句由 `T9SentenceDecoder` 用后向二元启发式束搜索（每位置最多 24 条路径、次要多音读音正向搭配衰减、`T9C3` 词图超边、`T9C5` 1–4 字词级二元搭配加分、个人自学习词动态词图超边注入、个人词转移反哺以及带个人版本键的前缀解码增量缓存）搜索整句，手动分词与锁定读音限制可选路径；长句整句命中后自动附加自然前缀局部候选（`isT9SentencePrefix`），点选上屏后通过 `T9PinyinSession.consumeLeadingDigits(forReading:)` 精确扣除前段数字并在新上下文中续解，同时支持连续局部选词自动合成 2–5 字用户新词。传给端侧 `SentenceRecall` 的候选池保留 Top-3 并优先纳入结构差异化路径。

简拼与缩写方面：全拼 + 末尾声母优先走纯本地零 Rime 往返的 `mergingLocalAbbreviationCandidates`（基于 `Mandarin.t9` 高频词索引并结合个人词频），未命中时再回退 `abbreviationProbeQueries` 或接入词图超边与个人词频的全简混合 DAG（`mergingMixedAbbreviationCandidates`）；2–4 键纯声母高频简拼由 `mergingShortInitialCandidates` 直接二分查询 `T9C5` 离线精确拼音简拼表（修复多音字简码键位并补齐 4 键四字成语/口语简码，保护精确全拼首选，仅在无精确全拼或 Rime 首选为低相关简拼碰撞时提权，并保留原 Rime 索引）。左侧拼音栏（`sidebarCandidates(from:)`）按当前候选读音将最可能的音节置顶，方便一键锁定分词。个人习惯存储（`T9PersonalFrequencyStore`）使用 App Group 独立文件（上限 4,000 条，自动迁移旧 `UserDefaults`），支持 30 天半衰期时间衰减与非首选主动纠错加权。

SwiftPM 随包分发只读映射文件 `Mandarin.t9`（`T9C5` 格式，约 9.1 MB，包含 4093 字级 2/3-gram、加权词表、12.3 万条词图边、26 万条由 `Scripts/extract_t9_word_bigrams.cpp` 按 PMI 归一化提取的 1–4 字词级二元搭配，以及 1.4 万条 2–4 键精确拼音纯声母简码）。键盘不会下载数据或保存训练样本。更新词表或 `.gram` 后可原地升级 `T9C5` 词图、词级二元表与简码表，或从 [Cassotis Lexicon 固定版本](https://github.com/shenmin/cassotis-lexicon/tree/c8c7617dd66d9c8d253fe8eda63f5102f4e10f0a/data/generated) 完整重编：

```bash
python3 Scripts/build_t9.py --upgrade-from Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Resources/Mandarin.t9
# 或完整重编：
python3 Scripts/build_t9.py /path/to/data/generated
```

评测与调参：`T9SentenceCases.swift` 保留 50 句开发样例与 25 句验证样例做回归；`Scripts/T9Benchmark/corpus_default.tsv` 扩充至 305 条（覆盖开发/验证回归、日常口语、高歧义碰撞、长句输入、简拼缩写、2–3 键短简拼、词级搭配与上下文续写），可运行 `python3 Scripts/tune_t9.py` 自动化寻优 `T9DecoderTuning` 参数。

### 4.3 英文词频索引

`ShuiShuiLogic` 通过 SwiftPM 打包 `English.symspell`，首次查询时以只读方式映射。重建时从 [SymSpell 词库目录](https://github.com/wolfgarbe/SymSpell/tree/master/SymSpell) 取得以下两个原始文件，在仓库根目录运行

```bash
python3 Scripts/build_symspell.py frequency_dictionary_en_82_765.txt frequency_bigramdictionary_en_243_342.txt
```

脚本校验两份源文件的 SHA-256。索引使用前 7 个字母生成删除组合，常用长词额外生成二阶组合。只有增强档会对 7 个字母及以上的单词尝试两次编辑。更新二进制格式时同步修改 `SymSpell.swift` 的读取逻辑。

---

## 5. 性能与内存规范

### 5.1 键盘扩展内存红线（目标常驻 < 35 MB，iOS Jetsam 红线 ~48–60 MB）
1. **优先使用预编译词库**。主 App 在后台检查共享目录并按需复制 `Resources/RimeData/build`。文件齐全时跳过 Rime 初始化，仅在复制后仍缺文件或用户手动重编时启动引擎。键盘扩展始终使用 `fullMaintenanceOnStart: false`。
2. **单方案运行 + 内存告警释放**：切换模式时清理前序编码；收到 `didReceiveMemoryWarning()` 时立即销毁所有已打开抽屉视图，并调用 `RimeEngineAdapter.handleMemoryWarning()` 释放 Rime 活跃 Session 与陈旧缓存。
3. **视图复用**　`KeyPopupBubbleView` 按布局复用。多行候选、数字、符号、表情、剪贴板与短语、快捷设置面板按需创建，在内存告警时释放临时视图。

### 5.2 端侧 AI

- 中文候选与联想分别读取 `CandidateMode` 和 `PredictionMode`。旧的 `ss.baiduCloudPinyin` 布尔值仅在新设置缺失时用于迁移。两项可独立选择端侧模式。端侧推理不触发云查询，也不以联网方式兜底。
- iOS 新模型为 5.39M 参数的字级因果 Transformer，训练、安装、回放及真机验收见 [ShuiNext V2](Scripts/ShuiNext/README.md)。Xcode 在 `LanguageModel/Transformer/ShuiNextV2.mlpackage` 存在时编译新模型。未安装时使用原有的 6 字上下文、2560 字表 MLP。
- V2 在串行 actor 内执行。全拼按字母约束搜索，九键复用完整路径。整句重排可从空上下文开始，8 ms 防抖计入 80 ms 期限。上屏后使用同一个模型做下一字预测。V2 的进程 footprint 保护值为 32 MiB，超限退避 15 秒。保留置顶、锁音和原始 Rime 索引。模拟器测量不能替代真机峰值和 P95 验证。
- 以下命令仅用于重新训练旧版 MLP。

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
- **在 `ShuiShuiInputApp/` 或 `ShuiShuiKeyboard/` 内增删文件**：更新 [Scripts/generate_xcodeproj.py](Scripts/generate_xcodeproj.py) 后执行：
  ```bash
  python3 Scripts/generate_xcodeproj.py
  ```

### 6.2 验证命令清单
> **注意**：若工作区位于非 APFS 卷（如 `/Volumes/数据`），执行 `swift test` 与 `xcodebuild` 时请指定位于 APFS 盘的 `--scratch-path` / `-derivedDataPath`（如 `/tmp/...`），可避免 Swift index-store 原子重命名报错。

键盘包的完整命令见[第 9 节](#ios-keyboard-checks)。在 `test` 前加上 `-only-testing:ShuiShuiKeyboardUITests/RapidTypingTests` 可单独验证连打。全拼测试记录模拟触摸分发和布局耗时的中位数及 P95，不包含屏幕显示和宿主 App 上屏耗时。

```bash
# 1. 核心逻辑单元测试（macOS 秒级运行）
swift test --package-path Packages/ShuiShuiLogic --scratch-path /tmp/shuishui-swift-build

# 2. iOS 模拟器完整构建（主 App + 嵌入键盘扩展）
xcodebuild -project ShuiShuiInput.xcodeproj \
  -scheme ShuiShuiInputApp \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/shuishui-derived \
  CODE_SIGNING_ALLOWED=NO \
  build

# 3. iOS 真机 arm64 链接验证（无签名检查）
xcodebuild -project ShuiShuiInput.xcodeproj \
  -scheme ShuiShuiInputApp \
  -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/shuishui-derived-ios \
  CODE_SIGNING_ALLOWED=NO \
  build
```

### 6.3 真机签名与调试清单
1. 用 Xcode 打开 `ShuiShuiInput.xcodeproj`，在 `ShuiShuiInputApp` 与 `ShuiShuiKeyboard` 两个 Target 中配置你的 **Apple Developer Team**。
2. 将占位 Bundle ID（`com.shuishui.input` / `com.shuishui.input.keyboard`）与 App Group（`group.com.shuishui.input.shared`）同步改为你名下的唯一 ID（同步修改 `.entitlements` 与 [PreferencesStore.swift](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Models/PreferencesStore.swift) 中的 `ShuiShuiAppGroup.suiteName`）。
3. 装机后打开主 App，确认首页能在检查键盘和词库期间显示。看到「词库就绪」后，在 **系统设置 → 通用 → 键盘 → 键盘 → 添加新键盘** 启用「睡睡输入法」。返回主 App 检查启用状态是否刷新，再结束进程并重复冷启动，确认首页和试打框正常显示。
4. 调试键盘扩展断点或内存时，在 Xcode 菜单选择 **Debug → Attach to Process → `ShuiShuiKeyboard`**，并配合 **Instruments（Allocations / Activity Monitor）** 观测连续输入 5 分钟的常驻内存峰值（目标 `< 40 MB`）。

---

### 6.4 双击打包和发布

在 Finder 的项目根目录双击 `发布Mac.command` 或 `发布iOS.command`。保留脚本在项目中的位置。需要完整 Xcode 和 Git，Mac 构建还需要 [Mac 构建指南](Mac/README.md) 所述的双架构 librime。

1. **只打包**。选 `1` 或回车，默认使用当前版本。文件保存在 `build/releases/` 下，重复构建另存一份。试填新版本也不会写回源码。
2. **发布**。选 `2`，默认将末位版本号加一，也可以输入三段数字。填一行更新说明。脚本会校验压缩包里两个组件的版本，并显示要提交的文件、目标仓库和附件。
3. **确认**。确认文件清单中的共享代码和其他改动都适合公开后，输入屏幕上的完整标签，例如 `mac-v1.0.8` 或 `ios-v1.0.6`。直接回车只保留本地包。确认后会写回版本、提交列出的文件、推送 main、创建草稿并上传单个附件。上传校验通过后才会公开发布。

发布要求本地 main 与 origin/main 同步，且暂存区为空。Git 通过 HTTPS 推送，GitHub API 使用 `GH_TOKEN`、`GITHUB_TOKEN` 或 Git 已保存的 GitHub 凭据，需要目标仓库的 Contents 读写权限。若网络中断，先检查本地提交、远端 main 和 [发布草稿](https://github.com/shuishuizi1s/shuiinput/releases)，避免重复操作。

Mac 输入法和剪贴板共用 `Mac/Config/Version.plist`，默认临时签名、未公证。iOS 主应用与键盘扩展的 Info.plist 同步更新。公开 IPA 不含开发描述文件，需要自行重签并配置 App Group。真机开发签名仍按上节操作。

---

## 7. 后续演进建议（Backlog）

- [ ] **真机手感与出词调优**：基于真机实测微调 26 键/九宫格键帽高度、边缘热区偏移权重（按 Rime 下一步候选字母动态传入 `preferredKeyIDs`）与震动强度。
- [ ] **自动化词库预编译**。App 已打包 `Resources/RimeData/build/`。剩余工作是用宿主机脚本生成并校验这些产物，减少手工同步步骤。
- [ ] **用户词库本地导入导出**：通过系统文件选择器支持纯本地备份/恢复 `*.userdb` 与常用短语 JSON。
- [x] **无界液态玻璃**已作为无界主题内的独立开关实现。后续在真机复核持续输入的帧率、内存与边缘连点。

---

<a id="chatgpt-work"></a>

## 8. ChatGPT 开发工作记录（2026-12-27）

本节为历史记录。滑动改选、空格移光标及早期玻璃外观等行为已调整，当前行为见第 2、3、9 节。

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
- **本地与可选联网。** 在主 App 分开设置“中文候选”和“选词后联想”。新安装默认两项均为本地。新增本地联想表、百度云拼音和联网续词，可连续点选“今天”→“天气”→“真好”。两种联网功能单独确认，均需完全访问。退格、切换文档或收起键盘后丢弃过期响应。
- **端侧 AI。** 两项设置分别增加离线选项。内置约 780 KiB 的 `ShuiNext.mlmodel`，用最近两个汉字调整中文候选或补充续字。模型按需加载，空闲 15 秒后卸载，内存不足时回退本地。九宫格整句解码可独立运行，无需开启端侧 AI。训练、资源与内存策略见第 5.2 节。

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

1. **顶栏改版已核对。** 已移除旧版“睡”标识。`testModeSelectionAndAlignment` 检查“九、全、英、五”及停用方案后的排列。
2. **真机复查启动与连打。** 覆盖安装后多次冷启动，确认首页和试打框及时显示。再用双拇指连续输入，特别检查空格后首字母、连删后补字、九宫格锁音与候选栏滑动后点选。
3. **分别验证三种输入来源。** 关闭完全访问时验证离线和端侧模式。分别开启两项联网功能后测试断网、快速退格和切换输入框。按第 6.3 节测量键盘扩展连续输入 5 分钟的内存峰值。

---

<a id="codex-ios"></a>

## 9. Codex 工作记录 · iOS 键盘（2026-12-27 至 12-28）

本轮从高速连点漏响应开始，先调整事件处理和布局，再根据真机反馈修复无界透明区，最后加入可关闭的液态玻璃。本文记录本次 iOS 键盘工作。第 8 节保存较早版本的实现和测试数据。

### 9.1 高速点按与切换

| 症状 | 当前实现与维护入口 |
| --- | --- |
| 顶部切换方案慢，点当前方案仍停在面板 | [ModeSwitcherView](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Views/ModeSwitcherView.swift) 和 [TopBarView](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Views/TopBarView.swift) 按下即分发。`switchMode(to:)` 直接切到所点的已启用方案，重复点当前方案可退出抽屉。`showSelectedContent()` 在下一指到来前设置目标视图尺寸并完成布局 |
| 连点同一按钮、两指交替时漏触发或重复开关 | 主键盘和固定控件按触点身份分别跟踪，不对整颗按钮设时间防抖。`KeyboardTouchObserver` 仅处理属于当前视图的触点。方案、工具、返回、分类等固定按钮复用 `ImmediateControlTapRecognizer`，在最后一个触点离开后清除高亮 |
| 回车少换行、退格少删字，边角比图标中心难按 | 所有布局按键（含退格、回车）已统一为非交互 `KeyCapView`，由 `BaseTouchKeyboardView` 固定 `hitRects` 与唯一 `KeyboardTouchObserver` 路由。同批触点按时间戳处理，用弱引用指针集合识别观察器已处理过的视图回调。取消、重置、切换面板时停止连删。回车不启动连删计时器 |
| 英文连续退格或换行时反复读取宿主上下文 | [EnglishTyping.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Controller/EnglishTyping.swift) 在没有待处理纠错时直接调用 `deleteBackward()` 或 `insertText("\n")`。存在待纠错内容时保留更正和撤销流程 |
| “常用、英文、数学、序号”轮换卡顿 | [符号面板](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Drawers/KeyboardDrawers.swift) 分别缓存符号与表情视图。`SymbolCategoryKey` 只更新相关分类颜色。`SymbolGridView` 复用 20 个格子，正常显示 4×4，滚动时多用一行。在顶部换类且格子齐全时只更新 16 个标题，重复点当前分类回到首行 |
| 首次点击只停止滚动，或换类后插入旧符号 | 滚动区域保留拖动取消能力。换类、隐藏或重排格子前取消旧按压。切换抽屉时取消旧布局的活动触点。顶部及展开候选、九宫格拼音侧栏和短语列表要分别测点选与滚动 |
| 点按网格边界命中相邻键 | [KeyboardGrid.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Layouts/KeyboardGrid.swift) 统一行列边界，`sharedEdgePoint` 用 0.0001 pt 补偿坐标换算误差，恰在共边时归右侧或下方。优先采用 UIKit 命中的实际控件，间隙和外侧留白再由布局补足。根视图下方补偿有上限，避免侵入系统按钮 |

<a id="transparent-key-fix"></a>

### 9.2 透明按钮触控区域的修复方法

**复现特征**　无界键帽看起来连成一片，快速点退格、回车、分类文字或工具图标周围的空白时，实际删除或换行次数偏少。相同操作在精工上表现正常。早期尝试统一两套主题的命中逻辑后，真机仍能复现。局部图层采样发现，命中测试通过的按钮边缘可能完全透明。为这些区域加上 1% 中性灰后，用户在真机确认原问题解决。这是本项目的实测修复，未确认系统内部原因，也没有证据表明 1% 是 iOS 的统一命中阈值。

**实现步骤**

1. 在 [KeyboardThemeTokens.swift](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Models/KeyboardThemeTokens.swift) 统一定义 `seamlessControlFill = RGBAColor(hex: 0x808080, alpha: 0.01)`。无界浅色和深色的 `functionKeyBackground` 都引用它。这里是 **1% 不透明度**。
2. 在实际按键、按钮或单元格的完整矩形上绘制底色，覆盖字形和图标四周的空白。使用 [KeyboardThemeResolver.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Theme/KeyboardThemeResolver.swift) 的 `theme.controlUnderlay`。仅给图标、文字、圆角装饰或整个键盘容器涂色，不能保证每个控件自己的边缘有像素。
3. 颜色的 alpha 与视图的 alpha 分开处理。保留控件、玻璃及父视图正常的不透明度，避免设置 `view.alpha = 0.01`。没有必要叠加透明触摸层、扩大到相邻键或引入延迟来补救。
4. 每个目标只绘制一次中性灰。普通功能键由 `GlassSurfaceView` 的 `.function` 绘制。空格、T9 标点和数字虽然使用字母键面，仍由 [KeyCapView.swift](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Views/KeyCapView.swift) 在键面下保留中性灰。真正的 26 个字母和 T9 的 2–9 组合键不另外叠灰。
5. 按下可临时换成按压色，选中可显示强调色。松开、取消、复用和切换主题后，按当前状态重设颜色。精工继续使用自己的键帽颜色，`controlUnderlay` 会恢复为透明。

以原本无底色的独立控件为例，在主题配置时应用以下代码。已经使用 `.function` 的键面不用再次应用。

```swift
backgroundColor = theme.controlUnderlay
```

**新增控件检查表**

| 区域 | 实际承载底色的位置 |
| --- | --- |
| 方案、顶栏和候选 | 方案按钮、工具按钮、展开按钮、候选格 `contentView`、展开候选键面和拼音侧栏的每个按钮 |
| 符号及表情 | 未选中的分类按钮、返回键、每个 `SymbolKey.layer`、右侧功能键。符号候选区另有固定键面，复用时保留每格底色 |
| 短语、剪贴板 | 行单元格和侧边键。右侧同一位置在短语中是空格，在剪贴板中是“清空”，两者的颜色和提交时机不同 |
| 快捷设置 | 当前有四个方案按钮、四个工具按钮和“完成”。字号与高度各使用一个 `QuickCapsuleSlider`，整条滑条承载底色，内部胶囊负责绘制进度。替换旧加减按钮时需同时迁移底色、点按和拖动测试 |

**再次漏点时按顺序排查**

1. 比较精工、无界关闭玻璃、无界开启玻璃。先在无编码的多行文本框内分别点键中心、四角、共边和图标外留白。核对实际文本，不能只看高亮、振动或按钮回调。
2. 比较 `root.hitTest` 的返回目标、键帽 `frame`、`hitRects` 和当前面板。若目标错误，检查坐标转换、间隙补偿和旧视图是否仍可命中。
3. 若目标正确，运行 `testSeamlessKeyPaddingHasRenderedPixels`。它用 1×1 位图采样编辑键、分类、方案和工具按钮的局部图层，在左右内侧各取一点。透明空白的 alpha 为 0，当前 1% 底色的断言范围是 1…5/255。检查时避开文字、分隔线和选中高亮。整屏截图可能被父层底色填满，不能代替此检查。
4. 若局部底色也正确，再对照按下次数、动作执行次数与宿主文本变化。检查旧触点晚到、重复回调、连删定时器、组合串和纠错状态。复现记录只需机型、系统、模式、坐标和计数，避免采集真实输入内容。

### 9.3 无界的液态玻璃与最终配色

在主 App 首页“键帽风格”或“设置 → 外观与方案”选择无界后，可切换“液态玻璃”。[偏好设置](Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Models/PreferencesStore.swift)的 `ss.seamlessGlass` 缺省为开启，默认主题仍为精工。iOS 26 以下、开启系统“降低透明度”或关闭开关时，保留无界平面键面。切换深浅色与辅助功能选项时，根视图重新解析主题。

| 区域 | 无界静止状态 |
| --- | --- |
| T9 | 中间三列的八个字母组合键、左上角 `t9.punc` 和底部横向空格组成连续输入区。两侧功能列保留系统底色 |
| 全拼、英文、五笔 | 26 个字母与空格同色。Shift、退格、标点、中英切换、回车等保持功能区底色 |
| 数字 | 0–9 和空格使用字母键面。返回、运算符、小数点、符号入口、退格和回车保持功能区底色 |
| 符号 | 中间滚动候选格与右侧空格使用字母键面。候选格保留各自的 1% 灰底，左侧分类和右侧其他功能键不铺玻璃。当前分类用强调色 |
| 表情、短语、剪贴板 | 表情面板仅空格使用字母键面；短语和剪贴板的内容区（列表卡片）与短语空格使用字母键面，列表行保留各自的 1% 灰底。剪贴板“清空”、表情格与右侧其他功能键保持原有样式 |
| 顶栏、展开选词、快捷设置 | 保留各自原有背景、选中和按压反馈，不叠加输入区玻璃。这里的展开选词与符号面板的候选符号是两个独立区域 |

**避免整块键盘浮起。** 早期整板铺玻璃时，顶栏和功能键也出现了矩形亮边。仅设置不规则遮罩时，模拟器截图仍能看到标点和退格被提亮。当前实现将 `LetterGlassBackdrop` 放在根视图最底层，与按键并列。它不接收触摸，也不参加辅助功能选取。每块 `UIVisualEffectView` 使用非交互的 `UIGlassEffect(style: .regular)`，由普通矩形父视图裁切外溢阴影。启用时 `gridFaceOpacity` 浅色为 0.76，深色为 0.44。这两个值只控制输入键面的颜色，独立于触控底色的 0.01。

[键帽](Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/Views/KeyCapView.swift) 的 `isLetterKey` 表示按键本身是否为字母，`usesLetterFace` 表示是否使用字母配色。维护时按动作选择 `matchesLetters`，不要为了改色把空格、数字或标点改成字母。`LetterGlassBackdrop.fit` 合并横向连续且上下对齐的键行，容忍屏幕像素取整误差。T9 使用一块，数字和符号各两块，26 键最多三块。多余裁切视图隐藏复用。符号区按可见窗口裁切，不随内容偏移移动，也不为单个格子创建特效。切换方案和面板时复用已有玻璃，按键高亮只更新键面。

<a id="ios-keyboard-checks"></a>

### 9.4 验证结果与复跑方法

| 验证范围 | 已确认的结果和边界 |
| --- | --- |
| 真机反馈 | 用户确认 1% 灰底解决了最初的透明区域漏点。后续扩大覆盖、加入玻璃以及数字和符号改色，尚未逐项完成真机验收 |
| 最终 iOS 键盘包 | 2026-12-28 在 iPhone 17 Pro 模拟器运行 `ShuiShuiKit-Package`，键盘相关 60 项、Rime 1 项通过，共 61 项，0 失败。已覆盖快捷设置从四个加减键改为两条滑条后的底色与手势检查 |
| 设备构建 | `ShuiShuiInputApp` 和嵌入的键盘扩展通过 iOS 设备架构无签名构建。没有执行签名安装或发布 |
| 阶段性模拟器连点 | 在本地临时测试宿主的多行文本框内，英文、九宫格、符号面板分别对回车和退格的左上及左下边角各连点 10 次，共 120 次，字符数和换行数符合预期。符号分类另做 20 次轮换、60 次重复点按及滚动后选符号。结果来自开发过程中的不同版本，临时宿主未纳入仓库，不计入上面 61 项 |
| 外观复核 | 模拟器分阶段查看了九宫格、英文、数字、符号面板及深色外观。最终数字区和符号候选格另做浅色截图检查。回归用例覆盖无界浅深色、玻璃开关及切回精工 |

从仓库根目录运行以下命令。若本机没有相同机型，先用 `xcrun simctl list devices available` 确认可用模拟器。构建缓存放在本机 APFS 卷上。

```bash
(
  cd Packages/ShuiShuiKit && \
  xcodebuild -scheme ShuiShuiKit-Package \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
    -derivedDataPath /tmp/shaninput-press-kit \
    -parallel-testing-enabled NO test
)

xcodebuild -project ShuiShuiInput.xcodeproj -scheme ShuiShuiInputApp \
  -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/shaninput-press-letters-only \
  CODE_SIGNING_ALLOWED=NO build
```

缩小范围时，在第一条命令的 `test` 前加入 `-only-testing:ShuiShuiKeyboardUITests/KeyboardLayoutTests` 或 `-only-testing:ShuiShuiKeyboardUITests/RapidTypingTests`。重点用例可在[布局测试](Packages/ShuiShuiKit/Tests/ShuiShuiKeyboardUITests/KeyboardLayoutTests.swift)与[连打测试](Packages/ShuiShuiKit/Tests/ShuiShuiKeyboardUITests/RapidTypingTests.swift)中查找。

| 要检查的变化 | 回归用例 |
| --- | --- |
| 透明留白、主题切换及 1% 底色 | `testSeamlessKeyPaddingHasRenderedPixels`、`testOnlyLetterKeysSkipSeamlessUnderlay`、`testSeamlessPanelButtonsAndCandidatesResetOnThemeChange` |
| 横竖屏与玻璃边界 | `testSeamlessGlassCoversInputKeysAndSymbolCandidates`、`testSeamlessSharedEdgesMatchKeyFrames` |
| 独立编辑键、取消及迟到的回调 | `testRapidEditsAcrossKeyboardsAndInterruptedTouches`、`testReturnHandlesBatchedPressesAndDirectViewDeliveryExactlyOnce`、`testDeleteRepeatStopsOnRecognizerResetAndReturnStillWorks` |
| 顶部按钮、同键双指与方案切换 | `testOverlappingPressesOnSameControlAreIndependent`、`testAlternatingToolbarAndModePressesBeforePreviousRelease`、`testSameModeReturnsFromDrawerAndFirstKeyWorksBeforeLift` |
| 符号分类、复用与滚动 | `testSymbolCategoriesUpdateBeforeTheNextTouch`、`testSymbolGridFollowsScrollThemeAndResize`、`testRapidNumberAndSymbolRoundTripsWithFingersStillDown` |

**真机复测**　准备可换行的文本框，输入 80 个普通字符并将光标移到末尾，确认无选区和未提交编码。连续按回车 20 次，应增加 20 行，再连续退格 20 次，应恢复原文。分别测试中心、靠边和双指交替，长按退格后立即补字，确认定时器已停止。随后快速轮换“常用 → 英文 → 数学 → 序号”，连续点同一分类、滚动再点符号、切回当前方案并立即输入。最后对比两种主题、深浅色、横竖屏和玻璃开关。模拟器耗时仅覆盖测试中测量的处理流程，真机还需检查宿主上屏延迟、长时间输入时的流畅度和扩展内存。
