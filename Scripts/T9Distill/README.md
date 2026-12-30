# 睡睡九键 23M 纯中文小模型蒸馏工程（RTX 5060 Ti 16GB）

针对 RTX 5060 Ti 16GB 设计的**两阶段蒸馏方案**，在不增加 iOS 端体积（量化后仍保持 **~14–24 MB**）的前提下最大化九键准确率：

1. **一阶段（底座蒸馏）**：用 **`Qwen2.5-7B-Instruct`（在线 4-bit NF4，仅占 ~5.5 GB 显存）** 或 `Qwen2.5-3B/1.5B`（BF16）做老师，通过**12,288 纯中文子词表严格对齐 KL 蒸馏**训练 6 层 **~23M 参数** `Qwen2ForCausalLM` 学生模型。
2. **二阶段（T9 碰撞难例精调）**：自动基于仓库 Rime 拼音词库构造海量**同 T9 数字串碰撞负例**（如“九点/酒店”“发个/打个”等），用 Pairwise Margin/DPO + SFT 锚定损失拉大正确句与错误碰撞句的得分差，零体积增加。

- **最终体积与内存**：
  - `Q4_K_M` GGUF：**~14 MB**（运行时内存 < 25 MB，稳过 iOS Keyboard Extension 60 MB 红线）
  - `Q8_0` GGUF：**~24 MB**（运行时内存 < 35 MB）

## Windows + RTX 5060 Ti 16GB 一键运行

1. 安装 **Python 3.11**（勾选 Add Python to PATH）与最新 **NVIDIA 驱动**。
2. 在 PowerShell 中进入本目录并运行（默认即开启 **7B 4-bit 在线老师 + 100 万句语料 + 二阶段 T9 难例微调**）：

```powershell
cd Scripts\T9Distill
.\run_windows.ps1 -UseHFMirror
```

> RTX 5060 Ti 为 Blackwell (`sm_120`) 架构，脚本会自动安装 **PyTorch CUDA 12.8 (`cu128`)**，请勿使用旧版 `cu121`/`cu124`。

### 常用参数调整

- **想先快速试跑一版（3B BF16 老师，耗时减半）**：
  ```powershell
  .\run_windows.ps1 -Teacher "Qwen/Qwen2.5-3B-Instruct" -Teacher4Bit:$false -MaxSamples 600000 -UseHFMirror
  ```
- **加入本地 LCCC 对话语料**（强烈推荐，最贴合手机聊天口语）：
  ```powershell
  .\.venv\Scripts\python.exe prepare_corpus.py --teacher Qwen/Qwen2.5-7B-Instruct --local-corpus D:\data\lccc_large.jsonl --max-samples 2000000
  ```
- **喂入真实解码器挖出的难例 TSV（每行 `正确句\t错误首选`）**：
  ```powershell
  .\.venv\Scripts\python.exe train_t9_dpo.py --hard-negatives-tsv D:\data\mined_t9_errors.tsv --max-pairs 200000
  ```

## 训完后导出给 macOS / iOS 使用

产物位于 `Scripts/T9Distill/work/exported/shuishui-t9-23m-hf/`。拷贝回 macOS 后，用 `llama.cpp` 转成 ~14 MB GGUF 即可直接跑 T9 约束解码与 `T9Benchmark` 185 句验收：

```bash
python3 convert_hf_to_gguf.py shuishui-t9-23m-hf --outfile shuishui-t9-23m-f16.gguf --outtype f16
llama-quantize shuishui-t9-23m-f16.gguf shuishui-t9-23m-q4_k_m.gguf Q4_K_M
```
