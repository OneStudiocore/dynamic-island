# 灵动岛 · Dynamic Island for Mac

[![Build](https://github.com/OneStudiocore/dynamic-island/actions/workflows/build.yml/badge.svg)](https://github.com/OneStudiocore/dynamic-island/actions/workflows/build.yml) [![Release](https://img.shields.io/github/v/release/OneStudiocore/dynamic-island?label=release&color=black)](https://github.com/OneStudiocore/dynamic-island/releases/latest) [![License: MIT](https://img.shields.io/badge/license-MIT-black.svg)](LICENSE) [![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black.svg)](#安装)

macOS 顶部那颗胶囊：鼠标靠近就张开，里面装着天气、番茄钟、应用启动台、文件暂存、音乐、剪贴板、待办、笔记，还有一个能直连本机 Ollama 和 13 家云端大模型的 AI 面板——包括用本机 ComfyUI 出图和改图。暂存文件还能直接进文件工作台压成 ZIP、转成 MP4 / MP3 / AAC / PNG / JPG；第一次配置时，向导会按本机内存推荐能跑的模型，小内存机器直接给云端出路。

**v1.7.1 稳定版**：延续 1.7.0 的自动化配方、URL Scheme/CLI 与「自动化配方中心」；本版把音乐波形改为 Core Animation 渲染、音量改为 CoreAudio 事件监听、快捷键补齐 `⌥ 空格`，并加固刘海/多屏几何、全屏检测合并与暂存持久化，展开与空闲时的周期性开销更低。

**v1.7.0 新增自动化配方与 URL/CLI 入口**：下载、桌面等文件夹可先预览按类型/月份整理的移动方案，确认后执行；重名自动编号、执行前备份、保存完整映射并支持一键撤销。配方中心还提供压缩/转换文件、总结/翻译剪贴板等快捷入口；`dynamicisland://` 深链和 `Tools/island` 命令可打开面板、填入草稿、定位配方或拉起文件选择，但不会绕过预览和审批自动改文件。

**v1.6.0 新增可在本机干活的 Agent**：经审批后可列目录、读文件、写入/移动/删除/批量改名和执行本地命令；支持「本会话始终允许同类操作」，删除、覆盖、移动和改名前自动备份，并在 Agent 操作中心查看授权、审计记录、备份批次和一键恢复。另含权限与运行环境体检、三分钟安全体验流程，以及文件工作台拖拽产出、动画流畅度和资源占用优化。

原生 AppKit + SwiftUI，没有 Xcode 工程，`swiftc` 直接编成 `.app`。玻璃用 macOS 26 官方的 `glassEffect(_:in:)`，不是画出来的假模糊。

![总览](assets/readme/overview.png)

![交互演示](assets/readme/demo.gif)

### 文件工作台

选中暂存文件即可压缩成 ZIP，或进入转换页把文件拖进源槽、选目标格式、看真实转码进度；完成后可从产出槽把文件直接拖到桌面、访达或外置盘，也能隔空投送。

| 文件与操作 | 转换进度 |
|---|---|
| ![工作台：压缩 / 转换 / 隔空投送](assets/readme/workbench.png) | ![格式转换与进度](assets/readme/workbench-convert.png) |

### 开箱按内存选模型

![向导按内存推荐模型](assets/readme/models.png)

向导自动识别物理内存并按档位推荐 4B / 8B / 12B 模型；低于 8 GB 时不引导下载跑不动的本地模型，而是提示 AI 能力不可用，并给出配置云端 Key 的入口。

## 安装

```bash
# 1) 下载 DMG：Releases → 最新版 → DynamicIsland-x.y.dmg，拖进「应用程序」
# 2) 首次启动被 Gatekeeper 拦下时，执行一次：
xattr -dr com.apple.quarantine "/Applications/灵动岛.app"
```

或者用 Homebrew：

```bash
brew install --cask ./Casks/dynamicisland.rb   # 本地 cask 文件
```

不签名、不联网校验、不装后台服务，删掉 App 就干净了。

### 支持范围

| 项 | 状态 |
|---|---|
| 系统 | **仅 macOS 26+**（`glassEffect` 等液态玻璃 API 的门槛），没有旧系统降级分支 |
| 芯片 | Apple Silicon 实测；**Intel 未测**，不保证能启动 |
| 平台 | 只有 macOS，**没有 Windows / Linux / iOS 版本** |
| 签名 | ad-hoc，未公证；首次启动要手动去 quarantine，或 `brew install` 后按 caveats 执行 |
| 更新 | 应用内「检查更新…」下载、校验、替换、重开全自动；下载走多线路多线程，慢线自动剔除 |

更细的用法、排障和隐私说明见 [docs/usage.md](docs/usage.md)、[docs/faq.md](docs/faq.md)、[docs/privacy.md](docs/privacy.md)。

## 它有什么

| 面板 | 能力 |
|---|---|
| 主页 | 实时天气与逐小时预报、番茄钟、快速笔记、CPU/内存/磁盘、常用 App 快捷启动 |
| 启动台 | 扫全盘已装 App，中文名、实时搜索、整行吸附不错位 |
| 文件暂存 | 真拖拽（`NSDraggingDestination`），逐行拖出、点击定位、落盘保存 |
| 文件工作台 | 暂存文件压缩 ZIP，图片 / 视频 / 音频格式转换（PNG·JPG·MP4·MP3·AAC），源槽拖入、真实进度、产出槽与隔空投送 |
| 自动化配方 | 文件夹按类型/月份预览整理，重名避让、执行前备份、移动清单、审计与一键撤销；附带压缩转换和剪贴板快捷动作 |
| URL / CLI | `dynamicisland://`、`lingdongdao://` 与 `Tools/island` 支持打开面板/中心、填入 AI 草稿、定位配方和拉起快捷操作；外部链接不自动执行写操作 |
| 音乐 | Apple Music / QuickTime：真实封面、曲名、作者、播放控制与可用进度；不支持的服务保持空态 |
| 计时 | 1/5/10/25 分钟环形进度，收起态常驻倒计时胶囊，到点响铃 |
| 剪贴板 | 复制即记录、去重、可配保留条数、点条目回填 |
| 待办 / 笔记 | 岛内直接增删改，自动保存 |
| AI 对话 | 流式输出、上下文用量环、推理强度五档、本机/云端模型一键切、图片与当轮屏幕多模态输入 |
| MCP 工具 | 加载本机 stdio MCP 服务；明确的只读工具可自动调用，写改删、命令执行与陌生工具先过审批卡 |
| 本地 Agent | 列目录、读文件、写文件、移动、批量改名、删除、shell 与主动提问；按风险审批，支持本会话同类授权 |
| 备份与恢复 | 文件写、移、删、覆盖、改名前保存原文件；审计按月落盘，可在 Agent 操作中心定位备份并恢复 |
| 权限体检与体验 | 检查辅助功能、屏幕录制、麦克风、摄像头、通知、Ollama/ComfyUI/内存/磁盘，并提供三分钟安全示例 |
| 屏幕感知 | 读取选中文字、窗口标题与本地 OCR；截图及屏幕文字随当轮消息发往当前模型端点 |
| 语音播报 | 系统嗓音或本机 Kokoro-82M，支持自动朗读与流式分句播报 |
| 本地记忆 | 对话与笔记在本地检索，相关片段注入后续问题；可关闭、可清空 |
| 电脑操作 | 动电脑前先弹审批卡：规则拼的「动作 + 参数」在上，0.5B 一句话摘要在下，只给「取消 / 同意」 |
| 外部会话 | 扫本机 Claude Code / Codex / DSH / Gemini / Qwen / OpenCode 等 CLI 的会话，一键跳回终端或编辑器 |
| 屏幕框选 | 点一下岛就收回、光标变十字，拖一个框，松手自动把这块画面送进对话 |
| 自动更新 | 更新页多线路多线程下载（GitHub 直连 + 镜像并行、慢线自动换），落地前做长度 + sha256 + 镜像三重校验，通过后自动替换并重开 |

### AI：本机优先，云端可选

- **本机**：直连 Ollama（默认 `http://127.0.0.1:11434`），自动列出已装模型、实时探活，往返耗时显示在状态灯旁。
- **按内存推荐**：开箱向导读取物理内存，按档位推荐 4B / 8B / 12B 模型并标注推荐项；低于 8 GB 直接显示「AI 能力不可用」，可一键跳去配置云端模型，不硬塞下载。
- **云端**：13 家厂商统一成一套「模型 → 端点 → 密钥」配置，界面里是原生下拉，不用手填 JSON。
- **出图**：接本机 ComfyUI（默认 `127.0.0.1:8188`），三种模型随时切：

| 模型 | 步数 | 特长 |
|---|---|---|
| FLUX 3 Klein | 10 | 通用，构图稳 |
| Qwen 2.1 Turbo | 8 | 生成 + 编辑一体，支持参考图 |
| Mage-Flow Turbo | 4 | 最快，编辑有独立权重 |

出图不是干等一根进度条：采样进度来自 ComfyUI 的 ws 帧，画面是一团随进度显影的粒子；收尾可选「单图超分」或「生成式超分」（低 denoise 重绘 + Real-ESRGAN 4×）。

### 交互细节

- 悬停展开、移出收起；尺寸、圆角、距顶和内容缩放使用统一动画曲线，动画速度与「减弱动态效果」设置全局生效。
- 顶栏的画幅、档位、精细程度、出图模型都是点开即选的下拉，贴着被点的胶囊长出来；选完自动收回并记忆。
- 出图模式左侧那颗照片按钮变成「挑一张图来改」，挂上参考图后输入框提示变成「要改哪里… 回车改图」。
- 中 / 英 / 日三套文案，全部走 `L()` 查表，缺译不空白。
- 收起态自己会报系统动静：插上电源、充满、跌破 20%，蓝牙耳机连上或断开，某个 App 开了麦克风。四秒扫一遍，只报变化，免打扰时段闭嘴。

### 扩展

`~/Library/Application Support/灵动岛/extensions/` 下一个文件夹就是一个扩展：`manifest.json` 写名字和运行间隔，`main.js` 里放 `onTick()`，用 `island.notify()` 往岛上说话，用 `island.state()` 读电量、蓝牙、麦克风、正在播放的歌。脚本跑在后台线程，不联网也不碰文件。示例和 API 见 [docs/extensions.md](docs/extensions.md)。

## 从源码构建

```bash
git clone https://github.com/OneStudiocore/dynamic-island.git
cd dynamic-island
./Tools/run-tests.sh   # 纯逻辑测试：守卫、审批、SSE、工具解析、屏幕图片、播报、记忆计分等
./build.sh             # SwiftPM 增量构建 → 灵动岛.app，失败退回 swiftc 全量
open 灵动岛.app
```

只需要 Command Line Tools，不需要 Xcode.app。打 DMG：`./Tools/make-dmg.sh 1.7.0`，会打印 sha256；有证书时带上 `SIGN_IDENTITY` / `NOTARY_PROFILE` 走签名与公证。

CI 在 macOS 26 上跑同一套测试再出包；打 `v*` tag 会自动发 Release（`.github/workflows/release.yml`）。

## 目录

当前 `src/` 下有 **116 个 Swift 文件**，另有 1 个逻辑测试入口和若干 `Tools/` 辅助脚本；Git 已跟踪文件数以提交时为准。

```
src/                 116 个 Swift：AppKit 宿主 + SwiftUI 面板 + 服务层
  src/Services/       47 个服务（AI、Agent、配方、备份审计、出图、下载、语音、MCP、记忆、审批…）
  src/Core/           12 个纯逻辑（路径守卫、配方规划、URL 路由、审批文案、SSE、版本比较…）
  src/Pet/            8 个（桌宠渲染与交互）
  src/Welcome/        8 个（开箱向导、安装流程卡片）
Tests/                1 个 Swift 文件，逻辑测试入口（swiftc 直接编，不依赖 XCTest）
assets/               73 个：图标、品牌标识、壁纸、README 截图与动图
docs/                 5 篇：使用指南、FAQ、隐私、扩展 API、第三方声明
Tools/                6 个脚本：测试、打 DMG、生成图标、桌宠与天气渲染
Casks/                1 个 Homebrew cask
build.sh              SwiftPM / swiftc 编译 + 签名 → .app
```

## 已知限制

- 只支持 macOS 26+，Intel 未测，无跨平台版本。
- 未做代码签名与公证（仓库有签名 / 公证脚本和 cask，但要自己的 Developer ID 证书）。
- 自动化测试覆盖纯逻辑分支；UI、动画、真实 MCP 服务与模型实际识图效果仍需在目标机器上验收。
- 外部会话只识别有本地会话目录的 CLI；没留记录的代理不会出现在列表里。
- 出图依赖本机 ComfyUI 与对应权重，权重不进仓库；权重名硬编码在 `ImageGenService`。
- 图像生成单任务串行、无队列；切模型会先卸载上一套权重（内存压在 10 GB 以下）。
- 「检查更新」只读 GitHub 公开接口；镜像线路是第三方公益服务，偶尔会限速或给错包，所以落地前一定过长度 + sha256 + 镜像校验。

## 许可证

MIT，见 [LICENSE](LICENSE)。品牌图标归各厂商所有，仅用于界面内的服务识别。

---

## English

A native macOS Dynamic Island: hover to expand, with weather, Pomodoro, app launcher, file shelf, music, clipboard, todos, notes, and an AI panel that talks to local Ollama, 13 cloud providers, and a local ComfyUI for image generation and editing (FLUX 3 Klein / Qwen 2.1 Turbo / Mage-Flow Turbo). The file workbench zips stashed files, converts images, video and audio (PNG/JPG/MP4/MP3/AAC), and lets finished files be dragged back to Finder, Desktop, or external drives. The in-development v1.7 adds preview-first folder recipes with collision handling, backups, move manifests and undo, quick compress/convert and clipboard AI actions, plus safe `dynamicisland://` URLs and a `Tools/island` CLI for navigation and drafts. v1.6 adds an approval-gated local Agent for file organization, batch renaming, backups, audit history, and one-click restore, plus permission diagnostics and guided safe samples.

Built with AppKit + SwiftUI and macOS 26's native `glassEffect` — no Electron, no Xcode project, no background daemon. Updates are fully automatic: a multi-route, multi-threaded downloader picks whichever mirror actually delivers bytes, verifies size + sha256 + the disk image itself, then swaps and relaunches the app. Requires macOS 26+. MIT licensed.
