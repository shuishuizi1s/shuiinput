# Third-Party Licenses

ShuiShuiInput（睡睡输入法）uses the following open-source components:

1. **librime** (`https://github.com/rime/librime`, v1.18.0) & **librime-octagram** (`https://github.com/lotem/librime-octagram`, commit `57d18b9`) — BSD-3-Clause License
2. **[librime-xcframework 1.18.0-pack.0.0.0](https://github.com/ghostflyby/librime-xcframework/releases/tag/1.18.0-pack.0.0.0)** supplies the unified static XCFramework (`Frameworks/librime.xcframework`, containing `ios-arm64`, `ios-arm64_x86_64-simulator`, and `macos-arm64_x86_64`) for librime 1.18.0, its plugins (`octagram`, `lua`, `predict`, `logsink`, `varpage`), and static dependencies (Boost, glog, LevelDB, Marisa, OpenCC, yaml-cpp). Each component retains its upstream license.
3. **万象中文语法模型 `wanxiang-lts-zh-hans.gram`** ([amzxyz/RIME-LMDG](https://github.com/amzxyz/RIME-LMDG)) — CC-BY-4.0 License（macOS 端使用）
4. **Rime 八股文简体词级语法模型 `zh-hans-t-essay-bgw.gram`** ([lotem/rime-octagram-data](https://github.com/lotem/rime-octagram-data)) — LGPL-3.0 License（iOS 端使用）
5. **rime-ice（雾凇拼音完整词库与部分错拼规则）** ([source](https://github.com/iDvel/rime-ice/blob/main/rime_ice.schema.yaml), commit `1b6b7d8f02889df9a7fb17e6597bcb4b3835c8f9`, version `2026-01-26`) — GPL-3.0 License
6. **rime-wubi（86 版五笔词库）** (`https://github.com/rime/rime-wubi`) — LGPL-3.0 License
7. **rime-prelude** (`https://github.com/rime/rime-prelude`) — LGPL-3.0 License
8. **[SymSpell](https://github.com/wolfgarbe/SymSpell)** — [MIT license](Licenses/SymSpell.txt). The English index is compiled from the upstream unigram and bigram frequency dictionaries. See [upstream dictionary credits](https://github.com/wolfgarbe/SymSpell#frequency-dictionary) for the underlying corpus sources, including Google Books Ngrams and SCOWL.
9. **[SymSpellSwift](https://github.com/gdetari/SymSpellSwift/tree/88c49ac41624cd69ce7bcb14ce5a3164aaf417b4)** — [MIT license](Licenses/SymSpellSwift.txt). Includes the suggestion and edit-distance code with lookup adapted to a memory-mapped index for the keyboard extension.

**T9 language data.** The character and conversational statistics in `Mandarin.t9` are adapted from [Cassotis Lexicon by shenmin and contributors](https://github.com/shenmin/cassotis-lexicon/tree/c8c7617dd66d9c8d253fe8eda63f5102f4e10f0a/data/generated), [CC BY-SA 4.0](Licenses/Cassotis-CC-BY-SA-4.0.txt). The adapted statistics are distributed under the same license. [Scripts/build_t9.py](Scripts/build_t9.py) filters, interpolates and quantizes the forward character model and conversation frequencies, and packs them alongside the readings and phrase IDs from the rime-ice subset credited above. Conversation frequencies include counts from LCCC-large, Wang et al., NLPCC 2020 ([upstream attribution](https://github.com/shenmin/cassotis-lexicon/blob/c8c7617dd66d9c8d253fe8eda63f5102f4e10f0a/attribution/ATTRIBUTION.md#lccc), [MIT notice](Licenses/LCCC.txt)).

The bundled ShuiNext Core ML model was trained locally using the bundled Rime dictionaries (including the rime-ice subset above) and conversational examples in [the training script](Scripts/train_keyboard_model.py) and [the prediction table generator](Scripts/generate_predictions.py).

Note: Because bundled dictionaries include GPL-3.0 / LGPL-3.0 licensed Rime data files, the complete source code and dictionary assets of this project are distributed openly in compliance with their respective licenses.

## macOS development bundle

The macOS build statically links the same unified `Frameworks/librime.xcframework` (`macos-arm64_x86_64`, librime 1.18.0 with `octagram`) as iOS and no longer depends on an external Squirrel `librime.1.dylib`. See the [BSD notice](Licenses/librime-BSD.txt).

[OneBoard](https://github.com/WLJDSG/OneBoard) informed the clipboard workflow. Squirrel informed macOS input source integration. The Swift UI, sync protocol and input controller in this project are independent implementations. Neither application's source code is vendored.
