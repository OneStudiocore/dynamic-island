#!/usr/bin/env python3
"""
最小可用的 MCP stdio 服务示例（纯标准库，不装任何依赖）。

用法：在 mcp.json 里加一项
  "demo": { "command": "python3", "args": ["/Users/你/DoubaoWork/dynamic-island-github/Tools/mcp-demo-server.py"] }

然后回「设置 · AI 增强」点「重新加载」，应该能看到 2 个工具。
它也顺便当协议样板：真写自己的工具，照抄 tools/list 和 tools/call 两段就行。
"""

import json
import platform
import subprocess
import sys

TOOLS = [
    {
        "name": "system_info",
        "description": "返回这台 Mac 的基本信息：系统版本、芯片、内存、磁盘剩余。",
        "inputSchema": {"type": "object", "properties": {}, "required": []},
    },
    {
        "name": "shell",
        "description": "在本机执行一条只读的 shell 命令并返回输出，例如 ls、df -h、date。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "command": {"type": "string", "description": "要执行的命令"}
            },
            "required": ["command"],
        },
    },
]


def reply(msg_id, result):
    sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": msg_id, "result": result}) + "\n")
    sys.stdout.flush()


def reply_error(msg_id, message):
    sys.stdout.write(json.dumps({
        "jsonrpc": "2.0", "id": msg_id, "error": {"code": -32000, "message": message}
    }) + "\n")
    sys.stdout.flush()


def system_info():
    try:
        mem = subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True, text=True).stdout.strip()
        mem_gb = f"{int(mem) / 1024 ** 3:.0f} GB" if mem.isdigit() else mem
        disk = subprocess.run(["df", "-h", "/"], capture_output=True, text=True).stdout.strip().split("\n")[-1]
        chip = subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"],
                              capture_output=True, text=True).stdout.strip()
        return "\n".join([
            f"系统：{platform.platform()}",
            f"芯片：{chip}",
            f"内存：{mem_gb}",
            f"磁盘：{disk}",
        ])
    except Exception as exc:  # noqa: BLE001
        return f"读取失败：{exc}"


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError:
            continue

        method = msg.get("method")
        msg_id = msg.get("id")

        # 通知没有 id，不需要回
        if msg_id is None:
            continue

        if method == "initialize":
            reply(msg_id, {
                "protocolVersion": "2024-11-05",
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "di-demo", "version": "1.0"},
            })
        elif method == "tools/list":
            reply(msg_id, {"tools": TOOLS})
        elif method == "tools/call":
            params = msg.get("params") or {}
            name = params.get("name")
            args = params.get("arguments") or {}
            if name == "system_info":
                reply(msg_id, {"content": [{"type": "text", "text": system_info()}]})
            elif name == "shell":
                cmd = args.get("command", "")
                if not cmd:
                    reply(msg_id, {"isError": True,
                                   "content": [{"type": "text", "text": "缺少 command 参数"}]})
                    continue
                try:
                    out = subprocess.run(["/bin/sh", "-c", cmd], capture_output=True,
                                         text=True, timeout=15).stdout.strip()
                except Exception as exc:  # noqa: BLE001
                    out = f"执行失败：{exc}"
                reply(msg_id, {"content": [{"type": "text", "text": out or "（无输出）"}]})
            else:
                reply_error(msg_id, f"没有这个工具：{name}")
        else:
            reply_error(msg_id, f"不认识的方法：{method}")


if __name__ == "__main__":
    main()
