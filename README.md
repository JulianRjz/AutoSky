# AutoSky

<p>
  <a href="https://github.com/JulianRjz/AutoSky/releases/latest/download/AutoSky-macOS-arm64.dmg"><img src="https://img.shields.io/badge/Download-macOS%2014%2B%20(.dmg)-0ea5e9?style=flat-square&logo=apple&logoColor=white" alt="macOS App (.dmg)" /></a>
  <img src="https://img.shields.io/badge/100%25%20Native-Swift%20%2F%20SwiftUI-f97316?style=flat-square&logo=swift&logoColor=white" alt="Pure Native Swift" />
  <img src="https://img.shields.io/badge/Zero%20Python-Single%20App%20Binary-10b981?style=flat-square" alt="Zero Python" />
  <img src="https://img.shields.io/badge/ChatGPT%20Plan-No%20API%20Key-7c3aed?style=flat-square" alt="ChatGPT Plan" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-475569?style=flat-square" alt="MIT License" /></a>
</p>

**English** | [简体中文](README.zh-CN.md)

**An open-source macOS alternative to OpenAI Skydive — 100% native Swift / SwiftUI real-time AI desktop control assistant (macOS 14+, zero Python runtime).**

AutoSky streams your screen via `ScreenCaptureKit`, reads UI structure via macOS Accessibility (`AXUIElement`) with **Set-of-Mark** visual numbering and **red-crosshair closed-loop feedback**, switches dynamically between **Fast-Action & Slow-Planning**, and executes mouse/keyboard/app actions incrementally as the model streams its response.

---

## Key Features

- **Three Execution Engines**
  1. **HTTP Responses SSE** — Works with OpenAI `/v1/responses` or any OpenAI-compatible `/v1/chat/completions` vision model (`gpt-4.1`, Qwen-VL/Omni, etc.) with Keep-Alive connection reuse and incremental action streaming (`ResponsesActionExtractor`).
  2. **ChatGPT Plan (No API Key)** — Reuses your locally signed-in Codex CLI (`codex login`) via a locked-down `codex app-server` JSON-RPC subprocess (read-only sandbox, shell/MCP/web search disabled).
  3. **Qwen Omni Realtime (Full-Duplex WebSocket + Tool Calling)** — Continuous 1 FPS screen stream + 16 kHz PCM16 microphone capture + 24 kHz audio playback with native Realtime Function Calling (`session.update` tools → `function_call` → `function_call_output` loop), barge-in, and echo suppression.
- **Adaptive Fast-Action / Slow-Planning Dual Mode**
  - Uses `low` reasoning effort on initial task decomposition, user interjections, and completion verification (with a live Plan-Act checklist & premature-`done` guard), then automatically switches to `none` (no-thinking) for ultra-fast intermediate execution rounds.
- **Set-of-Mark Grounding + Red-Crosshair Closed-Loop Feedback**
  - Deep macOS Accessibility traversal (including Chrome/Firefox/Electron web DOM via `AXEnhancedUserInterface`) assigns numbered `[1..50]` red badges onto outgoing frames and resolves clicks/typing directly to exact screen coordinates.
  - Every outgoing frame automatically draws a crisp **red crosshair** at the previous pointer landing point so the vision model can instantly verify and self-correct any coordinate offset.
- **Native macOS Integration**
  - `ScreenCaptureKit` continuous live capture (`1280px`, `detail: high`) with static-desktop fallback.
  - Smart native `open_app` / `close_app` / `open_url` with localized macOS app display name resolution and graceful `NSRunningApplication.terminate()`.
  - Skydive-inspired **60fps fluid liquid-plasma floating orb** (`⌘⇧K`) that morphs into an expandable Plan-Act HUD capsule + full-screen visual action annotations + physical mouse override (moving your mouse pauses AI immediately).
  - Self-termination guard so `⌘Q` actions never accidentally quit AutoSky itself.
- **Stable Local Code Signing**
  - `scripts/build_app.sh` pins a local code-signing identity (`.autosky-signing-identity`) so macOS Screen Recording & Accessibility permissions persist across rebuilds.

---

## Benchmarks: AutoSky vs. Traditional CUA

Traditional Computer-Use Agents (CUAs) suffer from three compounding latency bottlenecks documented in OSWorld temporal evaluations: per-turn screenshot/disk I/O, cumulative multi-turn image context bloat (making later turns up to **3× slower**), and pixel-guessing trial-and-error (**1.4×–2.7×** extra steps).

AutoSky eliminates these overheads with a native Swift `ScreenCaptureKit` live buffer, incremental SSE action execution (`ResponsesActionExtractor`), Set-of-Mark Accessibility grounding, native macOS shortcuts (`open_app` / `close_app` / `open_url`), and a bounded stateless frame window:

| Metric | Traditional CUA (Screenshot Loop) | AutoSky (Native Swift + SSE) | Speedup |
|---|---|---|---|
| **Screen capture + encode overhead** | ~289 ms / turn (`screencapture` + resize + base64) | **< 5 ms** (live `ScreenCaptureKit` ring buffer) | **~58× faster** |
| **Action dispatch timing** | Waits for full JSON / tool-call completion | **Incremental SSE execution** (fires on first action token) | **-0.3s to -1.0s / turn** |
| **Single-step latency (TTFA)** | 5–15 s / step (up to **3× slower** on later turns) | **1.3–2.6 s / step** (flat latency, zero context snowball) | **3×–6× faster** |
| **Typical task: Open browser & search** | 4–6 turns (click browser → address bar → type → enter) · **~20–45 s** | 1–2 turns (`open_url` + verify) · **~2–4 s** | **5×–10× faster E2E** |
| **Click accuracy / retry loops** | Pure `(x, y)` pixel guessing (frequent misclicks) | **Set-of-Mark `[1..50]` AX IDs** (zero pixel drift) | **50%+ fewer turns** |

> **Measurement Notes:** Capture overhead (`289 ms` avg over 3 runs) and AutoSky TTFA (`1.3–2.0 s` on Qwen-Omni-Flash SSE, `2.0–2.6 s` on GPT-6.1 Terra SSE) were measured on Apple Silicon macOS 14+ at `1280px` JPEG. Traditional CUA step latency (`5–15 s/step`, `3×` late-turn slowdown, and `1.4×–2.7×` step overhead) reflects published OSWorld temporal benchmark baselines.

---

## Requirements

- **macOS 14.0+** (Sonoma / Sequoia or newer)
- **Xcode Command Line Tools** (`xcode-select --install`, Swift 5.10+)
- No Python or Node runtime required to run `AutoSky.app` (Python 3 + `websockets` is only needed for optional loopback tests in `scripts/check_frames.sh`).

---

## Quick Start

### Option 1 · Download `.dmg` Installer (Apple Silicon, macOS 14+)

Download [**`AutoSky-macOS-arm64.dmg`**](https://github.com/JulianRjz/AutoSky/releases/latest/download/AutoSky-macOS-arm64.dmg) from [GitHub Releases](https://github.com/JulianRjz/AutoSky/releases/latest), drag `AutoSky.app` into **Applications**, and launch it.

> If macOS Gatekeeper prompts on first launch for an unnotarized open-source build, right-click `AutoSky.app` → **Open** (or run `xattr -dr com.apple.quarantine /Applications/AutoSky.app`).

### Option 2 · Build & Launch from Source

```bash
git clone https://github.com/JulianRjz/AutoSky.git
cd AutoSky
./scripts/build_app.sh
open dist/AutoSky.app
```

> **Note:** Stop any running `AutoSky` instance (`pkill -x AutoSky`) before rebuilding with `./scripts/build_app.sh`. Run `./scripts/package_dmg.sh` to create a distributable `.dmg`.

### 2. Grant macOS Permissions

On first launch, open **AutoSky Settings** (`⌘,` or menu bar icon → *设置与权限...*) and grant:
- **Screen Recording** (屏幕录制) — required for `ScreenCaptureKit` live frames
- **Accessibility** (辅助功能) — required for Set-of-Mark UI inspection and mouse/keyboard control
- **Microphone / Speech Recognition** (麦克风 / 语音识别) — optional, only needed for voice commands

### 3. Pick a Model Mode

- **HTTP Responses SSE**: Enter your Base URL (e.g. `https://api.openai.com/v1`), model name (e.g. `gpt-4.1`), and API Key.
- **ChatGPT Plan**: Install [Codex CLI](https://developers.openai.com/codex), run `codex login` (Sign in with ChatGPT), and select **ChatGPT 订阅** in Settings — no API key needed.
- **Qwen Omni Realtime**: Enter your Realtime WebSocket URL (`wss://...`), model name, and API Key.

---

## Shortcuts

| Shortcut | Action |
|---|---|
| `⌘⇧K` | Show / Hide floating HUD capsule |
| `⌥Space` | Toggle hands-free continuous voice conversation (all modes + neural TTS) |
| `⌘⇧Esc` | Emergency stop current task |
| Move physical mouse | Auto-pause and hand control back to you (configurable in Settings) |

---

## Project Structure

```text
Sources/AutoSky/
├── AutoSkyApp.swift                 # Menu bar app, lifecycle & self-termination guard
├── Agent/
│   ├── SkydiveAgentEngine.swift     # Main orchestration loop & native app/URL executor
│   ├── ResponsesStreamClient.swift  # HTTP Responses / Chat Completions SSE streaming client
│   ├── CodexPlanStreamClient.swift  # Locked-down Codex CLI (ChatGPT Plan) JSON-RPC client
│   └── OmniRealtimeStreamClient.swift # Full-duplex WebSocket audio/video client
├── Core/
│   ├── AccessibilityTreeService.swift # Deep AX tree & Set-of-Mark ID resolver
│   ├── LiveScreenStreamService.swift  # ScreenCaptureKit live pipeline + badge overlay
│   ├── ScreenCaptureService.swift     # Fallback display capture
│   ├── InputController.swift          # CGEvent mouse/keyboard synthesis
│   ├── GlobalHotkeyManager.swift      # Global hotkeys & physical mouse override
│   ├── PermissionsManager.swift       # macOS TCC permission monitor
│   └── RealtimeAudio*.swift           # 16kHz mic capture & 24kHz PCM playback
├── Models/
│   ├── AgentAction.swift              # Action schema & Set-of-Mark coordinate resolution
│   └── AppConfig.swift                # Persistent UserDefaults configuration
└── UI/
    ├── FloatingHUDView.swift          # Floating command & real-time log capsule
    ├── OverlayWindowController.swift  # Transparent screen annotation overlay
    └── SettingsView.swift             # Engine, model, and permission settings
scripts/
├── build_app.sh                       # Release build + .app bundler + pinned local signing
├── check_frames.sh                    # Loopback WebSocket & frame timing check
└── check_interruption.sh              # Interruption check
```

---

## Safety & Privacy

- API keys are stored locally in macOS `UserDefaults` on your machine and sent only to the endpoint you configure.
- In **ChatGPT Plan** mode, AutoSky never reads Codex credential files; it spawns a locked-down `codex app-server` with `shell_tool`, web search, and all MCP servers disabled.
- High-risk actions (payments, irreversible deletions, password entry) prompt for confirmation via `ask_user`, and `⌘⇧Esc` halts execution at any time.

---

## License

[MIT](LICENSE)
