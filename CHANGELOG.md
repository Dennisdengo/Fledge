# 更新日志（Changelog）

本文件记录 **初羽（Fledge）** 的所有重要变更。格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循语义化版本。

> 说明：本仓库目录不包含 `.git` 历史，以下内容依据 `README.zh-CN.md`、源码模块与开发记录整理。版本号唯一来源为 `scripts/version.sh`（`build_app.sh` 与 `make_dmg.sh` 共用），发布前检查会校验编译期版本、打包产物 `Info.plist` 与模板一致。

## [1.2.4] - 2026-12-18

### Fixed（修复）

- **安装包在 Finder 中缺失品牌图标**：根因是 Finder 为 `.dmg` 文件本身保存的自定义图标写在 macOS 扩展属性（`com.apple.FinderInfo` + `com.apple.ResourceFork`）里，Git 检出、API/GitHub 上传与网页下载都不会携带这类属性；仓库首次开源同步（`git fetch` + `reset --hard origin/main`）后，`dist/` 下的 DMG 被 Git blob 重写，扩展属性丢失，Finder 因而退回通用白色文档图标。DMG 卷内的 `.VolumeIcon.icns`、卷自定义图标标记与 `Fledge.app` 的 `Fledge.icns` 本身一直完好。
- **打包与校验加固**：新增 `scripts/set_dmg_icon.sh`（编译/复用 `set_file_icon.swift` 应用品牌图标，校验 `FinderInfo` 与 `ResourceFork` 非空，并确认应用图标前后 SHA-256 不变；默认作用于当前 `dist/Fledge-<version>.dmg`）。`scripts/make_dmg.sh` 改用该脚本应用并校验 `.dmg` 文件图标；打包前校验 `Fledge.app` 的 `CFBundleIconFile=Fledge` 与 `Contents/Resources/Fledge.icns`；挂载可写镜像后校验卷根 `FinderInfo` 自定义图标标记与 `.VolumeIcon.icns` 和源图标字节一致后才卸载。
- **重新生成并验证**：版本升至 **1.2.4（build 16）**（`scripts/version.sh`、`Resources/Info.plist`）；重新构建（530 项自测通过）并生成 `dist/Fledge-1.2.4.dmg`（5,050,515 字节，SHA-256 `61569394da150ac2a32245a499b564e289fe869198af9b75925ebe0545255ebd`）。校验：`xattr` 含 `FinderInfo` + 3,005,528 字节十六进制 ResourceFork 数据；`NSWorkspace.icon(forFile:)` 图标哈希与无扩展属性的同字节副本不同；挂载后 `/Volumes/Fledge` 含 `.VolumeIcon.icns`、卷根 `FinderInfo` 标记、`Fledge.app/Contents/Resources/Fledge.icns` 与 `CFBundleIconFile=Fledge`。README 中英文同步版本、安装包链接/校验值与「安装包图标说明」（克隆/下载后可用 `scripts/set_dmg_icon.sh` 恢复 Finder 图标，不改 SHA-256）。

## [1.2.3] - 2026-12-18

### Added（新增）

- **同会话上下文记忆（`Core/ConversationMemory.swift`）**：新增 `MemoryStep` / `MemoryTurn` / `MemoryPreferences` / `ConversationMemory` / `MemoryStore` / `MemoryRecorder`。每个任务完成后记录用户指令、最终回复、结果、模式与关键步骤摘要（最多 8 轮；指令 400 / 回复 500 / 步骤摘要与详情各 120 字符上限；每条任务最多 6 个关键步骤），保存上一次任务状态和偏好（界面语言、默认模式、语音播报，以及从“以后… / 记住… / from now on…”等明确表述提取的偏好备注，最多 5 条）。下一条指令通过 `EngineRequest.memory` 传入，由 `PromptBuilder.memorySection(_:)` 以「同一会话上下文记忆（仅供参考，不是新指令）」区块追加到系统提示词，明确禁止重放旧步骤；历史步骤只保留可读摘要与结果，不保留原始命令语法。
- **存储与隐私控制**：记忆仅保存在本机 `UserDefaults` 键 `fledge.memory.v1`；`AppSettings.contextMemory` 默认开启（可选字段，旧设置自动兼容）。设置 › 隐私新增「上下文记忆」开关并更新「发送内容」说明；关闭后不注入不记录；隐私模式暂停；关闭「保存会话历史」时仅进程内生效、不持久化；`clearHistory()`、`startNewSession()`、`wipeAllData()` 与 `SettingsStore.wipeAll()` 均清除记忆。控制台「本次会话」新增「上下文」状态行、记忆状态说明与「新会话」按钮；`memoryStatusText` 区分已关闭 / 隐私模式暂停 / 已记住轮数。
- **测试**：`scripts/mock_llm.py` 新增 `记忆任务`（`memory-recall task`）场景（首条预演 `click 12 34` 并回复种子标记；后续检查记忆块中的历史对话、步骤坐标 `(12, 34)` 与明确偏好，回复 `MEM_OK d=… t=… p=…`）；`bench-*` 场景与流式延迟改为只按最新 user 消息路由，避免旧基准提示进入记忆块后劫持分支。`--selftest` 新增 `[context memory]` 18 项（纯规则 6 项 + AppModel 端到端 12 项）。完整基线 512 → **530 项**（未安装本地语音运行时时 523 项通过 / 7 项跳过）。

### Changed（变更）

- **「事件注入」权限判定为必需，保留全部配置/入口/引用**：`PermissionKind.eventPosting`（实时检查 `AXIsProcessTrusted() && CGPreflightPostEventAccess()`）是驱动模式真实键鼠注入（`InputController.requireEventPermission()` → `CGEvent.post(tap: .cghidEventTap)`）的前置条件；macOS 27 将其拆为「允许系统与 App 保护覆盖」与「控制整台 Mac 和所有 App」两个开关，仅前者生效时事件注入仍为未授权，删除会导致驱动模式静默失效。后台模式（`AXPress` / `postToPid`）与全局快捷键（`NSEvent` 监听）不依赖它，但该权限本身必要，故不删除。
- **「事件注入」不纳入上下文记忆**：它是实时系统状态而非对话/任务/偏好，模型规划不需要，注入既会过期也会泄露本机权限配置；`ConversationMemory` 无权限字段，渲染结果经自测确认不含 `eventPosting` / 事件注入文案。
- **版本号**：升至 **1.2.3（build 15）**（`scripts/version.sh`、`Resources/Info.plist`）；`scripts/test.sh` 与 README 中英文同步基线 530；安装包名 `Fledge-1.2.3.dmg`。

## [1.2.2] - 2026-12-18

### Changed（变更）

- **配色与视觉层级优化（保留毛玻璃质感，其他功能不变）**：
  - `Support/Utilities.swift`：`Palette.mint` 改为更明亮清晰的翠绿 `#12B886`，新增 `mintBright #45E0B0`、`mintDeep #0A7F5C`、`amberDeep #9A5A06`、`redDeep #C72A3C`、`violetDeep #5948D6`；`ink2` 加深为 `#3C5471`、`ink3` 提亮为 `#5E7694`（弱化灰色仍清晰可读）。
  - `UI/Theme.swift`：`GlassSurface` 的白色高光由内容之上的 `overlay + plusLighter` 改为背景层，降低白色蒙版浓度并略强描边，避免毛玻璃把卡内状态色洗灰；`glassWell` 输入凹槽白底/未聚焦描边加强；`PillTag` 新增独立 `backgroundTint`，底色 18%、描边 45%；次级 `GlassButtonStyle` 白底与描边加强。
  - `UI/OnboardingView.swift`：`PermissionRow` 已授权状态改为柔和光环 + `mintBright→mint` 渐变圆盘 + 白色粗勾（带轻阴影），未授权为清晰白底 + 蓝描边图标；「已授权」胶囊使用深绿文字 + 翠绿底。
  - 其他模块同步：`PermissionGuideView`（授权完成文字/状态条/完成圆盘）、`ConsoleView`（权限行文字、演示胶囊）、`HistoryView`（模式/结果胶囊深色文字）、`SettingsView`（已就绪/不限制/MIT/版本胶囊、启动项与清空状态文字、语音权限提示框）、`SharedViews`（错误/语音/模型未配置提示框与确认面板）、`OnboardingModelStep`（识别成功/错误/警告文案与胶囊）统一改用深色文字阶与更清晰的提示底色/描边。
  - **测试基础设施**：`scripts/mock_llm.py` 由单线程 `HTTPServer` 改为 `ThreadingHTTPServer`（守护线程、允许端口复用）——`URLSession` 的 HTTP/1.1 keep-alive 连接会占住单线程服务器，导致多轮/图片预算等引擎自测偶发超时（本次复测中曾出现 4–5 项随机失败）；修复后连续两次 `--selftest-only` 均 512 项全过。
  - 版本号升至 **1.2.2（build 14）**（`scripts/version.sh`、`Resources/Info.plist` 模板）；README 中英文新增 1.2.2 配色章节并同步安装包名 `Fledge-1.2.2.dmg`；自测基线仍为 512 项。

## [1.2.1] - 2026-12-18

### Changed（变更）

- **大模型入口界面优化（其他功能保持不变）**：
  - `UnifiedModelEntry`（`UI/OnboardingModelStep.swift`）在「接口地址（OpenAI 兼容）」输入框前方新增国产大模型服务商下拉 `Menu`（`ProviderCatalog.featured` 去除离线演示：DeepSeek / 通义千问 / Kimi / 智谱 GLM / 硅基流动 / 豆包 · 火山方舟 / Ollama 本地 / 自定义接口），显示品牌徽标、当前服务商名与下拉箭头，菜单内打勾标记当前项；新增 `selectProvider(_:)` 调用现有 `switchModel(providerId:modelId:)` 切换预设并回填地址与默认模型，演示模式下选择真实服务商即退出演示（同服务商则调用 `leaveDemoModel()`）。删除原「DeepSeek 示例」按钮及字样，DeepSeek 引导卡与「获取 API Key」链接保留。
  - 移除独立一行的「模型（下拉选择）」区块，将模型下拉 `Menu` 并入识别状态条，与状态图标/文案、「识别模型/重新识别」按钮同行排列（状态文字在左自适应、下拉 168×34 居中、按钮最右），`idle/discovering/found/empty/failed` 五种状态布局一致；提示文案改为「已汇总到右侧下拉菜单，选择即生效」；调整 `VStack` 间距、状态条内边距与按钮内边距使对齐更自然。
  - 其他功能保持不变：防抖自动提交、自动识别、错误提示、演示模型入口、`resolveModel()` 调用流程与 `[model api]` 29 项自测全部保留（基线仍为 512 项，全部通过）。
- 版本号升至 **1.2.1（build 13）**（`scripts/version.sh`、`Resources/Info.plist` 模板）；README 中英文同步页面结构、模型章节与新安装包名 `Fledge-1.2.1.dmg`。

## [1.2.0] - 2026-12-18

### Added（新增）

- **所有国产大模型统一到一个 API 入口，填写一次即可自动识别可用模型并汇总到同一个下拉菜单**：
  - 设置 › 模型与接口、首次引导第 1 步、模型选择面板统一复用 `UnifiedModelEntry`（`UI/OnboardingModelStep.swift`）：只保留单一「接口地址 + API Key」输入区、模型下拉选择、识别状态与必要错误提示；移除服务商网格、模型平铺选择、重复的接口地址/Key 配置面板和采样温度 UI（仍保留设置字段供调用流程使用）。以 DeepSeek 为例的引导卡写明接口地址 `https://api.deepseek.com/v1` 与 `platform.deepseek.com › API keys` 创建的 `sk-…` 密钥，提供「DeepSeek 示例」一键回填与「获取 API Key」链接；粘贴 Key/修改地址后防抖自动提交并识别，无需额外保存步骤；密钥仍只保存到系统钥匙串。
  - `LLMClient` 新增 `modelsEndpoint(_:)`、`parseModelIDs(_:)`、`listModels(baseURL:apiKey:)`：调用 OpenAI 兼容 `GET {baseURL}/models`，兼容带/不带 `/v1`、尾斜杠、粘贴 `/chat/completions` 或 `/models` 的地址，兼容 `data`/`models`/裸数组与字符串或对象条目；HTTP 非 2xx 与无法识别的响应分别抛出明确 `LLMError`。
  - `ProviderCatalog.detectAPIProvider(_:)` 按域名识别 DeepSeek、通义千问（DashScope）、Kimi（Moonshot）、智谱 GLM、硅基流动、豆包方舟（`ark.*.volces.com`）与本地 Ollama（`127.0.0.1:11434`），未知地址按自定义接口处理。
  - `ModelCatalog.aggregate(rawIDs:customVision:)` 去首尾空白、过滤向量/重排/语音/图像/视频等非对话模型、按不区分大小写 ID 合并重复项并统计数量；已知模型补全 `ProviderCatalog` 目录展示名/说明/视觉标记，未知模型以名称启发式判断视觉能力（`looksLikeVision`）。
  - `AppModel` 新增 `apiProvider`、`unifiedEndpoint`、`modelPickerOptions`、`ModelDiscoveryState`（`idle/discovering/found/empty/failed`）、`applyUnifiedAPI(endpoint:key:discover:)`、`discoverModels(manual:)`、`clearUnifiedKey()`、`useDemoModel()`、`leaveDemoModel()`、`resetModelDiscovery()`、`friendlyDiscoveryError(_:)`；`effectiveVision(for:modelId:)` 优先使用识别到的模型元数据，`resolveModel()` / `LLMClient.stream` / 截图与摄像头上下文流程保持不变；下拉选择走现有 `setModelId`。
  - **异常处理**：识别失败（401/403 无效 Key、404 不支持 `/models`、429 限频、网络失败、模型列表格式不可识别）显示明确中英文原因与「重新识别」，并保留当前选择；接口返回空列表显示 `empty` 并保留当前模型在下拉中；重复模型合并且状态条显示已合并/已忽略数量；识别成功时若当前模型不在列表内自动选择服务商默认或第一项。离线演示模型降级为入口底部次级文字链接，并通过新增 `AppSettings.apiProviderId` / `apiModelId` 记住与恢复上一个真实 API 配置。
- **测试**：`--selftest` 新增 `[model api]` 29 项（服务商域名识别 7 家 + 未知/非法地址、`/models` 地址拼接、三种响应形状 + 非法格式、去重/过滤/元数据/视觉启发式、mock `GET /models` 成功与 401、统一入口切换服务商与默认模型、非法地址拒绝、DeepSeek 默认恢复、演示模型往返、识别结果填充下拉并自动选择、`resolveModel()` 沿用现有调用流程、重复模型合并、视觉模型透传、空列表保留原选择、无效 Key 提示、非法列表格式提示、无 Key 手动提示与静默自动跳过）。`scripts/mock_llm.py` 新增 `GET /models`（默认列表、重复/非对话场景 `test-dup-models`、空列表 `test-empty-models`、非法响应 `invalid-models`、无效 Key 401）。完整基线 483 → **512 项**（未安装本地语音运行时 505 项通过 / 1 项跳过）。

### Changed（变更）

- 版本号升至 **1.2.0（build 12）**（`scripts/version.sh`）；`Resources/Info.plist` 模板同步；`scripts/test.sh` 与 README 中英文更新基线、安装包名及模型章节；设置页「模型与接口」改为单一入口，移除采样温度 UI；摄像头失败提示与设置隐私说明文案同步（不再提及「支持视觉」勾选）。

## [1.1.9] - 2026-12-17

### Fixed（修复）

- **修复敏感操作确认面板一移动鼠标就消失、自动化流程被退出并陷入死锁**：根因是驱动模式开启「你一碰键鼠就暂停」时，`HumanInputMonitor` 捕获的真实鼠标移动/点击（包括你移向确认面板的「允许」按钮这一动作）会触发 `AppModel.handleHumanInput()` 直接 `stop()`，而引擎对 `.deny` 只把该步标记 `roundFailed = true` 让模型重试，于是确认框关闭、任务被停或模型反复重试同一步。
  - `AppModel` 新增 `humanInputGraceUntil` 与 `isHumanInputSuppressed` / `humanInputWouldPause`（静态可测 `humanInputShouldPause(isRunning:mode:pointerPause:inputSuppressed:)`）：确认面板显示期间（`pendingConfirm != nil`）及 `resolveConfirm(_:)` 关闭后 1.2 秒宽限内，键鼠接管暂停检测不触发；面板外仍照常“一碰就暂停”。`handleHumanInput()` 改用 `humanInputWouldPause` 守卫。
  - `ConfirmPanel`（`AppDelegate.showConfirm`）改为 `isMovableByWindowBackground = false`（不再被背景拖动/误移）、`hidesOnDeactivate = false`、`acceptsMouseMovedEvents = true`、`collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`，显示时 `NSApp.activate(ignoringOtherApps: true)`，保持稳定置顶、可点击。
  - **拒绝 / 超时有明确状态且不再死锁**：`AgentEngine.handleLine` 的 `choice == .deny` 分支新增 `stopRequested = true`，任务以 `.stopped` 结束、该步标为 `skipped`（详情含“拒绝”），模型不再重试同一步。点「拒绝」走新方法 `AppModel.denyPendingConfirm()` 写入“已取消：你拒绝了这一步，任务已停止。”；倒计时超时写入“确认超时，已自动拒绝这一步，任务已停止。”后再 `resolveConfirm(.deny)`（超时提示不会被覆盖）。确认（`.allow` / 会话放行）后自动化流程照常继续。
- **修复实时交互对话失效（无法持续监听 / 播报期间无法打断 / 强制朗读）**：
  - `setRealtimeVoice(_ on:)` 不再顺带把 `settings.speakReplies` 置为 `true`：回复默认仅以文字显示，需要朗读时在「设置 › 语音 › 语音播报回答」单独开启；开启实时对话时立即刷新语音状态并调用 `continueRealtimeIfNeeded()`，关闭时取消延时恢复、`stopSpeaking()` 并在监听中 `speech.cancel()`。
  - `continueRealtimeIfNeeded()` 不再要求 `!speaking`、不再等 `handleSpeechFinished`：只要实时对话开启、语音输入可用、引擎就绪且当前没有任务/待确认/报错，0.25 秒后即恢复监听（播报期间也监听）。`handleSpeechFinished` 仅复位 `speaking` 与播报回声文本后再次续听；`speak()` 的 `onFailure` 复位 `speaking` 并续听，避免 TTS 失败后监听永久卡住；`finish(outcome:)` 在任务 `.done` 后总是续听；摄像头流程提前返回与关闭请求结束时也会续听。
  - **检测到用户说话立即停播（barge-in）**：`speak()` 记录 `spokenTextForBargeIn`，`speech.onUpdate` / `onFinish` 在播报期间先经 `AppModel.isOwnSpeechEcho(_:against:)` / `isLikelyOwnSpeechEcho`（去标点、小写后比较包含关系，或 ≥4 字符且前缀相似度 ≥ 0.6）排除初羽自身播报的回声；确认为用户说话即 `stopSpeaking()`，`onFinish` 随后 `ask(text)` 把用户的话转入识别结果处理。
  - **旧设置一次性迁移**：`AppSettings` 新增 `voiceRealtimeTextOnlyVersion: Int?`；`SettingsStore.migrated` 对旧版本中 `voiceRealtime == true` 的设置强制 `speakReplies = false` 并标记版本 1，之后用户手动重新打开「语音播报回答」会保留。
  - 设置 › 语音与首次引导第 4 步的「语音播报回答」「实时语音对话」说明文案同步为“默认仅文字、朗读可选、持续监听、一开口即停播”。

### Changed（变更）

- 版本号升至 **1.1.9（build 11）**（`scripts/version.sh`）；`Resources/Info.plist` 模板同步；README 中英文更新为 `dist/Fledge-1.1.9.dmg` 与 1.1.9 说明章节。

### Tests（测试）

- `--selftest` 新增 `[confirmation]` 6 项（驱动模式下正常键鼠接管暂停、确认面板显示期间忽略真实键鼠、预演不暂停、风险操作先确认一次、拒绝后任务以 `.stopped` 结束且无死锁并只确认一次、被拒步骤 `skipped` 且详情含“拒绝”）；`[app lifecycle]` 新增 3 项（待确认时抑制键鼠接管、`denyPendingConfirm()` 清空面板并给出明确拒绝原因且仍在宽限内、再次 `resolveConfirm(.deny)` 不覆盖原因）；实时语音迁移 2 项（旧设置自动回到仅文字并标记版本、手动重开保留）与 `isOwnSpeechEcho` 回声判定 1 项（含前缀/包含/不同文本/空串 4 个断言）；`scripts/mock_llm.py` 新增确认任务脚本（先 `click "发送"` → 确认后 `say` → `done`）。新增 12 项，完整基线 471 → **483 项**；`scripts/test.sh` 与 README 基线文案同步（未安装本地语音运行时 476 项通过 / 1 项跳过）。

## [1.1.8] - 2026-12-17

### Fixed（修复）

- **修复首次授权前“找不到摄像头权限 / 无法添加初羽”的引导缺口**（排查结论：macOS 的「系统设置 › 隐私与安全性 › 摄像头」只列出曾请求过权限的应用，且没有手动“+”添加按钮；初羽此前未打开隐私开关、也从未触发过 TCC 请求，所以系统列表与「系统权限」面板里都没有摄像头条目）：
  - 控制台左侧「系统权限」新增「摄像头（按需）」状态行：未开启显示「去开启 ›」并打开初羽自己的「设置 › 隐私」；已开启未授权显示「去授权 ›」触发系统授权弹窗/引导；已授权显示「已允许」。它只是权限状态快捷入口，不是摄像头开关。
  - 控制台/菜单栏面板的「按需拍摄摄像头画面未开启」提示新增「去隐私设置」按钮（`CameraSnapshotNotice.openPrivacySettings`）并注明不是 macOS 系统设置；`AppModel.settingsPaneRequest` / `requestSettingsPane(_:)` / `consumeSettingsPaneRequest()` 让设置窗口直接切到「隐私」分区（`SettingsView` 消费一次，已打开窗口时通过 `onReceive` 即时切换，新建窗口时在 `onAppear` 消费）。
  - 设置 › 隐私：开关关闭时新增说明——首次打开本开关或第一次问“我手里拿的是什么”时弹出的系统「允许」就是唯一入口，点一次长期有效、无需打开「相机」App；系统摄像头列表只显示请求过权限的应用且没有“+”按钮，授权前看不到「初羽」属正常。状态行文案同步说明。
  - `NSCameraUsageDescription` 中英文（`Resources/Info.plist`、`zh-Hans.lproj/InfoPlist.strings`、`en.lproj/InfoPlist.strings`）更新为 1.1.7 之后的一次性快照口径；`CameraManager.deniedText` 与 `PermissionKind.camera` 引导步骤补充“列表只显示请求过权限的应用、没有手动添加按钮”。
- **测试**：`[camera app flow]` 新增 4 项（开关关闭提示含「去隐私设置」快捷入口、请求隐私分区、请求只被消费一次、打开开关后清除跳转提示），完整基线 467 → **471 项**。`scripts/test.sh` 与 README 基线文案同步。

### Changed（变更）

- 版本号升至 **1.1.8（build 10）**（`scripts/version.sh`）；`Resources/Info.plist` 模板同步；README 中英文更新安装包 `dist/Fledge-1.1.8.dmg`、摄像头首次授权说明与基线数字。

## [1.1.7] - 2026-12-17

### Fixed（修复）

- **修复输入框里 Ctrl+C / Ctrl+V（以及 ⌘C / ⌘V）无法复制粘贴**：根因是初羽是纯代码构建的菜单栏（`.accessory`）应用，`NSApp.mainMenu` 一直是 `nil`——AppKit 的 ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z 是主菜单 Edit 菜单项的按键等价物，由主菜单经响应链派发给第一响应者（SwiftUI `TextField` / `SecureField` 的字段编辑器 `NSTextView`），没有主菜单这些快捷键就只是普通按键，不会触发复制粘贴。
  - 新增 `App/AppMainMenu.swift`：启动与切换界面语言时安装标准 App 菜单（关于、设置… ⌘,、服务、隐藏 ⌘H / ⌥⌘H、退出 ⌘Q）与 Edit 菜单（撤销 ⌘Z、重做 ⇧⌘Z、剪切 ⌘X、复制 ⌘C、粘贴 ⌘V、删除、全选 ⌘A），所有编辑项 `target = nil` 走 First Responder 响应链，系统原生校验可用状态、剪贴板与撤销行为完全不变；退出时卸载本地监听（`AppDelegate`）。
  - `TextEditingShortcuts` 本地 `keyDown` 监听只把**纯 Control+C / Control+V**（恰好 `[.control]`，忽略 Caps Lock，不拦截 ⌘/⌥/⇧ 组合、不拦截其余按键、不拦截按住重复）映射到焦点所在可编辑 `NSTextView` 自己的 `copy(nil)` / `paste(nil)`；守卫 `isEditable`、输入法组字中（`hasMarkedText()`）、安全输入框（`NSSecureTextFieldCell` / Secure 类型）不复制、无可选内容时不复制。
  - `SettingsView` 打开窗口 0.35 秒后无条件 `makeFirstResponder(nil)` 的抢焦点逻辑改为 `SettingsAutoFocusGuard`：只要用户在该窗口点击或按键就不再抢焦点，且只清理内容为空、无组字文本的字段编辑器，避免刚点进输入框却粘贴无效。
  - `HotkeyBinding.HotkeyValidator.reserved` 新增 ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z / ⇧⌘Z 与纯 ⌃C / ⌃V，禁止把它们录成说话键或急停键。
- **修复「模型不支持摄像头画面 / 视觉」的提示并重构按需摄像头**：
  - 移除界面上所有独立的摄像头开关：控制台顶部的 `CameraControlCard`、面板头部的 `CameraToggleIconButton` 与 `PopoverCameraStrip`、设置里的 `CameraPrivacyCard`（含开启/关闭按钮、实时预览与四条规则）全部删除；`UI/CameraViews.swift` 只保留不可交互的状态提示 `CameraSnapshotNotice` 与设置里的权限状态行 `CameraPrivacyStatusNote`（不含任何摄像头开关）。
  - 能力合并到「设置 › 隐私 › 按需拍摄摄像头画面」隐私开关（`AppSettings.cameraOnDemand: Bool?` / `allowsCameraSnapshots`，默认**关闭**，旧设置 JSON 缺字段按关闭处理；`AppModel.setCameraSnapshotsAllowed(_:)`）。打开开关时立刻经 `PermissionManager.requestCamera()` 请求 macOS 摄像头权限；设置里显示系统授权状态，未允许时可点「请求权限」，拒绝后走 `PermissionKind.camera` → `Privacy_Camera` 引导。
  - `CameraManager` 改为一次性快照器：`captureSnapshot(waitingUpTo:) async -> CameraSnapshotOutcome`（`.snapshot(jpeg:)` / `.denied` / `.unavailable` / `.failed` / `.cancelled`），状态机 `idle / requestingPermission / capturing / denied / unavailable / failed`；每次拍摄先检查/请求授权（`.notDetermined` 弹系统框，`.denied`/`.restricted` 直接返回 `.denied`），只用 `CameraCapturePipeline` 取**第一帧**，随后立刻在采集队列 `stopRunning()`、移除全部输入输出、清空 delegate 并释放设备，再把这一张 JPEG（最长边 960 px、质量 0.6）交给调用方——没有常驻会话、没有实时预览、没有闲置计时器；`cancel()` / `shutdownSynchronously()` 可立即中止权限等待或拍摄并释放。
  - `AppModel` 摄像头流程重写：`cameraBlockReason` 只检查隐私模式、隐私开关（以及演示模型 / 缺 API Key），**不再**用 `resolved.vision` 预判拦截；`ask()` 识别到看实物类提问（`CameraIntent.detect` 扩充：「我手里拿的是什么」「看一下我现在手里拿的是什么」「我手上拿的」等中英文问法，否定句仍不触发）后调用 `startCameraSnapshotRequest(prompt:)`：拍照 → 把这一张以 `imageDataURL: "data:image/jpeg;base64,…"` 附加到 user 轮（与屏幕截图同一套 `LLMClient` 图片消息格式）→ 流式回答；即使模型被标为非视觉也能发送图片、根据画面回答，不会再出现「当前模型不支持视觉，无法分析摄像头画面」的拦截提示；若服务商拒绝图片输入，则以 `cameraRequestFailureText` 展示原始错误并建议换用支持视觉的模型或打开自定义接口的「支持视觉」。
  - 新增 `setCameraSnapshotsAllowed(_:)` / `requestCameraPermission()` / `cancelInFlightSnapshot(notice:)` 与 `enforceCameraSettings()`：隐私模式开启、隐私开关关闭时即时取消进行中的拍摄并释放摄像头；`stop()`、双击 Esc 急停、`wipeAllData()`、退出应用（`shutdownCamera()`）都会取消并释放；「关闭摄像头 / 取消拍照」只取消进行中的拍摄并说明“摄像头平时保持关闭、拍完即释放”。移除 `toggleCamera` / `closeCamera` / `retryCameraPermission` / `openCameraPermissionGuide` / `analyzeCameraNow` / `cameraIdleTimeoutText` 与闲置自动关闭逻辑。
  - 文案同步：`PermissionGuideView` 摄像头授权说明、设置 › 隐私的隐私模式与「发送内容」说明、控制台安全栏（“摄像头默认关闭；仅在隐私设置允许且你明确提问时临时拍一张，拍完即关”）与控制台/面板占位文字更新；`scripts/mock_llm.py` 摄像头场景改为匹配“手里拿的是什么”（含“现在”等插入语）英文问法。

### Added（新增）

- **隐私设置**：设置 › 隐私新增「按需拍摄摄像头画面」开关（默认关闭）与系统摄像头权限状态行（显示已允许 / 未允许并附「请求权限」按钮）。
- **一次性快照 API**：`CameraSnapshotOutcome`、`CameraManager.captureSnapshot(waitingUpTo:)`、`cancel()`、`clearProblem()` 与测试缝 `testSnapshotJPEG` / `testAuthStatus`（`testMode` 下不触碰真实摄像头与系统弹窗）。
- **测试**：`--selftest` 新增 `[editing]` 16 项（主菜单 Edit 项的 Copy/Paste/Cut/Select All/Undo/Redo 按键与修饰符、`target == nil` 响应链路由、纯 Control+C/V 映射、Caps Lock、⌘ 组合与混合修饰符不拦截、只读视图 / 按钮 / nil 拒绝、普通字段不误判为安全输入框、剪贴板组合禁止录为说话 / 急停键）；重写 `[camera]` 与 `[camera app flow]`，覆盖一次性快照返回唯一一帧后回到空闲、无画面干净失败、拒绝授权返回 `.denied` 且不采集、隐私开关默认关闭 / 往返 / 旧设置兼容、默认空闲、开关关闭只提示去隐私设置且不写历史、隐私模式拒绝、自然语言提问（含“看一下我现在手里拿的是什么”变体）拍一张并把图片作为输入交给模型回答且不产生“不支持视觉 / 摄像头”提示、拍完即回空闲、历史仅存文字、拒绝授权 / 拍摄失败处理、“关闭摄像头”说明、关闭开关与清空全部数据复位、退出同步释放；完整基线由 446 提升至 **467 项**（未安装本地语音运行时为 460 项通过 / 1 项跳过）。`scripts/test.sh` 基线文案同步更新。
- **文档**：`README.zh-CN.md` / `README.md` 的按需摄像头章节改写为「按需拍摄摄像头画面（隐私开关 + 一次性快照）」，更新窗口布局、目录结构、自测说明、基线数字与权限说明；版本号升至 1.1.7（build 9）。

### Security（安全）

- 摄像头不再有任何常驻采集会话或实时预览：每次只在明确提问且隐私开关打开、非隐私模式、已获系统授权时启动一次采集，取到一帧立即停止并释放设备；模型只收到这一张图片，而非实时摄像头画面。
- 隐私开关默认关闭、打开即请求系统授权；隐私模式、关闭隐私开关、停止 / 急停、清空全部数据与退出应用都会立即取消拍摄并释放摄像头；快照图片只在内存中存在一瞬，不落盘、不写入历史 / 审计日志 / 诊断包，历史仅保存问题与文字回答。

## [1.1.6] - 2026-12-17

### Added（新增）

- **按需开启的摄像头（默认关闭，不持续采集）**：
  - 新增 `Core/CameraManager.swift`：`CameraManager`（`@MainActor` 状态机：`off / requestingPermission / starting / on / denied / unavailable / failed`）、`CameraCapturePipeline`（`AVCaptureSession` + `AVCaptureVideoDataOutput`，BGRA 帧回调在串行 `sampleQueue`，`alwaysDiscardsLateVideoFrames`，限频 5 帧/秒，最长边 720 px 预览与 960 px / JPEG 0.6 上传编码，监听 `AVCaptureSession.runtimeError`）、`CameraFrameProcessor`（复用 `ScreenCaptureService.scaledDimensions` 等比缩放、不放大，`CIContext` 输出 `CGImage`，`NSBitmapImageRep` 编码 JPEG）、`CameraDeviceSelection`（优先内置真实相机，排除 OBS 等虚拟设备，其次外接真实相机，最后任意可用设备）、`CameraIntent`（中英文开启 / 关闭 / 否定意图检测，如“打开摄像头看看我手里拿的是什么”“open the camera…”与“不要打开摄像头”“don't open the camera”）。
  - `CameraManager` 提供 `enable()` / `disable(note:)` / `shutdownSynchronously()` / `currentFrameData(waitingUpTo:)` / `noteActivity()`、`pushTestFrame` 与 `testMode` 测试缝；`disable()` 递增代际、取消闲置计时器、清空 `latestFrame / latestFrameData / framesDelivered`，并在采集串行队列同步 `stopRunning()`、移除全部输入输出、清空 delegate 与回调队列，关闭即停止采集并释放摄像头（绿色指示灯熄灭）；闲置 `defaultIdleTimeout = 180` 秒自动关闭并设置提示文案。
  - `AppModel` 新增按需摄像头流程：`toggleCamera()` / `closeCamera(byUser:)` / `retryCameraPermission()` / `openCameraPermissionGuide()` / `analyzeCameraNow()` / `shutdownCamera()`、`startCameraAnalysis(prompt:)`（`PromptBuilder.cameraSystem()` + `cameraUserText(question:)` 与当前一帧 `data:image/jpeg;base64,…`，流式累计回答，只观察不生成电脑操作命令，历史以 `.guide` 模式仅保存问题与文字回答，`steps` 为空）、`beginCameraRequest(prompt:)`（自然语言“打开摄像头看看…”自动启用，授权后经 `permissions.$camera` 自动续启，等第一帧可用后分析，完成后 `cameraAutoSession` 自动关闭并提示）、`performCameraCloseRequest()`（“关闭摄像头”请求立即停止并释放）、`enforceCameraSettings()`（隐私模式 / 演示模型 / 非视觉模型 / 缺 API Key 时拒绝启用并提示原因，切换模型、清空 Key、开启隐私模式立即关闭）、`cameraIdleTimeoutText` 与 `cameraNotice`。
  - `PermissionKind.camera`（`Privacy_Camera` 锚点，即时生效 `needsFreshProcess = false`）；`PermissionManager` 新增 `camera` 状态、`refresh()` 同步与 `requestCamera()`；`PermissionGuideView` 增加摄像头图标、标题、等待/已授权文案、设置路径与 3 步引导；`Diagnostics` 的 `PermissionSnapshot` 与诊断文本新增 `camera`。
  - 新增 `UI/CameraViews.swift`：`CameraControlCard`（控制台顶部按需摄像头卡片：开关、实时预览、看当前画面、权限/设备/失败/闲置提示与隐私说明）、`CameraPreviewView`（16:9 实时预览，角标“实时预览 · 仅本机”）、`CameraToggleIconButton` 与 `PopoverCameraStrip`（菜单栏面板开关与缩略预览条）、`CameraPrivacyCard`（设置 › 隐私卡片与四条使用规则）。
  - 控制台、面板与设置 › 隐私接入摄像头入口与状态；开启时面板/控制台的模式说明与占位文字切换为“看当前画面回答，只观察不操作电脑”，控制台安全栏增加“摄像头默认关闭，按需手动开启，关闭即释放”，设置 › 隐私补充隐私模式关闭摄像头与发送内容说明。
  - `Info.plist` 与中英 `InfoPlist.strings` 新增本地化 `NSCameraUsageDescription`；`scripts/build_app.sh` 的本地化检查列入该键，系统框架白名单加入 `CoreImage` 与 `CoreVideo`；`scripts/mock_llm.py` 新增摄像头分析场景（校验恰好 1 张图片且问题与请求一致，返回“白色杯子”示例回答）。
- **测试**：`--selftest` 新增 `[camera]` 23 项（默认关闭且无帧、设备选择优先级、帧缩放不放大与 JPEG 编码、CVPixelBuffer 路径、测试模式开启/收帧/最新帧/关闭清帧、闲置自动关闭与提示、重新开启清提示、中英文意图识别含否定句、摄像头系统提示词与用户文案、摄像头权限引导与诊断字段 `camera` 且不含 base64 图像）与 `[camera app flow]` 20 项（默认关闭、隐私模式拒绝启用、手动开启并显示帧、对当前画面提问只观察不操作且历史仅文字、关闭摄像头请求、自然语言自动开启→回答→自动关闭释放、切到非视觉模型/开启隐私模式/自定义非视觉模型拒绝、清空全部数据与退出同步释放），完整基线由 403 提升至 **446 项**（未安装本地语音运行时为 439 项通过 / 1 项跳过）。`scripts/test.sh` 基线文案同步更新。
- **文档**：`README.zh-CN.md` 与 `README.md` 新增「按需摄像头」章节，更新版本、权限、自测、目录结构与本地化检查说明。

### Security（安全）

- 摄像头默认关闭，不创建采集会话、不持续采集；画面仅在本机内存预览，不录制、不落盘、不生成文件。
- 仅在用户提问或点「看当前画面」时把当前一帧压缩为 JPEG 发往所选视觉模型用于该次回答，不发送其他位置；不写入历史、审计日志或诊断包（历史仅保存问题与文字回答，诊断包仅含 `camera` 布尔状态）。
- 隐私模式、演示模型、非视觉模型与缺少 API Key 时禁止启用摄像头，设置变更即时关闭；关闭、急停、清空全部数据、退出应用与闲置超时都会停止采集并释放摄像头资源。

## [1.1.5] - 2026-12-17

### Fixed（修复）

- **修复「系统设置里明明已设为允许，初羽却仍提示没打开」**：实机确认 macOS 27 的「系统与 App 保护覆盖」新授权只对**重启后的新进程**生效——已运行的旧进程 `AXIsProcessTrusted()` / `CGPreflightPostEventAccess()` 持续返回 false（用户手动点「重启初羽」后侧栏才变绿）。现在 `PermissionManager` 记录用户是否刚从系统设置返回（`openSettings` 发送深链时与 `NSWorkspace.didActivateApplicationNotification` 观察 `com.apple.systempreferences` 激活），引导打开期间从系统设置切回初羽（点一下浮动引导窗口即可）时**自动重启初羽一次**让新授权立刻生效，无需再手动点「重启初羽」；正在执行任务时不自动重启，避免打断任务。适用于辅助功能、事件注入与屏幕录制（麦克风 / 语音识别在旧进程内即时生效，不触发重启）。
- **重启后保留现场并自动打勾**：`performRelaunch()` 通过 `NSWorkspace.OpenConfiguration.arguments` 把当前打开的窗口（首次引导 / 控制台 / 设置 / 历史记录）带回新进程，并把输入框里尚未发送的文字经 `UserDefaults`（`fledge.relaunchDraft`）带到新进程；待确认的引导类型（`fledge.pendingPermissionGuide`）随重启保留（仅重启后 20 秒内有效，平常冷启动不会复活旧引导）。新进程启动时 `restorePendingGuide()` 发现授权已生效 → 直接弹出绿色 ✓「已获得授权」面板后自动收起（`AppDelegate` 额外订阅 `$lastGrantedKind` 以接住启动前就完成的确认）；若尚未生效则恢复引导并显示提示；若辅助功能已生效但事件注入未生效，✓ 淡出后自动继续引导「事件注入」那一项。若重启过程中窗口关闭调用 `dismissGuide()`，不会清掉待确认标记。
- **引导文案更新**：步骤第 4 步改为「点一下本窗口（切回初羽）——它会自动重启一次让新授权立刻生效，随即打勾 ✓」；提示文案改为「已在系统设置里设为允许，但这里还显示未授权？」并解释 macOS 27 只在重启后交付新授权；提示的显示阈值由 12 秒缩短为 8 秒；页脚与「重启初羽」按钮帮助文案同步说明自动重启；`PermissionKind.needsFreshProcess` 区分需要新进程的权限。

## [1.1.4] - 2026-12-17

### Added（新增）

- **一键授权引导（浮动窗口 + 直达系统设置）**：新增 `PermissionKind` 与 `PermissionGuideView`。在控制台左侧权限面板点「去授权 ›」/「一键授权」、首次引导第 3 步、设置 › 快捷键「一键授权引导」、语音权限提示，或任意执行步骤因缺权限失败时，应用用深链直接打开对应的系统设置页面（`Privacy_Accessibility` → macOS 27「系统与 App 保护覆盖」/ 旧版「辅助功能」，以及 `Privacy_ScreenCapture`、`Privacy_Microphone`、`Privacy_SpeechRecognition`），同时在屏幕右侧浮出置顶引导窗口（`.floating`，跨桌面可见）。窗口按当前 macOS 版本列出编号步骤（例如 macOS 27：点「初羽」右侧 ⓘ → 把「允许系统与 App 保护覆盖」和「控制整台 Mac 和所有 App」设为允许 → 系统确认点「允许」），每 0.4 秒轮询真实授权状态，**授权生效的瞬间自动打勾并收起**；提供「打开系统设置」「重新检查」「在访达中显示」「重启初羽」按钮，打开超过约 12 秒（或辅助功能已放行但事件注入未生效）时显示「已经设为允许却仍提示未授权？点重启初羽即可生效」。
- 控制台左侧权限面板新增「事件注入」状态行与「一键授权」快捷入口（按 辅助功能 → 事件注入 → 屏幕录制 → 麦克风 的优先级跳到首个缺失项）；每个未授权项均可点击进入引导。

### Fixed（修复）

- **修复「已经设置了权限，却还是提示没设置」**：
  1. **更新后授权丢失（根因）**：此前为 ad-hoc 签名，其 designated requirement 绑定二进制的 cdhash，每次重新构建或覆盖安装 `/Applications/Fledge.app` 后都会变化，macOS 已记录的屏幕录制 / 辅助功能授权随之失效。新增 `scripts/sign_app.sh`：首次使用时在 `~/Library/Application Support/Fledge/Signing/` 自动创建专用钥匙串与自签代码签名证书（仅本机、不进入登录钥匙串、构建后立即还原钥匙串搜索列表），之后以该稳定身份签名，designated requirement 固定为 `identifier "com.fledge.app" and certificate root = H"…"`，后续升级不再丢失已授权限；创建失败自动回退 ad-hoc，不影响构建。`scripts/build_app.sh` 改调该脚本。
  2. **界面状态过期**：`AppModel` 转发 `PermissionManager.objectWillChange`，控制台等所有窗口在权限变化时立即重绘；`PermissionManager` 监听 `NSApplication.didBecomeActiveNotification`，从系统设置切回初羽的瞬间立即刷新（此前控制台侧栏只在 `onAppear` 刷新，可能持续显示旧的「未允许」）。
  3. **两类权限混为一谈**：`InputController.missingControlPermission()` 区分「辅助功能未允许」与「辅助功能已允许但事件注入未生效」，分别给出对应引导；后者直接提示点「重启初羽」生效，不再笼统报「缺少辅助功能 / 事件注入权限」。
- `InputController.permissionFailure` 与分层定位的 `accessibilitySkipped` / `screenRecordingDenied` 分支改为触发 `PermissionManager.active?.beginGuide(for:)` 自动引导；`--selftest` / `--bench` / `--voicecheck` 等无界面运行不弹窗、不打开系统设置。

## [1.1.3] - 2026-12-17

### Changed（变更）

- **取消单次任务最大步数上限**：移除 `AgentEngine` 的两处步数上限截断（`stepsIssued >= maxSteps` 时的「已达到本次最大步数，先停在这里」及提前结束），任务会持续「执行 → 观察 → 回传结果与最新截图 → 下一轮规划」循环，直到模型输出 `done` / `ask`、连续两轮没有有效新命令，或用户手动停止（双击停止键 / 关闭任务）。不再因 12 步上限而中途停在未完成状态。
- **安装包品牌图标与去除重复应用副本**：`scripts/make_dmg.sh` 现同时把 `Resources/Fledge.icns` 写入 DMG 卷的 `.VolumeIcon.icns`（并设置卷自定义图标）与 `.dmg` 文件自身的自定义 Finder 图标（`scripts/set_file_icon.swift` + `NSWorkspace.setIcon`）；打包结束自动清理暂存目录。构建产物目录迁到隐藏的 `.build/`（`build_app.sh`、`test.sh`、`bench.sh`、`make_dmg.sh` 同步），Spotlight 不再索引 `build/Fledge.app` 与 `build/dmg-stage/Fledge.app` 这些开发副本——搜索「初羽」只显示 `/Applications/初羽`（Fledge.app）一个结果。
- **设置 › 安全**：原「单次任务最大步数」步进器替换为只读「不限制」徽标与说明（`maxSteps` 字段仅为兼容旧设置 JSON 保留，不再生效；删除 `maxStepsRange`）。中文/英文 README 同步说明。

## [1.1.2] - 2026-12-17

### Fixed（修复）

- **修正 macOS 27 的授权入口名称与路径**：实机确认 macOS 27.3 把控制 Mac / 其他 App 的权限从「辅助功能」重构为 **「隐私与安全性 › 系统与 App 保护覆盖」**（英文 `System & App Protection Override`；旧版系统叫“辅助功能 / 无障碍”）；左侧顶层的「无障碍」只是旁白、缩放、指针控制等功能设置页，不是应用授权列表。执行失败提示、定位失败提示、设置 › 快捷键状态、首次引导第 3 步与中英文 README 全部改为正确入口，并写明在列表中点「初羽」右侧 **ⓘ** 将其设为允许；列表里没有时点下方「+」添加「应用程序」里的 Fledge.app。「去授权」深链 `Privacy_Accessibility` 在 27.3 上实测会直接打开「系统与 App 保护覆盖」页面。

## [1.1.1] - 2026-12-17

### Fixed（修复）

- **权限提示适配新系统名称**：macOS 27 中文界面把「辅助功能」改名为「无障碍」。执行失败时的「缺少辅助功能 / 事件注入权限」提示、定位失败的屏幕录制/无障碍提示、设置 › 快捷键的授权状态与首次引导第 3 步统一改为「无障碍（旧版系统称“辅助功能”）」的表述，并说明应用在系统列表里也可能显示为 **Fledge**（与 `CFBundleName` 一致）。
- **系统列表找不到「初羽」时的操作引导**：权限提示与引导页补充「若列表里没有，点列表下方『+』添加『应用程序』里的 Fledge.app，或从访达拖入」；设置 › 快捷键未授权时新增「在访达中显示」按钮（`PermissionManager.revealAppInFinder`），一键在访达中选中当前运行的 Fledge.app 便于拖入授权列表。

## [1.1.0] - 2026-12-17

自 1.0.0 起的全部公开变更。

### Added（新增）

- **本地开源语音引擎（默认，完全离线）**：语音输入与播报默认使用本机推理的开源模型——**Kokoro-82M v1.1**（中英多语言 int8，103 音色，中文 `zf_001` / 英文 `af_maple`，24 kHz）做自然语音合成，**sherpa-onnx 流式 Zipformer 中英双语模型**做语音识别（边说边出部分结果、端点检测自动收尾）；由 `scripts/voice_service.py` 常驻子进程经 `LocalVoice` 客户端提供流式 `tts_audio` / `asr_partial` / `asr_final`，`scripts/setup_voice.py` 一键安装独立 venv 与模型（`~/Library/Application Support/Fledge/Voice/`），不依赖在线服务或系统「听写」。
- **低延迟实时语音交互**：`VoiceSpeaker` 本地路径按句分段（≤ 180 字，不丢字），边合成边播（首段 PCM 到达即经 `AVAudioPlayerNode` 播放，播完一段再请求下一段）；`SpeechManager` 本地路径仅需麦克风权限，`AVAudioEngine` 采集经 `pcm16kMono` 转为 16 kHz 单声道并按 100 ms 分片送入识别流，部分结果实时写入输入框，松开 / 静音 2 秒 / 45 秒自动成句发送；`SpeechStateMachine`（授权 → 启动 → 监听 → 部分结果 → 松开 / 静音 / 超时 → 完成 / 回退 / 取消 / 失败）对本地与系统路径通用；播完自动继续监听实现免提连续对话，新任务、停止或说话键可立即打断播报。
- **语音引擎选择与系统回退**：`VoiceEngineKind`（`local` 默认 / `system` 回退，rawValue 存设置 `voiceEngine`，缺省与未知值一律解析为 `local`，旧设置 JSON 兼容）；设置 › 语音 › 语音引擎与首次引导第 4 步可切换，系统语音（`Speech` / `AVSpeechSynthesizer`）仅作为显式可选回退并保留原权限与状态机逻辑；`AppDelegate` 启动预热本地模型、退出清理子进程。
- **语音权限提示**：`SpeechPermissionIssue`（麦克风 / 语音识别 / 两者）随界面语言即时切换，本地引擎只提示麦克风、系统回退才提示语音识别；首次引导、设置 › 语音、控制台错误卡片显示「去设置授权」与「请求授权」。
- **快捷键录制与冲突检测**：`HotkeyBinding` / `HotkeyRecorder` / `HotkeyValidator` / `HotkeyMatcher`；说话键与急停键均可录制，检测同键冲突、缺修饰键、急停键规则与系统保留组合，录制期间暂停全局热键。
- **识别 / 朗读语言跟随界面语言**：`SpeechLocale.auto` 默认随界面切换 `zh-CN` / `en-US`，可在设置 › 语音固定；旧设置通过 `localeVersion` 一次性迁移。
- **分层定位与 OCR 回退**：辅助功能精确文本 → 规范化相等 → 前缀 / 包含 → `Vision` OCR 回退 → 明确失败（中英双语原因，绝不盲目点击）；预演 / 引导只标记位置。
- **上下文增强**：前台应用 AX 可交互元素摘要（角色映射、视觉排序、去重、50 项 / 1500 字符上限、超时降级、绝不读取安全输入框值）、Token 本地估算（CJK 1 字 1 token、其余 4 字符 1 token、图片瓦片估算）、截图等比压缩（默认最长边 1280 px / JPEG 62%，可调 640–2560 px 与 30–95%）、多轮只保留最新一张截图、隐私模式完全关闭截图与 AX 摘要。
- **安全闸门升级**：分级 `allow / confirm(类别, 原因) / deny(原因)`，危险命令直接拒绝清单，敏感操作按类别确认，`AXSecureTextField` 一律确认且参数在历史 / 事件 / 模型观察 / 日志中打码为 `••••`；「本次会话内允许同类操作」仅内存、仅本次任务有效，凭据类别永不放行。
- **审计、诊断与数据清理**：审计日志 `audit.jsonl`（JSONL、脱敏、`0600`、2 MB × 5 轮转、后台串行写入、可关闭）；设置 › 隐私导出脱敏诊断包（应用版本、系统、权限、设置、审计尾部、密钥黑名单擦除）；「清空全部数据」清除历史、审计归档、设置、钥匙串 API Key、内存缓存与界面状态。
- **性能基准工具**：`Fledge --bench` / `--bench-launch` / `--bench-idle` / `--bench-window` 与 `scripts/bench.sh`，覆盖冷启动到状态栏图标、空闲 / 运行 RSS、1000–4000 字 SSE 流式解析、100 条历史渲染、连续 20 次任务内存、窗口打开关闭释放。
- **发布工程**：`scripts/version.sh` 版本号单一来源；`build_app.sh` 编译前生成 `FledgeBuildInfo.swift` 并写入 `Info.plist`，构建后执行发布前检查（无第三方依赖、图标与本地化资源、版本写入、`codesign --verify`、`--selftest` 全过）；`make_dmg.sh` 产出 `dist/Fledge-1.1.0.dmg` 与 `.sha256`；新增 `CHANGELOG.md` 与英文 `README.md`。

### Changed（变更与优化）

- **流式解析线性化**：新增 `StreamingLineBuffer` 增量行扫描，替代逐字 `buffer += delta` 的 O(n²) 拼接，`\r\n` / 跨分片 / Unicode 语义与旧 `drainLines` 逐字符一致。
- **持久化移出主线程**：设置与历史记录改为防抖后台串行写入（`PersistenceWriter`），支持 flush、取消待写与清空；审计日志使用后台串行 `AuditSink`。
- **任务与窗口生命周期**：任务代际标记防止旧流 / 旧回调覆盖新回答，`stop()` 只发出一次 `.finished(.stopped)`；`AppModel` 取消时清理回调与状态；`AppDelegate` 作为窗口代理在关闭后释放窗口并同步窗口注册表。
- **版本显示动态化**：控制台、设置侧栏、关于页的 `v1.0.0` 硬编码替换为 `Diagnostics.versionLabel`（读取 Bundle 版本，回退为编译期常量）。
- **脚本**：`scripts/test.sh` 新增 `--selftest-only`，并在内部调用 `build_app.sh --no-selftest` 避免重复自测；`scripts/bench.sh` 构建时跳过自测；`make_dmg.sh` 校验待打包 App 的版本与 `scripts/version.sh` 一致，SHA256 文件使用相对文件名（可在 `dist/` 内直接 `shasum -a 256 -c` 校验）。
- **测试**：`--selftest` 新增流式扫描、防抖持久化、审计异步、取消与 AppModel 生命周期、版本单一来源、语音引擎默认等断言（`[voice engine]` 6 项：默认 local、未知/缺省解析、默认 JSON 不含 voiceEngine、旧设置解码保持 local、48 kHz 立体声 100 ms → 16 kHz 单声道 Int16 3200 字节、电平换算），完整基线由 394 提升至 **403 项**（未安装本地语音运行时为 396 项通过 / 1 项跳过）；`--voicecheck` 改为实测本地 Kokoro 播放、麦克风回环本地流式识别与免提实时循环。

### Fixed（修复）

- 长文本 SSE 流式响应逐字拼接导致的耗时与内存平方级增长。
- 主线程同步写盘造成的界面卡顿与潜在丢写。
- 任务停止 / 重跑时旧流回调重复触发或覆盖新结果的问题。
- 窗口关闭后对象未释放、窗口注册表残留的问题。
- 文本输入在中文输入法 / 安全输入框下的兼容与打码问题。
- 语音输入与播报相互阻塞、播报被新任务打断后回调误停新播报的问题。
- 本地流式识别在纯静音约 2 秒后返回端点事件、被误当作「说完」而提前结束免提监听的问题：服务端仅在解码出文本时才上报 `asr_final` 并重置流，应用端只在采集收尾阶段（`.finishing`）才把 `asr_silence` 视为结束；免提监听时的无语音活动阈值由 0.05 降至 0.02，低音量说话也能持续续期。
- 本地采集启动时对输入节点重设当前设备导致 AVAudioEngine 缓存格式与 HAL 实际格式不一致（tap 收不到数据或二次安装 tap 抛出格式失配异常）的问题：改为每次采集新建引擎、测试设备提示改走系统默认输入设备并在结束时还原、tap 使用节点实时格式；播报输出同理仅在非默认设备时切换。
- `--voicecheck` 在系统输出音量偏低时声学回环识别不准的问题：实测期间临时将输出音量提到 70% 并在结束时还原；同时避免在首段合成尚未出声前就启动采集而被 2 秒静音超时提前收尾。

### Security（安全）

- API Key 仅保存于 macOS 钥匙串，不写入设置、历史或诊断包；诊断导出前以已存密钥做全文替换，隐私模式额外脱敏全部审计参数与 URL 查询值。
- 凭据类操作永不「会话放行」；安全输入框内容不进入 AX 摘要、模型观察、历史与日志。

## [1.0.0] - 2026-12-17

首个完整发布版本。

- 应用更名为 **初羽 / Fledge**，完成中英双语运行时（`L(zh, en)` / `Bi(zh, en)`，界面、菜单、提示词、历史记录即时切换）。
- 5 步首次引导、羽毛品牌图标与状态栏模板图标、控制台 / 面板 / 历史 / 设置（7 分区）/ 敏感操作确认面板 / 屏幕标记浮层。
- 多轮「观察—执行」闭环、逐行指令语法（`click / doubleclick / rightclick / move / drag / type / press / scroll / open / wait / say / done / ask`）、鼠标移动与键鼠接管、后台与驱动模式区分。
- 接入 DeepSeek、通义千问、Kimi、智谱 GLM、硅基流动、豆包·火山方舟、Ollama 本地、自定义接口与内置演示模型；API Key 存钥匙串，设置与历史存 `UserDefaults`。
- 本地离线语音初版（可选 Python 语音环境与自测）、免提实时对话、自测 `--selftest`、`--voicecheck`、`--mousecheck`、`--permcheck`、`scripts/test.sh`、DMG 打包与 `README.zh-CN.md`。

[1.1.0]: #110---2026-12-17
[1.0.0]: #100---2026-12-17
