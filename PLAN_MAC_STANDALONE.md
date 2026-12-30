# Mac 端剥离 Rime：纯自研引擎 + 完整万象语言模型实施计划

> 创建于 2026-12-30 · 仓库目录：`/Volumes/数据/shaninput`
> 目标：彻底移除 macOS（及全仓库）对 `librime` / C++ / ObjC / LevelDB 的依赖，实现 **iOS / macOS 统一纯 Swift 自研引擎 + 完整万象 `.gram`（366 MB）零拷贝 `mmap` 语言模型**。

---

## 0. 开工约束与前置检查

- **保留工作区**：当前 `main` 分支已有大量 iOS 独立引擎未提交改动，严禁 `git reset` / `git clean` 覆盖既有工作；未经明确要求不提交/推送 Git。
- **构建缓存放本机 APFS**：项目位于外置卷，所有 `swift test` / `swift build` 均使用 `--scratch-path /tmp/...`。
- **隐私与零联网红线**：保持 `Scripts/audit_zero_network.sh` 通过，引擎与词库读取绝不引入网络调用。
- **保留原始词表语料**：后续删除 `Resources/RimeData/` 打包依赖前，必须保留 `cn_dicts/*.dict.yaml`、`wubi86*.dict.yaml` 与 `wanxiang-lts-zh-hans.gram` 作为离线构建自研词库的源语料（可迁至非打包目录如 `DataSources/`），同时确认 `Windows/` 端是否仍依赖旧文件。

---

## 1. P0 前置修复：恢复 Mac 端断链文件

**现状问题**：`Mac/Input/DeviceLanguageModel.swift` 与 `Mac/Input/SentenceNetwork.swift` 原先软链接到已被删除的 `Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/LanguageModel/`，在当前外置卷已损坏为 `unsupported reparse tag 0xa000000c`，直接阻塞 `ShuiShuiMac` 编译。

**执行动作**：
1. 从 `HEAD` 恢复 `Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/LanguageModel/DeviceLanguageModel.swift` 与 `SentenceNetwork.swift` 的内容，作为**实体文件**写入 `Mac/Input/DeviceLanguageModel.swift` 与 `Mac/Input/SentenceNetwork.swift`（与已复制为实体的 `Mac/Input/ShuiNext.mlmodel` 保持一致）。
2. 验证 `swift build --scratch-path /tmp/ss-mac-preflight` 编译通过。

---

## 2. 里程碑 1：纯 Swift `WanxiangGrammar`（零拷贝 `mmap` 读取器）

**目标**：在 `Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/` 新增 `WanxiangGrammar.swift`（~150 行纯 Swift，iOS / macOS 通用），直接 `mmap` 读取 `Rime::Grammar/1.0` 格式的 `.gram` 文件（支持完整 366 MB `wanxiang-lts-zh-hans.gram` 与精简版）。

**二进制协议规范**（以 `Scripts/extract_t9_word_bigrams.cpp` & `Scripts/prune_wanxiang_gram.cpp` 为准）：
- 魔数：字节 `0..<14` 为 ASCII `"Rime::Grammar/"`，文件长度 `>= 44`。
- `da_size`：字节偏移 `36` 处小端 `UInt32`，数组总长需满足 `fileSize >= 44 + da_size * 4`。
- Double-Array Trie：字节偏移 `44` 起的 `UnsafeBufferPointer<UInt32>`：
  - `hasLeaf(u) = (u >> 8) & 1`
  - `valueOf(u) = u & 0x7FFF_FFFF`
  - `labelOf(u) = u & 0x8000_00FF`
  - `offsetOf(u) = (u >> 10) << ((u & (1 << 9)) >> 6)`
- Key 编码（`gramEncode`）：
  - ASCII `< 0x80`（`0` 编码为 `0xE0`，其余原字节）；
  - CJK `0x4000..<0xA000`：低字节为 0 时输出 `[0xE1, (u >> 8) + 0x40]`，否则输出 `[(u >> 8) + 0x40, u & 0xFF]`；
  - 其余 Unicode 按 7-bit 变长编码（`0xE0 | n` + 高位带 `0x80` 字节）。

**接口设计**：
- `init?(fileURL: URL)`：使用 `Data(contentsOf: fileURL, options: .alwaysMapped)` 只读映射，零堆拷贝；提供 `releaseMemory()` 支持内存告警释放。
- `rawValue(for key: String) -> UInt32?`：精确查表。
- `score(context: String, word: String) -> Double`：复刻 `librime-octagram` 最长后缀回退策略（按窗口尝试 `contextTail + word` 4/3/2-gram → 词频 `word$` → 未命中平滑惩罚）。

**验证**：
- 在 `Packages/ShuiShuiLogic/Tests/ShuiShuiLogicTests/` 新增 `WanxiangGrammarTests.swift`：
  - 校验真实 `Resources/RimeData/wanxiang-lts-zh-hans.gram` 可加载、零崩溃；
  - 抽检常见词频与搭配（如 `今天天气`、`人工智能`、`我想去北京` 等），核对返回值与 `extract_t9_word_bigrams.cpp` 一致；
  - 单次查询性能基准（目标 < 1 µs/次）。

---

## 3. 里程碑 2：桌面高配词库 + 万象直连 Beam Search + 基准对比

**目标**：让 `Pinyin26Decoder` 在加载 `WanxiangGrammar` 时达到（或超越）Rime + 万象的长句整句精度与响应速度。

**执行动作**：
1. **桌面全量词表**：
   - 使用 `Scripts/build_t9.py --full`（覆盖 `8105 + base + ext + others + tencent`）生成桌面高配词库 `Mandarin_full.t9`（确保 Mac 资源目录可直接加载，不依赖 iOS App Group 下载流程）。
   - 检查 `Wubi86.txt` 是否已完整覆盖 `wubi86.dict.yaml` + `wubi86_ext.dict.yaml` 的词组与简码；若有缺失则更新生成脚本重新导出。
2. **万象直连 Beam Search**：
   - 在 `T9SentenceDecoder` / `Pinyin26Decoder` 中注入可选的 `WanxiangGrammar` 实例（Mac 默认挂载内置 `wanxiang-lts-zh-hans.gram`；iOS 默认 `nil` 或按需挂载下载包）。
   - 将 `WanxiangGrammar.score(context:word:)` **直接接入 DAG Beam Search（beam = 8~12）的状态转移打分**（而非仅对粗排 Top-K 重排），并将光标前文 `precedingContext` 传入首词打分。
3. **定量基准对比（必须先过线再切引擎）**：
   - 扩展 `Scripts/T9Benchmark/main.swift`，使用 `Scripts/T9Benchmark/corpus_pinyin26_long.tsv` 同台对比：
     - 基线：`RimeEngineAdapter` + `wanxiang-lts-zh-hans.gram`
     - 自研：`StandaloneChineseEngine` + `Mandarin_full.t9` + `WanxiangGrammar`
   - 验收指标：Top-1 / Top-5 整句准确率持平或优于 Rime 基线，单键 P99 延迟 < 5 ms。

---

## 4. 里程碑 3：补齐 Mac 桌面功能并切换 `ShuiInputController`

**目标**：补齐 `Mac/Input/Controller.swift` 中 Rime 的最后 4 项功能缺口，并将 Mac 端彻底切换到 `StandaloneChineseEngine`。

**执行动作**：
1. **五笔四码不自动上屏（极小）**：
   - 在 `StandaloneChineseEngine` 增加 `setOption("wubi_auto_commit", value: Bool)`（默认 `true`），透传给 `decodeWubiLocked(autoCommitIfUnique4:)`，替代 `RimeEngineAdapter.holdWubiCode(_:)`。
2. **五笔 `z` 键拼音反查（`mac_wubi_lookup`）**：
   - 在 `Wubi86Table` 增加懒加载的词→五笔编码反向索引（或随表预生成轻量反查表）。
   - 在 `StandaloneChineseEngine` 支持 `currentSchema == "mac_wubi_lookup"`：去掉前导 `z` 后调用 `decodePinyin26Pool`，为每个候选词查询五笔编码填入 `Candidate.comment`（如 `znihao` → `你好` / `wqvb`）。
3. **四种双拼（小鹤 / 自然码 / 微软 / 搜狗）**：
   - 在 `Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Logic/` 新增 `DoublePinyinTranslator.swift`，实现 `flypy`、`zrm`、`mspy`、`sogou` 四套声母/韵母/零声母规则（含微软/搜狗的 `;` 键）。
   - 在 `StandaloneChineseEngine` 支持 `shuishui_double_*` schema：将双拼编码实时映射为全拼音节流喂给 `Pinyin26Decoder`，保留原始双拼串处理退格与部分上屏。
   - 新增 `DoublePinyinTranslatorTests.swift` 覆盖 4 套方案的常见字、零声母、特殊韵母与 `;` 键。
4. **SQLite 持久化用户词典（`UserDictionaryStore`）**：
   - 替代 `StandaloneChineseEngine` 当前 `UserDefaults`（上限 600 key）的简易词频存储：
     - macOS 路径：`~/Library/Application Support/ShuiShuiInput/UserDict/userdict.sqlite`（支持 `SS_TEST_ROOT` 覆盖便于测试）；
     - iOS 保持轻量（继续使用私有 `Application Support` 或现有轻量方案，不放 App Group 避免 `0xdead10cc`）。
   - 支持：容量扩展至数万条、**分步选词自动合成新词**（如先选“睡睡”再选“输入法”自动学习整词）、按时间衰减与权重排序、支持重置清空。
5. **切换 Mac 输入法入口**：
   - `Mac/Input/Controller.swift`：`RimeEngineAdapter` → `StandaloneChineseEngine`（移除 `import ShuiShuiRimeEngine`，同步 `wubiAutoCommit`、双拼 schema、`mac_wubi_lookup` 与偏好变更回调；顺手统一复用 `MacPreferenceKey` 常量消除硬编码 key）。
   - `Mac/Input/main.swift`：`--test-engine` 改为校验 `StandaloneChineseEngine`（覆盖全拼、双拼、五笔、五笔反查与 `ShuiNext.mlmodelc`）。

---

## 5. 里程碑 4：彻底剥离 Rime 与文档同步

**执行动作**（仅在里程碑 3 真机/本机实测通过后执行）：
1. **代码与包依赖清理**：
   - 根目录 `Package.swift`：移除 `librime`、`ShuiShuiRimeObjC`、`ShuiShuiRimeEngine` 目标及 `ShuiShuiMac` / `T9Benchmark` 对它们的依赖。
   - `Packages/ShuiShuiKit/Package.swift`：移除 `librime`、`ShuiShuiRimeObjC`、`ShuiShuiRimeEngine` 与 `ShuiShuiRimeEngineTests`，使 `ShuiShuiKit` 成为纯 iOS 键盘 UI 包。
   - 删除 `Packages/ShuiShuiKit/Sources/ShuiShuiRimeObjC/`、`Packages/ShuiShuiKit/Sources/ShuiShuiRimeEngine/`、`Packages/ShuiShuiKit/Tests/ShuiShuiRimeEngineTests/`、`Frameworks/librime.xcframework`（先确认无其他平台依赖）及 `Resources/RimeDataIOS/`。
   - 清理 `OfflineLexiconPack.swift` 中的旧 Rime 常量（`fullBuildFileNames` 等）以及 `ShuiShuiInputApp/ContentView.swift` 中的 `deployRimeSchemas` 命名残留。
2. **打包脚本更新**：
   - 更新 `Scripts/build_mac.sh`：不再复制整个 `Resources/RimeData/`，改为只打包 `wanxiang-lts-zh-hans.gram`、`Mandarin_full.t9`（或随 `ShuiShuiLogic` 资源）与 `ShuiNext.mlmodelc`。
3. **单一信源文档同步**：
   - 更新 `README.md`、`Mac/README.md`、`HANDOFF.md` 与 `THIRD_PARTY_LICENSES.md`（移除 librime / LevelDB 描述，补充纯自研 + 万象 `.gram` 架构说明）。

---

## 6. 验收清单与验证命令

```bash
cd "/Volumes/数据/shaninput"

# 1. 纯 Swift 核心逻辑 + WanxiangGrammar + 双拼 + 五笔反查 + 用户词典单测
swift test --package-path Packages/ShuiShuiLogic --scratch-path /tmp/ss-logic-test

# 2. 联网边界静态审计
bash Scripts/audit_zero_network.sh

# 3. Mac 全量构建、签名验证、引擎自检与菜单测试
SS_TEST_MENU=1 Scripts/build_mac.sh

# 4. iOS 模拟器回归编译（确认共享 ShuiShuiLogic 改动零回归）
xcodebuild -project ShuiShuiInput.xcodeproj -scheme ShuiShuiInputApp \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/ss-ios-sim CODE_SIGNING_ALLOWED=NO build
```

**人工实测验收项（本机安装 `ShuiShuiMac.app` 后）**：
- 全拼长句（10~20 音节）连打准确率与响应流畅度；
- 四种双拼（含微软/搜狗 `;` 键）切分与退格；
- 五笔 86 四码自动上屏开关（开/关）、五码顶屏、`z` 键反查；
- 分步选词造新词后二次输入直接首屏命中；
- `ShuiNext.mlmodel` 端侧联想与候选重排、剪贴板伴侣联动与偏好即时同步。
