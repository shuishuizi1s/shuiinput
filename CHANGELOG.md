# Changelog

## [Unreleased]

### 新增
- 全键盘新增 `123` / `#+=` 双页数字与符号面板，输入断句标点（如 `，。？！`）后自动切回全键盘，输入数字及其他非断句符号时保留在当前面板便于连续输入。
- 支持 iOS 输入框内实时显示拼音/五笔编码（默认开启，可在设置页「输入模式」中随时开关）。
- 新增基于 2D 高斯模型的按键偏移在线学习，持续适配个人手指落点习惯，并支持在设置页查看样本数与一键重置。
- 新增数字后量词与单位上下文消歧义，在阿拉伯数字或中文数词后输入九键/拼音时自动优先推荐匹配的量词与常用单位（如 `个 / 项 / 笔 / 巷 / 小时`）。
- 优化九宫格整句 Top-5 召回多样性与逐键解码性能，消除词格构建热路径中的高频字符串与集合分配，提升九键长句响应速度与前 5 候选覆盖率。
- 新增「上屏即删自动不学习」机制，选词后立即退格删除时自动撤销本次词频、上下文转移与触控偏移学习，防止错词污染个人词库。
- 补齐英文与符号场景下输入 `@` 后的常用邮箱后缀补全，并新增选词后的中文标点上下文联想（如疑问句联想 `？`、感叹语联想 `！`、转折词联想 `，`）。
- 设置页「输入模式」新增「九键简拼」三档开关（简拼混拼 / 仅句末简拼 / 仅全拼），可按个人习惯控制九宫格单码声母简拼策略。
- iOS 端新增 6 套按键音预设（原生清脆、沉稳厚重、清亮通透、轻柔克制、圣熊猫轴、静电容）及自定义音色均衡器（低频、中频、高频、音调），支持在设置页实时微调、试听与一键还原。
- **iOS 下拉候选抽屉右上角同位退格键**（`CandidateDrawerView`、`CandidateGridFlowLayout`、`ShuiShuiKeyboardRootView`）：
  - 在下拉候选抽屉右上角新增与主键盘（九宫格 / 数字 / 符号面板）同位置、同尺寸（`KeyboardGrid` `row: 0, col: 4`）的退格键，支持点击退格、长按连删与左滑清空；首行候选自动让出退格键区域，第 2 行起保持满宽展示，适配九键/26 键与精工/无界主题。
- **iOS 端开放四种双拼方案**（`SettingsView`、`ContentView`、`ShuiShuiKeyboardRootView`）：
  - 在设置页「输入模式」新增「拼音方案」选择器，正式开放「全拼 / 小鹤双拼 / 自然码双拼 / 微软双拼 / 搜狗双拼」，键盘布局与独立中文引擎实时联动切换并共享个人词频与上下文记忆。
- **九键下拉候选框「单字」筛选开关**（`T9PinyinSidebarView`、`CandidateDrawerView`、`ShuiShuiKeyboardRootView`）：
  - 在九键展开候选抽屉的左侧拼音栏底部新增固定锚点按钮「单字」，点击后可一键过滤为单字候选并自动向后补页拉取更多单字（保留真实候选索引），收起候选抽屉或切换至非九键布局时自动重置。
- **候选偏好档位「日常均衡 / 整句优先」**（`DecodingProfile`、`PreferencesStore`、`T9SentenceDecoder`、`Pinyin26Decoder`、`T9StandaloneEngine`、`StandaloneChineseEngine`、`SettingsView`、`ShuiShuiKeyboardRootView`）：
  - 在设置页「输入模式」新增公开可切换的「候选偏好」选项，默认为「日常均衡」（保留长串首屏 2–4 字前缀词可达、九宫格全拼保护与紧凑 Beam 预算）；
  - 切换为「整句优先」后，优先在首屏排满完整整句候选并适度放宽 Beam 宽度、Pass 2 万象语法重排路数与整句多样性保底，同时支持评测脚本通过 `--decoding-profile daily|sentence` 指定档位。

### 优化
- 键盘快捷设置面板升级为单行 6 键图标配短字布局，新增繁体中文、Emoji 候选与中英混输一键开关，并与主题风格、面板动效及更多设置同排呈现。
- 重构 iOS 设置页为「核心体验 / 个性化 / 词库与数据」三级分组与独立二级页面，主屏精简至一屏并附带当前状态摘要，移除重复的剪贴板入口并将音色均衡器改为按需展开。
- 升级内置离线大词库为全量无截断主词库（涵盖 136 万余条 2–6 字词并采用 16 位精细词频排序），消除 26 键全拼与九宫格受 T9 单键 18 词上限截断导致的常见词（如「歧义」「有歧义」等）被挤出候选列表问题。
- 优化九键选词、分词与跨键盘学习体验：整句末尾完整音节不再被前缀展开抢占，同时保留词级半截前缀补全；按同码音节数动态放大高重码格候选上限；退格解锁音节后临时记忆所选读音防跳变；九键与 26 键全拼/双拼按规范拼音双向共享个人学习词频，换键盘不丢习惯。
- 升级 iOS 端按键音为低延迟实时直混引擎并大幅提升响度，支持按需唤醒与空闲自动休眠以显著降低待机耗电，同时消除主应用试听与蓝牙双音频引擎空转，快速连打跟手连贯且不打断后台音乐。
- **iOS 已上屏长按退格帧同步线性加速**（`TouchGestureStateMachine`、`KeyboardLayouts`、`ShuiShuiKeyboardRootView`）：
  - 为已上屏文字的长按退格接入基于 `CADisplayLink` 的帧同步线性加速删除（10 字/秒在 1.6 秒内平滑线性提速至 34 字/秒），消除原有三档阶梯定时器跳变与掉帧顿挫感，并在连删期间跳过多余的 `documentContextBeforeInput` 同步 XPC 读取；未上屏拼音/编码长按退格保持原节奏，删空未上屏编码后自动平滑切入已上屏线性退格。
- **底层中文解码引擎全面提速（逐键响应提速 ~37%，P95/P99 降幅 36%–45%）**（`Resources`、`T9SentenceDecoder`、`Pinyin26Decoder`）：
  - 将 `Bundle.logicResources`、内置词库/语法 URL 与环境变量检测改为进程级静态缓存，并在 `T9DecoderBox` 增加 `(tier, generation)` 快路径，彻底消除逐键期间的 `Bundle`/`FileManager` 文件系统调用；
  - 预计算 `Mandarin.t9` 转移表的 `bigramEndOffsets`（bigram/trigram 区间拆分，缩小二元查找范围 ~3.4×）与 `phrase2..5Offsets` 4096 桶首字索引（将 `phraseTier` 二分从 24.6 万条收敛至 ~18 条 L1/L2 缓存行），并为 122 万条词级二元表 `wordBigramBonus` 引入 58 位均匀哈希一步插值 + 窗口二分；
  - 将 Beam Search 热循环 `BeamNode` 改为零 ARC 的纯整数 POD 结构（外置 `letterPool` 索引并预分配 Beam 容量），外提 `WordEdge` 词内不变转移与先验，并将词格查表与 Pass 2 语法重排改为零分配 ASCII 字节前缀匹配与 ID 打包直查；
  - 将 `T9DecodeCache` 升级为 4 槽 LRU，为 26 键与九宫格的模糊/容错统一 DAG 同步接入增量 Beam 前缀复用，大幅压低错拼场景 P95/P99 尾延迟。
- **26 键全拼精准词格查词、增量缓存、N-best 多样性与个人记忆统一**（`T9SentenceDecoder`、`Pinyin26Decoder`、`StandaloneChineseEngine`）：
  - 新增零分配 `lookupExactPinyinWordLattice`，扫描完整 T9 同码桶并直接按精确拼音匹配，消除 26 键词边被 T9 碰撞词截断的问题；
  - 为 26 键全拼接入增量词图前缀缓存（`reusableWordGraphPrefix`）与增量 Beam 前缀缓存（`reusableBeamPrefix`），统一 1–48 字母稳定 Beam 档位，并对未敲完音节中间态将简拼词图限定在尾部窗口；
  - 补齐 Pass 1 单字边 `textHash` O(1) 去重，在 26 键终层限制同前缀单字同音变体最多占 3 槽，扩容 26 键终层 Beam 与 Pass 2 重排路数，并校准 `WanxiangLite.gram` 纯精确全拼词级搭配权重与 Pass 2b 破局阈值；
  - 统一 26 键（含双拼）与九键的个人记忆系统：接入 `PersonalPredictionStore` 上下文转移学习与 `T9PersonalFrequencyStore`（30 天衰减 + 非首选 2.5× 快速习得），并收紧无边缘偏移时的合法拼音改写门槛防止专有名词误纠。
- **iOS 主应用排版对齐、防截断优化与 SF Symbols 图标统一**（`ContentView`、`SettingsView`）：
  - 主应用全局 `.tint()` 跟随自定义键盘主题色实时联动，统一首页与设置页配色；
  - 首页状态条补齐 SF Symbols 状态图标并放开固定高度约束，输入方案卡片补充默认方案提示与勾选态图标，键帽风格卡片统一为 16pt 圆角与 10pt 网格间距；
  - 设置页与隐私页补齐 iOS 原生圆角图标徽标，主题色选择与离线词库行改为双行舒展排版，并对齐表单内键帽风格网格边距。
- **26 键全拼热区防抢键与连续 2D 高斯空间容错**（`HitTestBiasEngine`、`KeyboardLayouts`、`TypingCorrection`、`Pinyin26Decoder`）：
  - 前端热区改为「键帽核心区优先忠实命中 + 外缘/键隙公平距离竞争」，避免预测邻键抢占刻意点中键帽内部的按键；拼写态下将空格键与退格键纳入防误触保护，降低底排字母误触上屏/误删；
  - 后端将邻键触控加权由离散三档升级为连续二维高斯对数似然比（按目标音节独立建边计分），并为边缘落点开放触控门控的合法拼音邻键竞争（如 `mihao` 偏左偏向 `n` 时可自动挽回为 `你好`，居中或反方向落点与已知词保持保护）。
- **降低九宫格声母简拼优先级，保护全拼首屏候选**（`T9SentenceDecoder`）：
  - 当九宫格输入命中合法全拼单音节或全拼首选（如 `542` = `jia`/`lia`、`64` = `ni`）时，禁止纯声母简拼、尾声母简拼与混合简拼抢占首屏（前 5 格）候选位，并提高简拼准入权重阈值，避免 `加工厂`、`六合彩` 等低频简拼挤掉 `家`/`加`/`假` 等全拼候选；
  - 混合简拼边缘惩罚由 `-18` 收紧至 `-22`，仅在无合法全拼路径或用户个人词频已学习时前置展示。
- **九宫格逐键响应提速 3×**（`T9SentenceDecoder`）：
  - 在 `backwardHeuristic` 中使用定长时间戳去重数组替代 `Set<Int>` 哈希集合，并收敛启发式候选上限，降低堆分配与查表开销；
  - 统一 1–48 位输入长度的 Beam 档位，避免中长句跨 28 位时击穿增量 Beam 前缀缓存；
  - 针对正常九键整句与音节未敲完的中间态增加词覆盖率与前缀早退逻辑，避免逐键重复触发全串简拼与容错重算。
- **整句与前缀候选平衡及解码流水线减法**（`T9SentenceDecoder`、`T9StandaloneEngine`、`Pinyin26Decoder`、`DeviceLanguageModel`、`ShuiShuiKeyboardRootView`）：
  - 挂载完整 366 MB 万象语法包时，九宫格（T9）自动放宽 Beam 宽度至 24 路（终层 36 路）、Pass 2 万象重排路数至 24 路并增强搭配权重与 Pass 2b 滑窗触发阈值；日常均衡模式下长串九键首屏整句上限提升至 4 条（保留第 5 槽前缀词可达）；
  - 为 `tier >= 6` 的高频词边补齐词内生僻字 `prior` 保底与词内凝聚力转移保底，并放开九键终层同前缀去重保护，解决「花呗 / 借呗 / 青菜 / 米线 / 单机游戏」等现代高频词因单字频低或老字符表缺 bigram 在 Pass 1 被提前剪枝的问题，26 键与九宫格 Top-1 / Top-5 召回率同步大幅提升；
  - 将 `selectDiverseTopSentences` 的 `minGuaranteedFull` 回调为 2 且收紧长句（≥5字）单字/双字尾音同音变体去重；同时为 26 键与九宫格接入长串首屏槽位编排（前 5 格最多保留 3 条整句并优先前置 2–4 字高频前缀词），长串首屏前缀可达率由 55.0% 提升至 100.0%；
  - 为九宫格补齐合法音节邻键容错表（`T9FuzzyTables.neighborValidMap`）、弱接缝检测（`hasWeakSeam`）与阶段一词格邻键快查，并放开 3–4 字九键短语的 `WanxiangLite.gram` 轻权重搭配重排，在保持合法拼音误纠率 0.00% 的前提下将九键误触 Top-1 由 5.95% 提升至 19.05%、日常短词 Top-1 提升至 54.26%；
  - 从线上同步/异步热路径彻底摘除重复执行的 `OnDeviceCandidateReranker`，并移除 iOS 端 Rime 遗留后处理（`correctingPinyin`、`preferringSentenceFinalParticle`）与约 1,000 行不可达死代码（含 `SentenceNetwork.swift`、旧 Rime 九键路径与死语法分支）；
  - 引入强类型 `CandidateSource` 替代脆弱的负数区间判断，修复独立引擎下尾部简拼守卫失效。
- **冷启动与内存开销优化**（`T9SentenceDecoder`、`T9StandaloneEngine`、`Pinyin26Decoder`、`T9PersonalFrequencyStore`、`Wubi86Table`）：
  - 将 `byID`、`byIDAllPinyins`、`byIDAndDigits` 扁平化为 4096 定长数组并用零分配 UTF-8 字节扫描解析字表，消除启动时 4,096 个嵌套字典的堆分配；
  - 将 `byInitialLetter`、26 键模糊纠错表、8105 生僻字表与 Emoji 映射表改为按需懒加载，并为 `Pinyin26FuzzyTables` / `T9FuzzyTables` 接入内存告警释放钩子；
  - 移除 `T9PersonalFrequencyStore` 常驻 RAM 的 `cachedRawData`，并用 `#if os(macOS)` 隔离 `Wubi86Table.reverseCode` 14 万条反查表构建。

### 修复
- 优化 iOS 键盘扩展的原生 `UIInputView` 宿主挂载与窗口重挂后的渲染恢复逻辑，并移除 `textDidChange` 中的同步剪贴板 XPC 查询以降低系统截图或切屏瞬间的卡顿风险。
- 优化 macOS 五笔 `z` 键拼音反查响应：反查词表与拼音引擎改为后台预热，消除首次反查掉帧；按 `z` 后不再上屏显示反查提示说明，仅保留 `z` 编码。
- 修复九宫格输入尾声母简拼（如 `shi bu s`）时，部分覆盖的前缀词（如 `是不`）压过完整覆盖按键的高频词（如 `是不是`）的问题。
- **修复 URL 模式点分词键 `'` 误删字符**（`ShuiShuiKeyboardRootView`）：移除 `layoutDidTapSegment()` 中误粘贴的删字符分支。
- **修复主 App 修改任意设置会重置当前键盘模式**（`ShuiShuiInputApp/ContentView`）：`AppViewModel.savePreferences()` 仅在默认模式实际变更时才同步覆盖 `currentMode`。
- **内置轻量语法包升级与校准重排**（`WanxiangLite.gram`、`Scripts/build_ios_gram_lite.cpp`、`T9SentenceDecoder`）：
  - 将内置词级蒸馏语法包 `WanxiangLite.gram` 扩容至 38.7 MB（504.5 万条纯词级搭配，基于 `Mandarin_full.t9` 过滤，零拷贝 `mmap`）；
  - 在 Pass 2 中为 `WanxiangLite.gram` 启用命中加分、未命中中性回退的校准重排（并保护 2–4 字九键短词不被误翻）。
- **借鉴 OneBoard 全拼的高收益引擎升级**（`WanxiangGrammar`、`T9SentenceDecoder`、`Pinyin26Decoder`、`ModernExtLexicon`）：
  - 为 `WanxiangGrammar` 的 `mmap` 映射区增加 `madvise(MADV_RANDOM)` 与 `adviseDontNeed()` 接口，降低 iOS 顺序预读造成的 RSS 膨胀；
  - 将 Beam Search 热循环的 `Path` 改为零拷贝 `BeamNode` Arena 链式回溯 + 64 位 FNV-1a `textHash` O(1) 去重，消除 `[Letter]` 数组反复拷贝，全线逐键响应提速 ~34%；
  - 新增低置信度 Top-8「切分无关」2–5 字滑窗语法重排，仅在 Top-1/Top-2 势均力敌时介入打破跨词歧义；
  - 内置零拷贝扩展词库升级为紧凑 8 字节索引格式并全量扩容至约 116 万条（支持 2–6 字专业与现代词汇，免手动下载离线包），同步接入 26 键全拼、双拼与九宫格解码，显著提升法律、医疗、科技、金融、工程等专业词汇首屏出词率。

### 变更与移除
- 移除「纯黑白」与「黑白琴键」两套键盘主题。
- 移除九宫格多按与少按纠错，仅保留邻键误触与相邻键位顺序纠错。
