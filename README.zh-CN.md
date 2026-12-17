# AutoSky

<p>
  <a href="https://github.com/JulianRjz/AutoSky/releases/latest/download/AutoSky-macOS-arm64.dmg"><img src="https://img.shields.io/badge/下载-macOS%2014%2B%20(.dmg)-0ea5e9?style=flat-square&logo=apple&logoColor=white" alt="macOS App (.dmg)" /></a>
  <img src="https://img.shields.io/badge/100%25%20原生-Swift%20%2F%20SwiftUI-f97316?style=flat-square&logo=swift&logoColor=white" alt="纯原生 Swift" />
  <img src="https://img.shields.io/badge/零%20Python%20依赖-单体%20App-10b981?style=flat-square" alt="零 Python 依赖" />
  <img src="https://img.shields.io/badge/ChatGPT%20订阅-免%20API%20Key-7c3aed?style=flat-square" alt="ChatGPT 订阅" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-475569?style=flat-square" alt="MIT License" /></a>
</p>

[English](README.md) | **简体中文**

**开源版 OpenAI Skydive — 100% 纯原生 Swift / SwiftUI 打造的 macOS 实时 AI 桌面操控助手（macOS 14+，零 Python 依赖）。**

AutoSky 通过 `ScreenCaptureKit` 持续采集桌面画面，结合 macOS 辅助功能树（`AXUIElement`）的 **Set-of-Mark 红底标号定位**与**红十字准星闭环纠偏**，自动在**快行动 / 慢规划双模式**之间切换，并在模型流式输出的同时逐条执行鼠标、键盘和应用操控动作。

---

## 核心特性

- **三大执行引擎模式**
  1. **HTTP Responses SSE** — 支持 OpenAI `/v1/responses` 及任意 OpenAI 兼容的 `/v1/chat/completions` 视觉模型（如 `gpt-4.1`、Qwen-VL / Omni 等），Keep-Alive 长连接复用 + 流式增量动作提取（`ResponsesActionExtractor`），边吐边执行。
  2. **ChatGPT 订阅模式（免 API Key）** — 直接复用本机已登录的 Codex CLI（`codex login`），通过锁定沙箱的 `codex app-server` JSON-RPC 常驻子进程规划动作（只读沙箱，自动禁用 `shell_tool`、联网搜索与全部外部 MCP）。
  3. **Qwen Omni Realtime（全双工 WebSocket + 原生工具调度）** — 1 FPS 持续视频流 + 16 kHz PCM16 实时麦克风采集 + 24 kHz 语音播放，支持原生 Realtime Function Calling（`session.update` 注册工具 → `function_call` → `function_call_output` 多轮闭环）、随时打断（Barge-in）与回声抑制。
- **自适应「快行动 + 慢规划」双模式**
  - 首轮拆解任务、用户中途纠偏或完工验收时自动开启 `low` 低思考规划（附带实时 Plan-Act 进度清单与防提前结束护栏）；中间连续操作步骤自动切为无思考极速模式（`none`），兼顾大脑与速度。
- **Set-of-Mark 零偏差定位 + 红十字准星闭环纠偏**
  - 深度遍历 macOS 辅助功能树（自动为 Chrome / Firefox / Electron 开启 `AXEnhancedUserInterface` 获取网页 DOM），在发送给模型的画面上标注红底白字 `[1..50]` 编号，点击和输入直接映射到精确屏幕坐标。
  - 每次点击/拖拽后，下一帧回传截图会自动在上次落点处绘制**高对比度红十字准星**，让视觉模型一眼看出是否点偏并立刻修正。
- **原生 macOS 深度集成**
  - 基于 `ScreenCaptureKit` 的高清（`1280px` / `detail: high`）连续画面流与静态桌面兜底抓屏。
  - 原生 `open_app` / `close_app` / `open_url`：自动匹配系统应用的英文包名与中文本地化显示名，支持优雅关闭应用（绕过 Chrome 长按 `⌘Q` 拦截）。
  - 类 Skydive **60fps 流体悬浮球**（`⌘⇧K`）可丝滑展开为计划清单胶囊 + 全屏透明动作标注层 + 物理鼠标自动让权（你一动鼠标，AI 立刻暂停交权）。
  - 防误杀保护：执行快捷键时自动交还前台焦点，防止 `⌘Q` 误关 AutoSky 自身。
- **本地固定证书签名**
  - `scripts/build_app.sh` 会固定本地签名身份（`.autosky-signing-identity`），后续重新编译不会丢失 macOS 屏幕录制和辅助功能权限。

---

## 速度评测：AutoSky vs 传统 CUA

在 OSWorld 等公开桌面 Agent 时延评测中，传统 CUA（截屏轮询型）普遍受困于三大叠加瓶颈：每步临时截屏编码开销、多轮历史截图堆积导致的「雪球效应」（后期步骤最高变慢 **3×**），以及纯像素盲猜造成的试错返工（冗余步数达人类的 **1.4×–2.7×**）。

AutoSky 通过纯原生 Swift `ScreenCaptureKit` 内存实时帧缓存、SSE 边吐边执行（`ResponsesActionExtractor`）、Set-of-Mark 辅助功能树红标号定位、原生系统捷径（`open_app` / `close_app` / `open_url`）以及无历史图堆积的状态窗口，大幅压缩端到端耗时：

| 评测维度 | 传统 CUA（截屏轮询型） | AutoSky（原生 Swift + SSE） | 提速幅度 |
|---|---|---|---|
| **单步画面采集与编码开销** | ~289 ms / 步（`screencapture` 落盘 + 缩放 + Base64） | **< 5 ms**（`ScreenCaptureKit` 内存实时帧缓冲） | **约 58× 更快** |
| **动作触发时机** | 必须等模型把整段 JSON / Tool Call 全部生成完 | **SSE 边吐边执行**（吐完第一个动作对象立刻派发） | **每轮提前 0.3–1.0 秒** |
| **单步首动作延迟（TTFA）** | 5–15 秒 / 步（后期因上下文膨胀最高变慢 **3×**） | **1.3–2.6 秒 / 步**（多轮耗时平稳，无雪球膨胀） | **3×–6× 更快** |
| **典型任务：打开浏览器并搜索** | 4–6 轮（点浏览器 → 点地址栏 → 输入 → 回车）· **约 20–45 秒** | 1–2 轮（`open_url` 直达 + 核验）· **约 2–4 秒** | **端到端快 5×–10×** |
| **点击准度与返工率** | 纯靠模型猜 `(x, y)` 像素坐标，易点偏重来 | **Set-of-Mark `[1..50]` 红标号 + AX 控件树**零像素偏差 | **总轮数减少 50%+** |

> **评测说明**：画面采集开销（3 次实测均值 `289 ms`）与 AutoSky 首动作耗时（`1280px` 高清图下，Qwen-Omni-Flash SSE 约 `1.3–2.0s`，GPT-6.1 Terra SSE 约 `2.0–2.6s`）均在 Apple Silicon macOS 14+ 真机实测；传统 CUA 基线数据（`5–15s/步`、后期 `3×` 减速与 `1.4×–2.7×` 冗余步数）参考 OSWorld 公开时延评测报告。

---

## 环境要求

- **macOS 14.0+**（Sonoma / Sequoia 及以上）
- **Xcode Command Line Tools**（`xcode-select --install`，Swift 5.10+）
- 运行 `AutoSky.app` 无需 Python 或 Node 环境（仅运行 `scripts/check_frames.sh` 本地回环测试时需要 Python 3 + `websockets`）。

---

## 快速开始

### 方式一 · 直接下载 `.dmg` 安装包（Apple Silicon，macOS 14+）

前往 [GitHub Releases](https://github.com/JulianRjz/AutoSky/releases/latest) 下载 [**`AutoSky-macOS-arm64.dmg`**](https://github.com/JulianRjz/AutoSky/releases/latest/download/AutoSky-macOS-arm64.dmg)，将 `AutoSky.app` 拖入 **应用程序（Applications）** 即可启动。

> 开源构建未经过 Apple 公证，首次打开若弹出系统安全提示，请右键 `AutoSky.app` → **打开**（或在终端执行 `xattr -dr com.apple.quarantine /Applications/AutoSky.app`）。

### 方式二 · 从源码编译启动

```bash
git clone https://github.com/JulianRjz/AutoSky.git
cd AutoSky
./scripts/build_app.sh
open dist/AutoSky.app
```

> **提示**：重新编译前请先退出正在运行的 AutoSky（`pkill -x AutoSky`）；如需打包分发 `.dmg`，可运行 `./scripts/package_dmg.sh`。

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
| `⌥Space` | 开启 / 关闭全模式随时语音对话（含拟人音色回复） |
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
