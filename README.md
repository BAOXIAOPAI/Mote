<div align="center">
  <img src="screenshots/icon.png" width="96" height="96" alt="Mote App Icon" />
  <h1>Mote</h1>
  <p><strong>常驻 macOS 菜单栏的轻量级 AI 快问与多引擎翻译助手</strong></p>
  <p>
    纯 AppKit 原生构建 · Swift 6 严格并发 · 流式对话与思考过程折叠 · 多模态图片/文件 · 多引擎离线/AI 翻译
  </p>
  <p>
    <img src="https://img.shields.io/badge/macOS-15%2B-000000?style=flat-square&logo=apple" alt="macOS 15+" />
    <img src="https://img.shields.io/badge/Arch-Apple%20Silicon-0A84FF?style=flat-square" alt="Apple Silicon" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
    <img src="https://img.shields.io/badge/License-MIT-34C759?style=flat-square" alt="MIT License" />
  </p>
  <p>
    <a href="#界面预览">界面预览</a> ·
    <a href="#核心特性">核心特性</a> ·
    <a href="#配置-ai-翻译">配置 AI 翻译</a> ·
    <a href="#从源码构建">从源码构建</a> ·
    <a href="#数据与隐私">数据与隐私</a>
  </p>
</div>

---

**Mote** 基于 [LingoBar](https://github.com/yuman07/LingoBar) 演化而来，保留了轻量便捷的菜单栏翻译体验，并围绕「高频快问」重新打磨了交互、原生 Markdown 渲染、多模态附件、语音转写与本地历史管理。Mote 与原项目使用独立的应用名、Bundle ID 和数据目录，可同时安装、互不影响。

## 为什么做 Mote

市面上的 AI 客户端与 Agent 工具越来越臃肿，大多围绕重型开发项目、工作区和复杂工作流设计；而日常里很大一部分需求只是**「随口一问」**——查个报错、贴张截图、润色或翻译一段话。为了这类高频微需求专门切回浏览器开网页，或者拉起一个笨重的 Agent 窗口，打断感太强。

**Mote** 想做的是一个**即问即走、轻量、高度自定义**的 macOS 菜单栏托盘：全局快捷键随手唤起，自由配置任意兼容 OpenAI 的模型、端点与 Prompt，问完即走回到手头的工作，不抢焦点、不绑生态。

## 界面预览

<table>
  <tr>
    <td align="center" width="33%">
      <img src="screenshots/chat-preview.png" alt="Mote 快问界面" /><br />
      <sub><b>快问 (Chat)</b> · 原生 Markdown 与代码高亮</sub>
    </td>
    <td align="center" width="33%">
      <img src="screenshots/translate-preview.png" alt="Mote 翻译界面" /><br />
      <sub><b>翻译 (Translate)</b> · 多引擎自动降级</sub>
    </td>
    <td align="center" width="33%">
      <img src="screenshots/history-preview.png" alt="Mote 历史记录界面" /><br />
      <sub><b>历史 (History)</b> · 搜索、收藏与恢复追问</sub>
    </td>
  </tr>
</table>

## 核心特性

### 💬 快问（Quick Ask）
- **菜单栏即开即用**：接入任意兼容 OpenAI Chat Completions 的服务，支持流式逐段输出与整段 JSON 返回；生成中可随时停止并保留原问题，追问自动附带完整上下文。
- **多 Profile 随时切换**：在会话工具栏即可切换已保存的配置或模型，同时保留当前对话上下文；支持 HTTPS、本机免密钥服务，以及显式开启的局域网 / Tailscale HTTP 地址。
- **原生阅读体验**：支持标题、加粗、斜体、列表与行内代码。标明语言的围栏代码块在流式输出时即可显示语法高亮，配色跟随系统深浅模式。右键可复制整块代码或单条回答。服务端返回的 `reasoning_content` 会以可折叠容器弱化呈现并保存在本地。
- **灵活窗口尺寸**：支持在 `340pt` 与 `560pt` 宽度间一键展开/收起并记忆状态；清空对话后窗口自动收回紧凑高度。支持回车或 `⌘Return` 发送、`Shift+Return` 换行，以及重新生成最后一条回答。

### 📎 多模态图片、文件与语音
- **图片与文档**：支持 `⌘V` 粘贴截图、拖放文件或点击 `+` 选择。单条消息最多附加 6 张图片（长边自动降采样至 2048 px）；支持 UTF-8 文本、代码、配置文件与原生 PDF 文本提取（单文件上限 20 MiB，不做扫描件 OCR）。
- **按需序列化**：纯文本请求保持字符串格式，仅在附带图片时使用 OpenAI 多模态数组；文本与 PDF 内容自动携带文件名注入上下文。
- **原生语音输入**：点击麦克风即可开始/结束实时语音转写为可编辑文本（基于 Apple 原生语音识别，仅将转写后的文字发送给 AI 服务）。

### 🌐 多引擎翻译与历史管理
- **三引擎自动降级**：内置 **Apple**（本机离线）、**Google**（免密钥端点）与 **AI 翻译**（默认关闭），支持拖拽调整优先级，仅按顺序尝试已勾选引擎，失败或超时自动切换下一个。
- **统一历史记录**：在同一页面切换查看快问会话与翻译记录，支持关键词搜索、星标收藏、删除与一键回填恢复（翻译历史最多保留 500 条，收藏不计入上限）。
- **原生细节**：全局快捷键唤起（默认 `⌥⌘T`）、开机启动、跟随系统深浅色、中英文界面自动适配。

## 配置 AI 翻译

1. **配置服务 Profile**：在「设置 → AI 设置」中添加并保存兼容 OpenAI Chat Completions 的配置（地址、模型、鉴权、请求头等），AI 翻译会直接复用，无需重复填写密钥。
2. **绑定翻译模型**：在翻译引擎列表中点击 **AI → 配置…**。默认「跟随当前快问模型」，也可单独固定一个更轻快的 Profile（不影响快问当前选中的模型，支持独立超时设置，默认 120 秒）。
3. **自定义 Prompt（可选）**：支持通过 `{{sourceLang}}`、`{{targetLang}}` 与 `{{text}}`（必须出现一次）自定义翻译模板，可随时「恢复默认」。设计参考了 [Zotero PDF Translate 的 GPT 翻译](https://github.com/windingwind/zotero-pdf-translate)。
4. **启用与排序**：勾选 **AI** 引擎并拖拽到目标优先级即可生效；仅当实际轮到 AI 引擎时才发送当前原文与翻译指令，不会附带快问历史或附件。

## 从源码构建

### 方式一：使用 Xcode（推荐用于正式构建）

若 `xcode-select -p` 指向 Command Line Tools，请先切换至 Xcode：

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

用 Xcode 打开 `Mote.xcodeproj`，选择 `Mote` scheme 后按 `⌘R` 运行；或使用命令行：

```bash
# 构建并运行
xcodebuild -project Mote.xcodeproj -scheme Mote -configuration Debug -derivedDataPath build build
open build/Build/Products/Debug/Mote.app

# 运行全部 Swift Testing 单元测试
xcodebuild -project Mote.xcodeproj -scheme Mote -derivedDataPath build test
```

### 方式二：无 Xcode 本地开发版（`scripts/build-local.py`）

仅需安装 Command Line Tools 与免费版 [Swift Playground](https://apps.apple.com/app/swift-playground/id1496833156)（提供宏插件），即可通过 SwiftPM 编译测试并打包独立的本地开发版 `work/Mote Dev.app`：

```bash
python3 scripts/build-local.py --test      # 编译并运行全部单元测试（模拟网络，无需真实密钥）
python3 scripts/build-local.py --package   # 构建并打包独立的 Mote Dev.app
open "work/Mote Dev.app"
```

<details>
<summary>展开查看：本地开发版环境要求、测试覆盖与凭证隔离说明</summary>

1. **环境依赖**：脚本需要 **Swift Playground**（借用其中的 `SwiftData`、`Previews` 和 `Foundation` 宏插件）以及 Command Line Tools 自带的 **macOS 26 SDK**（`/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk`）。首次运行会自动拉取固定版本的 `KeyboardShortcuts 2.4.0`。
2. **测试覆盖**：单元测试基于 Swift Testing，使用内存 SwiftData 数据库、临时附件目录与模拟网络响应，覆盖快问流式分片/断流/停止/长上下文/多模态/图片压缩/PDF 解析/推理分片、语音状态机、Markdown 与代码复制、宽窗自适应、AI 翻译模板与降级等全部核心路径。
3. **开发版凭证隔离**：开发版使用独立的 Bundle ID（`com.baoxiaopai.Mote.dev`），由于 ad-hoc 签名在每次重打包后 CDHash 会变化，旧 Keychain ACL 不再信任新包，因此开发版将 API 密钥与自定义请求头保存至用户私有目录 `~/Library/Application Support/com.baoxiaopai.Mote.dev/development-credentials/`（目录 `0700`、文件 `0600`、原子写入并排除系统备份），不再访问钥匙串，重打包后无需重新输入密码授权。**注意**：开发凭证文件未加密，仅受当前 macOS 用户边界保护，请勿在开发版存入生产密钥；Xcode 正式版仍使用 macOS 钥匙串。

</details>

## 数据与隐私

- **正式版凭证**通过 macOS 钥匙串通用密码安全存储；**对话内容、附图与提取的文本**仅发送给你自己配置的 AI 服务，本机历史保存于本地 SwiftData 数据库，删除会话或清空未收藏记录时同步清理对应附件目录。

<details>
<summary>展开查看：本机数据与配置文件路径</summary>

正式版的 Bundle ID 为 `com.baoxiaopai.Mote`。开发版的偏好设置、历史和附件路径使用独立的 Bundle ID `com.baoxiaopai.Mote.dev`。

| 内容 | 正式版存储位置 |
| --- | --- |
| 偏好设置 | `~/Library/Preferences/com.baoxiaopai.Mote.plist` |
| 快问与翻译历史 | `~/Library/Application Support/com.baoxiaopai.Mote/default.store` |
| 聊天图片与附件缓存 | `~/Library/Application Support/com.baoxiaopai.Mote/chat-attachments/<conversationID>/<attachmentID>/` |
| API 密钥 | 钥匙串通用密码，服务名 `com.baoxiaopai.Mote.ai-naming`（开发版见上文私有目录） |

</details>

## 相关文档

- [CHAT_SPEC.md](CHAT_SPEC.md)：快问对话的设计目标与分阶段实现规格
- [SPEC.md](SPEC.md)：继承自 LingoBar 的翻译功能规格

## 致谢与协议

- 基于 [yuman07/LingoBar](https://github.com/yuman07/LingoBar) 二次开发与演进
- 全局快捷键功能使用 [sindresorhus/KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts)
- AI 翻译 Prompt 配置方式参考 [windingwind/zotero-pdf-translate](https://github.com/windingwind/zotero-pdf-translate)

本项目基于 [MIT License](LICENSE) 开源，LICENSE 中保留了原作者的版权声明。
