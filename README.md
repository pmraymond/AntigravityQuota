# QuotaPulse

Native macOS Menu Bar app & Desktop Widget (**SwiftUI + WidgetKit**) for monitoring real-time AI coding quotas across **Google Antigravity** (Gemini / Claude & GPT) and **OpenAI Codex**.

原生 macOS 顶部菜单栏工具 + 桌面小组件，实时监控 **Antigravity**（Gemini / Claude & GPT）与 **OpenAI Codex** 的剩余限额与重置倒计时。

---

## Features / 功能特性

- **Menu Bar Live Glance / 顶部菜单栏常驻**：
  - Default display: `Gemini 80% · Claude 92% · Codex 6%`
  - Customizable display modes: Full Names, Dual Platform (`AGY · Codex`), Icon Only, or Single Model; switchable between 5-hour and weekly windows.
- **Native Desktop Widgets / 原生桌面小组件（WidgetKit）**：
  - Supports **Small (2×2)**, **Medium (4×2, 3-column)**, and **Large (4×4)** desktop widgets.
  - Click any desktop widget to trigger an instant refresh (`quotapulse://refresh`).
- **Official Local CLI Data Sources / 官方本地 CLI 数据源（零逆向、不存凭据）**：
  - **Antigravity**: Invokes official `agy usage --json`.
  - **Codex**: Invokes official `codex app-server --stdio` (`account/rateLimits/read` JSON-RPC protocol), automatically detecting the `codex` CLI bundled in `ChatGPT.app` or installed locally.
  - Fault-isolated parallel fetching — if one source is unavailable, the other continues updating normally.
- **Auto-Sync / 自动同步**：
  - Periodic background refresh (`1 / 3 / 5 / 15 min`), automatic refresh after Mac sleep/wake, and Launch at Login (`SMAppService`).

---

## Prerequisites / 前置条件

- macOS 14.0+ (Apple Silicon / Universal)
- **For Antigravity quota**: Install and sign in to the official `agy` CLI:
  ```bash
  curl -fsSL https://antigravity.google/cli/install.sh | bash
  agy usage --json
  ```
- **For Codex quota**: Have **ChatGPT macOS App** (with bundled Codex CLI) or standalone `codex` CLI installed and signed in.

---

## Install / 安装方式

### Option 1: Download Release DMG (Apple Silicon)
Download `QuotaPulse-1.1.1.dmg` from [Releases](https://github.com/pmraymond/AntigravityQuota/releases) (signed with Developer ID & Apple Notarized), drag `QuotaPulse.app` into `Applications`, launch it once, then right-click your macOS Desktop → **Edit Widgets** → search **QuotaPulse**.

- Automatically detects `agy` and `codex` across standard paths, `ChatGPT.app`, `nvm`, `volta`, `pnpm`, and your login shell `PATH`.
- If `agy` CLI is not installed yet, click the built-in **一键安装 agy CLI** button directly in the menu bar popover.

### Option 2: Build from Source / 从源码编译

```bash
git clone https://github.com/pmraymond/AntigravityQuota.git
cd AntigravityQuota

# Local build (ad-hoc sign to run locally)
xcodebuild -project QuotaPulse.xcodeproj \
  -scheme QuotaPulse \
  -configuration Release \
  -derivedDataPath ./build \
  build

# Package into DMG (optionally pass Developer ID signing + Apple Notarization)
SIGN_IDENTITY="Developer ID Application: Your Name (YOURTEAMID)" \
DEVELOPMENT_TEAM="YOURTEAMID" \
NOTARY_PROFILE="your-notary-profile" \
./scripts/package_dmg.sh
```

---

## Architecture / 架构说明

1. **Host App (`QuotaPulse.app`, non-sandboxed)** runs official `agy` and `codex` CLIs in parallel, writes normalized JSON atomically to `~/Library/Application Support/QuotaPulse/quota.json`, and notifies WidgetKit via `WidgetCenter.shared.reloadAllTimelines()`.
2. **Widget Extension (`QuotaPulseWidget.appex`, App Sandboxed)** reads the shared snapshot read-only via `com.apple.security.temporary-exception.files.home-relative-path.read-only` and renders Small / Medium / Large desktop widgets.

## License

[MIT](LICENSE)
