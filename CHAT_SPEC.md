# Mote 快问对话规格说明（CHAT_SPEC）

## 一、定位与目标

Mote 是自用的 macOS 原生菜单栏工具（纯 AppKit + Swift 6，无 WebView），核心包含 **AI 快问快答** 与 **翻译** 两大能力。

「快问」的目标是：**保持菜单栏小工具的轻量与启动速度，同时在直接对话功能上对标 Gemini App**，补齐日常高频刚需能力，不因“轻量”而阉割核心体验。

---

## 二、现状基线

基于当前工作区代码：
- 已支持多 Profile（多服务商 / 多模型配置）、Bearer / `api-key` / 无认证、自定义 Header、`max_completion_tokens` / `max_tokens`、`system` / `developer` / `none`、`streaming` 开关、超时配置、精确 URL 与局域网 HTTP。
- 仍缺失或受限的部分：
  1. 会话界面无法直接快捷切换模型/Profile，且配置变更会清空当前会话。
  2. 仅支持纯文本输入，不支持图片输入与文件附件。
  3. 仅依赖系统听写，无内置麦克风语音输入按钮。
  4. 对话仅存内存，退出或点「新对话」即丢失，无本地会话历史。
  5. 客户端存在人为长度硬限制（单条输入 4,000 字、上下文 6 轮 / 24,000 字截断、单次响应 256 KB 上限）。
  6. 面板宽度固定 `340pt`，对话区为纯文本渲染，缺少基础 Markdown/代码块复制及消息级操作。

---

## 三、功能需求详述

### 1. 会话界面快捷切换模型（Profile）
- 在快问界面工具栏或输入框下方提供紧凑的 **模型/Profile 下拉选择器**，直接列出 `AISettings` 中已保存的全部 Profile（显示名称 + 模型 ID 摘要）。
- 切换 Profile 后**不清空当前对话上下文**，下一轮追问直接使用新选中的模型继续发送。
- 下拉菜单底部保留「管理 API 设置…」入口，点击打开 `AISettingsViewController`。
- 兼容现有 `AISettings` 存储结构与 Keychain 键名，不丢失已有配置。

### 2. 图片输入（视觉多模态）
- **输入方式**：
  - 剪贴板粘贴（`⌘V`）：当焦点在快问输入框且剪贴板含图片（PNG / TIFF / JPEG 等）时，自动作为图片附件加入，不破坏纯文本粘贴。
  - 拖拽图片文件到快问输入区。
  - 点击输入框旁的 `+` / 附件按钮选择图片文件。
- **预览与管理**：
  - 输入框上方展示水平缩略图条，每张图右上角带删除（`×`）按钮，单条消息允许附带多张图（建议上限 6 张）。
- **编码与请求**：
  - 发送前对超大图片按合理长边（如 2048px）与 JPEG/PNG 压缩，避免超过常见代理请求体限制。
  - 按 OpenAI Chat Completions 多模态协议编码：当消息含图片时，`content` 序列化为数组 `[{"type":"text","text":...}, {"type":"image_url","image_url":{"url":"data:image/...;base64,..."}}]`；纯文本消息保持普通字符串 `content` 以兼容不支持数组结构的旧模型。
  - 对话记录气泡中显示已发送图片的缩略图；若服务端返回不支持视觉/图片错误，清晰展示服务端错误摘要。

### 3. 添加文件附件
- **输入方式**：点击 `+` 按钮或拖拽文件到快问输入区，输入框上方以胶囊标签显示 `文件名 + 大小 + ×`。
- **支持格式（纯原生解析，零第三方依赖）**：
  - 常见纯文本与代码/配置文件（`.txt`, `.md`, `.json`, `.yaml`, `.yml`, `.xml`, `.csv`, `.log`, `.swift`, `.py`, `.js`, `.ts`, `.tsx`, `.jsx`, `.go`, `.rs`, `.java`, `.c`, `.cpp`, `.h`, `.sh`, `.sql`, `.html`, `.css` 等）：读取 UTF-8 文本并带上文件名/代码块包裹注入当前用户消息。
  - **PDF（`.pdf`）**：使用 macOS 原生 `PDFKit` 提取各页文本。
- **保护边界**：对无法读取为文本的二进制文件或超大单文件（如 > 20 MB）给出友好提示并拒绝附加，防止卡死主线程或打爆请求体。

### 4. 语音输入（麦克风）
- 输入区提供麦克风开关按钮（空闲 / 录音中两种明确视觉状态，录音中再次点击或按发送即结束录音）。
- **首期采用 macOS 原生方案**：使用 `AVAudioEngine` + `SFSpeechRecognizer` 进行语音转文字，实时将识别结果追加/更新到输入框中（支持中英文，优先跟随系统或自动适配）。
- 在 `Info.plist` 中补充 `NSMicrophoneUsageDescription` 与 `NSSpeechRecognitionUsageDescription`；首次使用时按系统规范申请权限，被拒绝时给出清晰的去系统设置开启的提示，不崩溃。

### 5. 会话历史本地保存（SwiftData）
- **数据模型**：在现有 SwiftData 容器中新增聊天持久化模型（如 `ChatConversation` 与消息存储结构，包含 `id`、`title`、`createdAt`、`updatedAt`、`favoritedAt`、`profileID`、`modelName`、消息列表及本地附件/图片缩略图引用路径）。
  - 图片与附件原文（如需回显）存入 `~/Library/Application Support/<bundleID>/chat-attachments/<conversationID>/`，避免把大 base64 塞进 SQLite 导致数据库膨胀；删除会话时同步清理对应附件目录。
- **自动保存与恢复**：
  - 每轮问答完成后自动保存/更新当前会话（首条用户消息前 30 字自动作为默认标题）。
  - 点击「新对话」开启空白会话，旧会话保留在历史中。
  - App 重启后可从历史中随时恢复任意会话继续追问。
- **历史入口（复用现有「历史」Tab）**：
  - 在「历史」Tab 顶部增加 `快问 | 翻译` 分段切换（默认切到最近使用或「快问」），沿用现有的搜索框、收藏（星标置顶）、单条删除与清空未收藏交互。
  - 点击任意快问历史条目，自动切回「快问」Tab 并加载完整消息继续对话。

### 6. 取消人为对话长度限制
- 移除单条提问 `4,000` 字符的硬限制（仅保留非空校验：无文本且无图片/附件时不可发送）。
- 移除追问固定 `6` 轮和 `24,000` 字符的客户端硬截断，默认携带当前会话完整消息上下文发送，交由所选模型的 Context Window 决定；若服务端返回上下文超限错误，完整透出可读错误原因。
- 将 `AIChatService.maxResponseBytes` 从 `256 KB` 放宽至 `8 MB`（仅作为防止恶意/异常无限流打爆内存的极端安全阈值）。

### 7. 配套阅读与交互体验（对标 Gemini App）
- **面板展开/收起**：快问页工具栏提供「展开/收起」按钮，可在紧凑宽（`340pt`）与舒适宽（`560pt`，对话区高度同步增大）之间一键切换并记忆状态；切换回翻译/历史/设置 Tab 时保持各自合适布局。
- **基础 Markdown 与代码块**：对话区支持标题、加粗、斜体、列表、行内代码、围栏代码块（等宽字体 + 区分背景色），并提供代码块或单条回答复制。
- **消息级操作**：支持重新生成最后一条回答、复制任意单条回答；若模型返回 `reasoning_content`（如 DeepSeek-R1 / Thinking 模型），在正文前以弱化样式或可折叠区块展示思考内容，避免思考阶段长时间空白。

---

## 四、分阶段实施规划

为保证每个阶段独立可编译、可测试、低风险，按 3 个 Phase 串行推进：

### Phase 1：对话核心打底（快捷切模型 + 取消长度限制 + 会话历史持久化）
- **范围**：
  1. 会话界面快捷切换模型/Profile（切换不丢当前上下文）。
  2. 取消 4,000 字输入限制、6 轮 / 24,000 字截断，放宽响应上限至 8 MB。
  3. SwiftData 会话持久化 + 复用「历史」Tab 增加 `快问 | 翻译` 切换（搜索、收藏、删除、点击恢复继续聊）。
  4. 顺手清理 `Info.plist` 中 `NSExceptionDomains` 里无效的 IP/CIDR 条目（保留 `NSAllowsLocalNetworking = true` 与 `ts.net`）。
- **验收**：
  - `python3 scripts/build-local.py --test` 全部通过（补充会话持久化、无长度截断、切换模型保留上下文的单元测试）。
  - `python3 scripts/build-local.py --package` 成功打包。

### Phase 2：多模态输入（图片输入 + 文件附件）
- **范围**：
  1. 扩展 `ChatMessage` 支持纯文本与多模态内容块（向后兼容旧消息与纯文本模型）。
  2. 支持 `⌘V` 粘贴图片、拖拽、文件选择添加图片（压缩 + 缩略图条 + 对话气泡展示）。
  3. 支持添加文本/代码/PDF（`PDFKit`）附件，胶囊标签展示与删除，超大/不支持文件提示。
  4. 附件落盘到 `chat-attachments/` 并随会话删除清理。
- **验收**：
  - `python3 scripts/build-local.py --test` 全部通过（补充多模态 JSON 序列化、PDF/文本解析、附件清理单测）。
  - `python3 scripts/build-local.py --package` 成功打包。

### Phase 3：语音输入与阅读体验升级
- **范围**：
  1. 接入 `AVAudioEngine` + `SFSpeechRecognizer` 实现麦克风语音输入与权限提示。
  2. 快问页增加「展开/收起」宽窗切换（`340pt` ↔ `560pt`）。
  3. 基础 Markdown / 代码块渲染、推理模型 `reasoning_content` 展示、以及最后一条回答「重新生成」。
- **验收**：
  - `python3 scripts/build-local.py --test` 全部通过。
  - `python3 scripts/build-local.py --package` 成功打包。

---

## 五、全局工程约束

- **技术栈**：纯 Swift 6（严格并发检查）+ AppKit + SwiftData，禁止引入 WebView 或第三方依赖。
- 为保持**数据兼容**，保留 `AISettings` 的 UserDefaults 键名、凭证 account 格式和已有 `TranslationRecord` 记录。正式版使用钥匙串服务 `com.baoxiaopai.Mote.ai-naming`，本地开发版使用 `com.baoxiaopai.Mote.dev` 数据目录下的私有凭证文件。
- **构建与测试**：每次改动需同步维护 `Mote.xcodeproj/project.pbxproj` 与 `Mote/Localizable.xcstrings`（中英文），并通过 `python3 scripts/build-local.py --test` 验证。
