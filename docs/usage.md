# 使用指南

## 安装

1. 从 [Releases](https://github.com/OneStudiocore/dynamic-island/releases) 下载 `DynamicIsland-x.y.dmg`，把「灵动岛.app」拖进「应用程序」。
2. 当前版本没有 Apple 开发者签名，首次启动被 Gatekeeper 拦下时执行一次：

   ```bash
   xattr -dr com.apple.quarantine "/Applications/灵动岛.app"
   ```

3. Homebrew 用户（需要自己建 tap 或本地安装 cask 文件）：

   ```bash
   brew install --cask ./Casks/dynamicisland.rb
   ```

要求 **macOS 26+**。按 Apple Silicon 优化，Intel 机器未做兼容性验证。

## 第一次运行要给的权限

按需授权，不给也能用，只是对应功能不工作：

| 功能 | 系统权限 | 位置 |
|---|---|---|
| 全局快捷键、全屏双击 Shift 呼出 | 输入监控 | 系统设置 → 隐私与安全性 → 输入监控 |
| 控制别的 App、模拟按键 | 辅助功能 | 系统设置 → 隐私与安全性 → 辅助功能 |
| 截图、相机镜像 | 屏幕录制 / 摄像头 | 系统设置 → 隐私与安全性 |
| 语音听写 | 麦克风 | 系统设置 → 隐私与安全性 → 麦克风 |
| 外部会话页读终端记录 | 完全磁盘访问（可选） | 系统设置 → 隐私与安全性 → 完全磁盘访问 |

> 用 ad-hoc 签名重建 App 后 cdhash 会变，输入监控授权可能失效，重新勾一次即可；用固定开发者证书签名时授权能长期保留。

## 岛怎么用

- 鼠标移到屏幕顶部胶囊上就展开，移开 0.35 秒收起；点右上角的锁头可以钉住。
- 顶栏图标切换面板：主页、启动台、文件暂存、音乐、计时、剪贴板、待办、笔记、AI 对话。
- AI 面板底部那根白色短条可以往下拖，把输入区拉高，适合写长指令。

## AI 面板

### 本机模型

- 直接连本机 Ollama（默认 `http://127.0.0.1:11434`），自动列已装模型。
- 设置 → AI 里可以改地址、上下文长度和温度；模型下拉会显示往返耗时。

### 云端模型

- 设置 → 云端 AI：选厂商、填密钥、选模型，界面里是原生下拉，不用手写 JSON。
- 密钥只存在本机 `UserDefaults`，不上传。

### 出图

- 依赖本机 ComfyUI（默认 `127.0.0.1:8188`）和对应权重，权重不进仓库。
- 三种模型：FLUX 3 Klein、Qwen 2.1 Turbo、Mage-Flow Turbo；支持挂参考图改图，收尾可超分。

## 授权与「要我动手？」卡片

灵动岛想动电脑时（跑命令、跑 AppleScript、打开 App），会先攒着不执行，在对话里弹一张卡片：

- 第一块是**规则拼的「动作 + 参数」**：逐字来自审批单，命令和路径一眼能看清。
- 下面才是本机 `qwen2.5:0.5b` 压出来的一句话摘要，只做陪衬；模型没跑起来会自动退回规则拼接。
- 点「同意」才执行，点「取消」整单作废。
- 完整审批单（JSON + Markdown）落在 `~/Documents/灵动岛/审批箱/`，执行记录落在 `~/Documents/灵动岛/操控记录/`。

审批单是本地文件信箱，谁批的、批了几点都留在单子上，不上传任何服务器。

## 外部会话

「插件 · 技能 · 伙伴」里的「外部会话」会扫本机各 CLI 代理留下的会话，显示项目、最近活动时间和是否在运行：

- 支持：Claude Code、Codex、DeepSeek Harness、Gemini CLI、Qwen Code、OpenCode、Aider、Cursor CLI、Amp、Crush、Kimi CLI、iFlow、Trae（按各自本地会话目录识别）。
- 「终端」在项目目录开 Terminal，「打开」优先用 VS Code，没有就在 Finder 定位。
- 只读会话文件，不修改、不上传。

## 设置备份

设置 → 通用 → 备份与恢复：

- 「导出设置」写出一个 JSON，只含界面与行为设置（`ui.` / `tune.` / `ai.` / `hud.` / `live.` / `hotkey.` / `dnd.` / `weather.` / `locale.` / `extensions.` / `chat.` 前缀）。
- 不含对话记录、API 密钥、文件和窗口位置。
- 「恢复设置」写回后重启灵动岛生效。

## 扩展

`~/Library/Application Support/灵动岛/extensions/` 下一个文件夹就是一个扩展：`manifest.json` 写名字和间隔，`main.js` 里放 `onTick()`，用 `island.notify()` 说话、`island.state()` 读状态。API 见 [extensions.md](extensions.md)。

## 构建与测试

```bash
./build.sh          # 编译成 灵动岛.app（增量走 SwiftPM，失败退回全量 swiftc）
./Tools/run-tests.sh  # 纯逻辑测试：验签、路径守卫、审批文案、SSE、剪贴板、窗口几何、设置快照
./Tools/make-dmg.sh 1.5.0  # 打 DMG，输出 sha256
```

有 Developer ID 证书时可以带签名和公证：

```bash
SIGN_IDENTITY="Developer ID Application: xxx (TEAMID)" \
NOTARY_PROFILE="island-notary" \
./Tools/make-dmg.sh 1.5.0
```

## 排查与帮助

设置侧栏的「排查与帮助」页内嵌了一个本机运行的 DeepSeek 1.5B（DeepSeek-R1-Distill-Qwen-1.5B，Q4_K_M，约 1.1 GB），不需要联网就能问答。

- 第一次进入若没装模型，页面顶部会给出「下载模型」：从 ModelScope 拉 GGUF，进度和速度实时显示，下完自动 `ollama create` 注册；Ollama 没开时点「重连」会尝试自动拉起。
- 只有一个对话框，不分「功能导航 / 故障排查」：问「桌宠大小在哪调」这类问题，模型回答后再自动切到对应设置页（没给跳转指令时本地关键词表兜底 `HelpIntent.localMatch`）；说「展开面板后鼠标会卡一下」这类故障，会先跑体检、再按症状检索打包进 App 的 `SourceIndex.txt`（全部 Swift 源码，约 1.4 MB），回答下面直接附体检结果与「重启 / 崩溃日志 / 复制报告」动作。
- 意图自动识别：`HelpIntent.looksLikeTrouble` 先按「崩溃、卡顿、没反应、报错…」兜一层，模型自己也会在回答里输出 `[DIAG]` 表示这是故障，两条路径都进排障流程；界面风格与岛内 AI 面板一致（用户气泡靠右染蓝、回答左侧无底、Markdown 渲染）。
- 一键体检会查 App 文件完整性、代码签名、本地模型、最近 7 天崩溃记录、磁盘空间和设置存储。
- 1.5B 的上下文塞不下全部源码，所以是「全量索引 + 按症状检索」，不是把 1.4 MB 直接灌进去。建议行里的「重启灵动岛 / 打开崩溃日志 / 复制报告」都是本机操作，不会自动改代码。

## 检查更新

设置侧栏最后一个「检查更新」页（原「关于」）会读 GitHub Releases 的公开接口：顶部是「自动更新」和「预发布版本」两行，下面是版本卡片，更新说明取自仓库 Release 正文。

- 点「现在更新」直接下载 DMG 到「下载」文件夹，卡片显示进度条与估算剩余时间（不显示百分比），下完校验 sha256，通过后给「打开安装包」。
- 「今晚更新」记下今晚 23:00，先收起页面，之后启动会再检查。
- 「自动更新」开启时每次启动静默查一次，只有真有新版本才打开这一页。
- 下载与安装始终由用户决定，App 不会自己替换自己。

