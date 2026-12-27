# 睡睡输入法 Mac 与 iPhone 测试版

本地测试包包含 macOS 14 及以上的原生输入法、独立菜单栏剪贴板和 iOS 17 及以上的主应用及键盘。Mac 支持 Intel 和 Apple 芯片。当前测试包可用局域网直连。iCloud 功能需要另外签名。

## 安装

1. 解压 Mac 压缩包，将两款应用、RegisterInput 和安装脚本保留在同一目录。双击“安装睡睡.command”，脚本检查签名，复制到当前用户目录并向 macOS 注册和启用睡睡。如系统弹窗询问是否添加输入法，请确认。重新运行相同版本可修复未启用的输入源，不会覆盖已安装的应用。也可以手动把 ShuiShuiMac.app 放到 `~/Library/Input Methods/`，把 ShuiShuiClipboard.app 放到 `~/Applications/`。本地构建使用临时签名，未经 Apple 公证。如系统阻止运行，请从可信源码在本机重新构建。
2. 脚本确认已启用后，从菜单栏选择睡睡输入法，无需注销。可在“系统设置 → 键盘 → 文字输入 → 编辑”查看已启用列表。手动安装或仍未出现时，点 ＋ 搜索“睡睡”或“ShuiShui”，或在简体中文下添加睡睡输入法。系统只列出一个睡睡输入源。切换全拼、五笔与英文使用输入法菜单或 Control + Shift + 空格。
3. 从睡睡输入法菜单打开“睡睡剪贴板”。关闭窗口后仍在菜单栏运行。切换到其他输入法不影响同步。需要开机启动时，将睡睡剪贴板加入系统登录项。
4. iPhone 用 Xcode 打开 ShuiShuiInput.xcodeproj，选 ShuiShuiInputApp 和已配对的开发设备运行，或用 Xcode 的 Devices and Simulators 窗口安装测试 IPA。测试 IPA 仅适用于描述文件已包含的设备，须启用开发者模式，过期后须重新构建。升级前保留所需数据。
5. iPhone 在“设置 → 通用 → 键盘 → 键盘 → 添加新键盘”添加睡睡。要在键盘可见时同步，需允许完全访问。只用主应用可单独配对测试。

## 配对与验证

- 两端连接到可互访的局域网，在剪贴板的“同步设置”开启“自动收录与双向同步”。Mac 点“生成配对码”，在 iPhone 睡睡主应用的“剪贴板 → 同步设置”输入后点“配对 Mac”。按系统提示允许本地网络及粘贴。看到“已加密直连”后再复制测试内容。配对码是密钥，请勿发给他人或复制到剪贴板。重置时两端移除直连配对，Mac 重新生成。
- 首次测试可关闭系统通用剪贴板的接力功能，以区分两个通道。先在 Mac 复制一段文字，在 iPhone 睡睡主应用前台或键盘可见时粘贴。反向复制链接，使用 Mac 的 ⌘V 粘贴。再复制一张小截图，确认两端历史缩略图和原图粘贴。测试后可恢复原来的接力设置。
- 如果停在等待上线，检查两端自动收录开关、Mac 菜单栏进程、本地网络权限、防火墙、访客 Wi-Fi 隔离和配对码。iOS 拒绝粘贴时可调整应用粘贴权限，再点“收录一次”。
- iOS 在主应用前台或键盘可用且有权限时读取当前内容。锁屏、应用挂起、键盘收起或安全输入框切换到系统键盘时无法持续收录，返回后只能读取当时尚在剪贴板的内容。可同时使用 Apple 通用剪贴板。键盘点文字直接插入，点图片后在支持图片的应用内粘贴。
- 新复制内容在对方没有更新的复制操作时自动写入。重连只尝试写入配对后最近 60 秒内的新内容，历史补齐仅进列表。原图慢于新复制内容到达时只缓存，不覆盖新内容。保持两端系统时钟自动校准。

## 输入与历史

| 操作 | 快捷键或入口 |
| --- | --- |
| 全拼、五笔 86、英文 | Control + Shift + 空格或输入法菜单 |
| 候选选择 | 方向键、数字 1 到 5、空格、鼠标 |
| 翻页 | Page Up / Page Down 或编码时按 - / = |
| 保留编码、取消编码 | 回车、Esc |
| 接受选词联想 | Tab |
| 本地纠错、端侧 AI、可选联网候选与联想 | 输入法菜单，联网另行确认 |

- 自动收录默认关闭。开启后当前和后续收录的内容可能传给配对设备，验证码按普通文本保存和同步。Mac 会跳过部分明确标为机密或临时的条目，不能识别全部敏感内容。复制密码、密钥前请暂停。配对密钥放在钥匙串，本地历史由 SQLite 和图片文件保存，未另做应用层加密。
- 默认保留 200 条普通记录，可选 30、100、200、500、1000 条。置顶不计入上限。“清空”保留置顶。删除、清空、调整上限仅作用于本机，删除标记防止同一事件重现。再次复制相同内容可作为新事件收录。旧版历史和暂停期间手动收录的内容仅本地保留。
- 文本和链接上限 256 KiB，图片上限 32 MiB。键盘扩展超过 6 MiB 的图片请到主应用收录或复制。历史先传缩略图，原图按需拉取。若原图未缓存且源设备不在线，可先复制预览图。
- Mac 数据在 `~/Library/Application Support/ShuiShuiInput/` 下，Rime 与 History 分开。移除时先在两端暂停并解除配对，从系统输入源移除睡睡，退出剪贴板，再移走上面两款应用。移走应用不会自动删除本地数据或远端副本。

## 源码构建

在仓库根目录运行，需 Xcode、Python 3 及兼容的 macOS librime。脚本默认从本机已安装的 Squirrel.app 读取动态库，可用 RIME_DYLIB 指向其他兼容的 librime.1.dylib。最终包已内置该库，运行无需安装 Squirrel。通用构建要求动态库也包含两个架构。

```bash
swift test --package-path Packages/ShuiShuiLogic -j 4
Scripts/audit_zero_network.sh
SS_UNIVERSAL=1 Scripts/build_mac.sh
xcodebuild -project ShuiShuiInput.xcodeproj -scheme ShuiShuiInputApp -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath build/Phone build
# 第一个参数换为 build_mac.sh 最后一行输出的目录
Scripts/package_for_testing.sh /path/to/package build/Phone/Build/Products/Debug-iphoneos/ShuiShuiInputApp.app
```

根目录 SwiftPM 工程复用现有 Rime 桥、词库、纠错、联想、端侧模型与可选联网客户端。Mac/Input 负责 InputMethodKit，Mac/Companion 负责常驻菜单栏。剪贴板共享实现位于 Packages/ShuiShuiLogic/Sources/ShuiShuiLogic/Clipboard。iOS 主应用和键盘用 App Group 共享数据库。直连由 Bonjour 发现设备，用 TLS 预共享密钥认证。两端交换事件 ID，缺失项分批拉取，原图分块校验。交互参考 [OneBoard](https://github.com/WLJDSG/OneBoard)，输入源配置参考 [Squirrel](https://github.com/rime/squirrel)。同步协议独立实现，仅用于睡睡两端。

### 启用 CloudKit 开发环境

1. 在同一开发团队配置 iCloud.com.shuishui.input 容器，关联 com.shuishui.input、com.shuishui.input.keyboard、com.shuishui.input.clipboard。保留 iOS 两个目标的 group.com.shuishui.input.shared。主应用与 Mac 剪贴板需要推送权限。重新生成对应开发描述文件。
2. 在上述 xcodebuild 命令中添加 `-xcconfig Scripts/Cloud.xcconfig`。Mac 构建时设置 `SS_MAC_PROFILE` 为匹配的 Mac 开发描述文件路径、`SS_IDENTITY` 为对应开发签名身份。当前基础签名构建不会启用 iCloud。
3. 两端登录同一 Apple 账户，另行开启“使用 iCloud 同步”。直连和云端按同一事件 ID 去重。云端使用私有数据库的 ShuiHistoryV1 区，ShuiClip 记录含 body、thumbnail 和 original。首次拉取仅合并历史。云端有独立副本，本机清理不会删除云端数据。
4. 验收需在两台签名设备上断开局域网直连，确认历史、原图、重新联网去重、账户切换暂停和后台通知。后台通知只更新历史。发布前另行验证生产环境、部署 CloudKit schema、完成正式签名与公证。
