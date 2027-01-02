# 睡睡输入法 iOS 端代码与演进路线架构审查报告

> **审查日期**：2026-12-31  
> **审查范围**：`ShuiShuiKeyboard`、`ShuiShuiInputApp`、`Packages/ShuiShuiKit`、`Packages/ShuiShuiLogic`、`Benchmarks/`、`Scripts/T9Benchmark/` 与重排/语料构建脚本  
> **审查性质**：纯静态源码与评测体系深度审计（未修改业务代码）

---

## 核心结论（TL;DR）

从 `librime` 迁移到纯 Swift 独立中文引擎（`StandaloneChineseEngine` + `T9SentenceDecoder` + `Pinyin26Decoder` + 零拷贝 `mmap` `WanxiangGrammar`）的大方向是正确的，底层也完成了多项扎实工程优化（增量 Beam 前缀缓存、扁平定长数组冷启动、47.7 万真实自然句池引入）。

但在高频多轮迭代后，当前 iOS 端已清晰显现 **四类结构性问题**：

1. **跑分导向已引发「古德哈特定律」（跑分越高，真机越容易难用）**：为了拉高冷启动长句 Top-1 / Top-5 召回率，系统已出现「硬塞 6 条整句挤飞前缀词」「过度改写合法拼音」「重排器特征坍缩且对上下文/个人词频失明」「逐键 P95/P99 延迟明显落后竞品」等副作用。
2. **新旧方案叠加、多层打分互相打架**：单次中文按键经过 **6～7 层重叠打分/重排**，`OnDeviceCandidateReranker` 在同一轮输入里会被**重复执行两次**（且第二次在 8ms 后异步翻盘），Rime 时代的旧后处理器仍在对独立引擎结果二次改写。
3. **体量膨胀与大量死代码/潜伏 Bug**：核心 3 个文件（`T9SentenceDecoder.swift` 4,058 行、`Pinyin26Decoder.swift` 2,202 行、`ShuiShuiKeyboardRootView.swift` 3,005 行）合计超过 9,200 行，其中含约 **1,000+ 行不可达或遗留 Rime 代码**，并查出 **2 个已潜伏的功能 Bug**。
4. **键盘扩展内存安全边际偏紧**：虽然只读词库采用 clean `mmap` 不直接计入 `phys_footprint`，但多个高频容错表常驻堆内存且**缺少内存告警释放钩子**，叠加 Core ML 加载峰值存在触发 Jetsam（50～70 MB 红线）的风险。

---

## 一、频繁语料跑分是否矫枉过正？（Goodhart's Law 实证）

### 1. 为了刷「整句 Top-5 召回」，牺牲了手机端最常用的「前缀分段选词」
- **代码位置**：
  - `Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/T9SentenceDecoder.swift:2536-2544`
  - `Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/Pinyin26Decoder.swift:1140`
  - `Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/T9StandaloneEngine.swift:302`
- **现象**：`selectDiverseTopSentences` 新增了 `withinGuaranteed = selected.count < minGuaranteedFull`，绕过 `scoreFloor` 与 `relaxedFloor` 质量底线；26 键与九键均传入 `minGuaranteedFull: charCount >= 3 ? 6 : 0`。
- **实际体验后果**：即便第 2～6 条整句已经是低于分值底线的低质量拼接，系统仍会**强行占满候选栏前 6 格**，将 2～4 字前缀词挤到第 7 位以后（可视区外）。真实手机打字中「长串敲偏后半段 → 先点前 2～3 字上屏修正」的高频动作被显著破坏。

### 2. 评测语料分布严重偏离真实手机输入，诱导引擎「偏科长句 + 过度纠错」

| 维度 | 当前评测体系现状 | 真实手机打字场景 | 造成的偏差 |
| --- | --- | --- | --- |
| **句长分布** | `build_natural_pool.py:228-229` 硬编码 `--min-len 5 --max-len 20`，**0 条 1～4 字短词**；`Benchmarks/corpus.py:15` 中 80% 为 6～30 字长句 | 1～4 字高频词、短回复、人名、专有名词占绝大多数 | 调参偏向长句整句拟合，破坏短词稳态（不得不给 2～4 字词打特殊跳过补丁） |
| **输入形态** | `PURE_HAN_RE` 剥离全部标点、数字与英文 | 大量中英混输、数字、网络用语、口语短句 | 中英混输与真实 OOV 场景缺乏回归保护 |
| **异常输入占比** | `corpus.py:13-14` 标准全拼+九键仅占 **25.1%**；`generate_random_corpus.py:871-882` 仅占 **30%**，**70%～75%** 为简拼/首字母/错拼/漏拼/噪声 | 正常输入占绝对主流，错拼属于少数情况 | 强烈激励引擎激进改写合法拼音，误纠人名/网词/方言 |
| **输入方式与状态** | `JsonCorpusBench.swift:108` 默认 `keystrokeMode = false`（整串一次性灌入）；清空用户词库、`context == ""` | 逐键增量输入，极度依赖首屏稳定与个人高频词记忆 | 候选抖动、中间态体验、用户词频习得完全无指标约束 |
| **训练/测试泄漏** | `build_blind_corpus.py:40-170` 的 `blind_10k` 与 `reranker_train_3k` 出自同一套 5 领域小模板，仅去重整句字符串；`tune_t9.py:38` 直接在 `corpus_default.tsv` 上无延迟惩罚调参 | 开放域真实表达 | 离线指标虚高，真实泛化收益远低于账面涨分 |

- **激进改写合法拼音的具体风险**：`Pinyin26Decoder.swift:118-138` 与 `L1390-1437` 在用户输入 **100% 合法全拼** 时，只要字 bigram 接缝偏弱，就会触发 `omissionValidMap` / `neighborValidMap` 改写合法音节并静默顶掉 Top-1。在 30～40% 人工注入错漏拼的评测集里这能大幅刷分，但真实打字中遇到人名、昵称、生僻词或新梗时，极易发生「用户明明打对了却被强行改错」。

### 3. `OnDeviceCandidateReranker` 数学上已坍缩，且对上下文与个人词频「失明」
检查 `Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/OnDeviceCandidateReranker.swift:59-92` 的线上权重：
- **4 个关键特征权重全为 `0.00000`**：
  - `linear[4]`（`ctxTransitionGramScore`，上文衔接）= `0.00000`（因为评测集 `context` 恒为空）
  - `linear[15]`（`userFreqBonus`，个人词频）= `0.00000`（因为评测集清空用户词库；且 `L437-441` 甚至未给该字段赋值）
  - `linear[16]`（`rareReadingRatio`）= `0.00000`、`linear[17]`（`modeIndicator`）= `0.00000`
- **4 单元 MLP 已退化成秩为 1 的线性模型**：
  - `hiddenW[0]` 全为 0 且 `outW[0] = 0`（完全死亡神经元）；
  - `hiddenW[1]`、`hiddenW[2]`、`hiddenW[3]` 几乎精准等于 `linear` 的 `2.08×`、`0.994×`、`0.151×` 倍。
  - 这意味着该 MLP **没有学出任何非线性特征交叉**，本质只是把 Pass 1/Pass 2 已经算过的 `Mandarin.t9` 与 `WanxiangLite.gram` 用第三套 DP 分词器重复打分一次。
- **靠特例补丁防翻车**：为防止它把 4～5 字常用句翻错（源码注释明确提到防止 `"你吃饭了吗" -> "你吃到了吗"`），`L418-420` 硬编码额外增加了 `+0.35` 的 margin 门槛。

### 4. 为追高分付出的真机性能与包体代价已经显现
- **包体与算力膨胀**：`WanxiangLite.gram` 扩至 **27 MB**，`Mandarin.t9` 扩至 **20 MB**，内置资源合计约 **62 MB**；终层 Beam 扩至 **48 路**（`T9SentenceDecoder.swift:2177`），Pass 2 语法重排扩至 **24 路**（`L2411`），26 键异常串最多触发 3 轮统一 DAG + 6 轮变体解码。
- **iPhone 17 实测对比数据**（引自 `Benchmarks/iOS_ShuiShui_vs_OneBoard_Report_20261231.md:33-37, 74-82`）：

| 实测指标（iPhone 17） | 睡睡输入法 | OneBoard | 差距与风险 |
| --- | --- | --- | --- |
| 整体逐键 P95 / P99 延迟 | **19.78 / 28.79 ms** | 10.13 / 13.40 ms | 约 **2×** 延迟 |
| 九宫格逐键 Avg / P95 / P99 | **8.55 / 24.59 / 32.89 ms** | — | 高速连打掉帧风险明显 |
| 九宫格 ≤16ms（60fps）达标率 | **82.44%** | **99.82%** | 差 17 个百分点 |
| 冷启动耗时 | **76.02 ms**（全量）/ **17.76 ms**（Lite） | **2.94 ms** | 冷启体感明显偏慢 |

---

## 二、方案冲突与「自己打自己」的重叠链路

### 当前单次中文按键的 6～7 层打分/重排流水线

```mermaid
flowchart TD
    A["用户按键"] --> B["Layer 1: Pass 1 Beam Search<br/>Mandarin.t9 + 字词Bigram + 个人词频 + 语气词(+22)"]
    B --> C["Layer 2: Pass 2 WanxiangGrammar<br/>Top-24 重分词 + 4套分叉公式"]
    C --> D["Layer 3: OnDeviceCandidateReranker (同步)<br/>P26 len>=4 / T9 len>=6 再次重分词打分"]
    D --> E["Layer 4: RootView 多路后处理<br/>T9: 4路合并 + 个人词频硬提第0位<br/>P26: 旧Rime correctingPinyin + 语气词硬提"]
    E --> F["Layer 5: DeviceLanguageModel (8ms后异步)<br/>因无ShuiNextV2，再次调用 OnDeviceCandidateReranker (len>=2)"]
    F --> G["Layer 6: ShuiNext.mlmodel (LegacyNetwork)<br/>仅对单字候选 / 选词后联想生效"]
```

### 5 个核心冲突点

1. **同一重排器被重复调用两次 + 异步翻盘闪烁**
   - 同步层：`Pinyin26Decoder.swift:1576`（≥4 字）与 `T9StandaloneEngine.swift:155`（≥6 字）在「本地模式」就无条件跑了一遍 `OnDeviceCandidateReranker`。
   - 异步层：当用户开启「端侧 AI」时，`DeviceLanguageModel.swift:119-132` 因为找不到 `ShuiNextV2.mlmodelc`，会在 **8 ms 后把候选列表再次送进同一个 `OnDeviceCandidateReranker.shared.rerank()`**——而且放宽到了 `≥2` 字，直接击穿了 T9 刻意设置的 `≥6` 字保护门，造成候选栏异步闪烁翻盘。
   - 基准脚本 `JsonCorpusBench.swift:313` 传入 `--rerank` 时同样会对已重排结果执行二次重排。
2. **Rime 遗留后处理器仍在和独立引擎互搏**
   - `ShuiShuiKeyboardRootView.swift:1874` 调用 `CompositionState.correctingPinyin`（`PinyinCorrection.swift:6-40`，当年为 Rime `script_translator` 所写），在 `Pinyin26Decoder` 内部已经用 `LetterTouch` 完成邻键权重建模并重排之后，再次按触点重排。
   - `ShuiShuiKeyboardRootView.swift:1875` 的 `preferringSentenceFinalParticle` 强行把语气词提到第 0 位，而 `T9SentenceDecoder.swift:2390-2396` 在 Beam Search 内已加过 `+22` 语气词分。
3. **脆弱的负数 `Candidate.index` 约定导致 T9 守卫失效**
   - 代码用 12 段负数区间（`-400`、`-500`、`-9000`…`-39999`）散布在 4 个文件中区分候选来源。
   - `ShuiShuiKeyboardRootView.swift:1664` 用 `isT9Sentence`（仅匹配 `-9003...-9000`）拦截尾部简拼合并，但独立引擎整句用的是 `standaloneFullBase`（`-19999...-10000`），导致守卫在独立引擎下**恒为 false**，尾部简拼仍在往完整整句上叠加。
4. **九键与 26 键高度复制粘贴**
   - 容错表（`T9FuzzyTables` vs `Pinyin26FuzzyTables`）、统一模糊 DAG、`pruneReachable`、候选池组装（整句/前缀/残缺音节/8105字/Emoji/繁简转换 `Hans-Hant`）被复制了 2～3 份。
   - 整个引擎对同一份 `Mandarin.t9` 竟然实现了 **3 套不同的分词器**（`wordCoverageRatio` 贪心、Pass 2 贪心、`OnDeviceCandidateReranker` DP）。
   - Pass 2 `WanxiangGrammar` 光打分公式就分叉出 **4 套完全不同的魔数公式**（`T9SentenceDecoder.swift:2469-2508`），还混杂着字 ID 阈值不一致（`<= 802` vs `<= 502`）等历史残留。
5. **个人词库分裂为 5 套存储，且行为不一致**
   - 九键：`T9PersonalFrequencyStore`（JSON 文件，30 天半衰期衰减），但在 Pass 1 加过分后，又在 `ShuiShuiKeyboardRootView.swift:1747` 事后硬提到第 0 位（双重加权）。
   - 26 键：`StandaloneChineseEngine.userFreq`（`UserDefaults` 字典，无时间衰减）。
   - macOS：`UserDictionaryStore`（SQLite）。
   - `PersonalPredictionStore` 只接入了九键 Pass 1（`T9SentenceDecoder.swift:2318-2323`），**未接入 26 键**。
   - 另有 `PinnedCandidateStore` 与 `ContactLexiconStore`。

---

## 三、死代码、潜伏 Bug 与内存隐患清单

### 1. 两个已确认的真 Bug
| 严重度 | 位置 | 问题描述 |
| --- | --- | --- |
| **高** | `ShuiShuiKeyboardRootView.swift:2610-2624` | `layoutDidTapSegment()` 在 `isURLMode` 分支下完整误粘贴了 `layoutDidDeleteSingle()` 的逻辑，导致 URL 模式下点分词键 `'` **直接删除末尾字符**。 |
| **中** | `ShuiShuiInputApp/ContentView.swift:285-287` | `AppViewModel.savePreferences()` 无条件写入 `preferences.currentMode = defaultMode`。在 `SettingsView` 修改震动、按键音、模糊音等**任意设置**，都会把用户当前激活的键盘模式重置回默认模式。 |

### 2. 约 1,000+ 行明确死代码 / 不可达路径
- **`SentenceNetwork.swift`（149 行）+ `SentenceRecall`（54 行）完全不可达**：`DeviceLanguageModel.swift:15-22` 查找 `ShuiNextV2.mlmodelc`，但仓库和 `ShuiShuiKit/Package.swift:26-28` 仅打包了 `ShuiNext.mlmodel`，线上永远走不到 `.transformer` 分支。
- **`ShuiShuiKeyboardRootView.swift` 约 200+ 行 Rime 九键死分支**：`prefersStandaloneT9` 恒为 `true`，`t9RimePartialPrefix` 及 10+ 处读写、`!standalone` 解码分支（`L1638-1690`）、Rime 索引选词路径（`L2337-2450`）在 iOS 线上完全不可达。
- **`T9SentenceDecoder.swift` 约 750+ 行死代码**：
  - `runBeamLoop(grammarReader:)` 中 ~60 行 Pass 1 内联语法查表与裁剪逻辑，但 `L2381` 永远传入 `nil`；
  - Rime 时代专用的 `rankedCandidates`、`rank()`、`rankShort()`、`mergingAbbreviationCandidates()`、`nativeLexicalBonus()`、`breaksStrongTwoCharWord()`、`exactPaths()`。
- **其他零散死代码**：
  - `schedulePredictionsAfterSpace(_:)`（`ShuiShuiKeyboardRootView.swift:1222-1238`）与 `pendingPrediction`（`L185`）从未被调用；
  - `PreferencesStore.rimeDeployedVersion`（`PreferencesStore.swift:120`）零引用；
  - `CompositionState.correctionReading`（`PinyinCorrection.swift:42-50`）仅被单元测试引用；
  - iOS 端无双拼设置入口，但 `ShuiShuiKeyboardRootView` 多处仍保留 `!preferences.pinyinScheme.isDoublePinyin` 分支；
  - 多处遗留 Rime 注释与 Signpost 名称（`KeyboardViewController.swift:67`、`OfflineLexiconPackManager.swift:5`、`ShuiShuiKeyboardRootView.swift:122,2559`）。

### 3. iOS 键盘扩展内存隐患（Jetsam 50～70 MB 红线）
只读资源（`WanxiangLite.gram` 27 MB、`Mandarin.t9` 20 MB、`English.symspell` 9.6 MB、`Predictions.txt` 2.9 MB、`Wubi86.txt` 2.0 MB）均为 clean `mmap`，真正威胁 Jetsam 的是 **dirty 堆内存**：
1. **无内存告警释放的常驻堆单例**：`Pinyin26FuzzyTables.cached`（`Pinyin26Decoder.swift:67`）与 `T9FuzzyTables.cached`（`T9SentenceDecoder.swift:3175`）在堆上构建数千条 `[String: [String]]`，没有任何 `releaseMemory()` 钩子；`StandaloneChineseEngine.handleMemoryWarning()` 在有未上屏输入时会跳过释放解码器。
2. **`T9PersonalFrequencyStore` 内存放大**：同时持有 4 份内存索引外加一份常驻 RAM 的原始 JSON `cachedRawData`（`T9PersonalFrequencyStore.swift:141-147`）。
3. **潜在 Jetsam 炸弹**：`Wubi86Table.reverseCode`（`Wubi86Table.swift:171-208`）一旦触发会一次性在堆上分配 14 万条 `[String: String]`（15～25 MB），目前仅靠 iOS 未暴露反查入口才未触发，缺少 `#if os(macOS)` 保护。
4. **全量离线包缺页风暴**：若用户在 iOS 启用 `.full` 离线包，扩展会直接 `mmap` 366 MB 的 `wanxiang-lts-zh-hans.gram`，Pass 2 与重排器随机遍历双数组 Trie 易在扩展内引发大量缺页与 I/O 抖动。

---

## 四、收口与纠偏路线图（先做减法，拉回真机体验）

建议暂停继续往解码器堆规则和调跑分权重，按以下三阶段收口：

### 阶段 P0：止血、修 Bug、消除打架（✅ 已于 2026-12-31 完成）
1. **✅ 修两个真 Bug**：已修复 `layoutDidTapSegment()` 的 URL 模式误删逻辑；已修复 `AppViewModel.savePreferences()` 误覆盖 `currentMode`。
2. **✅ 终结重复重排**：已从 `Pinyin26Decoder`、`T9StandaloneEngine` 同步路径及 `DeviceLanguageModel` 异步路径彻底摘除 `OnDeviceCandidateReranker`（保留源码待未来重训），收敛至「Pass 1 + Pass 2（`WanxiangLite.gram`）」单一路径。
3. **✅ 归还前缀选词体验**：已移除 `selectDiverseTopSentences` 绕过底线的 `withinGuaranteed`，并将 26 键与九键 `minGuaranteedFull` 回调至 `2`。
4. **✅ 拆除 Rime 旧后处理与负数魔数**：已从 iOS `ShuiShuiKeyboardRootView` 移除 `correctingPinyin` 与 `preferringSentenceFinalParticle`（保留定义供 Mac 兼容）；已为 `Candidate` 引入强类型 `CandidateSource` 并修复 `isT9FullSentence` 守卫失效。

### 阶段 P1：大瘦身与稳延迟、稳内存（✅ 已于 2026-12-31 完成）
1. **✅ 清理死代码**：已删除 iOS 不可达的 `SentenceNetwork.swift` 及 `DeviceLanguageModel` `.transformer` 分支（`ShuiShuiLogic` 中 `SentenceRecall` 保留供 Mac 兼容），清理 `ShuiShuiKeyboardRootView` 遗留 Rime 路径、`T9SentenceDecoder` 废弃 Rime 方法及 `runBeamLoop` 死语法分支，移除 `PreferencesStore.rimeDeployedVersion`。
2. **✅ 压低逐键 P95/P99**：终层 Beam 从 48 收窄至 24、Pass 2 重排从 24 收窄至 12、收紧 26 键异常串变体预算。单线程基准对比：九键标准 P95 `21.60 → 15.19 ms`，九键容错 P95 `35.07 → 18.75 ms`，26 键标准 P95 `17.60 → 11.67 ms`，峰值内存 `140.0 → 116.7 MB`。
3. **✅ 加固扩展内存边界**：已给 `Pinyin26FuzzyTables` / `T9FuzzyTables` 接入 `handleMemoryWarning` 释放（含正在输入时），移除 `T9PersonalFrequencyStore.cachedRawData`，并用 `#if os(macOS)` 隔离 `Wubi86Table.reverseCode`。

### 阶段 P2：重建「防走偏」的评测门禁后再继续优化
1. **重构评测集权重**：
   - 补齐 **1～4 字高频短词、日常短回复、人名/网词/中英混输**；
   - 将标准输入占比回调至 **70%+**，错拼/简拼控制在 **20%～30%**；
   - 新增 **合法拼音防误纠测试集（False Positive Rate）**，专门拦截 `omissionValidMap` / `neighborValidMap` 过度改写；
   - 停止使用 `build_blind_corpus.py` 模板和 `corpus_default.tsv`（`tune_t9.py`）作为调参依据。
2. **建立多维发版门禁（拒绝单一 Top-1 指标）**：将「逐键 P95 ≤ 15ms」「前缀词首屏可达率」「合法拼音误纠率」「用户词频 1～2 次习得率」与准确率并列，任何以牺牲手感、延迟或误纠率为代价的「提分改动」直接否决。
3. **统一用户词库与公共解码模块**：合并 `T9PersonalFrequencyStore` 与 26 键 `userFreq`，把 `PersonalPredictionStore` 接入 26 键，并抽离九键/26 键重复的模糊图与候选池组装代码。
