# 睡睡输入法 · 本地随机评测

在 Finder 打开本目录，双击 **01 睡睡快速准确率测试.command**。每次都会抽取 1,000 条新题、编译最新的 Mac Release 引擎并运行，结束后 Finder 会选中报告。第一次或代码改动后编译可能需要一两分钟。运行时请避免同时修改 Swift 源码和词库。

| 双击入口 | 用途 |
|---|---|
| 01 睡睡快速准确率测试 | 每次出新题，直接测睡睡。 |
| 02 复测上一次语料 | 原句、按键、顺序都不变。改完算法后用它查看同题净增减。 |
| 03 失败样本专项回归 | 只跑最新批次上一次 Mac 整批测试未命中首选的题。不能代表整批成绩。 |
| 04 仅生成全新1000条语料 | 只出题，之后双击 02 测这批。 |
| 05 睡睡与OneBoard真机对比 | 生成新题，按顺序在同一台 iPhone 上安装运行两个 XCTest 测试宿主。 |
| 06 连续三轮随机盲测 | 在 Mac 上连续跑三批新题。 |
| 07 查看历史评测报告 | 打开 runs 文件夹，终端按引擎、词库、语法和纠错设置列出成绩。每批只计最新整批结果。 |
| 08 用上次语料真机对比 | 用已有的最后一批题跑两边的 iPhone 测试。 |

## 看结果

每批的 runs/批次号/ 下有 corpus_1000.json 和 metadata.json。mac_ 开头是整批结果，subset_ 是专项，ios_ 是真机。每次回放都会新建结果目录。

- report.md 给出首选、前三、前五和字级准确率。Mac 的耗时按整句引擎解码计，真机按键延迟单列。
- comparison.csv 可用 Numbers 或 Excel 打开。Mac 表的排名 0 表示前 20 未命中。
- failures.csv 收录 Mac 首选错误的样本。records.json 保留原始逐句记录。
- Mac 默认使用全量词库、万象语法、26 键标准纠错、九键纠错关闭和临时空用户词库。Mac 结果不含 UIKit 和端侧异步重排。误差对比优先看同题复测。配对区间按逐句差值的正态近似计算，不涵盖模板相关性和引擎版本变化。

## 语料和历史

每批 26 键与九键各 500 条，十个领域各 100 条，五档长度分别 200、250、300、200、50 条。每条按键最多 72 键，过长会重抽，不会截断。每个 edits 条目的 index 是从 0 开始的音节位置，before 和 after 是编辑前后的按键片段。

内置题目由本地动作、对象、句型和预标注读音组合，适合快速回归。部分措辞可能生硬或相似，无法代表真实用户输入分布。可另备独立自然语料使用 --pool。没有下载训练集，也没有使用私人聊天记录。

保留 history.sqlite 和 runs 目录。每次出题会排除历史原句、同拼音和部分相近长句。配置的旧 corpus_10k.json 可读时也会排除其中的原句和拼音。来源不足会停止，请扩充语料。指定 --seed 仍会排除历史，精确回放用 --replay。只有首次使用且没有参与调参的批次才适合作盲测。

## 命令行

在项目根目录运行，使用 Python 3.9 或更新版本的标准库。Mac 跑分需要 Xcode 和项目内的全量词库、语法文件。

```bash
python3 Benchmarks/benchmark.py
python3 Benchmarks/benchmark.py --generate-only
python3 Benchmarks/benchmark.py --replay latest
python3 Benchmarks/benchmark.py --replay latest --scenario p26_jianpin
python3 Benchmarks/benchmark.py --replay latest --t9-strength standard
python3 Benchmarks/benchmark.py --replay latest --decoding-profile sentence
python3 Benchmarks/benchmark.py --failures
python3 Benchmarks/benchmark.py --rounds 3
python3 Benchmarks/benchmark.py --history
python3 Benchmarks/benchmark.py --compare --replay latest
python3 Benchmarks/benchmark.py --pool /path/to/tagged.tsv --generate-only
```

可用具体批次目录名替代 latest。外部 TSV 为 UTF-8、无表头，三列用 Tab 分隔。依次为领域、纯中文目标、空格分隔的无声调小写拼音。ü 写 v。提供 --pool 后只用此文件抽题，需要覆盖所有领域和句长，建议每格准备配额数倍的词句。拼音须预先校对，脚本仅校验格式、数量和按键一致性。

```text
travel	明天去重庆	ming tian qu chong qing
daily	我得去银行	wo dei qu yin hang
```

可用领域为 daily、chat、work、tech、travel、food、study、shop、service、leisure。扩展内置词块时同步维护 phrases.txt、patterns.txt 和 readings.txt。运行测试使用 `cd Benchmarks && python3 -m unittest -v test_benchmark.py`。

## 候选偏好档位与外部评测口径

睡睡输入法在引擎与宿主 App 设置（「设置 → 输入模式 → 候选偏好」）中公开提供两套解码策略档位（`DecodingProfile`）：

| 档位 | 设置名称 | 定位与核心行为 |
|---|---|---|
| `daily`（默认） | 日常均衡 | 面向真实手机单手输入：长串（≥5 字）首屏前 5 格最多保留 3 条整句并前置 2–4 字高频前缀词（保证首屏前缀可达率 100%），九宫格命中全拼时保护首屏不被简拼挤占，使用紧凑 Beam（24 路）与 Pass 2 重排（12 路）降低逐键延迟。 |
| `sentence` | 整句优先 | 面向完整整句连续输入与长句召回：首屏优先排满完整整句候选（不插队挤占前 5 格），适度放宽 Beam（终层 36 路）、Pass 2 万象语法重排（24 路）与整句保底数量。 |

**给外部拉取源码做横评/跑分时的建议口径**：
- 建议**同时评测 `daily`（默认日常档）与 `sentence`（整句优先档）**，或在报告中明确标注所测档位；因为 `daily` 主动让出长串前 5 格中的 2 格给前缀词，若只看纯整句 Top-5 / Top-10，仅测 `daily` 会低估引擎本身的整句解码召回能力。
- **命令行评测切换**：`benchmark.py`、`Scripts/run_ux_bench.py` 与 `T9Benchmark` 均支持 `--decoding-profile daily|sentence`（默认 `daily`）。
- **直接调用 Swift 引擎源码切换**：
  - 26 键（`StandaloneChineseEngine`）：设置 `preferences.decodingProfile = .sentence`，或调用 `engine.setDecodingProfile(.sentence)` / `engine.setOption("sentence_first", value: true)`。
  - 九宫格（`T9PinyinSession`）：在 `decodeStandaloneCandidates` 及 `merging*AbbreviationCandidates` / `mergingShortInitialCandidates` 中传入 `decodingProfile: .sentence`。

## 可选真机对比

连接一台已信任、已解锁且已开启开发者模式的 iPhone。Xcode 需要已配置好原评测工程的签名。多台设备可传 --device 加设备 UDID。两个测试的副本分别构建、串行执行，读取相同语料并校验每条目标和按键，取最后一键即时显示的前五项。脚本不删除现有用户词库，不自动卸载测试宿主。结果可能受宿主已有学习状态影响。

本机使用 paths.local.json 中的 harness 指向已有 ime_bench_harness 目录，oneboard 指向含 Packages 和 Resources 的 OneBoard/InputEngine 目录。也可用 IME_HARNESS 与 ONEBOARD_ENGINE 环境变量指定。OneBoard 当前在 /tmp 中，系统清理后需要把路径改到保留的本地副本。没有这些工程时仍可独立出题和进行 Mac 评测。真机失败先看 ios_ 目录内的构建及运行日志。
