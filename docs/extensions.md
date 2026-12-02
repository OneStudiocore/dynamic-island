# 扩展

灵动岛可以跑本地的 JS 小扩展。一个文件夹就是一个扩展，宿主按 `interval` 秒调一次 `onTick()`，脚本通过 `island.*` 跟岛说话。

收发都走本地：不联网、不读文件、不执行命令。

## 装一个

1. 菜单栏图标 → 设置 → 通用 → 扩展 → 「打开扩展文件夹」。
2. 把扩展文件夹整个拖进去，回到设置点「重新扫描」。
3. 那一行右边打开开关，下一轮到点就会跑。

首次启动会自动放一个「整点报时」作为例子，目录在：

```
~/Library/Application Support/灵动岛/extensions/
```

## 目录结构

```
my-extension/
├── manifest.json
└── main.js
```

`manifest.json`：

| 字段 | 必填 | 说明 |
|---|---|---|
| `name` | 否 | 显示名，缺省用文件夹名 |
| `version` | 否 | 只用于显示 |
| `description` | 否 | 设置里那行小字 |
| `interval` | 否 | 秒，默认 60，夹在 5～86400 之间 |
| `entry` | 否 | 脚本文件名，默认 `main.js` |

文件夹名就是扩展 id，改名等于换了一个扩展（开关状态也会重置）。

## 脚本

两个可选入口，都是全局函数：

```js
function onLoad() {
  // 被启用时跑一次，适合初始化
}

function onTick() {
  // 每 interval 秒跑一次
}
```

### island.notify(title, detail?, symbol?, seconds?)

在收起态顶部弹一颗胶囊。`symbol` 是 SF Symbols 名字，`seconds` 是停留秒数（夹在 2～12）。

```js
island.notify("构建完成", "dynamic-island · 3 个提交", "hammer.fill", 4);
```

### island.state()

读当前系统状态，返回一个对象：

```js
{
  battery: 68,          // 没有电池的台式机不出现这个字段
  charging: true,
  full: false,
  onAC: true,
  bluetooth: ["AirPods Pro"],   // 当前连着的蓝牙设备名
  micInUse: false,
  quiet: false,         // 是否在免打扰时段
  hour: 14,
  minute: 5,
  music: { title, artist, playing, elapsed, duration }   // 没在放歌时不出现
}
```

### island.log(message)

写到统一的日志里，排查用：

```bash
log stream --predicate 'eventMessage CONTAINS "[extension:"' --level info
```

## 几个约束

- 脚本在后台线程跑，不阻塞岛的动画；但**死循环会卡住自己的线程**，别写 `while(true)`。
- 宿主不提供 `fetch`、`require`、文件读写。需要外部数据，先在别处取好再写进脚本。
- 免打扰时段、总开关、单个扩展开关都会拦在弹气泡之前；`onTick` 本身照跑。
- 脚本改完不用重启 App：设置里点一下「重新扫描」即可。

## 能拿它做什么

- 整点报时、番茄钟之外的补充提醒
- 按系统状态提醒：电量低于 30% 又没插电、连上耳机时自动切到某首歌
- 把固定日程、喝水、站立这类节奏做成自己的提醒
