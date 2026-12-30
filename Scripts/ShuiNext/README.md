# 睡睡输入法 ShuiNext V2

5.39M 字符模型用于全拼和九宫格整句重排、上屏后下一字联想。正式训练在 Windows 电脑上完成，Core ML 转换在 Mac 项目中进行。键盘不需要完全访问。训练包不读取手机输入记录。

## Windows 一键训练

1. 使用 Windows 10/11 x64 和已更新驱动的 RTX 5060 Ti 16 GB。建议预留 20 GB 可用磁盘空间，系统盘也要有安装缓存空间。首次启动需要联网。训练时保持电脑接电，关闭自动睡眠。
2. 将 ZIP 完整解压到独立、可写的短路径，例如 `D:\ShuiNext-OneClick`。不要从压缩包内运行，也不要覆盖之前的实验目录。
3. 双击 **一键训练.cmd**，只启动一个窗口并保持打开。首次自动准备 Python 3.11、PyTorch 2.7.1 cu128、NumPy、PyArrow 和 ijson，然后检查 CUDA 与 BF16、下载清洗 LCCC、构建词表和同码难例、预训练、微调，并在每个阶段结束后评测全拼与九宫格。不需要准备 Qwen、CUDA Toolkit 或手动下载语料。
4. 出现 `Done` 后，把 **work/stage1.pt** 和 **work/stage2.pt** 拷回 Mac。训练过程与评测见 `work/training.log`，环境安装错误见命令窗口。比较两阶段的首选改对数 fixed、改错数 broken 和下一字命中率，再选择导出版本。断点文件 resume1.pt 和 resume2.pt 仅用于续训。

优先使用 py 启动器找到的 64 位 Python 3.11。找不到时通过 Windows 内置 curl 和 PowerShell 下载固定版本的 uv，校验 SHA-256 后在本目录准备 Python。工具与环境放在 .tools 和 .venv，启动后不要移动文件夹。网络需能访问 PyPI、PyTorch、Hugging Face 及其下载节点，自动安装 Python 时还可能访问 GitHub。环境下载失败时可先安装 64 位 Python 3.11 和 py 启动器。驱动或 CUDA 检查失败会停止，正式训练不会切到 CPU。

### 自动下载与清洗

- 双击入口只用公开的 [清华 CoAI LCCC-base](https://huggingface.co/datasets/thu-coai/lccc) [固定版本的 train 两个分片](https://huggingface.co/datasets/thu-coai/lccc/tree/81d998c10513b24cd560be3448d693e80d753fdc/base)，共 632,943,345 字节。不会下载官方验证集和测试集，也不读取 data 目录。ZIP 只带训练工具、词表种子、基准回放和许可文件。
- 默认先访问 huggingface.co，失败时与 hf-mirror.com 交替重试，也可通过 HF_ENDPOINT 指定兼容的 HTTPS 地址。仅下载数据文件，不使用登录令牌。按文件大小和 SHA-256 双重校验，校验失败停止或重试。若电脑不能连接这两个站点，可将同一版本两个 train Parquet 原样放入 `cache/lccc-base/` 后重启。
- 按 dialog 中的独立发言处理，做 NFKC 归一化，合并分词空格，过滤网址、长串数字、部分营销标记和明显重复，按标点及表情占位符切分汉字段。每段保留 2–24 字，分桶精确去重，排除回归目标。单字仍可作为长句内的预测目标。规则过滤不能保证去除所有隐私和不适宜内容。统计见 `cache/lccc-base/clean.json`。
- 默认约 2 亿个有效目标，最多 20 万对同音或同键难例。训练数据量不足时会重复抽样。回放只评估固定候选池，不能代替真机打字测试。

### 中断和重启

再次双击同一文件即可重试。未完成的语料下载按服务器支持的范围续传，清洗和样本构建按已完成的步骤复用，未完成的步骤从头重做。已准备好的训练文件会重新校验。第一阶段每 250 步、第二阶段每 100 步及各阶段结束时保存断点。上个断点之后未保存的进度会重跑。已训练完毕时重复启动会重新评测末阶段。请保留 work 目录，切勿混入其他实验文件。要从零开始，解压到新目录。

### 可选命令

在解压目录打开 PowerShell。第一条等价于双击，第二条只用合成语料在 CPU 上各跑两步，输出到 work/smoke，禁止用于发布。第三条将自动训练改为更小的批量和独立工作目录。

```powershell
.\run_windows.cmd --auto
.\run_windows.cmd --smoke
.\run_windows.cmd --auto --batch 64 --accum 8 --work work-small
```

手动训练可以显式提供文件，也可以在 data 中放入有权使用的 UTF-8 文本。支持逐行 TXT、JSONL（字符串、字符串数组、含 text 或 messages 的对象）、LCCC 顶层数组 JSON。未提供文件且 data 为空时默认使用 LCCC。不要把评测文件放入 data。自定义实验与一键训练使用不同的工作目录。

```powershell
.\run_windows.cmd "D:\corpus\train.json" --tokens 50000000 --work "D:\runs\trial"
```

手动续训须使用原来的 work、batch、accum、tokens 和数据。若第一阶段已完成、第二阶段尚无断点，使用 --start-stage2。下列命令按实际情况选一条。

```powershell
.\run_windows.cmd --resume 1 --tokens 50000000 --work "D:\runs\trial"
.\run_windows.cmd --resume 2 --tokens 50000000 --work "D:\runs\trial"
.\run_windows.cmd --start-stage2 --tokens 50000000 --work "D:\runs\trial"
```

### 难例与数据隔离

程序从 Mandarin.t9 固定收录 4093 个汉字，按训练集字频和 8105 字表补齐，含四个特殊符号共 5632 个 ID。按完整汉字片段的稳定哈希留出约 1% 做验证。默认排除仓库 305 句目标的精确匹配及至少四字目标的子串匹配。不要据此推断已排除全部近似句。建议另设独立、按会话隔离的口语测试集。

优先使用额外提供的同码真难例，余量用字词表中同拼音或同九键码的替换样本补齐。原始词典可能有多音字或语义均合理的选项，需要抽检。不要用 305 句或 evaluation 文件生成训练难例。

```powershell
.\run_windows.cmd --pairs "D:\corpus\hard.tsv" --work work-pairs
```

hard.tsv 为无表头 UTF-8，列用 Tab 分开，格式为「正句、负句」或「上文、正句、负句」。手工 TSV 需要事先确认同码。也支持将自有训练集整理成与 Scripts/T9Benchmark/corpus_default.tsv 一致的列，在 Mac 项目根目录运行以下命令，将导出文件传给 --pairs。可重复传入 --pairs。导出包含上文与候选，仅限获授权的离线训练文本。

```bash
swift run -c release T9Benchmark --ios-data --corpus /path/train.tsv --pool-tsv /tmp/t9-train.tsv --summary-only
swift run -c release T9Benchmark --ios-data --pinyin --corpus /path/train.tsv --pool-tsv /tmp/py-train.tsv --summary-only
```

## Mac 转换与验证

以下命令在完整项目根目录执行。只从自己生成的可信 checkpoint 导出。此处列出本次 Intel Mac 测试组合。Apple Silicon 可使用原生 Python 3.11 和对应的 PyTorch wheel。

```bash
python3 -m venv Scripts/ShuiNext/.venv
source Scripts/ShuiNext/.venv/bin/activate
python -m pip install torch==2.2.2 numpy==1.26.4 coremltools==8.3.0 scikit-learn==1.5.2
python Scripts/ShuiNext/export.py /path/stage2.pt --mode int8 --out Scripts/ShuiNext/work/ShuiNextV2.mlpackage
Scripts/ShuiNext/verify.sh Scripts/ShuiNext/work/ShuiNextV2.mlpackage
```

支持 --mode fp16、int8 和 lut6，后者是 K-means 调色板压缩。导出工具逐个比较 PyTorch 和 Core ML 的三个输入形状。verify.sh 用实际 Swift 推理代码回放 iOS 词库候选。检查两阶段、量化前后、联想验证集，重点关注原本正确被改错的数量。不要安装 smoke 权重。选择通过验证的模型后，安装到下面这个唯一位置并重新构建 iOS App。

```bash
ditto Scripts/ShuiNext/work/ShuiNextV2.mlpackage Packages/ShuiShuiKit/Sources/ShuiShuiKeyboardUI/LanguageModel/Transformer/ShuiNextV2.mlpackage
```

在设置中分别把候选和联想设为「端侧」。Xcode 会将模型编译到 SwiftPM 资源包。移出这个新包再重新构建可恢复旧模型。两个文件可以同时打包，actor 只加载一个模型。新模型加载失败时尝试 CPU，仍失败或内存不足时保留本地候选并退避。

## 实现与上线检查

- 5 层，256 维，4 头，FFN 1024，Pre-LN、GELU、学习位置表和共享输入输出权重，共 5,385,728 参数。PAD、BOS、EOS、UNK 对应 0、1、2、3。新行从 BOS 开始。只评分候选，按字数求均值，不加 EOS。微调使用正句 CE、带软间隔的 pairwise loss 和通用语料回放。
- 一次 MLProgram 调用。packed 为 Int32 [B,T,3]，最后一维分别为源字 ID、右移目标 ID、用于联想的选位标记。枚举 [6,16,3]、[6,24,3] 和 [1,16,3]。输出为逐位目标 log-prob 和一个 5632 维下一字 logits 向量。训练、Swift 和 evaluate.py 需保持协议一致。
- 保留本地首选，按解码器排名合并最多 12 条候选，最多评分 6 条。拒绝未知首选、手动前缀干扰和过长候选。按候选序号扣 0.04 nat/字，超过首选 0.20 nat/字才提升一项。阈值是待调起点。未启用 Qwen 蒸馏或独立排序头。
- 80 ms 输入重排窗口含 8 ms 防抖。旧请求失效时丢弃结果，已经开始的同步 Core ML 调用不会被强行中止。新模型使用 32 MiB footprint 保护及现有系统剩余内存检查。真机需观测冷启动、热推理 P50/P95/P99、快速退格、内存峰值、退避率与模型命中率。在慢机型上不能依赖模拟器推断延迟或 Jetsam 限额。
- 便携包中的 seed.json 由项目 Mandarin.t9、雾凇 8105 字表和基础词库、基准排除表提取。来源与许可见 THIRD_PARTY_LICENSES.md 及 Licenses。维护者先运行 verify.sh 再运行 python Scripts/ShuiNext/package_windows.py 即可重建便携包。
