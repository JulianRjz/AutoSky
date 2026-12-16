# AutoSky

**English** | [简体中文](README.zh-CN.md)

**An open-source macOS alternative to OpenAI Skydive — native Swift / SwiftUI real-time AI desktop control assistant (macOS 14+).**

AutoSky streams your screen via `ScreenCaptureKit`, reads UI structure via macOS Accessibility (`AXUIElement`) with **Set-of-Mark** visual numbering, and executes mouse/keyboard/app actions incrementally as the model streams its response.

---

## Key Features

- **Three Execution Engines**
  1. **HTTP Responses SSE** — Works with OpenAI `/v1/responses` or any OpenAI-compatible `/v1/chat/completions` vision model (`gpt-4.1`, Qwen-VL/Omni, etc.) with Keep-Alive connection reuse and incremental action streaming (`ResponsesActionExtractor`).
  2. **ChatGPT Plan (No API Key)** — Reuses your locally signed-in Codex CLI (`codex login`) via a locked-down `codex app-server` JSON-RPC subprocess (read-only sandbox, shell/MCP/web search disabled).
  3. **Qwen Omni Realtime (Full-Duplex WebSocket + Tool Calling)** — Continuous 1 FPS screen stream + 16 kHz PCM16 microphone capture + 24 kHz audio playback with native Realtime Function Calling (`session.update` tools → `function_call` → `function_call_output` loop), barge-in, and echo suppression.
- **Set-of-Mark Grounding (Zero Pixel Drift)**
  - Deep macOS Accessibility traversal (including Chrome/Firefox/Electron web DOM via `AXEnhancedUserInterface`) assigns numbered `[1..50]` red badges onto outgoing frames and resolves clicks/typing directly to exact screen coordinates.
- **Native macOS Integration**
  - `ScreenCaptureKit` continuous live capture (`1280px`, `detail: high`) with static-desktop fallback.
  - Smart native `open_app` / `close_app` / `open_url` with localized macOS app display name resolution and graceful `NSRunningApplication.terminate()`.
  - Floating SwiftUI HUD capsule (`⌘⇧K`) + full-screen visual action annotations + physical mouse override (moving your mouse pauses AI immediately).
  - Self-termination guard so `⌘Q` actions never accidentally quit AutoSky itself.
- **Stable Local Code Signing**
  - `scripts/build_app.sh` pins a local code-signing identity (`.autosky-signing-identity`) so macOS Screen Recording & Accessibility permissions persist across rebuilds.

---

## Requirements

- **macOS 14.0+** (Sonoma / Sequoia or newer)
- **Xcode Command Line Tools** (`xcode-select --install`, Swift 5.10+)
- No Python or Node runtime required to run `AutoSky.app` (Python 3 + `websockets` is only needed for optional loopback tests in `scripts/check_frames.sh`).

---

## Quick Start

### 1. Build & Launch

```bash
git clone https://github.com/JulianRjz/AutoSky.git
cd AutoSky
./scripts/build_app.sh
open dist/AutoSky.app
```

> **Note:** Stop any running `AutoSky` instance (`pkill -x AutoSky`) before rebuilding with `./scripts/build_app.sh`.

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
