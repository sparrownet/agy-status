# AgyStatus

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://swift.org)
[![Antigravity CLI](https://img.shields.io/badge/Antigravity-agy-4285F4?logo=google&logoColor=white)](https://antigravity.google)
[![iTerm2](https://img.shields.io/badge/Terminal-iTerm2-000000?logo=iterm2&logoColor=34D058)](https://iterm2.com)
[![100% Local](https://img.shields.io/badge/Privacy-100%25_Local-2EA44F)](#security--privacy)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**An always-on, ultra-lightweight macOS floating HUD and menu bar monitor for [Antigravity CLI (`agy`)](https://antigravity.google) sessions.**

Never come back 10 minutes late to an `agy` session that finished its turn or paused on a permission prompt. `AgyStatus` floats unobtrusively above all your macOS windows and Spaces without stealing focus, turns **RED** the moment a session needs your input or approval, turns **GREEN** when a turn finishes, and jumps straight to the exact **iTerm2** tab and split pane on click.

<p align="center">
  <img src="assets/preview.png" alt="AgyStatus floating HUD and menu bar preview showing approval-waiting (red), done (green), and running (blue) Antigravity sessions" width="680" />
</p>

---

## Features

- **Always-on floating HUD (`NSPanel`)** — Frosted native macOS HUD that floats above all apps and fullscreen Spaces, never steals keyboard focus, remembers where you drag it, and uses `< 1%` CPU.
- **Instant visual states + menu bar mirror**
  - **🔴 RED (`APPROVE` / `ASK` / `ERROR`)** — Session is waiting for your tool approval (e.g., `run_command`), waiting on `ask_question`, or hit an error.
  - **🟢 GREEN (`DONE`)** — Turn finished and all background tasks/subagents are done; ready for your next prompt.
  - **🔵 CYAN/BLUE** — Actively thinking, executing a tool, or waiting on background subagents/tasks.
- **Smart approval & subagent handling**
  - Automatically detects pending tool approvals (`run_command`, `edit_file`, `write_file`) even when sibling tools already finished.
  - Filters out nested subagent transcripts so you only see top-level interactive sessions.
  - Keeps sessions in **blue (running)** while they wait on background tasks (`fullyIdle: false`), only turning **green** + chiming when they truly wait on *you*.
- **Focused 15-minute window** — Only displays sessions active or updated within the last 15 minutes (plus any session you explicitly pin), keeping the HUD noise-free.
- **Exact iTerm2 click-to-focus** — Clicking any session row jumps straight to the exact iTerm2 window, tab, and split pane via `ITERM_SESSION_ID` (falling back to workspace folder or custom label matching).
- **Pin, rename, compact, chime** — Hover to pin a single session into a mini pill or dismiss it; right-click to assign a custom display label; toggle compact mode or completion chime (`Glass`) right from the header or menu bar.

---

## Requirements

- **macOS 14+** (tested on macOS 26 / Apple Silicon)
- **Swift 6+** (Xcode or Xcode Command Line Tools)
- **Antigravity CLI (`agy`)**
- **iTerm2** (for click-to-focus)

---

## Quick Start

```bash
chmod +x scripts/install.sh
./scripts/install.sh
open ~/Applications/AgyStatus.app
```

What `scripts/install.sh` does:
1. Compiles release binaries (`AgyStatus` and `agy-status-hook`) via Swift Package Manager.
2. Installs the hook CLI to `~/.local/bin/agy-status-hook`.
3. Packages a Dock-free (`LSUIElement`) macOS app bundle at `~/Applications/AgyStatus.app`.
4. Safely merges the `agy-status` hook entry into `~/.gemini/config/hooks.json` without clobbering other hooks.

> **First click-to-focus:** macOS will prompt once to grant `AgyStatus` Automation permission to control iTerm2. Allow it so clicking a session focuses the exact tab/pane.

### Launch at Login (Optional)

Open **System Settings → General → Login Items & Extensions** and add `~/Applications/AgyStatus.app`.

---

## Controls

| Action | Behavior |
|---|---|
| **Drag anywhere on HUD** | Move the floating window (position is persisted across launches) |
| **Click a session row** | Focus the matching iTerm2 window, tab, and split pane |
| **Hover → Pin (`📌`)** | Lock the HUD to only that session (click again to unpin) |
| **Hover → Dismiss (`✕`)** | Hide the session until it gets new activity |
| **Right-click a row** | Focus Terminal, Pin/Unpin, **Rename Label…**, or Dismiss |
| **Header buttons** | Toggle Compact Mode, toggle completion chime, or hide HUD to menu bar |
| **Menu bar (`🔴`/`🟢`/`🔵`/`⚪`)** | Show/Hide HUD, toggle Compact Mode / Chime / Privacy Mode / Idle sessions, Reset Position, Refresh, Quit |

---

## How It Works

```text
  Antigravity CLI (agy)
    ├── Lifecycle Hooks (~/.gemini/config/hooks.json)
    │     SessionStart · PreInvocation · PostToolUse · Stop
    │       └─▶ ~/.local/bin/agy-status-hook
    │             ├── Captures ITERM_SESSION_ID, cwd, model, title, fullyIdle
    │             ├── Writes ~/.cache/agy-status/sessions/<id>.json
    │             └── Posts DistributedNotification ("io.github.sparrownet.agy-status.updated")
    │
    └── Local Transcripts (~/.gemini/antigravity-cli/brain/<id>/.../transcript.jsonl)
          └─▶ Tail-read by TranscriptReader
                ├── Filters out nested subagents (source: "SYSTEM", type: "SYSTEM_MESSAGE")
                ├── Detects unfinished tool calls waiting on permission approval
                └── Surfaces already-running sessions started before hooks were installed
                                      │
                                      ▼
                    ~/Applications/AgyStatus.app
                 Floating NSPanel HUD + NSStatusItem
```

### Why `PreToolUse` is intentionally omitted

Antigravity's `PreToolUse` hook gates tool permissions and expects an explicit `allow`/`deny`/`ask` decision. Rather than interfering with `agy`'s permission engine, `AgyStatus` uses non-gating lifecycle hooks (`SessionStart`, `PreInvocation`, `PostToolUse`, `Stop`) combined with fast tail-reads of `transcript.jsonl` to detect `ask_question` and approval-blocked tool calls (`run_command`, `edit_file`, `write_file`).

---

## Project Structure

```text
agy-status/
├── Package.swift
├── scripts/
│   └── install.sh                         # Release build, .app bundler, and hooks.json setup
└── Sources/
    ├── AgyStatusCore/
    │   ├── SessionModels.swift            # SessionStatus, SessionPhase, atomic SessionStore
    │   └── TranscriptReader.swift         # Fast tail JSONL parser, subagent & approval detection
    ├── AgyStatusHook/
    │   └── main.swift                     # Fast Swift CLI invoked by agy lifecycle hooks
    └── AgyStatus/
        ├── main.swift                     # App entry point
        ├── AppDelegate.swift              # Non-activating floating NSPanel + NSStatusItem menu bar
        ├── SessionMonitor.swift           # Real-time state merger, 15m filter, transition chime
        ├── HUDView.swift                  # SwiftUI frosted HUD + row controls
        └── TerminalFocuser.swift          # iTerm2 AppleScript pane/tab/window focuser
```

---

## Development & Rebuilding

After editing Swift sources, rebuild, reinstall, and relaunch with one command:

```bash
./scripts/install.sh && killall AgyStatus 2>/dev/null || true; open ~/Applications/AgyStatus.app
```

---

## Security & Privacy

- **100% local, zero telemetry:** `AgyStatus` makes no external network requests. The optional `GetConversation` title lookup strictly validates that `ANTIGRAVITY_LS_ADDRESS` resolves to a local loopback host (`localhost`, `127.0.0.1`, or `::1`) before sending `x-antigravity-csrf-token`.
- **Restricted cache permissions:** `~/.cache/agy-status/` is created with `0700` permissions, session JSON files with `0600`, and stale session files older than 24 hours are automatically pruned.
- **Injection-safe iTerm2 focus:** Click-to-focus invokes static AppleScripts via `osascript` arguments (`on run argv`) rather than interpolating session titles or directory names into script source.
- **Privacy Mode:** Toggle **Privacy Mode (Hide Snippets)** from the menu bar when screen-sharing to show only workspace names and status indicators without command or prompt snippets.

---

## Troubleshooting

- **Enable debug hook logging (opt-in):** Run `agy` with `AGY_STATUS_DEBUG=1` to write a capped `0600` trace to `~/.cache/agy-status/events.log`.
- **Inspect cached session JSON:** `ls -la ~/.cache/agy-status/sessions/`
- **Click-to-focus doesn't switch tabs:** Check **System Settings → Privacy & Security → Automation → AgyStatus → iTerm2** is enabled.
- **HUD off-screen after disconnecting a monitor:** Click the menu bar icon → **Reset HUD Position**.

## Uninstall

```bash
killall AgyStatus 2>/dev/null || true
rm -rf ~/Applications/AgyStatus.app ~/.local/bin/agy-status-hook ~/.cache/agy-status
python3 -c 'import json,os; p=os.path.expanduser("~/.gemini/config/hooks.json"); d=json.load(open(p)); d.pop("agy-status", None); json.dump(d, open(p,"w"), indent=2)'
```

## License

MIT — see [LICENSE](LICENSE).
