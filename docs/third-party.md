# 第三方组件与声明

## 运行时依赖（都由用户自己装，不进仓库）

| 组件 | 用途 | 许可 | 说明 |
|---|---|---|---|
| [Ollama](https://github.com/ollama/ollama) | 本机大模型推理 | MIT | 默认 `127.0.0.1:11434`，只走本机回环 |
| [ComfyUI](https://github.com/comfyanonymous/ComfyUI) | 本机图像生成 | GPL-3.0 | 默认 `127.0.0.1:8188`；作为独立进程调用，不链接其代码 |
| ComfyUI-Impact-Pack / Impact Subpack | Real-ESRGAN 超分节点 | 各自仓库许可 | 超分功能依赖它，可选 |
| Real-ESRGAN 权重 | 图像超分 | BSD-3-Clause（代码）/ 权重见原仓库 | 权重由用户自行下载 |

## 模型

| 模型 | 用途 | 许可提示 |
|---|---|---|
| Qwen 2.5 0.5B | 审批摘要 | Apache-2.0（通义千问系列） |
| Gemma 系列 | 动作拆解兜底 | 遵循 Gemma Terms of Use |
| FLUX.3 Klein | 出图 | 遵循 Black Forest Labs 许可，商用前自查 |
| Qwen-Image 2.1 Turbo | 出图 / 改图 | 遵循通义千问系列许可 |
| Mage-Flow Turbo | 出图 | 遵循模型发布方许可 |

模型权重一律不进仓库；名称在 `ImageGenService` 里硬编码，换模型要改这里。

## 云端服务

13 家云端模型厂商通过 OpenAI 兼容接口调用，仅在你配置 Key 并主动发消息时联网。各家的模型、条款、计费与数据处理政策以厂商为准，本项目不做代理、不中转。

## 系统框架

AppKit、SwiftUI、CoreAudio、IOKit、IOBluetooth、CoreGraphics、CryptoKit、WebKit（扩展运行时）、EventKit 等均为 Apple 系统框架，随 macOS 提供。

## 品牌与商标

界面中出现的第三方名称、图标（OpenAI、Anthropic、Google、DeepSeek、Moonshot、MiniMax、智谱、百川、阶跃、零一万物等）仅用于标识所连接的服务，商标归各自所有者。本项目与这些公司没有隶属或背书关系。

## 本项目许可

MIT，见 [LICENSE](../LICENSE)。
