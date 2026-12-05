# Mote

常驻 macOS 菜单栏的轻量 AI 聊天托盘，同时保留翻译功能。基于 [LingoBar](https://github.com/yuman07/LingoBar) 修改而来，与原项目使用不同的应用名、bundle ID 和数据目录，可以同时安装、互不影响。

纯 AppKit 实现，Swift 6（严格并发检查），支持 macOS 15 及以上，仅 Apple Silicon。

产品展示名为 **Mote**；为兼容已有构建和数据，工程、模块、可执行文件仍使用 `LightAIBar`，bundle ID、偏好设置键、钥匙串服务名和数据目录保持不变。下文中的构建命令与路径使用这些技术名称。

## 功能

- **快问**：在菜单栏面板向已配置的 Chat Completions 服务提问，可从会话工具栏切换已保存的 Profile/模型而保留上下文。支持 HTTPS、本机免密钥服务，以及显式开启的局域网或 Tailscale HTTP 地址。支持流式逐段显示与整段 JSON 返回，回车或 `⌘Return` 发送，`Shift+Return` 换行；生成中可随时停止并保留原问题，追问默认发送完整对话上下文。会话自动保存在本机 SwiftData 历史中，可搜索、收藏、删除并恢复继续追问；API 密钥和自定义请求头按配置和服务来源保存：正式版使用 macOS 钥匙串，本地开发版使用用户私有文件（见下文）。
- **图片与文件**：快问输入框支持 `⌘V` 粘贴图片、拖放文件、点击 `+` 选图或选文件；发送前可在缩略图/文件条删除。单条最多 6 张图片，长边降采样至 2048 像素；支持 UTF-8 文本、代码、配置和原生 PDF 文本提取，单文件上限 20 MiB。不支持二进制文档、加密/禁止复制或无文本的扫描 PDF（不做 OCR）。纯文本请求仍发送字符串，含图片才使用 OpenAI 多模态数组；文本与 PDF 内容带文件名注入消息。图片能力取决于所选模型，不支持时直接显示服务端错误。
- **语音输入**：点击麦克风开始/结束，实时转写为可编辑文本；发送、新对话、恢复历史或离开快问时结束录音。首次使用请求麦克风与语音识别权限，拒绝时显示系统设置指引。使用 Apple 原生语音识别，音频可能由 Apple 处理；AI 服务只收到转写后的文字，不收到录音。
- **阅读与操作**：原生 Markdown（标题、加粗、斜体、列表、行内代码及围栏代码块），对话区右键可复制任意单条回答或所在代码块；服务端返回的 `reasoning_content` 以弱化样式显示并保存在本地。工具栏可重新生成最后一条回答，失败/停止不丢原回答或未发送草稿；展开/收起在 340pt 与 560pt 间切换并记忆，其他 Tab 仍使用原来的紧凑宽度。
- **翻译**：Apple（本机离线）、Google（免密钥端点）和 AI（默认关闭）。可拖动调整引擎顺序；只尝试已勾选的引擎，失败或超时自动换下一个。翻译过程中可以按「停止」保留原文并取消请求。
- **历史**：复用一个历史页面切换快问会话与翻译记录；翻译历史支持搜索和收藏，最多 500 条，收藏不计入上限。记录显示实际完成翻译的引擎；打开记录会回填原文、译文和来源，不会发起新的请求。
- 全局快捷键（默认 `⌥⌘T`）、开机启动、跟随系统深浅色、中英文界面。

## 配置 AI 翻译

1. 在「设置 → AI 设置」中添加并保存兼容 OpenAI Chat Completions 的 Profile。AI 翻译沿用该 Profile 的地址、模型、鉴权、请求头、消息角色和流式选项，无需重新输入密钥。
2. 在翻译引擎列表中点击 **AI → 配置…**。默认「跟随当前快问模型」，也可以固定一个更快的翻译 Profile，不改变快问的当前模型。AI 使用所选 Profile 的请求超时（默认 120 秒），不受 Apple / Google 默认 5 秒的限制。固定的 Profile 被删除后，AI 会跳过本次翻译，不会自行改用另一个配置。
3. 如需自定义，可修改翻译 Prompt。`{{sourceLang}}` 和 `{{targetLang}}` 分别表示源语言和目标语言，`{{text}}` 代表原文且必须出现一次。默认要求忠实自然、保留术语、代码和格式，只返回译文；点「恢复默认」后保存即可还原。配置方式参考了 [Zotero PDF Translate 的 GPT 翻译](https://github.com/windingwind/zotero-pdf-translate)。
4. 勾选 **AI** 并拖到所需位置。配置页会显示接收原文的服务地址。调整引擎设置不会自动把已有原文发给 AI；编辑原文或切换语言可发起新翻译。每次翻译开始时即确定目标 Profile，只有实际轮到 AI 才发送原文和翻译指令，不会发送快问会话或附件。译文不包含模型单独返回的推理内容。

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

`scripts/build-local.py` 用 SwiftPM 编译同一份源码，打包成独立的开发版 `work/Mote Dev.app`（展示名为 Mote）。开发版的 bundle ID 是 `com.baoxiaopai.LightAIBar.dev`，偏好设置、凭证和历史库都和正式版分开。脚本专用编译标记、该 bundle ID 和包内 `MoteCredentialStorage` 标记同时满足时，才使用开发凭证文件；本地编译若缺少隔离标记，会明确报错而不是回退到 Keychain。Xcode 正式版仍使用原有 Keychain service/account 与安全策略。

```bash
python3 scripts/build-local.py --test      # 编译并运行全部 Swift Testing 单元测试
python3 scripts/build-local.py --package   # 构建并打包开发版
open "work/Mote Dev.app"
```

本地测试使用模拟响应覆盖快问的分片、断流、停止、整段 JSON、长上下文、模型切换、多模态序列化、图片压缩、文本/PDF 解析、附件落盘与删除、推理分片和重新生成；同时验证语音服务状态机、Markdown/复制、输入区交互、宽窗切换、SwiftData 持久化/旧翻译库迁移、历史交互，以及 AI 翻译的模板渲染、Profile 选择、结果解析、失败降级、取消和引擎列表升级。测试使用临时附件目录、内存数据库和模拟网络，不需要真实 API 密钥或麦克风权限。全部用例统一使用 Swift Testing，可通过本地脚本或上面的 `xcodebuild … test` 命令运行。

自动化测试不能替代真实麦克风、系统权限弹窗、Apple 语音服务和指定视觉模型的端到端验收；这些需要在本机授权并配置服务后人工验证。

首次运行会从 GitHub 下载固定版本的 KeyboardShortcuts 2.4.0。开发版只做了本地 ad-hoc 签名，没有发布签名和公证。如果旧的开发版还在运行，先从菜单栏退出再打开新包。

#### 开发凭证与旧版迁移

ad-hoc 签名的 designated requirement 绑定 CDHash；源码或包内容变化后，旧 Keychain ACL 不再信任新包。进程内缓存无法解决新进程的首次读取。本机诊断曾确认旧条目仍绑定 `LightAIBar Dev.app` 的旧 CDHash，Mote 发送时授权未获批准，配置读取失败，请求尚未发到服务端。

- 本地开发版现在把 API 密钥和自定义请求头保存在 `~/Library/Application Support/com.baoxiaopai.LightAIBar.dev/development-credentials/`：目录 `0700`、文件 `0600`，原子写入，拒绝链接和不安全权限，排除系统备份。不放入 app、代码仓库或偏好设置，重新打包无需重新授权。
- **文件未加密，只提供当前 macOS 用户边界的保护，同用户进程可读取；不要存生产密钥。** 这是开发版限定的取舍，不降低正式版 Keychain 的安全级别。自签名证书会引入本机证书/私钥管理和首次授权，不能消除已有旧 ACL 的迁移，因此未采用。
- **开发版不再访问旧 Keychain，也不再提供导入按钮**。旧 ACL 与 CDHash 不参与设置、保存、发送、翻译、重启或重打包后的凭证读取；私有文件不存在就提示需要配置，文件损坏/权限错误则明确报错，不回退到钥匙串。已经保存的私有文件仍兼容。
- 打开「AI 设置」，填写服务地址、模型、新申请的 API 密钥和必要请求头后保存。密钥框留空或擦空表示保留已保存值；只有勾选「移除已保存的密钥」才删除。未填写必需密钥时不报告保存成功；显式删除后会提示需要重新填入才能发送。凭证文件未加密，真实发送仍取决于服务商的 Key、模型、额度与网络状态。
- Profile ID、来源隔离、偏好设置键和 SwiftData 历史库路径均不变；正式版和开发版不会互相导入凭证。

没有 Xcode 时，脚本需要：

- **Swift Playground**（App Store 免费，约 1 GB）：脚本借用其中的 SwiftData、Previews 和 Foundation 宏插件（后者供 `#Predicate` 使用），Command Line Tools 不带这些插件。
- **Command Line Tools 自带的 macOS 26 SDK**：位于 `/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk`。macOS 27 SDK 里 SwiftUI 的 `@State` 改成了宏，快捷键库 KeyboardShortcuts 用到了它，而 Command Line Tools 和 Swift Playground 都没有配套的插件，所以脚本固定使用 26 SDK。以后 Command Line Tools 更新时如果去掉了 26 SDK，这种方式就不能用了，到时需要安装 Xcode。

## 数据位置

| 内容 | 位置 |
| --- | --- |
| 设置 | `~/Library/Preferences/com.baoxiaopai.LightAIBar.plist` |
| 快问与翻译历史 | `~/Library/Application Support/com.baoxiaopai.LightAIBar/default.store` |
| 图片与附件原文/缩略图 | `~/Library/Application Support/com.baoxiaopai.LightAIBar/chat-attachments/<conversationID>/<attachmentID>/` |
| API 密钥 | 钥匙串中的通用密码，服务名 `com.baoxiaopai.LightAIBar.ai-naming` |

开发版的设置和历史把表中的 `com.baoxiaopai.LightAIBar` 换成 `com.baoxiaopai.LightAIBar.dev`；凭证使用上文的开发私有目录，不再写 Keychain。SwiftData 只保存消息和附件引用，不保存图片 base64；删除会话或清空未收藏时同步清理对应附件目录，不影响收藏会话和翻译历史。发送前移除的附件及放弃的新对话草稿也会清理，不删除用户选取的原文件。

内容会发送给当前配置的 AI 服务，包括完整会话、附图与文件提取文本；请勿附加不希望发送给该服务的资料。AISettings 现有偏好设置键与 Keychain service/account 命名保持兼容。

## 文档

- [CHAT_SPEC.md](CHAT_SPEC.md)：快问对话的目标与分阶段实现规格。
- [SPEC.md](SPEC.md)：继承自 LingoBar 的翻译功能规格。

## 致谢与许可

- 基于 yuman 的 [LingoBar](https://github.com/yuman07/LingoBar)。
- 全局快捷键使用 Sindre Sorhus 的 [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts)。

按 [MIT 许可证](LICENSE) 分发，LICENSE 中保留了原作者的版权声明。
