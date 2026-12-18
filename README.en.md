<p align="center">
  <img src="Resources/BrandMark.png" width="96" alt="Fledge" />
</p>

<h1 align="center">Fledge (初羽)</h1>

<p align="center">
  <b>A macOS desktop AI assistant built for Chinese LLMs</b><br/>
  Say it in one sentence — it sees your screen, plans the steps, and operates your Mac
</p>

<p align="center">
  <a href="https://github.com/Dennisdengo/Fledge/blob/main/LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20%C2%B7%20arm64-black" alt="macOS 14+ arm64" />
  <img src="https://img.shields.io/badge/Swift-5.9-orange" alt="Swift 5.9" />
  <img src="https://img.shields.io/badge/version-1.2.4%20(build%2016)-success" alt="Version 1.2.4 (build 16)" />
</p>

<p align="center"><a href="README.md">简体中文</a> | English</p>

![Fledge Console](docs/screenshots/console-en.jpg)

**Fledge (初羽)** is an open-source macOS menu-bar desktop AI assistant. Give it a natural-language instruction and it reads the current screen (a screenshot or an accessibility summary of interactive elements), plans the steps, then clicks, types, drags and scrolls through your Mac — feeding each step's result back to the model until the task is done.

- **Open source**: released under the **MIT License**; source code, build scripts, self-tests and installers are all public. Contributions are welcome.
- **Based on Freefall, re-developed for Chinese users and models**: Fledge is a secondary, localized/domestic development based on the open-source desktop agent [**Freefall**](https://github.com/walidboulanouar/freefall) (MIT License, Copyright © 2026 Freefall contributors). It rewrites the app natively in Swift / SwiftUI and redesigns model access, UI, voice, safety and privacy around Chinese users, Chinese LLMs and the domestic network environment (see [Domestic-localisation highlights](#domestic-localisation-highlights)).
- **Tested in real use**: with the required permissions granted and Drive mode enabled, Fledge has been **actually tested on a real Mac and successfully sent emails and WeChat messages**; sensitive actions such as sending, deleting or paying always go through an explicit confirmation panel first.

> Fledge is an independent derivative project — not an official Freefall release, and not affiliated with or endorsed by the Freefall authors or any model/app vendor.

---

## Domestic-localisation highlights

| Area | What Fledge adds on top of Freefall |
| --- | --- |
| **One entry for Chinese LLMs** | Built-in presets for **DeepSeek (default)**, Qwen (Tongyi), Kimi, Zhipu GLM, SiliconFlow, Doubao / Volcengine Ark, local Ollama and any OpenAI-compatible endpoint. Enter the endpoint and API key once; Fledge calls `GET /models`, deduplicates and filters chat models, and lists them in a single dropdown. |
| **DeepSeek-first integration** | DeepSeek (`https://api.deepseek.com/v1`) is the default provider; `deepseek-chat` and `deepseek-reasoner` are discovered automatically. For text-only models like DeepSeek no screenshot is uploaded — instead an accessibility summary of the frontmost window's interactive elements is sent, which is enough to locate controls. API keys are stored only in the macOS Keychain. |
| **Full Chinese experience** | Bilingual UI, system prompts, command grammar, permission guides, errors and diagnostics with instant Chinese / English switching; Chinese command verbs and full-width/half-width, case and whitespace normalisation. |
| **Local open-source voice** | Default speech uses local models: **Kokoro-82M** TTS + **sherpa-onnx streaming Zipformer** bilingual (zh/en) ASR. Recordings are never stored or uploaded, and everything runs offline; system speech can be used as a fallback. |
| **China-friendly mirrors** | `scripts/setup_voice.py` defaults to the `hf-mirror.com` model mirror and the Aliyun PyPI mirror, both overridable by environment variables. |
| **Local-first data** | No account, no telemetry, no cloud sync. Settings, history and context memory live in local `UserDefaults`; keys live only in the system Keychain. Includes Private mode, on-demand camera, wipe-all-data and a local diagnostics export. |
| **Works without a key** | A built-in offline demo model (`fledge-demo`) lets you explore the complete planning and dry-run flow without any API key or network. |

---

## Main features

- **See and act**: vision-capable models receive the current screen (1280 px JPEG by default, compression configurable); text-only models receive an accessibility summary of interactive elements (buttons/links/fields, up to ~50 items). Text-based control lookup falls back through explicit accessibility text → normalised match → prefix/contains → Vision OCR, and fails loudly instead of clicking blindly.
- **Natural language → desktop actions**: `click / doubleclick / rightclick / move / drag / type / press / scroll / open / wait / say / done / ask` (Chinese and English verbs accepted). A multi-round execute → observe (per-step result + latest screenshot/summary) → replan loop runs until the task completes; no step cap, stop any time.
- **Real tasks verified in practice**: sending emails, sending WeChat messages, browser search & summarisation, filling forms, organising files and other routine desktop operations (results depend on the target app's UI and login state).
- **Four modes**:

  | Mode | Acts on the Mac? | Notes |
  | --- | --- | --- |
  | **Dry run** (default) | No | Marks planned positions on screen only |
  | **Guide** | No | Highlights the next control step-by-step for the user to click |
  | **Background** | Yes (silent) | Uses accessibility APIs (`AXPress` / targeted events) without moving the real pointer; no drag |
  | **Drive** | Yes (real input) | Activates the target app and injects real mouse/keyboard events; requires "Allow Drive mode" and the Event Posting grant |

- **Safety gate (`SafetyGate`)**: every command is classified as `allow / confirm / deny`. High-risk shell commands (`sudo`, `rm -rf`, `mkfs`, `diskutil erase`, `curl … | sh`, `osascript` driving System Events, `killall`, `shutdown`, …) are denied; categories such as Sending & publishing, Delete & reset, Payment & trading, Sharing, Authorization & consent, Credentials & passwords and Privacy ask for confirmation (5–60 s countdown, adjustable, optional "allow this category for this session"). Typing into secure fields always requires confirmation and is masked as `••••` in history and logs.
- **Take back control**: in Drive mode, "pause when I touch keyboard/mouse" aborts the current action and pauses on any real input; double-`Esc` stops immediately.
- **Context memory (new in 1.2.3)**: within one session Fledge remembers recent dialogue, the last task's key state (outcome, mode, key step summaries) and explicit user preferences ("keep answers short from now on", "remember…"). The next instruction is sent with a "reference only — not a new instruction" memory block, so follow-ups are no longer isolated requests. Can be turned off, pauses automatically in Private mode, and is cleared by "New session".
- **History**: results, mode, model, duration and per-step status/error/raw model output are stored locally; search, review, retry or delete. Summaries follow UI language switches.
- **Local voice interaction**: hold `⌃ Space` to talk with live partial transcripts, release to send; low-latency realtime conversation stops speaking playback as soon as you talk; spoken replies are optional.
- **On-demand camera snapshot**: off by default; requires an explicit privacy switch and one-time confirmation; sends a single snapshot only.
- **Extras**: bilingual UI, first-run onboarding, per-permission guidance, local audit log, diagnostics bundle, token estimation, offline demo model.

---

## Install & quick start

### Requirements

- **macOS 14.0+ on Apple Silicon (arm64)**; Intel Macs are not supported.
- Network access to your chosen LLM API (DeepSeek etc.); the demo model and local speech models work offline.
- Optional local speech runtime (Python 3, ~480 MB download).

### Download

Get the latest installer from [Releases](https://github.com/Dennisdengo/Fledge/releases) or `dist/`:

| File | Notes |
| --- | --- |
| [`dist/Fledge-1.2.4.dmg`](dist/Fledge-1.2.4.dmg) | Latest installer (~4.8 MB; Fledge.app + Applications shortcut) |
| [`dist/Fledge-1.2.4.dmg.sha256`](dist/Fledge-1.2.4.dmg.sha256) | SHA-256: `61569394da150ac2a32245a499b564e289fe869198af9b75925ebe0545255ebd` (5,050,515 bytes) |

```bash
shasum -a 256 -c Fledge-1.2.4.dmg.sha256   # run inside dist/
open Fledge-1.2.4.dmg                       # drag Fledge.app to Applications
```

The build is ad-hoc signed and **not notarised by Apple**. On first launch, if macOS says the developer cannot be verified or the app is damaged: right-click → **Open** in Applications, allow it in System Settings › Privacy & Security, or run `xattr -dr com.apple.quarantine /Applications/Fledge.app`.

> **Installer icon note**: the DMG volume, installer window and `Fledge.app` all embed the brand icon. Finder's custom icon for the `.dmg` file itself lives in macOS extended attributes (`FinderInfo` + `ResourceFork`), which Git checkouts and web downloads do not carry. If `dist/` shows a plain white document icon in Finder, run `bash scripts/set_dmg_icon.sh dist/Fledge-1.2.4.dmg` from the repo root once to restore the brand icon (attributes only — file content and SHA-256 are unchanged); `bash scripts/make_dmg.sh` also applies and verifies it automatically.

### Configure a Chinese LLM (DeepSeek example)

1. Launch Fledge (a feather icon appears in the menu bar) and follow onboarding, or open **Settings › Models & API**.
2. Pick **DeepSeek** in the provider dropdown — the endpoint is filled with `https://api.deepseek.com/v1`.
3. Create an API key at [platform.deepseek.com](https://platform.deepseek.com/) (looks like `sk-…`) and paste it into the API key field.
4. Fledge calls `GET {endpoint}/models` and lists available models (`deepseek-chat`, `deepseek-reasoner`) in the inline dropdown; selecting one applies it. Invalid keys, empty lists, rate limits and parse errors all show clear messages with a Retry button.
5. Without a key, click the secondary link at the bottom of the entry: "No API key? Try the offline demo model (dry run only)".

Other providers (same single entry — just change the endpoint and key): Qwen `https://dashscope.aliyuncs.com/compatible-mode/v1`, Kimi `https://api.moonshot.cn/v1`, Zhipu GLM `https://open.bigmodel.cn/api/paas/v4`, SiliconFlow `https://api.siliconflow.cn/v1`, Doubao/Ark `https://ark.cn-beijing.volces.com/api/v3` (needs your inference endpoint ID), local Ollama `http://127.0.0.1:11434/v1`, or any OpenAI-compatible URL.

> API keys are kept only in the macOS Keychain (service `com.fledge.app`), never in config files and never uploaded.

### Optional: offline voice runtime

```bash
git clone https://github.com/Dennisdengo/Fledge.git && cd Fledge
python3 scripts/setup_voice.py
```

This creates a private Python environment under `~/Library/Application Support/Fledge/Voice/` and downloads Kokoro-82M TTS and the streaming Zipformer ASR models. Without it you can switch to system speech in Settings › Voice › Voice engine.

---

## Usage

1. **Start a task**: open the menu-bar popover or the Console window; type a Chinese/English instruction and press Return, or hold `⌃ Space` to speak (release to send).
2. **Pick a mode**: the default is **Dry run** (no real input). Review the plan first; when ready, enable **Settings › Safety › Allow Drive mode**, then choose **Background** or **Drive** in the popover's mode selector.
3. **Approve sensitive steps**: sending, deleting, paying etc. open a confirmation panel (countdown or Allow / Deny, plus "allow this category for this session").
4. **Review**: the final answer is shown (and optionally spoken); every step's status, duration and error is in History. Stop anytime with the stop button or double-`Esc`.

**Default shortcuts**: hold `⌃ Space` to talk; double-`Esc` to stop; both configurable in Settings › Shortcuts. In Drive mode, "pause when I touch input" interrupts on any real mouse/keyboard activity.

---

## Build from source

Requirements: macOS 14+, Xcode Command Line Tools (`xcode-select --install`), Python 3. **No third-party Swift dependencies** — system frameworks only.

```bash
git clone https://github.com/Dennisdengo/Fledge.git
cd Fledge

bash scripts/build_app.sh      # build + 7 static release checks + self-test (530 checks)
bash scripts/test.sh           # mock-LLM test run only (baseline: 530 checks)
bash scripts/make_dmg.sh       # package dist/Fledge-<version>.dmg + .sha256
open .build/Fledge.app
python3 scripts/setup_voice.py # optional: local offline voice runtime
```

- **Single version source**: `scripts/version.sh` (`FLEDGE_VERSION` / `FLEDGE_BUILD`).
- **Tests need no network or key**: `scripts/test.sh` starts a local mock LLM (`scripts/mock_llm.py`) and runs 530 assertions (523 passed / 7 skipped without the local voice runtime, still a pass).
- **Full engineering docs**: [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) (English) and [`docs/DEVELOPMENT.zh-CN.md`](docs/DEVELOPMENT.zh-CN.md) (Chinese); release history in [`CHANGELOG.md`](CHANGELOG.md).

```text
Sources/Fledge/
  App/       AppDelegate, AppModel (state machine), HotkeyMonitor, AppMainMenu
  Core/      AgentEngine, LLMClient (SSE), CommandParser, SafetyGate, InputController,
             TextLocator + VisionOCR, ScreenCapture + AccessibilityContext, PermissionManager,
             SettingsStore, ConversationMemory, LocalVoice / SpeechManager / VoiceSpeaker,
             Providers, Localization, Diagnostics, AuditLog, …
  UI/        PopoverView, ConsoleView, SettingsView, OnboardingView, PermissionGuideView,
             HistoryView, SharedViews, CameraViews, Theme
  Support/   main, SelfTest, Bench, MouseCheck, VoiceCheck, Utilities
Resources/   Info.plist, Fledge.icns, brand assets, localisations
scripts/     build_app.sh, test.sh, make_dmg.sh, version.sh, mock_llm.py, setup_voice.py,
             voice_service.py, sign_app.sh, bench.sh, make_icon.py, set_dmg_icon.sh
docs/        screenshots/, DEVELOPMENT.md, DEVELOPMENT.zh-CN.md
dist/        Fledge-1.2.4.dmg + SHA-256
```

---

## Contributing

Issues and pull requests are welcome — see [`CONTRIBUTING.md`](CONTRIBUTING.md). In short:

1. Fork the repo and branch from `main`.
2. Run `bash scripts/build_app.sh` (or `bash scripts/test.sh --selftest-only`) and make sure all static checks and the 530 self-test assertions pass.
3. Add assertions to `Sources/Fledge/Support/SelfTest.swift` for behaviour changes, and new mock scenarios to `scripts/mock_llm.py` when needed.
4. UI strings must be bilingual via `L("中文", "English")`; new providers go into `ProviderCatalog` in `Sources/Fledge/Core/Providers.swift`.
5. Keep the project free of third-party Swift dependencies and keep all user data local; never commit keys, personal data or machine-specific paths.

---

## Notes & known limitations

- **Safe by default**: the app starts in Dry run. Drive mode takes over the real mouse and keyboard; review planned steps in Dry run first and read confirmation panels carefully.
- **Models make mistakes**: plans and actions are not guaranteed correct. Watch what runs, especially irreversible actions (sending email/messages, deleting, paying); you are responsible for the outcome.
- **Permissions matter**: Drive mode needs both Accessibility and Event Posting (both switches enabled on macOS 27). Without Screen Recording the app cannot take screenshots or use OCR fallback.
- **Text-only vs vision models**: DeepSeek and similar text-only models cannot see screenshots and rely on the accessibility summary; for icon-heavy, canvas or coordinate-based work switch to a vision-capable Chinese model (e.g. `qwen-vl-max`, `kimi-latest`, `glm-4v-plus`, `doubao-1.5-vision-pro` or a local VLM).
- **Typing uses the clipboard**: `type` pastes via `⌘V` and restores the clipboard afterwards (for Chinese IME compatibility); secure fields that block paste fall back to synthetic key events.
- **Voice runtime size**: ~420–480 MB download, CPU inference (latency higher on slower Macs); system-speech fallback is available.
- **macOS only (arm64)**: ad-hoc signed, not notarised; download only from this repo's Releases / `dist/` and verify the SHA-256.
- **Privacy**: no account, no sync; keys in Keychain, settings/history/memory in local `UserDefaults`. Private mode stops screenshots, accessibility summaries and context memory. Clearing history or all data is irreversible. API usage is billed by your provider.
- **Use responsibly**: only on devices, accounts and apps you own or are authorised to automate, in compliance with their terms and applicable laws.

---

## License & acknowledgements

- **License**: [MIT](LICENSE). Free to use, modify, distribute and commercialise, provided the copyright and permission notices are retained.
- **Derivative-work notice**: Fledge (初羽) is a secondary localised/domestic development based on [**walidboulanouar/freefall**](https://github.com/walidboulanouar/freefall) (MIT License, Copyright © 2026 Freefall contributors). Building on Freefall's "voice + screen + any model" desktop-agent idea, Fledge was natively rewritten in Swift / SwiftUI and adds an independent implementation of: a unified Chinese-LLM entry with automatic model discovery (DeepSeek first; Qwen, Kimi, GLM, SiliconFlow, Doubao, Ollama…), a Chinese UI, prompts and bilingual diagnostics, local open-source speech (Kokoro-82M + sherpa-onnx Zipformer), the safety gate and confirmation flow with four modes, touch-to-pause and emergency stop, context memory, privacy controls, on-demand camera, audit/diagnostics, and a 530-assertion self-test suite with one-command build and packaging.
- **Thanks**: to the Freefall authors and contributors; to DeepSeek, Qwen, Kimi, Zhipu GLM, SiliconFlow and Doubao; and to the Kokoro-82M and sherpa-onnx projects.
- **Trademarks**: Freefall, DeepSeek, WeChat, Apple, macOS and all other names are the property of their respective owners and are used for identification only; no affiliation or endorsement is implied.
