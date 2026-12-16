# AutoSky 与 Skydive 技术差异

2026-12-15 · AutoSky 桌面项目预览版源码审阅和离线模拟。没有调用真实模型，也没有录制屏幕或麦克风。

## 关键判断

先解决模型能否在下一次判断前拿到新画面，再评估是否拆成两个模型。一个可复现的例子是模型点击菜单后，本地已看到菜单，服务端却可能还没收到对应帧。此时催模型确认，可能导致它重复点击，把菜单关掉。

[OpenAI 发布说明](https://openai.com/index/meet-skydive/)披露了执行中持续输入桌面视频、原生音频 token 和推理服务优化。其 17 倍和 26 倍指相对同一模型在原 ChatGPT Computer Use 下的视觉反应速度，OSWorld 2.1 完整任务约从 11 分钟降至 2 分钟。均为厂商数据，不能用于估算 AutoSky 的速度差。公开资料没有给出逐帧频率、编码、缓存策略或完整动作协议。

## 三条路径

以下路径均相对 Sources/AutoSky。

| 路径 | 用户输入与画面 | 动作开始条件 | 证据 |
|---|---|---|---|
| 默认连续窗口 | 语音转成最终文本。默认本地 3.5 FPS，每次请求默认选一帧 | HTTP SSE 一旦解析出完整动作就执行，后续画面要等下一请求 | [配置](../Sources/AutoSky/Models/AppConfig.swift#L186) · [流式解析](../Sources/AutoSky/Agent/VisionAPIClient.swift#L210) |
| Gemini Live | 持续发 JPEG，悬浮栏麦克风走系统语音识别，客户端音频发送函数未接入该入口 | 收到工具调用后执行 | [入口](../Sources/AutoSky/UI/FloatingHUDView.swift#L295) · [画面回调](../Sources/AutoSky/Agent/SkydiveAgentEngine.swift#L995) |
| Omni 实时语音 | 16 kHz PCM 与限速 JPEG 分开发送。文本触发另走视觉轮次 | JSON 计划等文本或音频转写完成，工具调用可单独触发 | [事件解析](../Sources/AutoSky/Agent/OmniRealtimeStreamClient.swift#L703) · [语音采集](../Sources/AutoSky/Agent/SkydiveAgentEngine.swift#L343) |

Omni 申请的输出模态为文本，代码也能接收部分音频事件。实际返回取决于网关。开启播报且有音频返回时，最近一次音频入队后 450 毫秒内抑制麦克风上行，可能漏掉用户插话。语音中断依赖服务端 speech_started。当前没有证据表明语音未说完即可稳定执行。双模型函数 launchDualBrainExecution 只有定义，未找到调用。辅助功能树提供控件摘要和坐标，实际点击走 CGEvent。

## 可复现的时序问题

[采集](../Sources/AutoSky/Agent/SkydiveAgentEngine.swift#L299)设为 1 FPS，[发送](../Sources/AutoSky/Agent/OmniRealtimeStreamClient.swift#L243)对间隔小于 1050 毫秒的帧直接丢弃。假设第 0 秒发送成功，第 1 秒跳过，第 2 秒才再次发送。[语音 JSON 计划验证](../Sources/AutoSky/Agent/SkydiveAgentEngine.swift#L711)等本地新帧最多 750 毫秒，再睡眠 550 毫秒，之后只追加文本与可选控件摘要，未绑定已发出的帧。工具调用分支不适用该时间公式。

运行 python3 docs/simulate_frame_timing.py。假设持续有帧、连接就绪、无退避和网络延迟，忽略轮询粒度、编码及控件读取耗时。动作结束时间在一分钟内每 10 毫秒独立取样，统计发起验证前是否已发出动作后的新图。

| 采集间隔 | 每分钟发帧 | 平均本地等待 | 验证前未发新图的样本占比 |
|---|---:|---:|---:|
| 1000 ms，当前 | 30 | 1022.5 ms | 50% |
| 1050 ms | 58 | 1036.4 ms | 0% |
| 500 ms | 40 | 805 ms | 33.3% |
| 250 ms | 48 | 680 ms | 40% |

后三行是假设场景。0% 仅在理想节拍下成立。模拟没有统计真实误点率，发出也不等于服务端已处理。仅提高采集频率可能使等待提前结束，验证却仍使用旧图。

## 工程优先级

1. 记录动作结束、帧采集、进入发送队列、发送完成、下一次推理请求和首个系统事件的单调时间与编号。限流时保留最新待发帧，到时主动发送。验证请求关联动作后帧，有服务端确认时再记录确认时间。超时先重新观察，避免重放点击。
2. 将语音开始、用户改口和停止绑定到指令版本。丢弃同一连接中旧轮次迟到的动作。先测试播报中插话，再决定是否启用本地回声消除和语音检测。
3. [官方系统卡](https://deploymentsafety.openai.com/gpt-6-1-terra/skydive)描述了独立的实时检查。[帮助中心](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac)也区分暂停和停止。AutoSky 已有鼠标接管、快捷键和模型询问工具，建议对外发和永久删除增加执行端复核。使用模拟目标测试，避免真实外发。
4. 在同一机器、同一任务集下各做 30 轮菜单展开、延迟弹窗、连续改口和中途接管。记录视觉变化到正确点击、用户开口到首次正确动作的 P50/P95，以及重复点击、停止后新增动作和任务成功率。当前 firstActionMs 只从 HTTP 调用前计到解析出动作，不能替代端到端数据。等有基线后再评估双模型收益。

## 预览版修复记录（2026-12-15）

上方表格为修复前基线。AutoSky-Live.app 在 Omni 实时语音路径采用最新帧替换、间隔到期主动发送和动作后写入检查。语音采集按设置限制在 1–4 FPS，WebSocket 图像发送间隔至少 1.05 秒。若 450 毫秒内无动作后采集样本，尝试一次独立截图。JSON 计划结束或工具动作结束后，4 秒仍未确认新画面写入就暂停。计划内连续动作不逐个等待。日志记录帧序号和客户端采集、写入耗时。服务端是否使用该帧仍需单独实测。

运行 bash scripts/check_frames.sh 可复测限流、取消、重连和本机 WebSocket 顺序（Python websockets 14+）。bash scripts/check_interruption.sh 复测键鼠中断。bash scripts/build_app.sh --live-preview 重新打包该预览版。原脚本不传参数会重建原版路径。
