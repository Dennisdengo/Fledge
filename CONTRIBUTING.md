# 贡献指南 · Contributing to Fledge（初羽）

感谢你愿意为初羽（Fledge）做贡献！无论是报告问题、改进文档、适配新的国产大模型，还是修复 Bug 与新增功能，都非常欢迎。

> English summary is at the bottom of this file.

## 开始之前

- 本项目基于 [Freefall](https://github.com/walidboulanouar/freefall)（MIT）二次国产化开发，以 **MIT License** 发布；提交贡献即表示你同意你的贡献同样以 MIT License 发布。
- 请先搜索 [Issues](https://github.com/Dennisdengo/Fledge/issues) 确认问题未被报告；较大改动建议先开 Issue 讨论方案，再提交 Pull Request。
- 本项目坚持两条原则：**零第三方 Swift 依赖**（仅系统框架）与**数据仅存本机**（不上传遥测、密钥只存钥匙串）。涉及这两点的改动需要充分说明理由。

## 开发环境

- macOS 14+（Apple Silicon / arm64）
- Xcode Command Line Tools：`xcode-select --install`（提供 `swiftc` 5.9+）
- Python 3（仅用于图标生成、发布检查辅助脚本与可选的本地语音运行时）
- 无需完整 Xcode，无需安装任何 Swift 包

## 本地开发与验证

```bash
git clone https://github.com/<your-name>/Fledge.git
cd Fledge

# 编译 + 7 项静态发布检查 + 内置自测（改动后必须全绿）
bash scripts/build_app.sh

# 只跑自测（复用现有 .build/Fledge.app，启动 scripts/mock_llm.py 模拟 LLM）
bash scripts/test.sh --selftest-only

# 运行界面
open .build/Fledge.app

# 打包（验证版本与打包流程时使用）
bash scripts/make_dmg.sh
```

当前自测基线为 **530 项**（未安装本地语音运行时时 523 项通过 / 7 项跳过）。提交 PR 前请确认 `bash scripts/build_app.sh` 输出 `== ALL PASS ==`。

## 代码约定

- **版本号**：只修改 `scripts/version.sh` 中的 `FLEDGE_VERSION` / `FLEDGE_BUILD`，不要手改 `Info.plist` 或生成文件。
- **界面文案**：所有用户可见文案使用 `L("中文", "English")` 同时提供中英文；术语保持一致（品牌名「初羽 / Fledge」、模式「预演 / 后台 / 驱动 / 引导」、结果「完成 / 已停止 / 失败」等）。
- **新增模型服务商**：在 `Sources/Fledge/Core/Providers.swift` 的 `ProviderCatalog` 中添加一条 `ProviderPreset`（名称 / 标语用 `Bi(中文, English)`），必要时补充 `detectAPIProvider` 的域名识别；模型列表由 `GET /models` 自动发现，无需硬编码。
- **新增桌面动作 / 命令**：同步更新 `Core/CommandParser.swift`、`Core/SafetyGate.swift`（危险与敏感规则）、`Core/InputController.swift`、`Core/AgentEngine.swift` 的系统提示词与观察反馈，以及 `Support/SelfTest.swift`。
- **安全相关**：任何绕过安全闸门、削弱确认流程或把密钥/密码写入日志的改动都不会被合并；新增敏感操作类别请默认 `confirm` 或 `deny`。
- **隐私相关**：设置/历史/记忆只能写入本机 `UserDefaults`；API Key 只能走 `KeychainStore`；新增持久化字段时须兼容旧数据解码（`decodeIfPresent` + 默认值），并在 `wipeAllData()` 中清理。
- **界面风格**：使用 `UI/Theme.swift` 的玻璃组件与 `Support/Utilities.swift` 的语义色阶（浅底文字用 `*Deep` 色，亮色只用于填充/圆点/进度），新增界面请同时考虑中文与英文长度差异。
- **依赖限制**：只允许 `import` 系统框架白名单（见 `scripts/build_app.sh` 的发布检查），不要引入第三方 Swift 包、二进制或网络字体。

## 测试要求

- 新增或修复行为时，在 `Sources/Fledge/Support/SelfTest.swift` 增加/更新断言，并在 PR 描述中说明新增了多少项、总数是否仍与基线一致（需要时同步更新 `scripts/test.sh` 的基线文案与 `README` / `README.en.md`）。
- 需要新的模拟响应时，在 `scripts/mock_llm.py` 增加场景分支（注意 `pick_lines` 按请求文本与对话轮次路由，避免关键字互相干扰）。
- 涉及界面的改动请附上中英文截图；涉及模型调用的改动请至少在 mock 场景下通过，有条件时附真实 DeepSeek API 验证结果。

## 提交与 Pull Request

1. Fork 本仓库，从 `main` 创建分支：`feat/xxx`、`fix/xxx`、`docs/xxx`。
2. 保持提交聚焦、信息清晰（推荐 Conventional Commits：`feat: …` / `fix: …` / `docs: …`）。
3. 确保 `bash scripts/build_app.sh` 全部通过；不要提交 `.build/`、`.workbuddy/`、`dist/` 下的旧版本安装包或任何真实密钥/个人数据。
4. 在 PR 描述中写明：改动内容、原因、验证方式与结果、是否影响界面/权限/隐私，并关联相关 Issue。
5. 维护者会在合理时间内审阅；请耐心响应评审意见。

## 报告问题

提交 Issue 时请尽量提供：macOS 版本与芯片（如 macOS 27.3 arm64）、初羽版本与 build 号（设置 › 关于）、所选模型与服务商、复现步骤、期望结果与实际结果；可附「设置 › 隐私 › 导出诊断包」（导出前请自行检查其中是否包含敏感信息）。**请勿在 Issue 中粘贴 API Key、密码或隐私内容。**

## 行为准则

请保持友善、尊重与建设性；不发布广告、无关内容或攻击性言论；尊重原项目 Freefall 及其贡献者，不冒充官方或作误导性表述。

---

## English summary

Thanks for contributing to **Fledge (初羽)** — an MIT-licensed macOS desktop AI assistant based on Freefall.

- **Prerequisites**: macOS 14+ (arm64), Xcode Command Line Tools; no third-party Swift dependencies are allowed (system frameworks only).
- **Before a PR**: run `bash scripts/build_app.sh` — all static release checks and the **530** self-test assertions must pass (`== ALL PASS ==`). Use `bash scripts/test.sh --selftest-only` for a quick re-run.
- **Conventions**: bump versions only in `scripts/version.sh`; all UI strings must be bilingual via `L("中文", "English")`; add new providers in `ProviderCatalog` (`Core/Providers.swift`); persist only to local `UserDefaults`/Keychain and keep backward-compatible decoding; never log keys or secrets; document new behaviours with self-test assertions in `Support/SelfTest.swift` and mock scenarios in `scripts/mock_llm.py`.
- **PRs**: branch from `main` (`feat/…`, `fix/…`, `docs/…`), keep commits focused, describe what/why/how verified, attach before/after screenshots for UI changes, and do not commit `.build/`, `.workbuddy/`, old DMGs or any real credentials.
- **Issues**: include macOS version/chip, Fledge version & build, provider/model, reproduction steps, expected vs actual behaviour. Never paste API keys or private data.
- **License**: by contributing you agree your contribution is released under the MIT License. Be kind and constructive; respect the original Freefall authors.
