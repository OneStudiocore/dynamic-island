# Dynamic Island for Mac

[简体中文](README.md) | **English**

**A native macOS Dynamic Island built with Swift, SwiftUI and AppKit — not an Electron wrapper. Connect it to Zhipu GLM, a local Ollama server, or other cloud model providers.**

[![Build](https://github.com/OneStudiocore/dynamic-island/actions/workflows/build.yml/badge.svg)](https://github.com/OneStudiocore/dynamic-island/actions/workflows/build.yml)
[![Release](https://img.shields.io/github/v/release/OneStudiocore/dynamic-island?label=release&color=black)](https://github.com/OneStudiocore/dynamic-island/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-black.svg)](LICENSE)
[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black.svg)](#requirements)

Dynamic Island for Mac is a menu-bar notch capsule that expands when you need it. It brings everyday tools into one compact surface: weather, Pomodoro timer, app launcher, file shelf, file conversion workbench, music controls, clipboard history, todos, notes, and an AI chat panel.

The AI panel supports local [Ollama](https://ollama.com/) models, **Zhipu GLM**, and other OpenAI-compatible/cloud providers. It can also connect to a local ComfyUI workflow for image generation and editing. Approved Agent tools can inspect files, organize folders, run explicitly approved commands, and keep backups before destructive operations.

![Overview](assets/readme/overview.png)

![Interaction demo](assets/readme/demo.gif)

## Highlights

- **Native stack**: Swift, SwiftUI and AppKit; macOS 26 `glassEffect` for the system glass appearance. No Electron, no embedded Chromium.
- **File shelf and workbench**: drag files into the island, compress to ZIP, convert between common image/video/audio formats, and drag results back to Finder.
- **Automation recipes**: preview folder organization by type/month, handle name collisions, back up before moves, keep a manifest, and undo a recipe.
- **Agent with approval boundaries**: file writes, moves, deletion, shell commands and GUI actions require approval unless a category has an explicit session grant. Backups and audit records are kept.
- **Local AI first**: use Ollama on `127.0.0.1:11434`, or configure Zhipu GLM and other cloud providers with native settings UI.
- **Optional local image generation**: connect to ComfyUI for FLUX, Qwen Image and Mage-Flow workflows.
- **URL scheme and CLI**: use `dynamicisland://` links or `Tools/island` to open panels, prefill drafts, locate recipes, and trigger file pickers without bypassing preview/approval steps.
- **Multilingual UI**: Chinese, English and Japanese strings through the project's `L()` lookup.

## Install

### DMG

1. Download the latest DMG from [GitHub Releases](https://github.com/OneStudiocore/dynamic-island/releases/latest).
2. Open it and drag **灵动岛.app** to `/Applications` (or `~/Applications`).
3. If Gatekeeper blocks the first launch, remove the downloaded-app quarantine attribute:

```bash
xattr -dr com.apple.quarantine "/Applications/灵动岛.app"
```

If you installed it under your user Applications folder, use:

```bash
xattr -dr com.apple.quarantine "$HOME/Applications/灵动岛.app"
```

### Homebrew

For the cask file in this repository:

```bash
brew install --cask ./Casks/dynamicisland.rb
```

Once the cask is available through your configured Homebrew tap, the intended command is:

```bash
brew install --cask dynamicisland
```

The cask `postflight` step attempts to remove `com.apple.quarantine` automatically. If macOS still blocks the first launch, run the manual `xattr` command above.

The app is **ad-hoc signed and not Apple-notarized**. It does not install a background daemon, and removing the app removes the main application bundle.

## Requirements

| Item | Status |
| --- | --- |
| macOS | **macOS 26 or later only**; the UI uses APIs such as the native liquid-glass effect and has no older-OS fallback. |
| Architecture | Developed and tested on Apple Silicon. **Intel Macs are untested** and may not launch or perform well. |
| Platforms | macOS only. There are no Windows, Linux, iOS or iPadOS builds. |
| Signing | Ad-hoc signed; **not notarized**. First-launch quarantine handling may be required. |
| Maintenance | This is currently a **single-maintainer project**; response time, device coverage and compatibility testing are limited. |
| Updates | The in-app updater downloads, verifies size/SHA-256, replaces the app and relaunches it. |

## Known limitations

Please read these before reporting an issue:

- **macOS 26+ is required.** There is no compatibility branch for macOS 15 or earlier.
- **The app is not notarized.** Gatekeeper may show a warning because the project does not currently ship with a continuously used Developer ID + notarization ticket.
- **Intel is not tested.** Most development happens on Apple Silicon.
- **It is maintained by one person.** Issue response, review bandwidth and regression coverage are limited; reproducible reports, logs, tests and pull requests help most.
- Automated tests focus on pure logic, parsing, persistence, geometry, approval policy and agent-loop state. SwiftUI layout, animation, real model vision quality, MCP servers and GUI automation still need manual verification on a real Mac.
- The external-session browser only detects CLI tools that keep local session directories.
- Local image generation requires your own ComfyUI installation and model weights; weights are not bundled.
- Image generation is serialized rather than a multi-job queue, and switching models unloads the previous weights to reduce memory use.
- Third-party download mirrors are best-effort public services. Update packages are still checked by size, SHA-256 and DMG validation before installation.

## AI and privacy

- Chat history, notes and local memory are stored on this Mac.
- If you choose a cloud provider such as Zhipu GLM, the current prompt, attached text, images and tool results needed for the request are sent to that provider's API. Review the provider's privacy policy before sending sensitive files or screenshots.
- File tools and shell commands are gated by approval and path/security checks, but you should still review every command and file path before approving.
- See [docs/privacy.md](docs/privacy.md) for more detail.

### On-screen control LoRA

The on-screen control agent runs a self-trained LoRA on top of MiniCPM-V-4.7-1B (41 MB, candidate-index coordinates). Weights and model card live in [Releases · model-gui-lora-mix7bb](https://github.com/OneStudiocore/dynamic-island/releases/tag/model-gui-lora-mix7bb); drop the adapter folder into the local model directory and pick it under Local AI → Vision Control. Training loss is not task success rate — we only report what we measured on device.

## Build from source

```bash
git clone https://github.com/OneStudiocore/dynamic-island.git
cd dynamic-island

# Logic tests: guards, approval policy, SSE parsing, tool syntax, persistence,
# geometry, agent approval loop and more.
./Tools/run-tests.sh

# Release build. SwiftPM is preferred; build.sh falls back to direct swiftc.
./build.sh

open "灵动岛.app"
```

The command-line tools from Xcode are sufficient for many builds, although the current release workflow uses the Xcode toolchain on macOS 26. To build a DMG:

```bash
./Tools/make-dmg.sh 1.7.1
```

## Project layout

```text
src/
  AppKit host, SwiftUI views, services, core logic, widgets and setup windows
src/Core/
  Pure logic: geometry, path guards, URL routing, approval text, SSE, recipes
src/Services/
  AI providers, Agent tools, backups, MCP, downloads, speech, memory and more
src/Stores/
  Chat / Agent / Files / System state stores introduced during incremental refactoring
Tests/main.swift
  Dependency-free logic test entry point used by Tools/run-tests.sh
Casks/dynamicisland.rb
  Homebrew cask
Tools/
  Test, packaging, icon and diagnostic scripts
```

The codebase is undergoing an incremental `IslandModel` decomposition. Compatibility properties currently preserve existing SwiftUI call sites while state ownership moves into domain stores; behavior extraction into dedicated coordinators is ongoing.

## Contributing

Issues and pull requests are welcome. For bug reports, include:

- macOS version and Mac architecture;
- app version;
- reproduction steps;
- relevant logs or diagnostic export;
- whether a local model, cloud provider, MCP server or GUI automation was involved.

Do not include API keys, cookies, private file contents or unrestricted shell output in public issues.

## License

[MIT](LICENSE). Third-party product names and icons belong to their respective owners and are used only for service identification.
