# Third-Party Licenses

ShuiShuiInput（睡睡输入法）uses the following open-source components:

1. **librime** (`https://github.com/rime/librime`) — BSD-3-Clause License
2. **[LibrimeKit-iOS v0.2.2](https://github.com/thomfang/LibrimeKit-iOS/releases/tag/v0.2.2)** supplies the iOS and simulator static libraries for librime 1.16.1, Boost.Filesystem, Boost.Regex, Boost.System, Boost.Thread, glog, LevelDB, Marisa, OpenCC and yaml-cpp. Each component retains its upstream license. The SHA-256 digest of `Frameworks.tgz` is `43a0921538827fedb2679e5d26bb389dec3759d44ccdcfd439e8ec21a7f93223`.
3. **rime-ice（雾凇拼音词库精简子集与部分错拼规则）** ([source](https://github.com/iDvel/rime-ice/blob/main/rime_ice.schema.yaml)) — GPL-3.0 License
4. **rime-wubi（86 版五笔词库）** (`https://github.com/rime/rime-wubi`) — LGPL-3.0 License
5. **rime-prelude** (`https://github.com/rime/rime-prelude`) — LGPL-3.0 License
6. **[SymSpell](https://github.com/wolfgarbe/SymSpell)** — [MIT license](Licenses/SymSpell.txt). The English index is compiled from the upstream unigram and bigram frequency dictionaries. See [upstream dictionary credits](https://github.com/wolfgarbe/SymSpell#frequency-dictionary) for the underlying corpus sources, including Google Books Ngrams and SCOWL.
7. **[SymSpellSwift](https://github.com/gdetari/SymSpellSwift/tree/88c49ac41624cd69ce7bcb14ce5a3164aaf417b4)** — [MIT license](Licenses/SymSpellSwift.txt). Includes the suggestion and edit-distance code with lookup adapted to a memory-mapped index for the keyboard extension.

**T9 language data.** The character and conversational statistics in `Mandarin.t9` are adapted from [Cassotis Lexicon by shenmin and contributors](https://github.com/shenmin/cassotis-lexicon/tree/c8c7617dd66d9c8d253fe8eda63f5102f4e10f0a/data/generated), [CC BY-SA 4.0](Licenses/Cassotis-CC-BY-SA-4.0.txt). The adapted statistics are distributed under the same license. [Scripts/build_t9.py](Scripts/build_t9.py) filters, interpolates and quantizes the forward character model and conversation frequencies, and packs them alongside the readings and phrase IDs from the rime-ice subset credited above. Conversation frequencies include counts from LCCC-large, Wang et al., NLPCC 2020 ([upstream attribution](https://github.com/shenmin/cassotis-lexicon/blob/c8c7617dd66d9c8d253fe8eda63f5102f4e10f0a/attribution/ATTRIBUTION.md#lccc), [MIT notice](Licenses/LCCC.txt)).

The bundled ShuiNext Core ML model was trained locally using the bundled Rime dictionaries (including the rime-ice subset above) and conversational examples in [the training script](Scripts/train_keyboard_model.py) and [the prediction table generator](Scripts/generate_predictions.py).

Note: Because bundled dictionaries include GPL-3.0 / LGPL-3.0 licensed Rime data files, the complete source code and dictionary assets of this project are distributed openly in compliance with their respective licenses.

## macOS development bundle

The local build uses macOS [librime](https://github.com/rime/librime) 1.16.0 from the installed [Squirrel](https://github.com/rime/squirrel) distribution. The engine is dynamically linked. See the [BSD notice](Licenses/librime-BSD.txt). A builder can supply a different compatible library via `RIME_DYLIB`. Check the notices for any statically linked dependencies of the chosen library before redistributing.

[OneBoard](https://github.com/WLJDSG/OneBoard) informed the clipboard workflow. Squirrel informed macOS input source integration. The Swift UI, sync protocol and input controller in this project are independent implementations. Neither application's source code is vendored.
