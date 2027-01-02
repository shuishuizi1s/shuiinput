# 睡睡输入法（ShuiShuiInput）

基于纯 Swift 自研引擎的开源输入法，支持 iOS 17+ 与 macOS 14+。iOS / macOS 统一使用 `StandaloneChineseEngine`（零 `librime` / C++ / LevelDB 依赖），macOS 端默认零拷贝 `mmap` 挂载完整万象语法模型（`wanxiang-lts-zh-hans.gram`）与桌面全量词库（`Mandarin_full.t9`），可选端侧 AI 和联网建议。

**[Mac 安装、iPhone 配对与开发指南](Mac/README.md)** · **[Windows 原生版架构与构建指南](Windows/README.md)** · Mac 原生输入法支持全拼、五笔和英文。剪贴板可选自动收录、加密直连与双向历史同步。验证码按普通文本处理。iCloud 另需支持 CloudKit 的签名。

## iOS 核心特性

- **零配置内置四大模式**（全部启用时左上角显示 **`九 全 英 五`**，停用的方案自动隐藏）：
  1. **九宫格拼音（`shuishui_t9`）**：定制 iOS 26 5×4 网格，首格 `,。?!` 连击循环（`，`→`。`→`？`→`！`），删除「选拼音」并将空格键横跨中三列拉长，退格与双行高回车之间常驻「分词」键（空闲置淡，编码态启用）；各布局回车键均随宿主 App 动态显示「发送 / 搜索 / 前往 / 完成 / 下一项 / 换行」。
  2. **26 键全拼（`shuishui_pinyin`）**：基于雾凇拼音 10 万高频精简词库 + 8105 标准字表，通过数字面板输入数字。
  3. **纯 86 版五笔（`wubi86`）**：纯粹不混拼音，支持四码唯一自动上屏与键面字根角标提示。
  4. **26 键英文**：直出 + Shift / CapsLock + 双击空格句号。
- **本地纠错**可在主 App 的「设置 → 本地纠错」中为全拼和英文分别选择关闭、保守、标准或增强，默认标准。两种纠错均可离线使用。
  - 全拼使用纯 Swift 音节 DAG + 词图解码与错拼纠错规则，标准和增强会结合按键落点调整候选顺序。例如输入 `zhognguo` 后可按空格选取“中国”，回车保留原编码。
  - 英文使用适配键盘内存限制的 SymSpellSwift，结合英文词频、前一个词、按键落点和 iOS 拼写检查。输入空格、常用标点或回车时检查当前单词，更正后立即退格可以恢复原拼写。
- **快速输入**　字母、空格、标点、退格和回车按下即响应，长按退格可加速连删。点顶部方案直接切换键盘。符号分类按下即切换，符号格可滚动，松手确认输入。
- **键帽风格**　默认使用精工原生。无界一体采用无间隙网格。iOS 26 及以上可在主 App 的“键帽风格”中开关无界液态玻璃。字母、空格、九宫格左上标点、数字和符号候选格同色，普通功能键保留系统底色。
- **候选偏好（`DecodingProfile`）**：主 App「设置 → 输入模式 → 候选偏好」提供 **日常均衡（`daily`，默认）** 与 **整句优先（`sentence`）** 两档。`daily` 面向手机日常高频短词与边敲边选（长串前 5 格保留 2–4 字前缀词可达、保护九宫格全拼）；`sentence` 面向整句连续输入与长句召回（优先排满整句并放宽 Beam / Pass 2 万象语法重排）。详见 [本地随机评测与外部评测口径](Benchmarks/README.md#候选偏好档位与外部评测口径)。
- **严格隐私与内存控制**：键盘扩展使用 UIKit，默认不联网。单方案切换 + 内存告警自动释放 Session 缓存。

## 本地、端侧 AI 与联网输入

在主 App **设置 → 输入模式** 分别选择「中文候选」和「选词后联想」。新安装默认都用本地词库。升级时保留已有联网偏好。

| 选项 | 本地 | 端侧 AI | 联网 |
| --- | --- | --- | --- |
| 中文候选 | 本地自研词库与万象语法模型排序纠错 | 根据光标前最多两个汉字调整全拼、九宫格和五笔候选（macOS） | 全拼和九宫格向百度查询拼音候选 |
| 选词后联想（也可关闭） | 使用内置联想表 | 根据刚选中的词调整联想顺序，补充高概率续字 | 将刚选中的 1 至 8 个汉字发送给百度搜索建议 |

选择两项「端侧 AI」即可离线使用模型，无需下载、完全访问或联网。随键盘内置的 Core ML 小模型约 780 KiB，支持短上下文下一字预测。词库先显示，预测结果按需补充。缺少上下文、模型不可用或内存紧张时使用本地结果。输入内容不会作为模型训练数据保存。

拼音或五笔选词后可连续点选，例如「今天」→「天气」→「真好」。联想只追加点选的部分。点 × 关闭本次联想，继续输入、删除、回车或空格按原意执行。英文不触发这两类查询。

联网前需分别确认数据用途，并在 **系统设置 → 通用 → 键盘 → 键盘 → 睡睡输入法** 中打开「允许完全访问」。单独授权不会自动开启联网。请求通过 HTTPS 传输，百度会收到查询和 IP 地址。未授权、超时或断网时仍可使用本地候选及本地联想。输入敏感内容前请确认两项都未选择联网。

两项联网功能均依赖第三方接口，可能限流或变更。联网联想基于搜索补全，可能出现热门搜索用语。云拼音的接口用法参考 [Fcitx 5 Cloud Pinyin](https://github.com/fcitx/fcitx5-chinese-addons/blob/master/modules/cloudpinyin/backend.cpp)，客户端以 Swift 独立实现。

## 文档索引

- [开发文档](DEVELOPMENT.md) · 架构、键盘输入、Rime 词库、端侧模型、联网边界与发布。
- [iOS 键盘改动与验证记录](DEVELOPMENT.md#codex-ios) · [透明按钮漏点修复](DEVELOPMENT.md#transparent-key-fix) · [复跑与真机检查](DEVELOPMENT.md#ios-keyboard-checks)。
- [开发交接](HANDOFF.md) · [本地评测与外部对比口径](Benchmarks/README.md) · [第三方许可](THIRD_PARTY_LICENSES.md)。

## 目录结构

- `Packages/ShuiShuiLogic/`：纯 Swift 核心模型、手势状态机、连击标点引擎、热区偏移、布局定义、独立中文引擎（`StandaloneChineseEngine`、`Pinyin26Decoder`、`T9SentenceDecoder`、`DoublePinyinTranslator`、`Wubi86Table`、`WanxiangGrammar`）与 SQLite 用户词典（支持 macOS 快速 `swift test`）。
- `Packages/ShuiShuiKit/`：iOS 17+ 纯 UIKit 键盘界面包（`ShuiShuiKeyboardUI`）。
- `ShuiShuiKeyboard/`：iOS Keyboard Extension 入口。
- `ShuiShuiInputApp/`：轻量化 SwiftUI 宿主设置与试打 App。
- `Resources/`：桌面高配词库 `Mandarin_full.t9` 及离线源语料 `Resources/RimeData/`（保留 `cn_dicts/*.dict.yaml`、`wubi86*.dict.yaml`、`wanxiang-lts-zh-hans.gram` 供离线构建与 Windows 端复用）。
- `Scripts/`：词库构建脚本、基准测试、Xcode 工程生成脚本与联网边界静态审计脚本。

## 构建与测试

```bash
# 1. 运行纯 Swift 核心逻辑单元测试（macOS）
swift test --package-path Packages/ShuiShuiLogic --scratch-path /tmp/shuishui-swift-build

# 2. 联网边界静态审计
bash Scripts/audit_zero_network.sh

# 3. 生成/刷新 Xcode 工程并在 iOS 模拟器编译
python3 Scripts/generate_xcodeproj.py
xcodebuild -project ShuiShuiInput.xcodeproj \
  -scheme ShuiShuiInputApp \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/shuishui-derived \
  CODE_SIGNING_ALLOWED=NO \
  build
```

## 真机安装说明

1. 使用 Xcode 打开 `ShuiShuiInput.xcodeproj`。
2. 分别在 `ShuiShuiInputApp` 与 `ShuiShuiKeyboard` 两个 Target 的 **Signing & Capabilities** 中选择你的 Apple Developer Team，并将 Bundle ID 与 App Group（`group.com.shuishui.input.shared`）同步改为你名下的唯一前缀（同时更新 `ShuiShuiAppGroup.suiteName`）。
3. 编译安装到 iPhone 后，打开 **睡睡输入法** 主 App。首页显示「词库就绪」后，前往 **系统设置 → 通用 → 键盘 → 添加新键盘 → 睡睡输入法** 启用。
