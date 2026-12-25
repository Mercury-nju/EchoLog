<p align="center">
  <img src="Resources/AppIcon_1024.png" width="128" height="128" alt="EchoLog Logo" />
</p>

<h1 align="center">EchoLog</h1>

<p align="center">
  <b>24 小时全自动常驻 macOS 菜单栏录音与本地离线实时转录工具</b><br/>
  打开电脑自动开始录音，合盖 / 休眠 / 锁屏自动保存并暂停，默认滚动保留近 7 天，支持任意时间段回溯摘取。
</p>

---

## 设计初衷

传统录音工具最大的痛点是**需要主动点「开始」和「结束」**——等真正意识到刚才那段沟通很重要时，往往早就错过了。  
**EchoLog** 反其道而行之：完全无感常驻 macOS 顶部菜单栏，只要你在电脑前工作就自动分段录制并实时离线转文字；合盖、休眠或锁屏自动安全停录；默认只保留近 7 天，不占无限硬盘空间。

## 核心特性

- **100% 全自动生命周期触发**
  - 开机 / 启动即自动录音，支持原生 `SMAppService` 开机自启。
  - 监听系统休眠（`willSleepNotification`）、合盖、锁屏（`com.apple.screenIsLocked`）、息屏及用户切换，自动安全落盘当前分段并暂停；唤醒或解锁后自动恢复。
  - 自动应对麦克风插拔与音频硬件变化；默认**优先使用 Mac 内置麦克风**，避免佩戴 AirPods 听音乐时被切至低音质通话模式（HFP）。
- **本地离线实时语音转录（零 API 费用、数据不出本机）**
  - 在 macOS 26+ 上直接驱动 Apple 新一代 **`SpeechAnalyzer` + `SpeechTranscriber`** 神经引擎（无 60 秒时长上限、低延迟流式出字、内置自适应桌面人声增益），并兼容 macOS 14–15 回退引擎。
  - 提供**菜单栏实时预览**、可自由拖放的**置顶悬浮实时字幕条**、以及带精确时间戳的**完整实时转录视图**。
  - 历史录音支持**全文搜索**，点击任意一句转写文字即可跳转到该秒原声回放。
- **任意时间段回溯摘取（跨分段无缝拼接）**
  - 输入任意起止时间（或一键选择「最近 5 / 15 / 30 / 60 分钟」），自动跨小时分段精准裁剪并无缝拼接成一段独立 `.m4a` 音频。
  - 若时间段包含当前正在录制的分段，自动无缝落盘后再提取，几秒前刚说的话也能立刻摘出；并同步摘取该时段对应的转写文字。
- **按时段连续分段 + 断电安全 + 7 天滚动清理**
  - 默认每小时按自然整点自动无缝切分（支持 15 / 30 / 60 / 120 分钟），采用 Fragmented M4A（每 15 秒刷盘一次），突发断电不丢已录内容。
  - 默认单声道 32 kbps AAC（约 14.4 MB/小时，每天工作 12 小时 × 7 天 ≈ 1.2 GB），超期自动清理旧文件与空目录；重要录音点亮**星标收藏**可永久豁免清理。

## 环境要求

- macOS 14.0+（推荐使用 **macOS 26+ Apple Silicon** 以解锁新一代 `SpeechAnalyzer` 离线语音引擎）
- Swift 6 / Xcode Command Line Tools

## 构建与安装

```bash
git clone https://github.com/Mercury-nju/EchoLog.git
cd EchoLog
chmod +x Scripts/build_app.sh
./Scripts/build_app.sh
```

构建产物位于 `build/EchoLog.app`，复制或拖入 `/Applications`（应用程序）后双击运行即可：

```bash
ditto build/EchoLog.app /Applications/EchoLog.app
open /Applications/EchoLog.app
```

首次启动授予「麦克风」与「语音识别」权限，在菜单栏 → 齿轮 →「偏好设置」中勾选「开机自动启动 EchoLog」即可全天候无感运行。

## 默认存储结构

```text
~/Library/Application Support/EchoLog/Recordings/
└── 2026-12-25/
    ├── 2026-12-25_14-00-00.m4a
    ├── 2026-12-25_14-00-00.transcript.json
    ├── 2026-12-25_15-00-00.m4a
    └── 2026-12-25_15-00-00.transcript.json
```

## License

[MIT](LICENSE)
