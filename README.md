# Contr

**Contr** (**Con**text **Tr**acking) is a lightweight macOS menu bar app that displays your **Claude** and **Google Antigravity (`agy`)** 5-hour (`5h`) and 7-day (`7d`) usage limits as live circular percentage gauges. No Dock icon, not in ⌘Tab.

## Features

- **Live Circular Gauges:** Displays `5h` and `7d` usage percentages directly in the menu bar with color-coded progress rings (green for Claude, blue for Gemini/Antigravity) and official service logos.
- **Google Antigravity (`agy`) Support:** Queries `agy usage --json` to track both **Gemini Models** and **Claude & GPT models** quotas along with exact reset times.
- **Flexible Claude Source:** Switch between **Auto (Claude Code → Antigravity)**, **Antigravity (Claude & GPT)**, and **Claude Code** from the Claude menu.
- **Claude Code OAuth Auto-Refresh:** Reads `Claude Code-credentials` from your macOS login keychain, automatically refreshes expired OAuth tokens, persists rotated tokens back to the keychain, and handles `429` rate-limit backoff cleanly.
- **Menu Bar Controls:** Click either gauge for exact used/remaining percentages, reset times, **Refresh**, **Launch at Login**, **Show Logos in Menu Bar**, **Show Google agy Usage**, and **Quit**.
- **Low Overhead:** Polls every 5 minutes (with timer coalescing) and automatically refreshes after waking from sleep.

## Requirements

- macOS 13.0+
- Swift 5.9+ (Xcode Command Line Tools)
- Logged in to [Claude Code](https://docs.anthropic.com/en/docs/claude-code) and/or [Google Antigravity (`agy`)](https://antigravity.google)

## Build & Install

```bash
./build.sh
```

This builds a release binary, packages and ad-hoc signs `build/Contr.app`, installs it to `~/Applications/Contr.app`, and launches it.
