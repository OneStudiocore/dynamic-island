# 排障 FAQ

## 打开时提示「已损坏」「无法验证开发者」

**原因**：App 是 ad-hoc 签名，没有经过 Apple 公证。

**处理**：

```bash
xattr -dr com.apple.quarantine "/Applications/灵动岛.app"
```

然后再打开。如果还不行，`xattr -l "/Applications/灵动岛.app"` 看还有没有残留的 `com.apple.quarantine`。

## 岛不出现 / 找不到窗口

1. 菜单栏有没有胶囊图标？没有说明进程没起来，终端里手动跑一次看报错：

   ```bash
   /Applications/灵动岛.app/Contents/MacOS/DynamicIsland
   ```

2. 是否开了「全屏自动隐藏」而当前前台是全屏 App？连按两下 Shift 呼出，或到设置里关掉。
3. 外接屏切换后窗口会重新定位；如果贴在错误那块屏，先在目标屏上把鼠标停一下再重启 App。

## 全局快捷键没反应

- 系统设置 → 隐私与安全性 → 输入监控，确认灵动岛在列表里并已勾选。
- 重新构建过 App（ad-hoc 签名）会换 cdhash，授权会失效，去掉再重新勾一次。
- 快捷键和别的 App 冲突时，换一个预设。

## 本机模型一直转圈

- `curl http://127.0.0.1:11434/api/tags` 看 Ollama 是否在跑。
- 设置里地址是否被改过（尾部不要带 `/v1`）。
- 模型名要和 `ollama list` 里完全一致。

## 云端模型报 401 / 403

- 密钥错了或过期；有些厂商要求单独开通模型权限。
- 检查 Base URL：多数厂商是 `https://api.xxx.com/v1`，有的一律要 `/v1` 结尾。

## 审批卡点了同意，执行结果打叉

先看 `~/Documents/灵动岛/操控记录/操控-*.md` 里的「执行步骤」和「系统原话」。

常见原因：

- **找不到应用**：`open -a "照片app"` 这类把「app / 应用」当名字的一部分，或中文名对不上英文包名。现在会先剥后缀、查中英映射、再扫 `/Applications` 与 `/System/Applications` 按路径打开；仍失败会把系统原话带回来。
- **命令不存在**：审批单里的命令用了没装的工具（比如 `ffmpeg`）。
- **权限不足**：需要辅助功能或完全磁盘访问。

## 审批卡上一句话摘要很怪

摘要来自本机 `qwen2.5:0.5b`，它只负责把动作压成一句话，偶尔会漏或多。**以卡片上「动作 + 参数」那一块为准**——那几行是规则拼的，逐字来自审批单。摘要模型没装或不响应时会自动退回规则拼接。

## 出图失败

- `curl http://127.0.0.1:8188/system_stats` 看 ComfyUI 是否在跑。
- 权重名是否和 `ImageGenService` 里硬编码的一致。
- 显存不够时先切到 Mage-Flow Turbo（4 步）。

## 全屏或游戏中岛挡住内容

设置 → 专注模式：开「全屏 App 时自动隐藏」，需要呼出时双击 Shift。

## 剪贴板记录重复 / 太多

设置 → 精细调节：开「剪贴板去重」，调「保留条数」。去重规则是「同一条重新提到最前」，不是保留两份。

## 怎么彻底卸载

```bash
killall DynamicIsland
rm -rf "/Applications/灵动岛.app"
rm -rf ~/Library/Application\ Support/灵动岛
rm -rf ~/Documents/灵动岛
defaults delete local.niuniu.dynamicisland
```

不装后台服务、不写系统目录，删完就干净。

## 怎么看日志

- App 自己写的：`~/Documents/灵动岛/操控记录/`、`~/Documents/灵动岛/审批箱/`
- 系统日志：`log stream --predicate 'process == "DynamicIsland"' --level debug`

提 Issue 时把这两处和相关截图一起贴上，能省很多来回。
