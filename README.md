# Contr

**Contr** (**Con**text **Tr**acking) is a lightweight macOS menu bar app that displays your AI usage quotas (`5h` and `7d`/`Weekly` windows) as live circular percentage gauges in the menu bar and visual linear usage bars in a unified dropdown menu. No Dock icon, not in ⌘Tab.

## Supported Trackers

Toggle any combination of trackers directly from the **Show Trackers** section of the menu (at least one tracker stays visible):

- **Claude** *(Green)* — Claude Code OAuth usage via macOS login keychain (`Claude Code-credentials`) with automatic OAuth token refresh and `429` rate-limit backoff.
- **Antigravity · Gemini** *(Blue)* — Google Antigravity Gemini models quota via `agy usage --json` (with HTTP fallback).
- **Antigravity · Claude & GPT** *(Purple)* — Google Antigravity Claude & OpenAI/GPT models quota via `agy usage --json` (with HTTP fallback).

## Features

- **Independent Menu Bar Gauges:** Each enabled tracker gets its own color-coded `5h` / `7d` circular gauge pair in the macOS menu bar (with optional service logos and persistent positions).
- **Unified Visual Dropdown:** Click any menu bar gauge to see visual linear usage bars, used/remaining percentages, and exact reset times for all enabled trackers in one place.
- **Selective Polling:** Only polls the backends for trackers you have enabled, every 5 minutes (with timer coalescing) and automatically after waking from sleep.
- **Native macOS Controls:** Toggle trackers on/off, **Refresh** (`⌘R`), **Show Logos in Menu Bar**, **Launch at Login**, and **Quit** (`⌘Q`).

## Requirements

- macOS 13.0+
- Swift 5.9+ (Xcode Command Line Tools)
- Logged in to [Claude Code](https://docs.anthropic.com/en/docs/claude-code) and/or [Google Antigravity (`agy`)](https://antigravity.google)

## Build & Install

```bash
./build.sh
```

This builds a release binary, packages and ad-hoc signs `build/Contr.app`, installs it to `~/Applications/Contr.app`, and launches it.
