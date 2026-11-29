# Personal MacBook notch

Hover over the camera cutout to see your local Codex and Claude Code sessions. Click a finish reminder or a recent turn to read the result. Type a follow-up and press **⌘Return** to continue that same conversation inside the notch.

<img src="docs/hover.gif" alt="The camera cutout expanding into activity on hover and folding closed as the pointer leaves" width="560">

## Open it

Download the universal app from the [latest release](https://github.com/g4nesh/notch-app/releases/latest), unzip it, move **Notch.app** into Applications, and open it. It supports macOS 13 or later on Apple silicon and Intel. The downloadable build has an ad hoc signature. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)

- **Hover** over the black camera housing, its side dots, or its lower lip. Move away to collapse. On a display without a camera cutout, use the top-center handle.
- **Click** the notch, the little screen icon in the menu bar, or the Dock icon to open the panel. The pin keeps it open while you work. Right-click the menu-bar icon for enable, pause reminders, and open-at-login controls.
- **Activity** shows each running project's elapsed time and latest tool step, plus the 40 most recent completions. Hover opens the panel without taking keyboard focus. Clicking a finished turn pins its result and opens the editor. Return adds a line, and **⌘Return** or the send arrow submits.
- **Replies** use the installed Codex or Claude Code client, with the original conversation and project. When an open Codex window owns a conversation, the notch can queue the message with that window and wait for its answer. If you later switch back to a Claude terminal that stayed open, resume the session there to load your notch turns before typing again. [Claude Code session behavior](https://code.claude.com/docs/en/sessions#branch-a-session)
- **Shelf** holds files for later. Drag files from Finder to the notch, or use **Choose files**. Drag an item out, reveal it in Finder, or remove its reference with the × button. The shelf persists across launches.
- The battery indicator shows the Mac’s own charge level. The panel respects Reduce Motion and keeps keyboard focus in your current app when opened by hovering.

## Connections and verification

Open the sliders in the notch, or right-click its menu-bar icon and choose **Settings & diagnostics**. Connect each agent you use.

| Agent | Where to check |
| --- | --- |
| Codex | In **Settings → Hooks**, or `/hooks` in the CLI, review and trust the installed commands. Start a new local turn. |
| Claude Code | Start a fresh local Code session or check `/hooks` in the CLI after connecting. |

The settings window reports hook installation, Codex trust when the engine exposes it, the latest real agent signal, and when the camera target last detected your pointer. **Run check** sends temporary activity and finish events through both providers’ local helper paths. The live app must observe them before the check can pass. Test events stay out of activity and history. Actual provider approval and delivery are reported separately.

Tracking starts on a local prompt submission. A tool request updates the running row, and a finish or reported interruption clears it. A crashed session with no further signal expires after one hour. These integrations cover local agent sessions. Ordinary web chats and hosted cloud runs do not send these hooks to the Mac. [Codex hooks](https://learn.chatgpt.com/docs/hooks) · [Claude Code hooks](https://code.claude.com/docs/en/hooks)

<img src="docs/preview-reply.png" alt="A finished turn with its result and a follow-up written in the notch" width="560">

## Local data

Recent turns store a short excerpt of the agent’s final answer, its provider, project directory, session identifier, and timing on this Mac. Live tool updates use a short category. Opening an older completion without a saved excerpt looks up the matching result in that session’s local log. A follow-up you send uses your configured agent and account. File shelf entries are local file references.

The installer merges hooks into `~/.codex/hooks.json` and `~/.claude/settings.json`. It honors `CODEX_HOME` and `CLAUDE_CONFIG_DIR` when set in the helper’s environment. The original application-support directory (`~/Library/Application Support/Turnbell/`) and bundle identifier are retained for existing settings, history, and hook approvals.

To remove the app, disconnect both providers in settings, turn off **Open at Login** if enabled, quit, then remove the app and its application-support folder.

## Build and test

Use Xcode Command Line Tools with Swift 6 or later.

```sh
swift test
./scripts/build-app.sh --universal
/usr/bin/python3 Integrations/test_bridge.py dist/Notch.app/Contents/Helpers/turnbell-hook
open dist/Notch.app
```

## Credits

[DynamicNotchKit’s NotchView](https://github.com/MrKai77/DynamicNotchKit/blob/cd0b3e52d537db115ad3a9d89601f20e0bee8d27/Sources/DynamicNotchKit/Views/NotchView.swift) is the basis for the top-anchored content reveal. The cutout geometry, animated shoulders and lower corners also adapt Kai Azim’s MIT-licensed implementation. [Boring Notch’s hover transition](https://github.com/TheBoredTeam/boring.notch/blob/b7611bbf32c627a3427408fc142486900d71a23f/boringNotch/ContentView.swift#L123-L128) informed the separate opening and closing motion. [Agent Notch](https://github.com/Forichok/Agent-Notch) provided a reference for agent activity beside the camera. [License](LICENSE) · [DynamicNotchKit license](Licenses/DynamicNotchKit.txt)
