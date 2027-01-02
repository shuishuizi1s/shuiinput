# Third-Party Licenses

ShuiShuiInput（睡睡输入法）uses the following open-source components:

1. **万象中文语法模型 `wanxiang-lts-zh-hans.gram`（macOS 端通过纯 Swift `WanxiangGrammar` 只读 `mmap` 读取）** ([amzxyz/RIME-LMDG](https://github.com/amzxyz/RIME-LMDG)) — CC-BY-4.0 License
2. **Rime 八股文简体词级语法模型** ([lotem/rime-octagram-data](https://github.com/lotem/rime-octagram-data)) — LGPL-3.0 License（仅用于离线词频/联想数据提取）
3. **rime-ice（雾凇拼音词库与部分错拼规则语料）** ([source](https://github.com/iDvel/rime-ice/blob/main/rime_ice.schema.yaml), commit `1b6b7d8f02889df9a7fb17e6597bcb4b3835c8f9`, version `2026-01-26`) — GPL-3.0 License
4. **rime-wubi（86 版五笔词库语料）** (`https://github.com/rime/rime-wubi`) — LGPL-3.0 License
5. **rime-prelude** (`https://github.com/rime/rime-prelude`) — LGPL-3.0 License（仅用于 Windows 端可选 Rime 兼容配置）
6. **librime** (`https://github.com/rime/librime`, v1.18.0) — BSD-3-Clause License（Apple 平台 iOS / macOS 已彻底剥离，仅 Windows 端动态加载外部 `rime.dll` 时引用 `rime_api.h` 头文件）
7. **[SymSpell](https://github.com/wolfgarbe/SymSpell)** — [MIT license](Licenses/SymSpell.txt). The English index is compiled from the upstream unigram and bigram frequency dictionaries. See [upstream dictionary credits](https://github.com/wolfgarbe/SymSpell#frequency-dictionary) for the underlying corpus sources, including Google Books Ngrams and SCOWL.
8. **[SymSpellSwift](https://github.com/gdetari/SymSpellSwift/tree/88c49ac41624cd69ce7bcb14ce5a3164aaf417b4)** — [MIT license](Licenses/SymSpellSwift.txt). Includes the suggestion and edit-distance code with lookup adapted to a memory-mapped index for the keyboard extension.
9. **[Mechvibes](https://github.com/hainguyents13/mechvibes-electron)** (Copyright © 2021 Hai Nguyen) & **Holy Pandas Soundpack** (Copyright © Thomas Lai) — MIT License. Real physical key-switch transients (Topre Purple Hybrid, Holy Panda) trimmed and normalized into `.caf` samples for iOS key-click feedback and EQ customization.

**T9 language data.** The character and conversational statistics in `Mandarin.t9` are adapted from [Cassotis Lexicon by shenmin and contributors](https://github.com/shenmin/cassotis-lexicon/tree/c8c7617dd66d9c8d253fe8eda63f5102f4e10f0a/data/generated), [CC BY-SA 4.0](Licenses/Cassotis-CC-BY-SA-4.0.txt). The adapted statistics are distributed under the same license. [Scripts/build_t9.py](Scripts/build_t9.py) filters, interpolates and quantizes the forward character model and conversation frequencies, and packs them alongside the readings and phrase IDs from the rime-ice subset credited above. Conversation frequencies include counts from LCCC-large, Wang et al., NLPCC 2020 ([upstream attribution](https://github.com/shenmin/cassotis-lexicon/blob/c8c7617dd66d9c8d253fe8eda63f5102f4e10f0a/attribution/ATTRIBUTION.md#lccc), [MIT notice](Licenses/LCCC.txt)).

The bundled ShuiNext Core ML model was trained locally using the bundled Rime dictionaries (including the rime-ice subset above) and conversational examples in [the training script](Scripts/train_keyboard_model.py) and [the prediction table generator](Scripts/generate_predictions.py).

Note: Because bundled dictionaries include GPL-3.0 / LGPL-3.0 licensed Rime data files, the complete source code and dictionary assets of this project are distributed openly in compliance with their respective licenses.

## macOS & iOS standalone engine

Both macOS and iOS run the pure-Swift `StandaloneChineseEngine` with zero `librime`, C++, or LevelDB dependencies. macOS memory-maps the read-only `wanxiang-lts-zh-hans.gram` model directly via `WanxiangGrammar` alongside `Mandarin_full.t9` and stores user dictionary entries in SQLite (`~/Library/Application Support/ShuiShuiInput/UserDict/userdict.sqlite`).

[OneBoard](https://github.com/WLJDSG/OneBoard) informed the clipboard workflow. Squirrel informed macOS input source integration. The Swift UI, sync protocol and input controller in this project are independent implementations. Neither application's source code is vendored.
