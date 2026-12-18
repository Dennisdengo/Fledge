<p align="center">
  <img src="Resources/BrandMark.png" width="96" alt="初羽 Fledge" />
</p>

<h1 align="center">初羽 Fledge</h1>

<p align="center">
  <b>面向国产大模型的 macOS 桌面 AI 助手</b><br/>
  说一句话，它看见屏幕、规划步骤，然后替你操作 Mac
</p>

<p align="center">
  <a href="https://github.com/Dennisdengo/Fledge/blob/main/LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20%C2%B7%20arm64-black" alt="macOS 14+ arm64" />
  <img src="https://img.shields.io/badge/Swift-5.9-orange" alt="Swift 5.9" />
  <img src="https://img.shields.io/badge/version-1.2.4%20(build%2016)-success" alt="Version 1.2.4 (build 16)" />
</p>

<p align="center">简体中文 | <a href="README.en.md">English</a></p>

![初羽 Fledge 控制台](docs/screenshots/console-zh.jpg)

**初羽（Fledge）** 是一款开源的 macOS 菜单栏桌面 AI 助手：用一句自然语言下达指令，它会读取当前屏幕（截图或可交互元素摘要）、规划操作步骤，并一步步点击、输入、拖拽、滚动来完成任务，再把每一步的执行结果回传给模型继续规划，直到任务完成。

- **已开源**：本项目以 **MIT License** 开源，源码、构建脚本、自测与安装包全部公开，欢迎使用与贡献。
- **基于 Freefall 二次国产化开发**：本项目基于开源桌面代理项目 [**Freefall**](https://github.com/walidboulanouar/freefall)（MIT License，Copyright © 2026 Freefall contributors）二次开发，并做了系统性的**国产化重构与增强**——使用 Swift / SwiftUI 原生重写为 macOS 应用，围绕国内用户、国产大模型、国内网络环境与中文习惯重新设计了模型接入、界面、语音、安全与隐私体系（详见 [国产化特性](#国产化特性)）。
- **经实际测试可用**：在授予必要权限并切换到驱动模式后，初羽已在真实 macOS 环境中**实际测试并成功完成发送邮件、发送微信消息**等日常桌面操作；发送、删除、支付等敏感动作会按安全策略弹出确认，由用户确认后才会执行。

> 本项目为独立二次开发作品，并非 Freefall 官方产物，与原项目作者、DeepSeek 及各模型/应用厂商均无隶属或背书关系。

---

## 目录

- [国产化特性](#国产化特性)
- [主要功能](#主要功能)
- [安装与快速开始](#安装与快速开始)
- [配置要求](#配置要求)
- [使用方式](#使用方式)
- [从源码构建](#从源码构建)
- [参与贡献](#参与贡献)
- [注意事项与已知限制](#注意事项与已知限制)
- [开源协议与致谢](#开源协议与致谢)

---

## 国产化特性

相比 Freefall 原项目默认面向海外模型与英文环境的设计，初羽面向中文用户和国产大模型做了完整改造：

| 维度 | 国产化改造 |
| --- | --- |
| **国产大模型统一入口** | 内置 **DeepSeek（默认）**、通义千问、月之暗面 Kimi、智谱 GLM、硅基流动、豆包·火山方舟、Ollama 本地与任意 OpenAI 兼容接口预设。只需填写一次 **接口地址 + API Key**，应用自动调用 `GET /models` 识别可用模型，去重并过滤非对话模型后汇总到同一个下拉菜单，选择即生效。 |
| **DeepSeek 优先适配** | 默认服务商与接口地址即 DeepSeek（`https://api.deepseek.com/v1`），自动识别 `deepseek-chat`、`deepseek-reasoner` 等模型；针对 DeepSeek 纯文本模型不上传截图，而是把前台窗口的可交互元素文本摘要发给模型，依然能准确定位控件；API Key 只存 macOS 系统钥匙串。 |
| **全中文体验** | 界面、系统提示词、命令语法、权限引导、报错与诊断信息全中英双语，可一键即时切换（简体中文 / English）；支持中文指令动词与全角/半角、大小写、空白规范化。 |
| **本地开源语音** | 默认使用本地推理的开源语音模型（**Kokoro-82M** 自然语音合成 + **sherpa-onnx 流式 Zipformer** 中英识别），录音不保存、不上传，完全离线；也支持切换为系统语音回退。 |
| **国内镜像加速** | 语音运行环境安装脚本 `scripts/setup_voice.py` 默认使用 `hf-mirror.com` 模型镜像与阿里云 PyPI 镜像，并支持环境变量覆盖。 |
| **数据本地化** | 无账号、无遥测、无云同步；设置、历史记录、上下文记忆均保存在本机 `UserDefaults`，密钥只保存在系统钥匙串；提供隐私模式、按需摄像头、清空全部数据与本地诊断包。 |
| **国产环境可用** | 内置离线演示模型（`fledge-demo`），没有 API Key、不联网也能体验完整的任务规划与预演流程。 |

---

## 主要功能

- **看见屏幕并执行**：视觉模型可读取当前屏幕截图（默认 1280 px JPEG，可调压缩率与最大边长）；纯文本模型则接收前台应用可交互元素摘要（按钮/链接/输入框，最多约 50 项）。按文本定位控件采用「辅助功能精确文本 → 规范化相等 → 前缀/包含 → Vision OCR 回退」分层匹配，找不到时明确报错，绝不盲目点击。
- **自然语言指令 → 桌面动作**：支持 `click / doubleclick / rightclick / move / drag / type / press / scroll / open / wait / say / done / ask`，中英文动词均可解析；多轮「执行 → 回传每步结果与最新截图/摘要 → 重新规划」循环直到完成，不设步数上限，可随时手动停止。
- **实际可完成的操作**：经实际测试，可实现**发送邮件、发送微信消息**，也适用于浏览器检索与总结、填写表单、整理文件、在各类桌面应用中执行例行操作等（能否完成取决于目标应用界面与登录状态）。
- **四种运行模式**：

  | 模式 | 是否真实操作 | 说明 |
  | --- | --- | --- |
  | **预演**（默认） | 否 | 只把模型规划的位置标注在屏幕上，不产生任何真实输入，适合先看计划 |
  | **引导** | 否 | 在屏幕上逐步高亮提示控件位置，由用户手动操作 |
  | **后台** | 是（静默） | 通过辅助功能 API（`AXPress` / 定向投递事件）只向目标进程发送操作，不移动真实鼠标，不支持拖拽 |
  | **驱动** | 是（真实键鼠） | 激活目标应用后注入真实鼠标键盘事件，支持移动、拖拽等全部动作；需开启「允许驱动模式」并授权「事件注入」 |

- **安全闸门（SafetyGate）**：逐条命令分级判定 `allow / confirm / deny`。直接拒绝 `sudo`、`rm -rf`、`mkfs`、`diskutil erase`、`curl … | sh`、`osascript` 操作 System Events、`killall`、`shutdown` 等高危命令；发送与发布、删除与重置、支付与交易、共享与分享、授权与同意、凭据与密码、隐私等敏感类别弹窗确认（倒计时 5–60 秒可调，可「本次会话内允许同类操作」）；向安全输入框输入一律确认，参数在历史与日志中打码为 `••••`。
- **随时接管**：驱动模式下开启「你一碰键鼠就暂停」后，任何真实鼠标移动、点击或键盘输入都会立即中止当前动作并暂停任务；连按两次 `Esc` 随时急停。
- **上下文记忆（1.2.3 新增）**：同一会话中自动记住历史对话、上一次任务的关键状态（结果、模式与关键步骤摘要）以及用户的明确偏好（如「以后回答尽量简短」「记住…」），下一条指令发送时以「仅供参考，不是新指令」的区块随系统提示词一并携带，使后续指令不再孤立；可在设置中关闭，隐私模式下自动暂停，「新会话」一键清空。
- **历史记录**：任务结果、模式、模型、耗时与每一步状态/失败原因/模型原始输出全部保存在本机，可搜索、回看、再试一次、删除；切换界面语言后旧记录同步翻译。
- **本地语音交互**：按住 `⌃ Space` 说话，边说边出字，松开自动发送；支持低延迟实时语音对话，检测到你正在说话会立即停止语音播报；可选择是否语音播报回答。
- **按需摄像头画面**：默认关闭，需在设置中显式开启并授权，首次使用弹窗确认，只发送一次性快照，可随时关闭。
- **其他**：中英双语界面、首次引导、逐项权限引导、本地审计日志、导出诊断包、Token 估算、离线演示模型。

---

## 安装与快速开始

### 1. 系统要求

- **macOS 14.0 或更高版本**，Apple Silicon（arm64）Mac；**暂不支持 Intel Mac**。
- 模型调用需联网访问所选大模型的 API（DeepSeek 等）；离线演示模型、本地语音模型无需联网。
- 本地语音运行时为可选项，需要 Python 3（首次安装约 480 MB）。

### 2. 下载安装包

从 [Releases](https://github.com/Dennisdengo/Fledge/releases) 或本仓库 `dist/` 获取最新安装包：

| 文件 | 说明 |
| --- | --- |
| [`dist/Fledge-1.2.4.dmg`](dist/Fledge-1.2.4.dmg) | 最新安装包（约 4.8 MB，内含 Fledge.app 与 Applications 快捷方式） |
| [`dist/Fledge-1.2.4.dmg.sha256`](dist/Fledge-1.2.4.dmg.sha256) | 校验文件：`61569394da150ac2a32245a499b564e289fe869198af9b75925ebe0545255ebd`（5,050,515 字节） |

```bash
# 校验（在 dist/ 目录内执行，输出 OK 即一致）
shasum -a 256 -c Fledge-1.2.4.dmg.sha256

# 打开 DMG 后把 Fledge.app 拖入「应用程序」
open Fledge-1.2.4.dmg
```

首次打开说明：本项目使用本地签名，**未经过 Apple 公证**，首次打开如提示「无法验证开发者」或「已损坏」：

- 在「应用程序」中 **右键 → 打开**，或到「系统设置 › 隐私与安全性」点击「仍要打开」；或
- 在终端执行：`xattr -dr com.apple.quarantine /Applications/Fledge.app`

> **安装包图标说明**：DMG 卷、安装窗口与 `Fledge.app` 均内置品牌图标；Finder 为 `.dmg` 文件本身显示的自定义图标保存在 macOS 扩展属性（`FinderInfo` + `ResourceFork`）中，Git 克隆与网页下载不会携带这些属性。若 `dist/` 中的安装包在 Finder 里显示为通用白色图标，在仓库目录执行一次 `bash scripts/set_dmg_icon.sh dist/Fledge-1.2.4.dmg` 即可恢复品牌图标（仅写扩展属性，不改变文件内容与 SHA-256）；重新运行 `bash scripts/make_dmg.sh` 时也会自动应用并校验。

### 3. 配置国产大模型（以 DeepSeek 为例）

1. 启动初羽（菜单栏出现羽毛图标），按首次引导依次完成模型配置、权限与练习；也可随时打开 **设置 › 模型与接口**。
2. 在「国产大模型」下拉中选择 **DeepSeek**，接口地址自动填入 `https://api.deepseek.com/v1`。
3. 到 [platform.deepseek.com](https://platform.deepseek.com/) › API keys 创建一个 Key（形如 `sk-…`）并粘贴到 API Key 输入框。
4. 应用会自动调用 `GET {接口地址}/models` 识别可用模型（通常为 `deepseek-chat`、`deepseek-reasoner`），汇总到同行右侧的模型下拉菜单，选中即生效；识别失败、Key 无效、无可用模型等情况均有明确中文提示，可点「重新识别」。
5. 没有 API Key 时，可点击入口底部的「没有 API Key？先用离线演示模型体验（仅预演）」体验完整流程。

**其他国产服务商**（直接填入统一入口即可，无需分别配置）：

| 服务商 | 接口地址 | 典型模型（自动识别） | 视觉（看图） |
| --- | --- | --- | --- |
| **DeepSeek（默认，推荐）** | `https://api.deepseek.com/v1` | `deepseek-chat`、`deepseek-reasoner` | 否（用可交互元素摘要） |
| 通义千问 | `https://dashscope.aliyuncs.com/compatible-mode/v1` | `qwen-plus`、`qwen-max`、`qwen-vl-max` | 是 |
| 月之暗面 Kimi | `https://api.moonshot.cn/v1` | `moonshot-v1-8k`、`kimi-latest` | 是 |
| 智谱开放平台 GLM | `https://open.bigmodel.cn/api/paas/v4` | `glm-4-flash`、`glm-4-plus`、`glm-4v-plus` | 是 |
| 硅基流动 SiliconFlow | `https://api.siliconflow.cn/v1` | `deepseek-ai/DeepSeek-V3`、`Qwen/Qwen2.5-VL-72B-Instruct` | 是 |
| 豆包·火山方舟 | `https://ark.cn-beijing.volces.com/api/v3` | `doubao-1.5-pro-32k` 等（需填推理接入点 ID） | 是 |
| Ollama 本地 | `http://127.0.0.1:11434/v1` | 本机已拉取模型 | 按模型 |
| 任意 OpenAI 兼容接口 | 任意兼容地址 | 自动识别 | 按模型名判断 |

> API Key **只保存在 macOS 系统钥匙串**（service `com.fledge.app`），不会写入任何配置文件或上传。

### 4. 可选：安装本地离线语音

本地语音模型不随安装包分发，需要时在克隆仓库后执行一次：

```bash
python3 scripts/setup_voice.py
```

脚本会在 `~/Library/Application Support/Fledge/Voice/` 下创建私有 Python 环境并下载 Kokoro-82M 语音合成与流式 Zipformer 中英识别模型（约 420–480 MB）。未安装时可在「设置 › 语音 › 语音引擎」切换到系统语音回退。

---

## 配置要求

### 系统权限

首次使用请按应用内「权限引导」逐项授权（系统设置 › 隐私与安全性）。授权后个别权限需要按提示**重启应用**生效。

| 权限 | 是否必需 | 用途与开启位置 |
| --- | --- | --- |
| **辅助功能**（Accessibility） | 必需 | 读取前台窗口控件（可交互元素摘要、按文本定位控件）并执行后台模式操作、全局快捷键。系统设置 › 隐私与安全性 › 辅助功能（macOS 27 显示为「系统与 App 保护覆盖」）。 |
| **事件注入**（Event Posting） | 驱动模式必需 | 向系统事件流注入真实鼠标/键盘事件。macOS 27 的授权分为「允许系统与 App 保护覆盖」与「控制整台 Mac 和所有 App」两个开关，**两个都必须打开**，否则驱动模式无法生效。 |
| **屏幕录制** | 看图/OCR 必需 | 截取当前屏幕供模型理解界面，及 Vision OCR 回退定位。系统设置 › 隐私与安全性 › 屏幕录制。 |
| **麦克风** | 语音输入时必需 | 按住说话与实时语音对话；录音不保存、不上传。 |
| **语音识别** | 使用系统语音回退时必需 | 仅切换为系统语音引擎时需要；默认本地语音不需要。 |
| **摄像头** | 可选（默认关闭） | 仅在「设置 › 隐私」打开「按需拍摄摄像头画面」并授权后，用于识别用户展示的物品。 |

### 运行环境

| 项目 | 要求 |
| --- | --- |
| 操作系统 | macOS 14.0+，arm64（Apple Silicon） |
| 模型 API | 任意 OpenAI 兼容 `/chat/completions` 接口（推荐 DeepSeek）；Key 由用户自行申请并承担相应费用 |
| 本地语音（可选） | Python 3；磁盘约 500 MB |
| 源码构建（可选） | Xcode Command Line Tools（`swiftc` 5.9+）；Python 3（生成图标/发布检查辅助）；无任何第三方 Swift 依赖 |

---

## 使用方式

### 基本流程

1. **发起任务**：点击菜单栏羽毛图标打开面板，或打开主窗口「控制台」；在输入框输入中文指令回车，或按住 `⌃ Space` 说话（松开自动发送）。
2. **确认模式**：默认「预演」只做标注、不操作电脑。首次建议先用预演查看模型规划的步骤；确认可靠后，到 **设置 › 安全** 打开「允许驱动模式」，再在面板的模式选择中切到「后台」或「驱动」。
3. **审阅确认**：遇到发送、删除、支付等敏感动作时弹出确认面板，倒计时结束或手动选择「允许 / 拒绝」；可勾选「本次会话内允许同类操作」。
4. **查看结果**：任务结束后回答显示在控制台/面板（可选语音播报），每一步的执行结果、耗时与失败原因可在「历史记录」中回看；可随时点停止按钮或连按两次 `Esc` 急停。

### 指令示例

```text
# 预演模式下先看规划（不会真的发送）
帮我打开邮件客户端，给 example@example.com 写一封主题为「本周工作周报」的邮件并发送

# 在微信中发送消息（需已登录 macOS 版微信，驱动模式下实测可用）
打开微信，给文件传输助手发送消息：下午三点开会，请准时参加

# 浏览器检索并总结
在浏览器里搜索「东阳明天天气」，把结果用三句话总结给我
```

> 以上为自然语言指令示例，具体执行步骤由大模型根据当前屏幕实时规划；「发送邮件」「发送微信消息」已在本机实际测试通过，但实际效果取决于你的应用版本、登录状态与网络情况。

### 默认快捷键

| 操作 | 默认按键 | 说明 |
| --- | --- | --- |
| 按住说话 | `⌃ Space`（Control + 空格） | 可在「设置 › 快捷键」录制修改，支持 `⌥ Space`、`⌃⌥ Space` 等 |
| 急停 | 连按两次 `Esc` | 随时中止当前任务，可自定义 |
| 暂停/接管 | 真实移动或点击鼠标 | 驱动模式下开启「你一碰键鼠就暂停」后生效 |

---

## 从源码构建

需要 macOS 14+、Xcode Command Line Tools（`xcode-select --install`，无需完整 Xcode）与 Python 3；项目**没有任何第三方 Swift 依赖**，只使用系统框架（SwiftUI、AppKit、ScreenCaptureKit、AVFoundation、Speech、Vision、CoreGraphics、ApplicationServices、Security 等）。

```bash
git clone https://github.com/Dennisdengo/Fledge.git
cd Fledge

# 一键编译 + 7 项静态发布检查 + 内置自测（默认运行，可用 --no-selftest 跳过）
bash scripts/build_app.sh

# 仅运行测试：启动模拟 LLM（scripts/mock_llm.py）执行全部自测（基线 530 项）
bash scripts/test.sh

# 打包 DMG（读取 scripts/version.sh 生成 dist/Fledge-<version>.dmg 与 .sha256）
bash scripts/make_dmg.sh

# 运行构建产物
open .build/Fledge.app

# 可选：安装本地离线语音运行时
python3 scripts/setup_voice.py
```

- **版本单一来源**：`scripts/version.sh`（`FLEDGE_VERSION` / `FLEDGE_BUILD`），构建与打包脚本共用；改版本只需修改这一个文件。
- **自测无需联网与 Key**：`scripts/test.sh` 会启动本地 mock LLM，覆盖指令解析、安全闸门、多轮引擎循环、图像预算、统一模型入口、上下文记忆、确认流程、本地语音回环等 **530 项**断言（未安装本地语音运行时时 523 项通过、7 项跳过，仍视为通过）。
- **完整工程文档**：模块架构、完整命令语法、提示词与 Token 估算、安全规则明细、逐版本变更等详见 [`docs/DEVELOPMENT.zh-CN.md`](docs/DEVELOPMENT.zh-CN.md)（中文）/ [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md)（English）以及 [`CHANGELOG.md`](CHANGELOG.md)。

### 项目结构

```text
Fledge/
├── README.md / README.en.md     中文 / 英文说明
├── LICENSE                      MIT 许可证（含 Freefall 原始版权与二次开发声明）
├── CONTRIBUTING.md              贡献指南
├── CHANGELOG.md                 版本变更记录
├── Sources/Fledge/
│   ├── App/                     AppDelegate、AppModel（状态机）、HotkeyMonitor、AppMainMenu
│   ├── Core/                    AgentEngine（多轮规划执行）、LLMClient（SSE 流式）、CommandParser、
│   │                            SafetyGate、InputController、TextLocator + VisionOCR、ScreenCapture +
│   │                            AccessibilityContext、PermissionManager、SettingsStore、ConversationMemory、
│   │                            LocalVoice / SpeechManager / VoiceSpeaker、Providers、Localization、Diagnostics、AuditLog 等
│   ├── UI/                      PopoverView、ConsoleView、SettingsView、OnboardingView、PermissionGuideView、
│   │                            HistoryView、SharedViews、CameraViews、Theme
│   └── Support/                 main、SelfTest、Bench、MouseCheck、VoiceCheck、Utilities
├── Resources/                   Info.plist、Fledge.icns、BrandMark 等品牌资源、中英本地化字符串、图标源图
├── scripts/                     build_app.sh、test.sh、make_dmg.sh、version.sh、mock_llm.py、
│                                setup_voice.py、voice_service.py、sign_app.sh、bench.sh、make_icon.py、set_dmg_icon.sh
├── docs/                        screenshots/ 界面截图；DEVELOPMENT*.md 完整工程文档
├── dist/                        最新安装包 Fledge-1.2.4.dmg 与 SHA-256 校验文件
└── .build/                      编译产物（不纳入版本控制）
```

---

## 参与贡献

欢迎通过 [Issues](https://github.com/Dennisdengo/Fledge/issues) 反馈问题、提出建议，或提交 Pull Request。详细流程与代码约定见 [`CONTRIBUTING.md`](CONTRIBUTING.md)，核心要求：

1. Fork 本仓库并从 `main` 创建特性分支（如 `feat/provider-xxx`、`fix/...`）。
2. 修改后本地运行 `bash scripts/build_app.sh`（或至少 `bash scripts/test.sh --selftest-only`），确保 **全部静态检查与 530 项自测通过**。
3. 新增或修改行为时同步补充 `Sources/Fledge/Support/SelfTest.swift` 中的断言；需要新的模拟响应时在 `scripts/mock_llm.py` 增加场景。
4. 新增界面文案请使用 `L("中文", "English")` 同时提供中英文；新增模型服务商可在 `Sources/Fledge/Core/Providers.swift` 的 `ProviderCatalog` 增加一条 `ProviderPreset`。
5. 保持「零第三方 Swift 依赖」与「数据仅存本机」的原则，不在代码与文档中提交密钥、个人数据或系统路径。

---

## 注意事项与已知限制

- **默认安全**：初始模式为「预演」，不会真实操作电脑。「驱动」模式会接管真实鼠标键盘，首次使用请先在预演中确认步骤，并逐项阅读敏感操作确认面板。
- **模型可能出错**：大模型生成的规划与操作不保证正确，请对执行过程保持关注，尤其是发送邮件/消息、删除、支付等不可撤销操作；由此产生的后果由使用者自行承担。
- **权限完整性**：驱动模式需要「辅助功能」与「事件注入」（macOS 27 下两个开关都开）同时授权；缺少屏幕录制权限时只能依据屏幕上下文与辅助功能文本工作，无法截图与 OCR。
- **纯文本模型 vs 视觉模型**：DeepSeek 等纯文本模型看不到屏幕截图，只能依据可交互元素文本摘要规划，复杂图标、画布、位置类操作建议切换到带视觉能力的国产模型（如 `qwen-vl-max`、`kimi-latest`、`glm-4v-plus`、`doubao-1.5-vision-pro` 或本地视觉模型）。
- **输入与剪贴板**：`type` 通过剪贴板粘贴（`⌘V`，随后恢复原剪贴板内容）兼容中文输入法；若目标应用禁止粘贴（密码框、安全输入模式），会回退为直接键盘事件并可能受输入法影响。
- **语音运行时**：本地语音模型约 420–480 MB，首次需要下载并由 CPU 推理，配置较低的 Mac 上延迟会增加；不安装可切换系统语音回退（部分环境需要联网或开启系统听写）。
- **安装包签名**：仅提供 arm64 构建，使用本地 ad-hoc 签名，**未经 Apple 公证**，首次打开需手动放行；请只从本仓库 `Releases` / `dist/` 下载并核对 SHA-256。
- **数据与隐私**：无账号、无云同步；密钥存系统钥匙串，设置/历史/上下文记忆存本机 `UserDefaults`。开启「隐私模式」后不上传截图、不读取可交互元素摘要、不记录上下文记忆；「清除历史」「清空全部数据」不可恢复。API 调用费用由你的模型服务商账号承担，请妥善保管 API Key。
- **合规使用**：请仅在你拥有或已获明确授权的设备、账号与应用上使用本软件，遵守目标应用的服务条款及所在地法律法规；请勿用于未经授权的访问、自动化滥用或规避安全机制。

---

## 开源协议与致谢

- **许可证**：[MIT License](LICENSE)。你可以自由使用、修改、分发与商用，但需保留原始版权与许可声明。
- **二次开发声明**：初羽（Fledge）基于开源项目 [**walidboulanouar/freefall**](https://github.com/walidboulanouar/freefall)（MIT License，Copyright © 2026 Freefall contributors）二次国产化开发。原项目提出并实践了「语音 + 屏幕 + 任意模型」的桌面代理理念；本项目在其基础上以 Swift / SwiftUI 原生重写，并独立实现了：
  - 国产大模型统一 API 入口与自动模型发现（DeepSeek 优先，兼容通义千问、Kimi、智谱 GLM、硅基流动、豆包方舟、Ollama 等）；
  - 中文界面、中文系统提示词与中英双语权限/诊断/历史体系；
  - 本地开源语音合成与流式识别（Kokoro-82M + sherpa-onnx Zipformer），默认离线、无需在线语音服务；
  - 安全闸门与确认面板、驱动/后台/引导/预演四种模式、碰键鼠暂停与急停；
  - 上下文记忆（同会话对话、任务状态与用户偏好）、隐私模式、按需摄像头、诊断包与本地审计；
  - 完整的内置自测体系（本地模拟 LLM，530 项断言）与一键构建/打包脚本。
- **致谢**：感谢 Freefall 原作者及所有贡献者；感谢 DeepSeek 及通义千问、Kimi、智谱 GLM、硅基流动、豆包等国产大模型服务商；感谢 Kokoro-82M、sherpa-onnx 等开源语音项目。
- **商标声明**：文中提及的 Freefall、DeepSeek、微信、Apple、macOS 等名称与商标归各自权利人所有，仅用于说明用途，不构成任何隶属、合作或背书关系。
