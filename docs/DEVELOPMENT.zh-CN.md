# Fledge（初羽）— 国产大模型桌面助手（macOS）
> **说明**：本文是初羽（Fledge）的完整工程与设计说明（架构、模块、全部自测项与逐版本变更细节），面向开发者与贡献者。面向用户与快速上手的精简版请阅读根目录的 [README.md](../README.md)。

**Fledge**（中文名 **初羽**）是一款 macOS 菜单栏桌面助手：说一句话，它看见当前屏幕、规划步骤，然后一步步操作你的 Mac。支持接入中国大模型（默认 DeepSeek，可扩展至通义千问、Kimi、智谱 GLM、硅基流动、豆包·火山方舟、Ollama 本地与任意 OpenAI 兼容接口）。

- 应用名：中文界面显示 **初羽**，英文界面显示 **Fledge**（Bundle ID `com.fledge.app`）
- 最低系统：macOS 14.0（arm64，Apple Silicon）
- 安装包：`dist/Fledge-1.2.3.dmg`（内含 Fledge.app 与「Applications」快捷方式，同目录附 `Fledge-1.2.3.dmg.sha256`）
- 版本：**1.2.3**（build 15；单一来源 `scripts/version.sh`） · 变更记录：[CHANGELOG.md](../CHANGELOG.md) · English: [README.en.md](../README.en.md)
- **全局界面语言**：支持简体中文 / English 即时切换，全文案（窗口、菜单栏、面板、设置、引导、历史记录、报错、系统提示词）随语言立即刷新

![控制台 · 中文](screenshots/console-zh.jpg)

## 一、快速开始

```bash
# 1. 生成图标（首次或修改 Logo 后执行，依赖 Pillow；源图为 Resources/LogoSource.jpg）
python3 scripts/make_icon.py

# 2. 编译 App（swiftc；优先由 scripts/sign_app.sh 用稳定本地身份签名，失败回退 Ad-hoc），并执行发布前检查：无第三方依赖、图标与本地化资源齐全、版本写入、codesign verify、--selftest 全过（--no-selftest 可只做静态检查）
bash scripts/build_app.sh

# 3. 运行
open ".build/Fledge.app"

# 4. 安装本地离线语音引擎（约 480MB：Kokoro-82M 中英自然语音合成 + 流式 Zipformer 中英语音识别）。默认语音引擎即为本地开源模型，完全离线、不依赖在线服务；首次使用前执行一次（未安装时可在「设置 › 语音 › 语音引擎」切到系统语音回退）
python3 scripts/setup_voice.py

# 5. 打包 DMG（按 scripts/version.sh 生成 dist/Fledge-1.2.3.dmg 与 .sha256）
bash scripts/make_dmg.sh

# 6. 可选：内置自测（不需要联网，使用本地模拟 LLM；已安装本地语音引擎时附带本地语音回环测试）
python3 scripts/mock_llm.py >/dev/null 2>&1 &   # 本地模拟 LLM，端口 18089
".build/Fledge.app/Contents/MacOS/Fledge" --selftest --mock "http://127.0.0.1:18089/v1"
".build/Fledge.app/Contents/MacOS/Fledge" --voicecheck --mock "http://127.0.0.1:18089/v1"   # 实测 TTS 播放、麦克风回环识别、免提实时对话
".build/Fledge.app/Contents/MacOS/Fledge" --mousecheck   # 实测移动 / 点击 / 输入 / 双击 / 右键菜单 / 拖拽 / 滚动（会临时打开 TextEdit）
```

> 安装 DMG：双击打开，把 **Fledge.app** 拖进 Applications。Ad-hoc 签名在首次打开时需在「系统设置 › 隐私与安全性」点「仍要打开」（或 `xattr -dr com.apple.quarantine "/Applications/Fledge.app"`）。应用为菜单栏小程序（`LSUIElement`），启动后出现在屏幕右上角状态栏。系统「应用程序」与通知中显示的名称会随系统语言显示为「初羽」或「Fledge」（由 `Resources/zh-Hans.lproj`、`Resources/en.lproj` 的 `InfoPlist.strings` 本地化）。

> 发布前检查与校验：`scripts/build_app.sh` 编译后默认执行发布前检查并打印 `[PASS]/[FAIL]`（无第三方依赖、图标与本地化资源、版本写入、codesign、`--selftest`），`scripts/test.sh` 单独复跑自测，`cd dist && shasum -a 256 -c Fledge-1.2.3.dmg.sha256` 校验安装包；详见第九章。

## 二、界面语言（简体中文 / English）

- **切换入口**：
  - 「设置 › 通用」顶部的「界面语言」分段按钮：`跟随系统 / 简体中文 / English`；
  - 状态栏图标右键菜单 ›「界面语言 / Language」子菜单；
  - 预览/测试参数：`--lang zh|en|system`（启动时指定并保存所选语言）。
- **即时生效**：切换后整个应用界面立刻使用新语言，无需重启——包括 SwiftUI 全部视图（面板、控制台、历史记录、设置、引导、确认框、模型选择、报错提示）、AppKit 窗口标题与状态栏提示、模型服务商名称/标语/模型说明、模型系统提示词与演示脚本、历史记录里旧任务的结果标签与步骤摘要。
- **术语一致**：四种模式固定为「预演 / 后台 / 驱动 / 引导」（Dry run / Background / Drive / Guide），品牌名固定为「初羽」（中文）/「Fledge」（英文）。
- **实现方式**：轻量自研本地化（`Sources/Fledge/Core/Localization.swift`）
  - `AppLanguage`（`system/zh/en`，保存在设置 `language` 字段，`跟随系统` 时按系统首选语言解析）；
  - `Loc.lang` 当前解析结果 + `L(zh, en)` 函数，所有视图文案在渲染时求值；
  - `Bi(zh, en)` 用于静态服务商/模型目录，读取时解析，切语言无需重建目录；
  - 历史记录使用语义化字段：`TaskOutcome`（done/stopped/failed）、`RunState`、`StepRecord.displaySummary`（由 `raw` 指令按当前语言重新生成摘要），旧记录也能随语言切换；
  - `AppModel.settings` 的发布触发 SwiftUI 全量重算，`AppDelegate` 订阅 `language` 变化刷新 AppKit 窗口标题与状态栏 tooltip。

| 中文界面 | English UI |
| --- | --- |
| ![面板 · 中文](screenshots/popover-zh.jpg) | ![Popover · English](screenshots/popover-en.jpg) |
| ![控制台 · 中文](screenshots/console-zh.jpg) | ![Console · English](screenshots/console-en.jpg) |
| ![通用设置（含语言切换）](screenshots/settings-zh.jpg) | ![General settings switched to English](screenshots/settings-en.jpg) |

## 三、页面结构

| 页面 | 说明 |
| --- | --- |
| 菜单栏面板（360×620） | 快捷指令框：头部品牌与状态、模型未配置提示卡、输入框 + 麦克风 + 发送/停止、快捷键提示、模式切换（预演/后台/驱动/引导）；没有单独的摄像头开关（按需摄像头快照在设置 › 隐私里开启，仅请求时显示一行状态提示）；活动流与「最近」记录、底部 历史 / 控制台 / 当前模型胶囊（点击切换模型） |
| 首次引导（720×700，5 步） | ① 选择模型（统一 API 入口：国产大模型下拉 + 接口地址 + API Key，识别状态条同行显示模型下拉与「重新识别」，带 DeepSeek 引导卡）② 发送什么、发给谁（数据披露 + 同意开关）③ 系统权限（屏幕录制 / 无障碍（辅助功能） / 事件注入 / 麦克风 / 语音识别，可实时刷新）④ 语音（语音输入、说话快捷键预设、本地开源语音播报、实时语音对话、语音引擎选择与权限提示）⑤ 练习（模拟窗口，一键运行演示） |
| 控制台（960×660） | 左侧导航 + 系统权限状态；主区多行指令输入（摄像头快照请求期间显示一行「正在临时拍摄一张当前画面…」/提示，无摄像头开关）、模式分段与说明、活动流（步骤时间线含每步耗时与失败原因 / 回答卡片 / 错误提示 / 可折叠「模型原始输出」）；右栏「本次会话」统计与安全说明（含「摄像头默认关闭；仅在隐私设置允许且你明确提问时临时拍一张，拍完即关」） |
| 历史记录（880×580） | 按 今天/昨天/更早 分组的会话列表、搜索、详情（结果、模式/状态/耗时胶囊、回答、逐步执行记录含每步耗时与失败原因、可折叠「模型原始输出」、「再试一次」、删除） |
| 设置（880×600，7 个分区） | 通用（含界面语言切换）/ 模型与接口（单一 API 入口：左侧国产大模型下拉 + 接口地址 + API Key，识别状态条同行显示模型下拉与「重新识别」，不再平铺服务商网格）/ 语音（默认本地开源引擎：Kokoro 自然播报 + 流式 Zipformer 识别，可切「系统语音（回退）」，识别/朗读语言默认跟随界面语言、长文本队列播报、权限提示与「去设置授权」）/ 安全 / 快捷键（说话键与急停键录制、冲突检测与提示）/ 隐私（「按需拍摄摄像头画面」隐私开关与系统权限状态、发送屏幕截图、隐私模式、截图压缩、审计日志开关、导出诊断包、清除历史、清空全部数据）/ 关于 |
| 敏感操作确认面板 | 无边框浮动面板，展示风险类别、原因与（已打码的）原始指令、倒计时自动拒绝、「拒绝 / 允许这一次」，非凭据类别额外提供「本次会话内允许同类操作」 |
| 屏幕标记浮层 | 预演/引导/确认/完成四种样式，透明点击穿透，仅在屏幕上标出目标位置 |
| 状态栏菜单（右键） | 打开控制台、历史记录、设置、界面语言子菜单、重新运行首次引导、退出 |

## 四、大模型接入

所有国产大模型共用一个 API 入口（OpenAI 兼容 `/chat/completions` + `GET /models`）。在「设置 › 模型与接口」、引导第 1 步或模型选择面板中只需填写一次**接口地址 + API Key**（以 DeepSeek 为例：接口地址 `https://api.deepseek.com/v1`，API Key 在 platform.deepseek.com › API keys 创建，形如 `sk-…`）；应用按接口域名自动识别服务商，调用 `GET {接口地址}/models` 识别该 API 可用的模型，过滤非对话模型、按 ID 合并重复项后汇总到**同一个下拉菜单**供选择，选中后沿用原有 `resolveModel()` / `LLMClient` 调用流程。界面只保留这一处 API 输入区（接口地址输入框前方是国产大模型下拉菜单，可一键切换 DeepSeek/通义千问/Kimi/智谱 GLM/硅基流动/豆包方舟/Ollama/自定义接口并回填对应地址）、同一行识别状态条内的模型下拉菜单与「识别模型/重新识别」按钮，以及必要错误提示，不再平铺服务商/模型网格。

常见国产服务商接口地址（直接填入统一 API 入口即可，无需分别配置）：

| 服务商 | 接口地址（填入统一入口） | 典型模型（由 `GET /models` 自动识别） | 看图（视觉） |
| --- | --- | --- | --- |
| DeepSeek（推荐） | `https://api.deepseek.com/v1` | `deepseek-chat`、`deepseek-reasoner` | 否 |
| 通义千问 | `https://dashscope.aliyuncs.com/compatible-mode/v1` | `qwen-plus`、`qwen-max`、`qwen-vl-max` | 是 |
| 月之暗面 Kimi | `https://api.moonshot.cn/v1` | `moonshot-v1-8k`、`kimi-latest` | 是 |
| 智谱开放平台 GLM | `https://open.bigmodel.cn/api/paas/v4` | `glm-4-flash`、`glm-4-plus`、`glm-4v-plus` | 是 |
| 硅基流动 SiliconFlow | `https://api.siliconflow.cn/v1` | `deepseek-ai/DeepSeek-V3`、`deepseek-ai/DeepSeek-R1`、`Qwen/Qwen2.5-VL-72B-Instruct` | 是 |
| 豆包·火山方舟 | `https://ark.cn-beijing.volces.com/api/v3` | `doubao-1.5-pro-32k`、`doubao-1.5-vision-pro-32k`（需填写推理接入点 ID） | 是 |
| Ollama 本地 | `http://127.0.0.1:11434/v1` | 本机已拉取的模型 | 按模型 |
| 任意其他地址（自定义接口） | 任意 OpenAI 兼容地址 | 自动识别；失败时保留当前选择（无 `GET /models` 的接口会提示 404） | 按模型名启发式判断 |
| 离线演示模型（`fledge-demo`） | 内置脚本，无需联网与密钥 | 入口底部的次级链接「没有 API Key？先用离线演示模型体验（仅预演）」；不占用 API 配置区 | — |

- **API Key 只保存在 macOS 系统钥匙串**（service `com.fledge.app`，account `apikey.<providerId>`），不写入任何配置文件；设置保存在 `UserDefaults`（`fledge.settings.v1`），历史记录保存在 `fledge.history.v1`。
- **模型切换**：面板/控制台右下角的模型胶囊（打开同一个统一 API 入口）、入口前方服务商下拉（切换服务商预设）或识别状态条同行的模型下拉（选择识别到的模型）。API 地址与 Key 按识别到的服务商存入钥匙串（`apikey.<providerId>`）；换回 DeepSeek 地址会自动显示 DeepSeek 已保存的 Key 与模型。
- **自动识别状态与异常处理**：`idle`（填写后自动识别）/ `discovering`（正在识别）/ `found`（已识别 N 个可用模型，显示已合并重复项、已忽略的非对话模型数量）/ `empty`（接口没有返回可用对话模型，保留原选择并在下拉中保留当前项）/ `failed`（401/403 Key 无效、404 不支持 `/models`、429 频控、网络失败、响应无法解析等均有明确中英文提示与「重新识别」）。重复模型按 ID 去首尾空白后不区分大小写合并；已知模型（DeepSeek/Qwen/Kimi/GLM/等目录内）补全展示名与视觉标记，未知模型用名称启发式判断视觉能力。
- **「看图」与上下文**：所选模型支持视觉且未开启隐私模式时，任务会把当前屏幕截图（默认 1280 px JPEG / 质量 62%，可在「设置 › 隐私 › 截图压缩」调整最大边长 640–2560 px、JPEG 质量 30–95%）随指令一起发给模型，多轮任务只保留最新一张截图；纯文本模型不发送截图，但会收到前台应用的可交互元素文本摘要（按钮 / 链接 / 输入框标题，去重并按视觉顺序，最多 50 项约 1.5k 字符）。隐私模式既不上传截图也不上传该摘要。控制台「本次会话」显示请求 token 估算。详见第五章「上下文结构、截图压缩与 Token 估算」。
- **扩展更多国产模型**：统一入口对任何 OpenAI 兼容地址都可用（只需在设置里改一次接口地址 + Key）；如需自动识别服务商名称与内置目录元数据，在 `Sources/Fledge/Core/Providers.swift` 的 `ProviderCatalog` 与 `detectAPIProvider` 增加一条 `ProviderPreset`（名称/标语用 `Bi(中文, English)`）。

## 五、交互流程

1. **发起任务**：在面板/控制台输入中文指令回车，或按住 `⌃ Space` 说话（默认说话键，可在「设置 › 快捷键」录制自定义；识别结果随说随显示，松开自动转写并发送，静音 2 秒或最长 45 秒自动结束；语音输入关闭时不启用）。运行中可点红色停止按钮或连按两次急停键（默认 `Esc`，可自定义）急停；驱动模式下轻碰键鼠也会暂停。
2. **模型规划**：系统提示词按当前界面语言生成（中文版称「初羽」，英文版称 Fledge），要求模型逐行输出指令语法，例如：
   ```
   click "搜索框"
   type "你好"
   press return
   say "已在屏幕上标出搜索框"
   done "任务完成"
   ```
   支持 `click / doubleclick / rightclick / move / drag / type / press / scroll / open / wait / say / done / ask`，中英文动词与带引号、列表符号均可解析。
   坐标类指令（坐标单位为「点」，截图换算：点 = 截图坐标 × 主屏宽点 ÷ 截图宽像素，主屏尺寸会随屏幕上下文一并告诉模型）：
   ```
   click 640 360                 # 在坐标处单击（doubleclick / rightclick 同理）
   move 640 360                  # 平滑移动鼠标指针（驱动模式）
   drag 420 300 780 620          # 从起点拖到终点（图标、画布、滑块）
   drag "项目计划" to "归档文件夹"  # 从一个 AX 元素拖拽到另一个元素
   ```
   `click / doubleclick / rightclick` 既可接坐标也可接带引号的控件文本（例如 `click "搜索框"`）。按文本定位采用严格分层回退（详见 `Core/TextLocator.swift` 与 `Core/VisionOCR.swift`）：
   1. **辅助功能精确文本**（区分大小写，标题 / 描述 / 占位符 / 值 / 帮助 / 角色描述按权重评分）；
   2. **规范化相等**：忽略大小写、全部空白与全角/半角差异（字符串匹配为纯函数）；
   3. **前缀 / 包含匹配**：规范化后仍无精确匹配时才使用，前缀优先于包含；
   4. **Vision.framework OCR 回退**：仅当前三层均无结果时才截取主屏并识别中英文文字，命中后按「Vision 归一化框 → 截图像素 → 主屏点」换算坐标（自动处理 Retina 缩放与多显示器/主屏左上原点），正常命中路径不会触发截图或 OCR；
   5. **明确失败**：仍未找到（或无屏幕录制权限 / 截图失败 / OCR 无文字 / OCR 无匹配）时返回中英双语原因，**绝不盲目点击**。定位发生在安全闸门放行之后；预演 / 引导命中后只标记位置，不发送点击。

   鼠标执行方式：
   - **驱动模式**：先激活目标应用并把目标窗口置前，再平滑移动指针后注入真实鼠标事件（`CGEvent`），因此必须先授权「事件注入」；
   - **后台模式**：通过辅助功能 API 仅向目标进程投递事件 / `AXPress`，不会移动真实指针，也不支持拖拽；
   - **预演 / 引导**：只做标记与预览，不产生真实输入。
3. **安全闸门（SafetyGate）**：
   - 默认模式为「预演」；「预演」与「引导」永远只做屏幕标记或提示，不真正操作；
   - 「驱动」需先在设置中开启「允许驱动模式」，且在弹窗中二次确认（opt-in 不放宽）；
   - 判定结果为分级 `allow` / `confirm(类别, 原因)` / `deny(原因)`；匹配前统一小写化并把连续空白/换行归一为单空格、去除管道 `|` 两侧空格；
   - **直接拒绝（deny）**：`sudo `、`rm -rf` / `rm -fr` / `rm -r -f`、`mkfs`、`diskutil erase`、`dd ... of=/dev/...`、`chmod -R` / `chmod --recursive`、`defaults delete`、`curl `、`... | sh` / `| bash` / `| zsh`、`base64 -d|sh`（含 `--decode`）、`osascript` + `System Events`、`killall `、`shutdown`、`reboot`、`socketfilterfw ... off`、`pfctl -d/-f`、`csrutil disable` / `csrutil authenticated-root disable`、`spctl --master-disable`、`关闭防火墙 / 关闭 SIP / 停用防火墙` 等；
   - **确认（confirm）**：敏感词按类别弹窗（发送与发布 / 删除与重置 / 支付与交易 / 共享与分享 / 授权与同意 / 凭据与密码 / 隐私），面板显示类别、原因与指令，可调整倒计时 5–60 秒或关闭常规确认；**向 `AXSecureTextField` 输入一律 confirm**（即使关闭常规确认），参数在历史、事件、模型观察与日志中打码为 `••••`；
   - **会话放行**：确认面板可「本次会话内允许同类操作」，仅内存态、仅本次任务有效（任务开始/结束/退出即清空），不写入设置；凭据类别（密码/安全输入框）永不会话放行。
4. **执行与观察**：每行命令流式到达后立即执行；一批命令执行完，初羽会把每一步的结果（成功 / 失败原因 / 被拦截或被拒绝）连同**最新屏幕截图**回传给模型，模型据此决定下一批命令，直到输出 `done` 或任务向你提问（**不设步数上限**，可随时手动停止）。某一步失败后本轮剩余命令会被跳过并交给模型重新规划，避免在错误状态下继续操作。随后汇总为回答并（可选）语音播报：长文本按句分段排队用本地 Kokoro 模型自然朗读（首段合成完即出声，可在「设置 › 语音 › 语音引擎」显式切换为系统语音回退），可被停止、新任务或说话键立即打断，且不会阻塞语音输入。
5. **随时接管**：驱动模式下开启「你一碰键鼠就暂停」后，任何真实的鼠标移动、点击或键盘输入都会立刻中止当前动作（包括正在进行的拖拽会松开鼠标按键）并暂停任务；初羽自己合成的操作事件带内部标记，不会误触发。双击急停键（默认 `Esc`，可在「设置 › 快捷键」更改）始终可急停。
6. **历史记录**：任务结束写入本机历史（可关闭或开启隐私模式），支持搜索、回看每一步（耗时、失败原因与可折叠「模型原始输出」）、再试一次与删除；记录以语义化字段存储，切换界面语言后旧记录的标签与步骤摘要也会同步翻译。

### 上下文结构、截图压缩与 Token 估算

- **发送给模型的上下文结构前后对比**（以中文界面首轮请求为例，系统提示词略）：
  - **之前**（仅应用名 / 窗口标题 + 主屏尺寸 + 可选截图）：
    ```
    用户请求：把当前页面保存一下
    当前模式：预演（不会真正操作，只会在屏幕上标出位置）。

    屏幕上下文：
    主屏幕：1512 × 982 点（左上角为原点…Retina 缩放 2x）。截图像素宽度 1280
    前台应用：Safari（com.apple.Safari）
    窗口/标题：Example — Dashboard

    （已附带当前屏幕截图，请据此判断界面元素和位置。）
    ```
  - **现在**（前台应用辅助功能树「可交互元素摘要」+ 实际截图像素尺寸 + 可选最新截图）：
    ```
    用户请求：把当前页面保存一下
    当前模式：预演（不会真正操作，只会在屏幕上标出位置）。

    屏幕上下文：
    主屏幕：1512 × 982 点（左上角为原点，x 向右、y 向下；Retina 缩放 2x）。截图像素尺寸 1280 × 832，换算到点坐标：点 = 截图坐标 × 1512/1280（横向）、× 982/832（纵向）。
    前台应用：Safari（com.apple.Safari）
    窗口/标题：Example — Dashboard

    可交互元素摘要（前台应用，按视觉顺序，已去重）：
    - 按钮「保存草稿」
    - 按钮「发布」
    - 链接「查看详情」
    - 输入框「搜索」

    （已附带当前屏幕截图，请据此判断界面元素和位置。）
    ```
    摘要由 `Core/AccessibilityContext.swift` 在后台线程读取前台应用（排除初羽自身）的 AX 树生成：角色映射 `AXButton/AXMenuButton → 按钮`、`AXLink → 链接`、`AXTextField/AXTextArea/AXSearchField/AXComboBox → 输入框`、`AXPopUpButton → 下拉框`、`AXCheckBox → 复选框`、`AXRadioButton → 单选框`、`AXMenuItem → 菜单项`；输入框只读占位符 / 标题 / 描述，**绝不读取 `AXValue`**，并跳过 `AXSecureTextField` 与隐藏元素（`AXHidden`）；`AXTitle → AXDescription` 取首个非空标签，折叠空白并截断到 48 字符；排序按视觉顺序（自上而下、行内自左向右，垂直间距 ≤ 8 pt 视为同一行；无位置信息的元素保持原顺序排在末尾）；按规范化文本（折叠空白、全半角/大小写归一）去重保留首个；默认上限 **50 项 / 1500 字符**（可用参数调整）；带 0.8 秒超时与 1200 节点 / 深度 14 上限，无辅助功能权限、应用无响应或超时都优雅降级为空串或部分摘要，不影响任务继续。
- **多轮只附最新一张截图**：每轮观察时先清空历史所有消息中的 `imageDataURL`（`ConversationContext.keepOnlyLatestScreenshot`），再仅把最新截图 base64 附到新的 `user` 观察消息上，历史轮的 base64 不再重复携带；`ConversationContext.screenshotCount` 可统计当前携带截图的轮数（≤ 1）。
- **截图压缩**：`ScreenCaptureService.scaledDimensions` 按最长边等比缩小（不放大，最小 2 px），`captureMainDisplayJPEG(maxEdge:quality:)` 用 `NSBitmapImageRep` 压缩为 JPEG（质量 0.1–1.0）；设置项 `screenshotMaxEdge` / `screenshotQuality` 缺省为 1280 px / 62%（`screenshotMaxEdgePixels` 夹 640–2560，`screenshotQualityPercent` 夹 30–95），旧设置 JSON 缺字段时自动取默认值；`screenSummary(maxEdge:)` 用真实像素尺寸给出坐标换算公式。设置 › 隐私提供「最大边长」「JPEG 质量」步进控件。
- **Token 估算方法**（`Core/TokenEstimator.swift`，纯本地启发式，不消耗额外请求）：CJK 字符（汉字、假名、谚文、CJK 标点与全角字符）每字约 **1 token**；其余字符每 **4 字符约 1 token**（向上取整）；每条消息固定 **+4 token**，整次请求加回复引导 **+3 token**；图片按 512 px 瓦片估算 `85 + 170 × ceil(宽/512) × ceil(高/512)`（从 JPEG 头读取像素尺寸，读不到按 765 计），base64 字符串本身不计入文本 token，且只统计 `user` 消息中的图片。例如 1280 × 832 截图占 3×2 = 6 块 → 85 + 1020 = 1105 token；估算结果通过 `EngineEvent.tokens` 在每次请求前上报，控制台右侧「本次会话 › Token」显示 `≈ 1,234`（无请求时显示 `—`），新任务开始时归零。
- **隐私门控**：隐私模式（`privateMode`）下引擎既不调用 AX 摘要提供者、也不附带任何截图（只发送用户文字与主屏尺寸 / 前台应用等基础上下文）；非视觉模型或关闭「发送屏幕截图给视觉模型」时不发送截图，但仍会发送可交互元素摘要（除非隐私模式）；视觉模型且非隐私模式时同时发送最新一张压缩截图与可交互元素摘要。

### 按需拍摄摄像头画面（1.1.8，隐私开关 + 一次性快照，默认关闭）

- **没有单独的摄像头开关**：能力只保留在「设置 › 隐私 › 按需拍摄摄像头画面」这个隐私开关里（`AppSettings.cameraOnDemand` / `allowsCameraSnapshots`，默认 **关闭**，旧设置 JSON 缺该字段也按关闭处理）。控制台顶部卡片、面板头部图标按钮与实时预览条、设置里的独立摄像头卡片都已移除；控制台和面板只在拍摄进行或需要说明原因时显示一行不可交互的提示（`CameraSnapshotNotice`）。
- **使用前必须先申请权限**：打开隐私开关时立刻调用 `PermissionManager.requestCamera()`（首次会弹出带 `NSCameraUsageDescription` 说明的系统授权框；无界面/自测环境不弹窗）；开关下方显示系统授权状态（`camera`），未允许时可点「请求权限」，被拒绝时经引导浮窗（`PermissionKind.camera` → `Privacy_Camera`）到「系统设置 › 隐私与安全性 › 摄像头」打开「初羽」。每次真正拍摄前 `CameraManager.captureSnapshot()` 仍会检查授权：未询问过则先弹系统请求，已拒绝/受限直接返回 `.denied` 并提示去系统设置，不会偷偷开启。
- **权限开启后摄像头仍默认关闭，只在明确需要时临时拍一张**：`CameraIntent.detect` 识别中英文“看实物”的提问（如「我手里拿的是什么」「看一下我现在手里拿的是什么」「打开摄像头看看…」「What am I holding?」）与“关闭/取消拍摄”请求；否定句（「不要拍照」「don't open the camera」）不触发。`ask()` 命中“看实物”意图后进入 `startCameraSnapshotRequest(prompt:)`：隐私模式下直接拒绝；隐私开关关闭时只说明去「设置 › 隐私」打开（不碰摄像头、不写历史、不发请求）；演示模型或缺少 API Key 时提示配置原因。
- **一次性快照，不持续采集、也不让模型直连摄像头**：`CameraManager.captureSnapshot()` 只为拍这一张启动 `CameraCapturePipeline`（`AVCaptureSession` + `AVCaptureVideoDataOutput`，BGRA 帧回调在串行 `sampleQueue`，`alwaysDiscardsLateVideoFrames`），等第一帧（默认 3 秒超时）后立刻在采集队列 `stopRunning()`、移除全部输入输出、清空 delegate 并释放设备，然后才把这一张 JPEG（最长边 960 px / 质量 0.6）返回给请求方。没有常驻会话、没有实时预览、没有闲置计时器；`cancel()` / `shutdownSynchronously()` 在停止、关闭隐私开关、隐私模式或退出应用时立即中止权限等待或拍摄并同步释放（等待方收到 `.cancelled`）。
- **与屏幕截图一致的模型输入，不再有“模型不支持视觉/摄像头”提示**：快照通过 `PromptBuilder.cameraSystem()` + `cameraUserText(question:)` 构造请求，图片以 `imageDataURL: "data:image/jpeg;base64,…"` 附加在这一轮 user 消息上，与截图共用同一套 `LLMClient` 图片消息格式。发送前**不再**用 `resolved.vision` 预判拦截，所以哪怕当前模型在目录里被标为纯文字模型，也不会再显示「当前模型不支持视觉，无法分析摄像头画面」— 模型能接受图片就直接根据这一张画面回答；若服务商确实拒绝图片输入，则把其原始报错加上「换用支持视觉的模型 / 打开自定义接口的『支持视觉』」的建议显示为错误信息（`cameraRequestFailureText`）。回答只观察、不生成也不执行电脑操作命令：历史记录为 `.guide` 模式、`steps` 为空，只保存问题与文字回答；图片只在内存里存在这一瞬，不落盘、不写审计日志或诊断包。
- **隐私模式与开关关闭即时取消**：`enforceCameraSettings()` 在隐私模式开启或隐私开关关闭时调用 `cancelInFlightSnapshot()` 取消进行中的拍摄/回答并释放摄像头、给出原因；停止按钮、双击 Esc 急停、清空全部数据、退出应用（`shutdownCamera()`）同样立即取消并释放。
- **权限提示**：`Info.plist` 与中英 `InfoPlist.strings` 均包含 `NSCameraUsageDescription`；`PermissionGuideView` 的摄像头文案说明“授权后仍不会持续采集，只在明确提问时临时拍一张并立即释放”。设备选择优先内置真实相机（排除 OBS 等虚拟摄像头），其次外接真实相机，最后才回退任意设备；无可用摄像头、超时或启动失败时返回明确原因并保持空闲。

- **首次授权与系统设置可见性（1.1.8）**：macOS 的「系统设置 › 隐私与安全性 › 摄像头」只列出曾请求过权限的应用，没有手动“+”添加按钮——所以首次开启前那里看不到「初羽」是正常的；在初羽自己的「设置 › 隐私」打开「按需拍摄摄像头画面」时（或第一次问“我手里拿的是什么”时）弹出的系统「允许」就是唯一入口，点一次后长期有效，无需打开「相机」App。控制台左侧「系统权限」新增「摄像头（按需）」状态行（去开启 › / 去授权 › / 已允许），点击即可打开初羽自己的「设置 › 隐私」或触发授权；控制台/面板的未开启提示附「去隐私设置」按钮并注明不是 macOS 系统设置；`NSCameraUsageDescription` 中英文文案改为一次性快照口径；`AppModel.settingsPaneRequest` / `requestSettingsPane` / `consumeSettingsPaneRequest` 让设置窗口定向到隐私分区（`SettingsView` 消费一次）。

### 上下文记忆与「事件注入」权限判定（1.2.3）

- **权限判定：保留「事件注入」（必要功能，不删除）**：`PermissionKind.eventPosting` 的实时判定为 `AXIsProcessTrusted() && CGPreflightPostEventAccess()`；`InputController` 在 `.drive` 模式下执行 click / doubleclick / rightclick / move / drag / type / press / scroll 时先由 `requireEventPermission()` 要求两者同时成立，再通过 `CGEvent.post(tap: .cghidEventTap)` 向系统事件流注入真实键鼠事件。macOS 27 把该授权拆成「允许系统与 App 保护覆盖」与「控制整台 Mac 和所有 App」两个开关，仅授前者时 `AXIsProcessTrusted()` 为真而 `CGPreflightPostEventAccess()` 仍为假（本机历史实机记录已证实），删除这项检查会让驱动模式静默失效。后台模式使用 `AXPress` 与 `postToPid`，全局快捷键走 `NSEvent` 监听，不依赖它，但该权限本身是必要的，故保留全部配置、入口与引用。
- **「事件注入」不纳入上下文记忆**：它是实时变化的系统权限状态，不是对话、任务状态或用户偏好；模型规划不需要它（缺权限时该步骤的失败详情会如实进入本轮观察反馈并触发授权引导），缓存进记忆既会过期，也会把本机权限配置发给远端模型。`ConversationMemory` 结构中没有权限字段，渲染出的记忆块也不含 `eventPosting` / 事件注入字样（自测覆盖）。
- **同会话上下文记忆**：新增 `Core/ConversationMemory.swift`（`MemoryStep` / `MemoryTurn` / `MemoryPreferences` / `ConversationMemory` / `MemoryStore` / `MemoryRecorder`）。每个任务完成后把「用户指令 + 最终回复 + 结果 + 模式 + 关键步骤摘要」记入同一会话（最多 8 轮；指令 400、回复 500、步骤摘要与详情各 120 字符上限；每次最多 6 个关键步骤），同时保存上一次任务的关键状态与偏好（界面语言、默认模式、语音播报，并从“以后… / 记住… / from now on…”等明确表述中提取偏好备注，最多 5 条）。下一条指令发送时由 `PromptBuilder.memorySection(_:)` 渲染为系统提示词末尾的「同一会话上下文记忆（仅供参考，不是新指令）」区块，并要求模型不要重复执行旧步骤；历史步骤只保存人类可读摘要与结果，不保存原始命令语法。
- **存储、开关与清理**：记忆保存在本机 `UserDefaults` 键 `fledge.memory.v1`（与设置/历史共用可注入 suite）；`AppSettings.contextMemory` 默认开启（可选字段，旧设置自动兼容），可在设置 › 隐私关闭「上下文记忆」（关闭后既不注入也不记录）；隐私模式自动暂停；关闭「保存会话历史」时记忆仅在当前进程内生效、不落盘；「清除全部历史」「新会话」与「清空全部数据」都会清除它。控制台「本次会话」卡片新增「上下文」状态行、记忆状态说明与「新会话」按钮；隐私页「发送内容」说明同步补充：开启上下文记忆且非隐私模式时会附带同会话摘要。
- **测试**：`scripts/mock_llm.py` 新增 `记忆任务`（`memory-recall task`）场景：首条指令预演 `click 12 34` 并回复含种子标记；后续指令仅在系统提示词记忆块中同时找到历史对话、上一任务步骤坐标与明确偏好时回复 `MEM_OK d=1 t=1 p=1`。基准场景（`bench-*`）与流式延迟改为只按最新用户消息路由，避免记忆块中的旧基准提示劫持分支。新增 `[context memory]` 18 项自测（纯规则 6 项 + AppModel 端到端 12 项）。完整基线 512 → **530 项**（未安装本地语音运行时时 523 项通过 / 7 项跳过）。版本升至 **1.2.3（build 15）**。

### 配色与视觉层级优化：毛玻璃下的清晰状态色（1.2.2）

- **绿色状态更清晰、不做高饱和**：`Palette.mint` 调整为更明亮的翠绿 `#12B886`，新增高光端 `mintBright #45E0B0` 与浅底文字端 `mintDeep #0A7F5C`；已授权的权限行图标改为「柔和光环 + 翠绿渐变圆盘 + 白色粗勾」，右上「已授权」胶囊改为深绿文字 + 翠绿底/描边（白底对比度由约 2.5:1 提升到 5.0:1），一眼可辨。
- **毛玻璃不再把颜色洗灰**：`GlassSurface` 的白色高光（原 `white 0.5` + `plusLighter` 叠加在内容之上）移到背景层，白色蒙版略降（tint 0.5 时约 0.86 → 0.74），保留磨砂与高光质感的同时让卡内文字、图标、状态色恢复通透；描边略加强，输入凹槽 `glassWell` 白底与未聚焦描边加深，输入框与卡片层级更清楚。
- **统一的语义色阶**：次级文字 `ink2 #3C5471`、弱化文字 `ink3 #5E7694`（白底 4.7:1，仍保持灰色弱化）、新增 `mintDeep #0A7F5C`、`amberDeep #9A5A06`、`redDeep #C72A3C`、`violetDeep #5948D6` 用于浅底文字/图标；`amber`、`red`、`blue` 仅用于填充、圆点与进度等非文字元素。
- **状态胶囊 `PillTag` 与提示框**：`PillTag` 增加独立底色（`backgroundTint`），文字改用深色阶、底色提高到 18%、描边 45%；「已授权 / 已就绪 / 仅本机 / 演示模型 / 已允许 / 演示目标 / 模式与结果胶囊 / 诊断标签」全部换成高对比配色。警告与错误提示框（语音权限、快捷键冲突、朗读/识别失败、模型未配置、需要确认等）底色约 0.16、描边约 0.42，图标与文字用 `amberDeep`/`redDeep`；次级按钮白底与描边略加强，主按钮仍为蓝色渐变。
- 其他功能、布局结构与交互流程保持不变；自测基线仍为 512 项。另将 `scripts/mock_llm.py` 改为多线程 `ThreadingHTTPServer`，避免 HTTP/1.1 keep-alive 占住单线程 mock 导致引擎自测偶发超时。

### 界面优化：服务商下拉与同行模型选择（1.2.1）

- **国产大模型下拉**：`UnifiedModelEntry` 在「接口地址」输入框前方新增服务商下拉 `Menu`（DeepSeek / 通义千问 / Kimi / 智谱 GLM / 硅基流动 / 豆包 · 火山方舟 / Ollama 本地 / 自定义接口），带品牌徽标、当前服务商名与下拉箭头，菜单内打勾标记当前项；选择后调用 `switchModel` 切换预设并回填该服务商地址与默认模型（离线演示模式下选择真实服务商即退出演示）。
- **移除「DeepSeek 示例」按钮**：不再提供示例回填按钮与字样，DeepSeek 引导卡与「获取 API Key」链接保留。
- **模型下拉并入识别状态条**：原单独一行的「模型（下拉选择）」移入识别状态条，与状态图标/文字、「识别模型/重新识别」按钮同一行居中排列（状态文字在左自适应、下拉居中、按钮在最右），`idle/discovering/found/empty/failed` 五种状态布局一致；提示文案改为「已汇总到右侧下拉菜单，选择即生效」；同时调整间距与内边距（下拉 168×34），其他功能（防抖自动提交、自动识别、错误提示、演示模型入口、`resolveModel()` 调用流程）保持不变。

### 统一国产大模型 API 入口与自动识别（1.2.0）

- **单一入口**：设置 › 模型与接口、首次引导第 1 步、模型选择面板统一复用 `UnifiedModelEntry`：只有「接口地址 + API Key」输入区、模型下拉菜单、识别状态条与必要错误提示，不再显示服务商网格/模型平铺/重复的 API 配置项；以 DeepSeek 为例的引导卡明确写出接口地址 `https://api.deepseek.com/v1` 与 `platform.deepseek.com › API keys` 生成的 `sk-…` 密钥，附「获取 API Key」链接（1.2.1 起「DeepSeek 示例」按钮改为接口地址前方的服务商下拉菜单）。粘贴 Key 或修改地址后自动防抖提交并识别，无需额外保存步骤；密钥仍只存系统钥匙串。
- **接口与数据流**：`LLMClient.listModels(baseURL:apiKey:)` 调用 `GET {baseURL}/models`（`modelsEndpoint` 兼容带/不带 `/v1`、尾斜杠、粘贴了 `/chat/completions` 或 `/models` 的地址；`parseModelIDs` 兼容 `data`/`models`/裸数组与字符串或对象条目）；`ProviderCatalog.detectAPIProvider` 按域名识别 DeepSeek、通义千问（DashScope）、Kimi（Moonshot）、智谱 GLM、硅基流动、豆包方舟（火山 `ark.*.volces.com`）与本地 Ollama（`127.0.0.1:11434`），未知地址按自定义接口处理；`ModelCatalog.aggregate` 去空白、过滤向量/重排/语音/图像等非对话模型、按不区分大小写的 ID 合并重复项并统计数量，为已知模型补全目录展示名/视觉标记、未知模型用名称启发式判断视觉能力；`AppModel.applyUnifiedAPI(endpoint:key:discover:)` 一次完成服务商切换、地址覆盖、Key 写入与识别；`discoverModels(manual:)` 维护 `ModelDiscoveryState`（`idle/discovering/found/empty/failed`），自动识别在无 Key/签名未变时静默跳过，手动点击或失败重试给出明确错误；识别成功时若当前模型不在列表内自动选供应商默认或第一项。下拉选择调用现有 `setModelId`，`resolveModel()`、`LLMClient.stream`、截图/摄像头视觉判断与上下文流程均保持不变。
- **异常与重复**：`empty` 状态保留原模型并在下拉中保留当前项；`failed`（401/403 无效 Key、404 不支持 `/models`、429 限频、网络失败、模型列表格式不可识别）会保留当前模型并给出可操作提示；重复模型在 `found` 状态显示「已合并 N 个重复项 / 已忽略 M 个非对话模型」。离线演示模型降级为入口底部的次级文字链接，并记住/恢复上一个真实 API 的服务商与模型（`apiProviderId` / `apiModelId`）。
- **测试**：新增 `[model api]` 29 项（服务商域名识别 7 家 + 未知地址、`/models` 地址拼接、三种响应形状解析与非法格式、去重/过滤/元数据/视觉启发式、mock `GET /models` 成功与 401、统一入口切换服务商与默认模型、非法地址拒绝、DeepSeek 默认恢复、演示模型往返、默认识别结果填入下拉并自动选择、`resolveModel()` 沿用现有调用流程、重复模型合并、视觉模型选中后视觉标记透传、空列表保留原选择、无效 Key 失败提示、非法列表格式提示、无 Key 手动提示与静默自动跳过）。完整基线 512 项。

### 确认面板稳定与实时语音对话（1.1.9）

- **敏感操作确认面板不再被鼠标移动误关闭、拒绝有明确状态（1.1.9）**：确认面板显示期间以及关闭后的 1.2 秒宽限内，驱动模式的「你一碰键鼠就暂停」不再把真实鼠标移动/点击当成接管而中止任务（`AppModel.humanInputShouldPause` / `isHumanInputSuppressed`）；`ConfirmPanel` 改为不可拖动、失焦不隐藏、接收鼠标移动事件并置顶到所有桌面与全屏空间，点「允许这一次 / 本次会话内允许同类操作」后自动化流程继续执行。在面板上点「拒绝」或倒计时超时都以 `.deny` 结束当前步骤并由 `AgentEngine.handleLine` 置 `stopRequested` 让任务以 `.stopped` 明确停止，同时写入提示“已取消：你拒绝了这一步，任务已停止。” / “确认超时，已自动拒绝这一步，任务已停止。”，模型不会反复重试同一步而陷入死锁。
- **实时语音对话持续监听、默认仅文字、可随时打断（1.1.9）**：`setRealtimeVoice(true)` 不再强制打开「语音播报回答」；回答始终先以文字显示，需要朗读时在「设置 › 语音 › 语音播报回答」单独打开。无论是否朗读，回答完成后（含播报进行中）都会自动继续监听下一句（`continueRealtimeIfNeeded`，TTS 失败或摄像头流程早退也会恢复）；监听中检测到你在说话（经 `isOwnSpeechEcho` 排除初羽自身播报的回声）会立即 `stopSpeaking()` 并转去识别你的话。旧设置里被强制开启的朗读通过一次性的 `voiceRealtimeTextOnlyVersion` 迁移恢复为仅文字，之后手动再打开朗读会保留。

## 六、快捷键

| 快捷键 | 作用 |
| --- | --- |
| `⌃ Space`（默认说话键；可在「设置 › 快捷键」点「录制」后按下任意含修饰键的组合，或选预设 `⌥ Space` / `⌃⌥ Space`） | 按住说话：部分识别结果随说随显示，松开自动转写并发送；静音 2 秒或最长 45 秒自动结束；播报中按下会立即打断播报开始说话 |
| 连按两次 `Esc`（默认急停键；可在「设置 › 快捷键」录制为 `Esc` 或任意含修饰键的组合） | 紧急停止当前任务、关闭确认框并清空标记（始终开启） |
| 设置 › 语音 › 实时语音对话 | 免提连续对话：说出指令 → 回答（默认仅文字显示，可在「语音播报回答」另开本地朗读）→ 自动继续听下一句；播报期间保持监听，你一开口立即停播并转去识别你的话 |
| `Return` | 输入框中发送 / 确认 |
| `⌘ A` | 输入框内全选 |

- **录制与冲突检测**：在「设置 › 快捷键」点说话键或急停键旁的「录制」，直接按下新组合键；录制期间全局热键暂停，不触发原功能。校验规则：两个键不能相同；说话键必须含修饰键（⌃ ⌥ ⇧ ⌘）；急停键只能是 `Esc` 或含修饰键的组合；`⌘ Space`、`⌘ Tab`、`⌘ Q`、`⌘ H`、`⌘ M`、`⌘ W`、`⌥⌘ Esc`、`⌃⌘ Q` 等系统快捷键会被拒绝。冲突或无效时保留原设置，并在快捷键页内显示中英即时切换的原因提示（继续等待重新录制或点「取消」；录制说话键时按无修饰 `Esc` 取消）。

## 七、项目结构

```
Fledge/
├── README.md           中文精简说明（用户向）
├── README.en.md        英文说明（与中文版对应）
├── CHANGELOG.md        版本变更记录（1.0.0 → 1.2.3）
├── docs/DEVELOPMENT.zh-CN.md / DEVELOPMENT.md  本文档（完整工程说明）
├── Sources/Fledge/
│   ├── App/            AppDelegate（状态栏/弹窗/窗口/语言菜单）、AppModel（状态机）、HotkeyMonitor
│   ├── Core/           Localization（双语运行时）、Models、Providers、SettingsStore（设置/历史防抖后台持久化）、CommandParser（含增量流式行扫描 StreamingLineBuffer）、
│   │                   SafetyGate、LLMClient（SSE 流式）、AgentEngine（多轮观察-执行循环 / 任务代际防重复回调）、InputController、
│   │                   AuditLog（审计 JSONL / 脱敏 / 2MB×5 轮转 / 后台串行写入与持久句柄）、Diagnostics（诊断包 / 密钥擦除）、
│   │                   AccessibilityContext（前台应用 AX 可交互元素摘要：视觉排序/去重/裁剪/超时降级）、
│   │                   TokenEstimator（请求 token 估算：文本 + 图片瓦片 + 消息开销）、
│   │                   TextLocator（分层匹配/OCR 选择/坐标换算纯函数与失败文案）、VisionOCR、
│   │                   HumanInputMonitor（真实键鼠接管检测）、
│   │                   ScreenCapture（主屏截图压缩/按最大边长与质量编码/OCR 回退抓帧）、PermissionManager（含语音识别权限）、
│   │                   HotkeyBinding（HotkeyCombo 快捷键模型 / 录制器 / 冲突校验 / 事件匹配）、CameraManager（按需摄像头快照：一次性 AVCaptureSession + VideoDataOutput 取一帧即停、帧缩放/JPEG 编码、CameraIntent 意图识别）、
│   │                   SpeechManager（默认本地流式 Zipformer 语音识别状态机，可显式回退系统 Speech：部分结果 / 松开 / 静音 2 秒 / 45 秒超时）、
│   │                   VoiceSpeaker（默认本地 Kokoro 流式合成播报，可显式回退 AVSpeechSynthesizer：长文本分段队列，可被打断）、
│   │                   LocalVoice（本地语音运行时客户端：Python 常驻子进程 JSON-lines 协议）、AudioDevice（音频设备选择）、OverlayCenter
│   ├── UI/             Theme（界面主题与通用组件）、SharedViews、PopoverView、OnboardingView、
│   │                   OnboardingModelStep、ConsoleView、SettingsView、HistoryView、CameraViews（CameraSnapshotNotice / CameraPrivacyStatusNote，只显示状态与权限提示，不含摄像头开关）
│   └── Support/        main、Utilities、SelfTest、Bench（--bench 性能基准 / 启动与空闲探针）、MouseCheck、VoiceCheck
├── Resources/          Info.plist、LogoSource.jpg（羽毛 logo 源图）、Fledge.icns、FledgeIcon-1024.png、
│                       BrandMark.png（界面品牌标记）、StatusIcon.png（状态栏羽毛模板图标）、zh-Hans.lproj/、en.lproj/
├── scripts/            make_icon.py、sign_app.sh（稳定本地代码签名身份，升级保留已授权限）、build_app.sh（编译 + 发布前检查 + 自测）、make_dmg.sh（按版本号打包与 SHA256）、
│                       version.sh（版本号单一来源：版本与 build 号）、mock_llm.py、test.sh（一键构建+模拟 LLM+自测，--build-only / --selftest-only）、
│                       bench.sh（一键构建+基准测量）、setup_voice.py（一键安装本地语音环境与开源模型 Kokoro-82M / 流式 Zipformer，支持 --no-models / --force-download）、voice_service.py（本地 TTS/ASR 常驻服务）
├── screenshots/   中英文界面截图
├── .build/              编译产物 Fledge.app（generated/FledgeBuildInfo.swift 由版本脚本生成）
└── dist/               Fledge-1.2.3.dmg 及 SHA256
```

- Swift 5.9 / SwiftUI，无 Swift 第三方依赖；仅使用系统框架（SwiftUI、AppKit、ScreenCaptureKit、AVFoundation、Speech、CoreGraphics、ApplicationServices、Security、ServiceManagement、Combine）。语音默认使用本地开源模型（Kokoro-82M 语音合成 + 流式 Zipformer 中英语音识别，经 sherpa-onnx 在 Python 常驻子进程中离线推理）；系统 `Speech` / `AVSpeechSynthesizer` 仅作为设置中的显式回退（见「十、语音」）。
- 窗口为无标题栏的全尺寸内容视图 + 透明背景，红色/黄色/绿色交通灯悬浮在内容之上。
- **品牌 logo**：App 图标（`Fledge.icns`）、界面品牌标记 `BrandMark` 与状态栏图标均由用户提供的羽毛 logo（`Resources/LogoSource.jpg`：蓝色圆角方块 + 白色羽毛）经 `scripts/make_icon.py` 提取生成。App 图标与 `BrandMark.png` 保留圆角方块与透明外缘，状态栏使用仅保留白色羽毛的模板图标 `StatusIcon.png`（随深浅色菜单栏自动反色）。

## 八、审计日志、诊断包与清空数据

- **审计日志**（`Sources/Fledge/Core/AuditLog.swift`）
  - 位置：`~/Library/Application Support/Fledge/audit.jsonl`；追加写入，文件权限 `0600`（仅当前用户可读写）；单文件达 2 MB 时轮转为 `audit.jsonl.1 … audit.jsonl.4`，最多保留 5 个文件（当前文件 + 4 个归档），更旧的自动丢弃。
  - 可在「设置 › 隐私 › 记录审计日志」关闭；默认开启，关闭后不再写入。旧版设置 JSON 无该字段时按开启处理。
  - 每行一个 JSON 对象，字段：`ts`（UTC ISO-8601 含毫秒）、`mode`（`dryRun/background/drive/guide`）、`kind`（命令类型 `click/type/press/open/say/done/…`）、`arg`（脱敏后的参数）、`decision`（`allow/confirm/deny`）、`reason`（确认/拒绝原因，普通放行为空）、`elapsedMs`（耗时）、`result`（`done/failed/skipped/stopped/denied/ok`）、可选 `category`（安全类别）。示例：
    ```json
    {"ts":"2026-12-16T15:04:05.123Z","mode":"background","kind":"type","arg":"••••","decision":"confirm","reason":"凭据与密码：…","elapsedMs":184,"result":"done","category":"credentials"}
    ```
  - **脱敏规则**：① 安全输入框（`AXSecureTextField`）输入及含密码/口令/验证码/密钥/令牌/secret/token/password 等语义的 `type` 文本，或形如 `sk-…`、`Bearer …` 的凭据，参数整体记为 `••••`；② URL/表单参数 `key/token/secret/password/passwd/code/signature/auth/credential` 的值替换为 `••••`；③ 隐私模式下任何非空参数一律 `••••`；④ 参数截断至 240 字符。API Key 本身从不传入日志。
- **步骤耗时、失败原因与模型原始输出**：控制台活动流与历史详情每条步骤右侧显示耗时（`123 ms` / `1.2 s`），失败步骤以红色显示「失败原因：…」，被跳过步骤显示「未执行：…」；任务完整原始模型输出保存在 `TaskRecord.rawModelOutput`（旧历史 JSON 仍可解码），在控制台与历史详情中以可折叠的「模型原始输出」区块展示（默认折叠，等宽字体，可选中复制）。
- **导出诊断包**（设置 › 隐私 › 导出诊断包…）：保存为文本文件（默认文件名 `Fledge-Diagnostics-YYYYMMDD-HHmmss.txt`），包含应用版本、macOS 版本与架构、权限状态（屏幕录制 / 辅助功能 / 事件注入 / 麦克风 / 语音识别 / 本地语音）、脱敏后的设置 JSON（从结构上不含 API Key，`baseURLOverrides` 去 userinfo 并擦除敏感查询参数）、最近审计日志（末尾 64 KB）及生成时间。隐私模式下额外把审计参数全部脱敏、把 URL 查询值替换为 `••••`；导出前还会把当前钥匙串中所有已保存的 API Key 作为黑名单从全文替换为 `••••`。
- **清空全部数据**（设置 › 隐私 › 清空全部数据…，二次确认）：停止当前任务并静音审计，清除会话历史（`fledge.history.v1`）、审计日志及所有轮转归档（`audit.jsonl*`）、设置（`fledge.settings.v1` 并恢复默认值）、钥匙串中 `com.fledge.app` 下的全部 `apikey.*` 条目，同时清空内存缓存与界面状态。

## 九、自测与调试

- `--selftest [--mock URL]`：覆盖指令解析（含 mouse / drag 坐标与中文别名）、安全闸门、服务商目录、设置持久化、**中英文双语与术语一致性（品牌名、模式名、结果标签、服务商文案、指令摘要、系统提示词、观察反馈格式、报错信息、历史步骤摘要随语言切换）**、品牌资源打包（品牌标记 / 状态栏模板图标）、本地语音 TTS 合成 + 流式识别回环（`[local voice]` 7 项，未安装运行时显示 SKIP）、**语音引擎默认（`[voice engine]` 6 项：默认 local 开源引擎、未知/缺省值解析为 local、默认设置 JSON 不含 voiceEngine、旧设置解码保持 local、48 kHz 立体声 100 ms 缓冲转 16 kHz 单声道 Int16 3200 字节、电平换算允许 ±2 误差）**、模拟 LLM 流式解析、引擎完整循环，**多轮闭环（回传每步状态/详情/耗时/执行后前台并触发第二轮规划）、失败回填（失败步骤带明确提示换策略）、防空转（连续两轮无有效命令停止且不发第三轮请求）**，**分层定位（大小写/空白/全半角规范化、精确/前缀/包含优先级、OCR 候选择优、主屏坐标换算与 Retina/多显示器映射、OCR 仅回退不拖慢正常路径、中英失败原因及真实 Vision OCR 识别合成中英文图像）**，**安全判定升级（分级 confirm 类别+原因、规范化后逐条危险规则、AXSecureTextField 一律确认、会话放行仅内存且不覆盖危险/凭据、密码参数打码 ••••、中英双语文案）**，**上下文与 Token（AX 角色映射、空白/全半角/大小写归一、视觉顺序与同行按 x 排序、去重保留首个、中英摘要格式、48 字符截断、50 项与 1500 字符双重上限、无效 pid 快速降级、超时返回回退值、无权限返回空摘要、中英系统提示词与 userText/observation 的摘要段、CJK 1 字 1 token/其余 4 字符 1 token、消息开销与回复引导、图片瓦片估算与 JPEG 尺寸读取、不可读图片回退 765、base64 不计入文本、千分位格式化、仅保留最新截图的会话辅助、截图等比缩放/不放大/最小 2 px、截图设置默认值与上下界夹取、旧设置 JSON 兼容、多轮请求仅一张截图且每轮上报 token、非隐私模式发送 AX 摘要与隐私模式不调用 AX 提供者且不带截图）**，**快捷键与语音状态机（HotkeyCombo 相等/哈希忽略显示标签、标签与修饰符顺序、NSEvent 录制捕获、预设映射、说话键/急停键同键冲突、缺修饰键、急停键须 Esc 或含修饰键、系统保留组合拒绝、中英文冲突提示随 Loc.lang 即时切换、事件匹配与松开任一修饰键结束说话、设置字段往返与旧 JSON 兼容、旧 locale 默认迁移、SpeechLocale 跟随界面语言与显式固定、SpeechPermissionIssue 中英提示与设置锚点、SpeechTiming 2 秒/45 秒、SpeechStateMachine 授权→启动→监听→部分结果→松开/静音/超时→完成/回退/取消/失败全覆盖、音频电平阈值、长文本分段不丢字与越界硬切、语速映射、诊断包含语音识别权限）**，**流式扫描与持久化（StreamingLineBuffer 与 drainLines 逐字符等价、跨分片 CRLF 与 Unicode 分片、1000 字单字符分片输出一致及耗时对比、设置/历史防抖与合并写入、flush、wipeAll/clearHistory 取消待写、审计异步写入/脱敏/0600/轮转/清理）**，**取消与生命周期（stop() 只发出一次 .finished(.stopped)、运行中启动新任务只发出新任务回调且旧流不覆盖新回答、AppModel 连续任务停止重跑与历史后台落盘）**，**版本单一来源（fallback 为语义化版本、Bundle 版本与编译期版本一致、versionLabel 由版本派生）**，**按需摄像头快照（`[camera]`：快照器默认空闲无帧、内置/外接/虚拟相机选择优先级、帧等比缩放不放大与 JPEG 编码、CVPixelBuffer 转 CGImage、隐私开关默认关闭/往返/旧设置按关闭解码、测试模式一次性快照返回唯一一帧后回到空闲、无画面干净失败、拒绝授权返回 `.denied` 且不采集、清除失败标记、取消与同步关闭、中英文“看实物”/关闭/否定意图识别、摄像头系统提示词与用户文案、摄像头权限引导步骤与诊断字段 `camera` 且不含 base64 图像；`[camera app flow]`：默认空闲且开关关闭、开关关闭时提问只提示去隐私设置且不写历史、打开开关后仍空闲、隐私模式拒绝、自然语言提问拍一张并把图片作为输入交给模型回答（非视觉标记模型也同样通过，无“不支持视觉/摄像头”提示）、拍完即回到空闲、只观察不操作电脑且历史仅存文字、另一种自然说法同样命中、拒绝授权/拍摄失败的处理、“关闭摄像头”说明、关闭开关与清空全部数据复位并保持空闲、退出同步释放）；`[editing]` 16 项（主菜单 Edit 项 ⌘C/⌘V/⌘X/⌘A/⌘Z/⇧⌘Z 与 target=nil First Responder 路由、纯 Control+C/V 映射与 CapsLock、⌘ 组合和混合修饰符不拦截、只读视图/按钮拒绝、安全输入框识别、剪贴板组合禁止录为说话/急停键）**。
- 一键测试脚本：`bash scripts/test.sh`（或 `./scripts/test.sh`），依次执行 `scripts/build_app.sh --no-selftest` → 后台启动 `scripts/mock_llm.py` → 运行 `Fledge --selftest --mock …`，任一阶段或任一断言失败返回非 0；`bash scripts/test.sh --build-only` 只编译（仍执行静态发布检查）；`bash scripts/test.sh --selftest-only` 使用现有构建直接自测（供 `build_app.sh` 与手动复跑，不重新编译）。可选环境变量：`FLEDGE_TEST_PORT=18089` 固定模拟服务端口、`FLEDGE_LANG=en` 切换脚本提示语言。
- **当前基线：530 项断言全部通过**（`0` 失败，`0` 跳过；本机已安装本地语音运行时）。1.1.9 新增 12 项：`[confirmation]` 6 项（确认面板显示时键鼠移动不触发暂停/停止、面板外仍正常接管、驱动模式风险操作确认一次后继续、拒绝后任务以 `.stopped` 结束无死锁且步骤标记为已拒绝跳过）、`[app lifecycle]` 中拒绝/取消状态 3 项、实时语音迁移 2 项（旧设置 `speakReplies` 回到仅文字、手动重开保留）及回声判定 1 项（4 个断言）；1.2.0 新增 `[model api]` 29 项（服务商域名识别、`/models` 地址与响应解析、去重/过滤/元数据/视觉启发式、mock 识别与 401、统一入口切换/演示往返、下拉填充与自动选择、`resolveModel()` 沿用现有流程、空列表/无效 Key/非法列表/无 Key 等异常处理）。若未运行 `scripts/setup_voice.py`，`[local voice]` 的 7 项会显示 `SKIP`，脚本汇总为 **523 项通过 / 7 项跳过**；此时仍以退出码 0 视为通过，完整环境以 530 项为基线。1.2.3 新增 18 项 `[context memory]`（默认开启/旧设置兼容、中英偏好语句识别、8 轮与长度截断、偏好条数上限、空记忆不注入、渲染含对话/任务状态/偏好且不含权限状态、首条记录并持久化、后续指令 d=1 t=1 p=1、轮次顺序、关闭开关、隐私模式、新会话、清除历史、关闭历史保存仅进程内、wipeAll 删除）。
- **发布前检查与打包**：`bash scripts/build_app.sh`（默认，不加 `--no-selftest`）在编译后逐项打印 `[PASS]` / `[FAIL]`，任一失败以非 0 退出：
  1. **无第三方依赖**：根目录无 `Package.swift` / `Podfile` / `Cartfile` / `Carthage` / `Pods` / `vendor` 等依赖清单；`Sources/Fledge` 仅 `import` 系统框架白名单（AVFoundation、AppKit、ApplicationServices、AudioToolbox、Carbon、Combine、CoreAudio、CoreGraphics、CoreImage、CoreVideo、Darwin、Foundation、ImageIO、ScreenCaptureKit、Security、ServiceManagement、Speech、SwiftUI、Vision）；`otool -L` 显示二进制仅链接 `/System/Library` 与 `/usr/lib`；
  2. **图标与品牌资源**：`Fledge.icns` 可被 `iconutil` 展开且含 `16x16` 与 `512x512@2x` 图标，`BrandMark.png`、`StatusIcon.png`、`voice_service.py`、`setup_voice.py` 均已打包；
  3. **本地化资源**：`zh-Hans.lproj/InfoPlist.strings` 与 `en.lproj/InfoPlist.strings` 均存在且含 `CFBundleDisplayName`、`NSMicrophoneUsageDescription`、`NSSpeechRecognitionUsageDescription`、`NSCameraUsageDescription`；
  4. **Bundle 元数据**：`Info.plist` 通过 `plutil -lint`，图标键 / 可执行文件名 / `PkgInfo`（`APPL????`）完整；
  5. **版本写入**：`Contents/Info.plist` 的 `CFBundleShortVersionString` / `CFBundleVersion` 与 `scripts/version.sh` 一致，`.build/generated/FledgeBuildInfo.swift` 由同一来源生成（改版本只需编辑 `scripts/version.sh`）；
  6. **签名校验**：`codesign --verify --deep --strict` 通过；优先由 `scripts/sign_app.sh` 用稳定本地身份签名（designated requirement 固定为 `identifier "com.fledge.app" and certificate root = H"…"`，升级保留已授权限），不可用时回退 Ad-hoc；
  7. **自测**：调用 `scripts/test.sh --selftest-only`，`--selftest` 全部断言通过且输出 `== ALL PASS ==`（`--no-selftest` 或 `FLEDGE_SKIP_SELFTEST=1` 可跳过）。
  `bash scripts/make_dmg.sh`（卷图标与 `.dmg` 文件图标均使用品牌徽标 `Resources/Fledge.icns`，并清理打包暂存目录）读取 `scripts/version.sh`，先校验 `.build/Fledge.app` 的版本与 build 号一致，再生成 `dist/Fledge-1.2.3.dmg`（`hdiutil verify` 校验）并在 `dist/` 写入 `Fledge-1.2.3.dmg.sha256`（内容为 `<sha256>  Fledge-1.2.3.dmg`，可在 `dist/` 内直接 `shasum -a 256 -c` 校验）。
- **性能基准复现**：`bash scripts/bench.sh [--no-build] [--rounds N]` 依次编译应用、启动模拟 LLM、运行 `Fledge --bench --mock …` 并输出可解析的 `BENCH <key> <value> <unit>` 行（同时保存到 `.build/bench/bench-latest.log`）。覆盖指标与测量方法：
  - 冷启动到菜单栏图标出现：`Fledge --bench-launch` 从进程入口计时到状态栏按钮窗口可见，运行 5 次取中位数（同时给出脚本外部 wall time）；
  - 空闲 / 运行中 RSS：真实 GUI 空闲驻留由 `Fledge --bench-idle` 启动 2 秒后读取；无界面基准进程在启动后测空闲、在流式任务进行中用后台采样器记录峰值（`phys_footprint` 与 `resident_size` 双指标）；
  - 1000/2000/4000 字 SSE 流式解析：`scripts/mock_llm.py` 的 `bench-sse:<n>` 场景以单字符分片无间隔返回，测量 `AgentEngine` 从 `run` 到 `.finished` 的耗时并校验接收字符数，用于验证流式解析由 O(n²) 变为线性；
  - 100 条历史渲染：构造 100 条含步骤的记录，`NSHostingView(HistoryView)` 完成离屏布局 + 绘制（含位图回读）计时，取中位数；
  - 连续 20 次任务：同一 `AgentEngine` 连续执行 20 个 `bench-quick` 任务，记录完成数、回调次数与前后 `phys_footprint` / RSS 差值；
  - 窗口生命周期：`Fledge --bench-window` 打开历史窗口→关闭→校验注册表移除且窗口释放→重新打开，输出各项标志。
- **多轮闭环执行**（`AgentEngine.runRemote`）：首轮及后续每轮都保留 SSE 流式逐行解析并立刻执行；一轮结束后若执行过动作且模型未输出 `done` / `ask`，就把本轮 `StepObservation` 整理为精简上下文作为新的 `user` 消息发回模型继续规划，直到 `done` / `ask` 或用户停止（不设步数上限）。不依赖 function calling，兼容 DeepSeek / Qwen 等 OpenAI 兼容接口；历史与结果展示语义不变。每轮回传格式（中/英随界面语言）：
  ```
  #1 | 状态：done | 命令：click "搜索框" | 耗时：12ms | 详情：点击「搜索框」 | 执行后前台：Safari — 搜索
  #2 | 状态：failed | 命令：click "不存在的按钮" | 耗时：305ms | 详情：没有找到「不存在的按钮」：辅助功能文本匹配未找到（已尝试精确、忽略大小写/空白/全半角、包含/前缀）；OCR 已识别 8 段文字但仍无匹配… | 执行后前台：Safari — 搜索
     ⚠ 该命令失败，请换策略。
  ```
  英文界面为 `#1 | status: done | command: ... | elapsed: 12ms | detail: ... | foreground after: Safari — Search`，失败步骤附 `⚠ This command failed — try a different approach.`，跳过步骤附 `↳ This step was skipped; change strategy or ask the user.`。消息末尾附最新屏幕上下文（前台应用、窗口标题、主屏与截图像素尺寸）、前台应用可交互元素摘要（隐私模式为空）及可选最新截图；对话中始终只保留本轮最新截图以控制 token。若某轮没有解析出任何新命令，引擎发送一次提醒（`PromptBuilder.emptyRoundNudge`）再试一轮，**连续两轮无有效新命令即停止**并提示“模型连续两轮没有返回可执行的新命令，已停止。”，避免空转。
- 脚本规避的不稳定点与处理方式：
  - **图形会话依赖**：`--selftest`、模拟 LLM 与引擎循环均为无界面运行，不启动 `NSApplication`、不请求屏幕录制 / 辅助功能 / 麦克风权限；脚本检测 `launchctl managername`，非 `Aqua` 会话只打印提示不阻塞。依赖真实窗口、鼠标与麦克风的 `--mousecheck` / `--voicecheck` 不纳入该脚本；CI 中可用 `--build-only` 仅验证构建。
  - **端口占用**：默认使用 `18089`；若已被占用，自动在 `18089–18120` 中选择空闲端口，并把实际 URL 传给 `--selftest`，避免误连残留服务；若通过 `FLEDGE_TEST_PORT` 指定固定端口且被占用，则明确报错并以非 0 退出。
  - **mock 就绪竞态**：启动后台进程后以 `POST /v1/chat/completions` 轮询 `choices` 响应作为就绪条件（最长约 15 秒、每 0.1 秒一次），不使用固定 `sleep`；若 mock 进程提前退出立即失败并输出其日志尾部。
  - **残留进程与临时目录**：`trap` 在 `EXIT / INT / TERM / HUP` 时终止 mock 子进程（超时后 `SIGKILL`）并清理 `mktemp` 临时日志；启动后 `disown` 避免系统 bash 3.2 在清理时输出 `Terminated: 15` 作业提示。
  - **系统 bash 3.2 与中文文案**：脚本不使用 bash 4+ 语法；对紧邻中文全角标点的变量统一使用 `${VAR}` 花括号写法，避免 bash 3.2 变量名解析吞掉多字节字符。仅依赖系统 `bash`、`curl`、`python3`（运行 mock 所需）与 Xcode 命令行工具，无第三方依赖。
- `--voicecheck [--mock URL]`：实机验证**默认本地语音引擎**——Kokoro-82M 本地合成经 `AVAudioEngine` 播放（校验 `lastUsedEngine == .local` 并记录首段出声延迟 `first_chunk`）、麦克风采集经本地流式 Zipformer 识别（检查边听边出的部分结果非空且与整句文本重合度 ≥ 0.45）、免提实时对话全链路（本地播报回答 → 自动继续监听 → 说出指令 → 模型响应 → 步骤执行 → 再次本地播报 → 再次监听）；测试前把设置 `voiceEngine` 显式设为 `local`。
- `--mousecheck`：实机验证鼠标操控——移动指针、坐标点击、中文输入法下输入文本、双击选中、右键上下文菜单、拖拽窗口、滚动滚动条，以及人工接管（合成事件不误触发、真实输入触发、被取消的驱动会话拒绝动作、移动途中可被中止）。
- `--permcheck`：打印辅助功能、事件注入、屏幕录制、麦克风、语音识别与摄像头权限状态（诊断包的权限段同步包含 `camera`）。
- **分层定位真机验证**：
  - **已授权**（系统设置 › 隐私与安全性 › 系统与 App 保护覆盖（旧版叫“辅助功能 / 无障碍”）中允许初羽，并打开屏幕录制）：先在预演模式发 `click "不存在的按钮XYZ"`，确认返回中英双语失败原因（辅助功能各层未匹配 + OCR 识别文字段数/无匹配）、不点击；再对屏幕上可见但 AX 取不到文本的控件（如画布/图片文字）发 `click "可见文字"`，确认经 OCR 回退命中且预演只显示标记；最后切到「驱动」并二次确认后重复，确认真实点击落在文字中心。
  - **未授权**（在系统设置关闭初羽的「辅助功能」与「屏幕录制」后重启应用）：发 `click "任意文字"`，确认不移动指针、不点击，并明确提示缺少辅助功能 / 屏幕录制权限及授权路径；再关闭辅助功能但只保留屏幕录制，确认仍能走 OCR 回退且失败时原因同时说明两项权限状态。
- 界面预览参数（不影响正常使用）：
  - `--window popover | console | settings | history`：直接打开对应窗口；
  - `--window settings --settings-pane general|models|voice|safety|shortcuts|privacy|about`：打开设置指定分区；
  - `--window onboarding --onboard-step agent|share|permissions|voice|practice`：打开引导指定步骤；
  - `--window confirm`：预览敏感操作确认面板；
  - `--lang zh | en | system`：指定界面语言（写入设置）；
  - `--auto-switch-lang zh | en`：启动 1.5 秒后自动切换语言，用于验证同一进程内界面即时切换。
- 权限：在「系统设置 › 隐私与安全性」中可授权屏幕录制、「系统与 App 保护覆盖」（macOS 27 中文名；旧版系统称“辅助功能 / 无障碍”，英文为 Accessibility / System & App Protection Override，位于 隐私与安全性 内，不是左侧顶层的「无障碍」功能页）、事件注入（驱动模式鼠标键盘）、麦克风（默认本地语音输入与播报只需此项）与语音识别（仅切换到系统语音回退时需要）。**一键授权引导**：控制台左侧权限面板的「一键授权」/「去授权 ›」、首次引导第 3 步、设置 › 快捷键「一键授权引导」、语音权限提示，或任何步骤因缺权限失败时，应用会直接用深链打开对应设置页（`Privacy_Accessibility` / `Privacy_ScreenCapture` / `Privacy_Microphone` / `Privacy_SpeechRecognition`），并在屏幕右侧浮出置顶引导窗口（`PermissionGuideView`）：按当前 macOS 版本列出编号步骤（macOS 27：点「初羽」右侧 ⓘ → 把「允许系统与 App 保护覆盖」和「控制整台 Mac 和所有 App」设为允许 → 系统确认点「允许」），每 0.4 秒轮询真实授权状态，授权生效的瞬间自动打勾并收起；窗口内提供「打开系统设置」「重新检查」「在访达中显示」「重启初羽」，打开约 8 秒后提示“已在系统设置里设为允许，但这里还显示未授权？”。**自动重启生效（1.1.5）**：macOS 27 的「系统与 App 保护覆盖」授权（以及屏幕录制、事件注入）只对重启后的新进程生效——已运行的旧进程会一直报告未授权。因此引导打开后，当你从系统设置切回初羽（点一下浮动的引导窗口即可）时，应用会自动重启一次（保留已打开的控制台/引导窗口与输入框中未发送的文字），新进程立即确认授权并显示绿色 ✓；无需手动点「重启初羽」，也不用重装或重新授权。正在执行任务时不自动重启。列表里没有「初羽」时点列表下方「+」添加「应用程序」里的 Fledge.app，或从访达拖入。未授权时仍可使用「预演 / 引导」与演示模型体验全部流程。**摄像头（按需申请，1.1.8）**：权限列表中的「摄像头」同样走这套引导——`PermissionKind.camera` 对应 `Privacy_Camera`，在引导浮窗里列出「系统设置 › 隐私与安全性 › 摄像头」步骤；打开「设置 › 隐私 › 按需拍摄摄像头画面」隐私开关时或首次真正拍摄前，系统弹窗会显示本地化后的 `NSCameraUsageDescription` 用途说明；若曾拒绝，设置里的权限状态行显示未允许并提供「请求权限」跳到「摄像头」列表（或浮出引导窗口），提问时则直接提示去系统设置打开「初羽」。授权后摄像头仍默认关闭、不持续采集，只在明确提问时临时拍一张。与辅助功能/屏幕录制不同，摄像头授权在当前进程即时生效，不会触发自动重启。
- **升级保留授权（稳定签名身份）**：`scripts/sign_app.sh` 首次构建时在 `~/Library/Application Support/Fledge/Signing/` 创建专用钥匙串与自签代码签名证书（不进入登录钥匙串，构建后立即还原钥匙串搜索列表），之后以该稳定身份签名，designated requirement 固定为 `identifier "com.fledge.app" and certificate root = H"…"`；因此覆盖安装新版本后，此前授予的屏幕录制 / 辅助功能授权仍然有效（早期 Ad-hoc 签名按 cdhash 绑定，每次更新都会失效并表现为“已经设置了权限却还提示没设置”）。创建失败自动回退 Ad-hoc，不影响构建。

## 十、语音（本地开源模型：自然合成 / 流式识别 / 低延迟实时交互）

- **默认引擎：本地开源模型（完全离线）**：语音合成使用 **Kokoro-82M v1.1**（多语言 int8 模型，103 个音色，中文默认 `zf_001`、英文默认 `af_maple`，24 kHz 自然语音；`lexicon-zh`、`lexicon-us-en`、`lexicon-gb-en`、`phone-zh.fst` / `number-zh.fst` / `date-zh.fst` 与 espeak-ng 音素数据随模型提供）；语音识别使用 **sherpa-onnx 流式 Zipformer 中英双语模型**（`encoder/decoder/joiner-epoch-99-avg-1.int8.onnx`，中英混合识别、边说边出部分结果、端点检测自动收尾）。两者由 `scripts/voice_service.py` 常驻子进程（JSON-lines 协议，`LocalVoice` 客户端）在 `~/Library/Application Support/Fledge/Voice/`（独立 venv + models，由 `scripts/setup_voice.py` 安装）内本机推理，不调用任何在线服务，也不依赖系统「听写」。
- **语音引擎选择与回退**：`VoiceEngineKind`（`.local` 默认 / `.system` 回退，rawValue 存设置 `voiceEngine`；缺省或未知值一律解析为 `local`，旧设置 JSON 无该字段时按 `local` 处理）。「设置 › 语音 › 语音引擎」默认选中「本地开源模型」，可显式切换为「系统语音（回退）」（Apple `Speech` / `AVSpeechSynthesizer`）。本地引擎只需麦克风权限；系统回退需要麦克风 + 语音识别。设置页与首次引导的引擎状态卡随所选引擎切换，本地模型未安装时提示运行 `python3 scripts/setup_voice.py`。应用启动后后台预热模型（`prewarm`），退出时关闭子进程。
- **本地语音合成与低延迟播放**（`Core/VoiceSpeaker.swift`）：
  - 长文本由 `VoiceSpeaker.segments(of:maxLength:)` 按句号/问号/感叹号/分号/换行等边界分句并合并为不超过 180 字的片段（超长句按长度硬切，保留全部字符），逐段请求 `LocalVoice.speak(text:locale:speed:)`；语速倍率 0.7–1.4 映射为模型 speed；
  - 子进程边合成边以 `tts_audio` 流式回传 24 kHz Int16 单声道 PCM（带 `sr` 与进度），收到首段音频即转 Float32 送入 `AVAudioPlayerNode`（`AVAudioEngine`，`scheduleBuffer(..., completionCallbackType: .dataPlayedBack)`）开始播放，不等整句合成完；一段播完再请求下一段，做到首段即出声的低延迟自然朗读；
  - 队列自然播完触发 `onFinished` → 实时对话模式下自动继续监听；`stopSpeaking()`、新任务 / 新回答、或按下说话键会立即 `LocalVoice.stopSpeaking()` + 停止音频引擎并清空队列（新合成请求会自动打断旧 TTS，旧回调按 token 忽略，不会误停新播报）；播报与语音输入互不阻塞。
  - **系统语音回退**（`engine: .system`）：每段生成一个 `AVSpeechUtterance`（音色随 `zh-CN` / `en-US`，语速为系统默认 × 倍率）依次入队，`stopSpeaking(at: .immediate)` 立即打断。
- **语音输入状态机**（`Core/SpeechManager.swift`，纯逻辑 `SpeechStateMachine` 可无界面自测，本地与系统回退共用）：
  - 阶段：`idle → requestingPermission → starting → listening → finishing → idle`，失败进入 `failed`（可从 `failed` 重新 `start`）；
  - 事件：`start` / `permissionGranted` / `permissionDenied(issue)` / `failure(msg)` / `captureStarted` / `partial(text)` / `release` / `silenceTimeout` / `maxDuration` / `final(text)` / `cancel`；
  - **本地引擎路径（默认）**：只需麦克风权限（不请求系统语音识别）→ `LocalVoice.startASR(locale:)` 打开本地识别流 → `AVAudioEngine` 输入节点 tap 采集 → `SpeechManager.pcm16kMono(from:)` 把任意采样率/声道转为 16 kHz 单声道 Int16（线性插值 + 声道平均 + 归一化）同时计算 RMS 电平 → `LocalASRFeeder` 在串行队列累积 100 ms（3200 字节）即经 `asr_audio` 分片送入 → 子进程持续回传 `asr_partial` 实时写入输入框（`onUpdate`）→ `release`（松开说话键 / 再点麦克风）/ `silenceTimeout`（2 秒无语音活动）/ `maxDuration`（45 秒上限）时发送尾部音频并 `asr_stop` → `asr_final`（`reason: endpoint|stop`）自动 `deliver(text)` 发送；`cancel`（Esc / 停止任务 / 清空数据）立即 `asr_cancel` 丢弃并复位音频。识别完全离线，中英混合随说随出。
  - **系统回退路径**（`engine: .system`）：`requestPermissions`（检查麦克风 `AVCaptureDevice` 与语音识别 `SFSpeechRecognizer` 授权，未决定时向系统申请）→ `startCapture`（建立识别请求，`shouldReportPartialResults = true`，支持时开启本地识别 `requiresOnDeviceRecognition`，输入节点 tap 送入识别器）→ 部分结果写入输入框 → 松开 / 静音 / 超时触发 `stopCapture`（1.2 秒内等最终结果，失败则用最后部分结果兜底）→ `final(text)` 自动发送或回到 `idle`。
  - **实时部分结果**：`listening` 期间 `SpeechManager.onUpdate` → `AppModel.transcript/draft`，面板/控制台输入框与活动流「正在听：…」实时刷新；松开或静音 2 秒 / 超时后 `onFinish` 自动 `ask(transcript)`。
- **权限提示与「去设置授权」**：`SpeechPermissionIssue`（`.microphone` / `.speechRecognition` / `.both`）在识别前检查权限失败时写入 `SpeechManager.permissionIssue`，中英文提示随 `Loc.lang` 即时切换；本地引擎只可能提示麦克风，系统回退才可能提示语音识别。`PermissionManager` 提供 `speechRecognition` 状态与 `requestSpeechRecognition()`（每 2 秒刷新，首次引导与设置 › 语音均显示）。设置 › 语音、控制台活动流错误卡片与引导第 4 步会在缺少权限时显示提示及「去设置授权」按钮（打开对应系统设置页 `Privacy_Microphone` / `Privacy_SpeechRecognition`）与「请求授权」按钮。`Info.plist` 与 `InfoPlist.strings` 含 `NSMicrophoneUsageDescription`、`NSSpeechRecognitionUsageDescription`。
- **识别与朗读语言**：`SpeechLocale` 支持 `auto`（默认，跟随界面语言：中文界面 → `zh-CN`，英文界面 → `en-US`）、`zh-CN`、`en-US`；`Settings › 语音` 可单独指定，指定后切换界面语言不再改变它。旧版设置里默认的 `zh-CN` 通过 `localeVersion` 一次性迁移为 `auto`（显式选择的 `en-US` 保留）。本地引擎按该语言选择音色（中文 `zf_001` / 英文 `af_maple`）与识别模型（中英双语同一模型）。
- **快捷键录制与冲突检测**（`Core/HotkeyBinding.swift`）：`HotkeyCombo`（键码 + ⌃⌥⇧⌘ 修饰键 + 显示标签，相等/哈希只比较键码与修饰键）、`HotkeyRecorder`（设置页录制，Esc 取消说话键录制）、`HotkeyValidator`（同键冲突、说话键需修饰键、急停键须 Esc 或含修饰键、系统保留组合）与 `HotkeyMatcher`（精确匹配、松开任一修饰键结束说话）。`HotkeyMonitor` 同时支持可配置说话键与急停键（连按两次 0.8 秒内触发），录制期间自动暂停全局监听且不吞按键。
- **音频设备**：默认使用系统输入/输出设备；`--voicecheck` 将麦克风输入固定到内置「MacBook Pro 麦克风」、输出固定到「MacBook Pro 扬声器」以便声学回环测试。

## 十一、已知限制

- 仅提供 arm64 构建；Ad-hoc 签名未经过 Apple 公证，首次打开需手动放行。
- 桌面自动化依赖辅助功能与事件注入授权：未授权时「后台 / 驱动」点击会退化为标记或提示，不会真正操作系统；后台模式不能移动指针与拖拽，需切换到「驱动」模式。
- 多轮观察依赖当前模型支持图片输入（视觉模型）才能看到每轮的新截图；纯文本模型虽会收到每步的文字执行结果与前台应用可交互元素摘要，但看不到画面布局，复杂图标 / 画布操作建议改用视觉模型。
- 文本输入 `type` 采用剪贴板粘贴实现（发送 `⌘V`，随后恢复原有剪贴板内容），以兼容中文输入法等无法接收合成 Unicode 按键的环境；若目标应用禁用粘贴（如密码框、安全输入模式），会回退为直接投递键盘事件并可能受输入法影响。
- 默认语音使用本地开源模型（Kokoro-82M TTS + 流式 Zipformer ASR），首次使用前需运行 `python3 scripts/setup_voice.py` 安装（本机约 480 MB，位于 `~/Library/Application Support/Fledge/Voice/`），之后完全离线运行、仅需麦克风权限，不依赖在线服务或系统「听写」。未安装时可在「设置 › 语音 › 语音引擎」切换为「系统语音（回退）」（需要系统语音识别权限，部分环境下系统识别需要联网或已开启系统「听写」，音色取决于 macOS 自带语音）。本地模型为 CPU 推理：本机实测中文约 5 秒文本合成 4.99 s、首段出声 1.42 s、RTF 0.76，流式识别 RTF 0.03；硬件较弱时延迟相应增加。
- 豆包·火山方舟需填写自己的推理接入点 ID（模型 ID 形如 `ep-...`）。
- 应用未做账号/云同步，所有数据均在本地（钥匙串 + UserDefaults）。
- 应用内界面语言与系统语言相互独立；系统级菜单（如系统权限弹窗、通知）跟随系统语言。「跟随系统」按系统首选语言解析为中文或英文。
