# AutoSky

[English](README.md) | **简体中文**

**开源版 OpenAI Skydive — 原生 Swift / SwiftUI 打造的 macOS 实时 AI 桌面操控助手（macOS 14+）。**

AutoSky 通过 `ScreenCaptureKit` 持续采集桌面画面，结合 macOS 辅助功能树（`AXUIElement`）的 **Set-of-Mark 红底标号定位**，在模型流式输出的同时逐条执行鼠标、键盘和应用操控动作。

---

## 核心特性

- **三大执行引擎模式**
  1. **HTTP Responses SSE** — 支持 OpenAI `/v1/responses` 及任意 OpenAI 兼容的 `/v1/chat/completions` 视觉模型（如 `gpt-4.1`、Qwen-VL / Omni 等），Keep-Alive 长连接复用 + 流式增量动作提取（`ResponsesActionExtractor`），边吐边执行。
  2. **ChatGPT 订阅模式（免 API Key）** — 直接复用本机已登录的 Codex CLI（`codex login`），通过锁定沙箱的 `codex app-server` JSON-RPC 常驻子进程规划动作（只读沙箱，自动禁用 `shell_tool`、联网搜索与全部外部 MCP）。
  3. **Qwen Omni Realtime（全双工 WebSocket + 原生工具调度）** — 1 FPS 持续视频流 + 16 kHz PCM16 实时麦克风采集 + 24 kHz 语音播放，支持原生 Realtime Function Calling（`session.update` 注册工具 → `function_call` → `function_call_output` 多轮闭环）、随时打断（Barge-in）与回声抑制。
- **Set-of-Mark 零偏差精准定位**
  - 深度遍历 macOS 辅助功能树（自动为 Chrome / Firefox / Electron 开启 `AXEnhancedUserInterface` 获取网页 DOM），在发送给模型的画面上标注红底白字 `[1..50]` 编号，点击和输入直接映射到精确屏幕坐标。
- **原生 macOS 深度集成**
  - 基于 `ScreenCaptureKit` 的高清（`1280px` / `detail: high`）连续画面流与静态桌面兜底抓屏。
  - 原生 `open_app` / `close_app` / `open_url`：自动匹配系统应用的英文包名与中文本地化显示名，支持优雅关闭应用（绕过 Chrome 长按 `⌘Q` 拦截）。
  - 悬浮 SwiftUI 指令胶囊（`⌘⇧K`）+ 全屏透明动作标注层 + 物理鼠标自动让权（你一动鼠标，AI 立刻暂停交权）。
  - 防误杀保护：执行快捷键时自动交还前台焦点，防止 `⌘Q` 误关 AutoSky 自身。
- **本地固定证书签名**
  - `scripts/build_app.sh` 会固定本地签名身份（`.autosky-signing-identity`），后续重新编译不会丢失 macOS 屏幕录制和辅助功能权限。

---

## 环境要求

- **macOS 14.0+**（Sonoma / Sequoia 及以上）
- **Xcode Command Line Tools**（`xcode-select --install`，Swift 5.10+）
- 运行 `AutoSky.app` 无需 Python 或 Node 环境（仅运行 `scripts/check_frames.sh` 本地回环测试时需要 Python 3 + `websockets`）。

---

## 快速开始

### 1. 编译与启动

```bash
git clone https://github.com/JulianRjz/AutoSky.git
cd AutoSky
./scripts/build_app.sh
open dist/AutoSky.app
```

> **提示**：重新编译前请先退出正在运行的 AutoSky（`pkill -x AutoSky`）。

### 2. 授予 macOS 系统权限

首次启动后打开 **AutoSky 设置**（`⌘,` 或点击顶部菜单栏图标 → *设置与权限...*），按提示授权：
- **屏幕录制（Screen Recording）** — `ScreenCaptureKit` 实时画面采集必需
- **辅助功能（Accessibility）** — Set-of-Mark 控件树识别与键鼠操控必需
- **麦克风 / 语音识别** — 可选，仅语音指令模式需要

### 3. 选择模型引擎

- **HTTP Responses SSE**：填写 Base URL（如 `https://api.openai.com/v1`）、视觉模型名称（如 `gpt-4.1`）和 API Key。
- **ChatGPT 订阅模式**：安装 [Codex CLI](https://developers.openai.com/codex) 并执行 `codex login` 登录 ChatGPT 账号，在设置中选择 **ChatGPT 订阅** 即可免 API Key 使用。
- **Qwen Omni Realtime**：填写 Realtime WebSocket 地址（`wss://...`）、模型名和 API Key。

---

## 快捷键

| 快捷键 | 功能 |
|---|---|
| `⌘⇧K` | 显示 / 隐藏悬浮指令胶囊 |
| `⌘⇧Esc` | 紧急停止当前任务 |
| 移动物理鼠标 | 自动暂停并交还键鼠控制权（可在设置中开关） |

---

## 目录结构

```text
Sources/AutoSky/
├── AutoSkyApp.swift                 # 菜单栏入口、生命周期与防误杀保护
├── Agent/
│   ├── SkydiveAgentEngine.swift     # 主编排循环与原生应用/网址执行器
│   ├── ResponsesStreamClient.swift  # HTTP Responses / Chat Completions 流式客户端
│   ├── CodexPlanStreamClient.swift  # 本机 Codex CLI（ChatGPT 订阅）JSON-RPC 客户端
│   └── OmniRealtimeStreamClient.swift # 全双工 WebSocket 音视频客户端
├── Core/
│   ├── AccessibilityTreeService.swift # 深度 AX 控件树与 Set-of-Mark ID 解析
│   ├── LiveScreenStreamService.swift  # ScreenCaptureKit 连续视频流与标号叠加
│   ├── ScreenCaptureService.swift     # 静态桌面截屏兜底
│   ├── InputController.swift          # CGEvent 键鼠事件合成
│   ├── GlobalHotkeyManager.swift      # 全局快捷键与物理鼠标接管检测
│   ├── PermissionsManager.swift       # macOS TCC 权限监听
│   └── RealtimeAudio*.swift           # 16kHz 麦克风采集与 24kHz 音频播放
├── Models/
│   ├── AgentAction.swift              # 动作协议模型与坐标解析
│   └── AppConfig.swift                # UserDefaults 持久化配置
└── UI/
    ├── FloatingHUDView.swift          # 悬浮指令与实时日志胶囊
    ├── OverlayWindowController.swift  # 全屏透明动作标注浮层
    └── SettingsView.swift             # 引擎、模型与权限设置面板
scripts/
├── build_app.sh                       # Release 编译、打包 .app 与固定签名
├── check_frames.sh                    # 本机 WebSocket 回环与帧调度测试
└── check_interruption.sh              # 任务中断逻辑检查
```

---

## 安全与隐私

- API Key 仅保存在本机 macOS `UserDefaults` 中，只会发送至你自己配置的模型服务地址。
- **ChatGPT 订阅模式**绝不读取 Codex 凭证文件，且以只读沙箱运行 `codex app-server`，自动禁用 `shell_tool`、联网搜索及全部 MCP 服务。
- 涉及支付、不可逆删除、密码输入等高风险操作时会通过 `ask_user` 请求确认，随时可按 `⌘⇧Esc` 急停。

---

## 开源协议

[MIT](LICENSE)
