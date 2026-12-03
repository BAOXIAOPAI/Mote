# LightAIBar

常驻 macOS 菜单栏的轻量 AI 聊天托盘，同时保留翻译功能。基于 [LingoBar](https://github.com/yuman07/LingoBar) 修改而来，与原项目使用不同的应用名、bundle ID 和数据目录，可以同时安装、互不影响。

纯 AppKit 实现，Swift 6（严格并发检查），支持 macOS 15 及以上，仅 Apple Silicon。

## 功能

- **快问**：在菜单栏面板向已配置的 Chat Completions 服务提问，可从会话工具栏切换已保存的 Profile/模型而保留上下文。支持 HTTPS、本机免密钥服务，以及显式开启的局域网或 Tailscale HTTP 地址。支持流式逐段显示与整段 JSON 返回，回车或 `⌘Return` 发送，`Shift+Return` 换行；生成中可随时停止并保留原问题，追问默认发送完整对话上下文。会话自动保存在本机 SwiftData 历史中，可搜索、收藏、删除并恢复继续追问；API 密钥和自定义请求头按配置和服务来源保存在 macOS 钥匙串。
- **翻译**：Apple 翻译（本机离线）和 Google 翻译（免密钥端点），可以调整引擎顺序，一个引擎失败或超时就自动换下一个。
- **历史**：复用一个历史页面切换快问会话与翻译记录；翻译历史支持搜索和收藏，最多 500 条，收藏不计入上限。
- 全局快捷键（默认 `⌥⌘T`）、开机启动、跟随系统深浅色、中英文界面。

## 构建

有两种构建方式：

- **不装 Xcode**：用 `scripts/build-local.py`，只需要 Command Line Tools 和 Swift Playground，见下面的「开发版」。
- **装了 Xcode**：用 Xcode 工程 `LightAIBar.xcodeproj`。发布流程 `release.yml` 用的也是这个工程。

装了 Xcode 时，如果 `xcode-select -p` 指向的是 `/Library/Developer/CommandLineTools`，先切换到 Xcode：

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

用 Xcode 打开 `LightAIBar.xcodeproj`，选择 LightAIBar scheme，按 ⌘R 运行。也可以在命令行构建和测试：

```bash
xcodebuild -project LightAIBar.xcodeproj -scheme LightAIBar -configuration Debug \
  -derivedDataPath build build
open build/Build/Products/Debug/LightAIBar.app

xcodebuild -project LightAIBar.xcodeproj -scheme LightAIBar -derivedDataPath build test
```

### 开发版

`scripts/build-local.py` 用 SwiftPM 编译同一份源码，打包成独立的开发版 `work/LightAIBar Dev.app`。开发版的 bundle ID 是 `com.baoxiaopai.LightAIBar.dev`，偏好设置、钥匙串和历史库都和正式版分开。

```bash
python3 scripts/build-local.py --test      # 编译并运行全部 Swift Testing 单元测试
python3 scripts/build-local.py --package   # 构建并打包开发版
open "work/LightAIBar Dev.app"
```

本地测试使用模拟响应覆盖快问的分片、断流、停止、整段 JSON、长上下文和模型切换，以及 SwiftData 会话持久化、旧翻译库迁移、历史交互和 Google 翻译回归，无需配置 AI 服务或访问真实服务。全部用例统一使用 Swift Testing，可通过本地脚本或上面的 `xcodebuild … test` 命令运行。

首次运行会从 GitHub 下载固定版本的 KeyboardShortcuts 2.4.0。开发版只做了本地 ad-hoc 签名，没有发布签名和公证。如果旧的开发版还在运行，先从菜单栏退出再打开新包。

没有 Xcode 时，脚本需要：

- **Swift Playground**（App Store 免费，约 1 GB）：脚本借用其中的 SwiftData、Previews 和 Foundation 宏插件（后者供 `#Predicate` 使用），Command Line Tools 不带这些插件。
- **Command Line Tools 自带的 macOS 26 SDK**：位于 `/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk`。macOS 27 SDK 里 SwiftUI 的 `@State` 改成了宏，快捷键库 KeyboardShortcuts 用到了它，而 Command Line Tools 和 Swift Playground 都没有配套的插件，所以脚本固定使用 26 SDK。以后 Command Line Tools 更新时如果去掉了 26 SDK，这种方式就不能用了，到时需要安装 Xcode。

## 数据位置

| 内容 | 位置 |
| --- | --- |
| 设置 | `~/Library/Preferences/com.baoxiaopai.LightAIBar.plist` |
| 快问与翻译历史 | `~/Library/Application Support/com.baoxiaopai.LightAIBar/default.store` |
| API 密钥 | 钥匙串中的通用密码，服务名 `com.baoxiaopai.LightAIBar.ai-naming` |

开发版把表中的 `com.baoxiaopai.LightAIBar` 换成 `com.baoxiaopai.LightAIBar.dev`。

## 文档

- [CHAT_SPEC.md](CHAT_SPEC.md)：快问对话的目标与分阶段实现规格。
- [SPEC.md](SPEC.md)：继承自 LingoBar 的翻译功能规格。

## 致谢与许可

- 基于 yuman 的 [LingoBar](https://github.com/yuman07/LingoBar)。
- 全局快捷键使用 Sindre Sorhus 的 [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts)。

按 [MIT 许可证](LICENSE) 分发，LICENSE 中保留了原作者的版权声明。
