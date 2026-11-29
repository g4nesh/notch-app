# Turnbell

A quiet completion bell for your MacBook notch. When Codex or Claude Code finishes a local turn, the agent’s mark and project name appear at the top of the screen for six seconds. Your current app keeps keyboard focus. Click the reminder to see recent turns.

<img src="docs/preview-compact.png" alt="A completed agent turn appearing at the MacBook notch" width="560">

## Install

Download **Turnbell-macOS.zip** from the [latest release](https://github.com/g4nesh/turnbell/releases/latest), unzip it, and move **Turnbell.app** into Applications. Open the app and choose **Connect** for the agents you use. The bell in the menu bar opens connections, recent turns, and previews.

Turnbell runs on macOS 13 or later on Apple silicon and Intel. The release has an ad hoc signature. [Apple’s guide](https://support.apple.com/en-us/102445) explains how to open an app from a developer you trust if Gatekeeper asks. You can also build it yourself.

## Connections

| Agent | Setup |
| --- | --- |
| Codex | In Turnbell, click **Connect** beside Codex. In Codex, open **Settings → Hooks**, or run `/hooks` in the CLI, then review and trust Turnbell’s **Stop** hook. Try a new local turn. |
| Claude Code | Click **Connect** beside Claude Code, then open a fresh Claude Code session in the terminal or the desktop app’s local **Code** tab. If Claude asks you to review the hook, approve it there. |

Turnbell uses the completion hooks in local Codex sessions and Claude Code. Hosted cloud runs and ordinary ChatGPT or Claude conversations have no local completion event for Turnbell to receive. Use **Preview reminder** to try the visuals anytime. [Codex hook reference](https://learn.chatgpt.com/docs/hooks) · [Claude Code hook reference](https://code.claude.com/docs/en/hooks)

## Daily use

- Click a reminder or choose **Recent turns** to open the last 40 completions, newest first. A burst of completions plays in sequence.
- Use the arrow on a Codex row to reopen that chat in the desktop app. The copy button gives you a terminal resume command for Claude Code, or for Codex when its desktop app is unavailable.
- Choose **Pause reminders** to keep recording turns quietly. When you launch Turnbell after time away, completed turns go straight into history.
- Choose **Open at Login** if you want Turnbell to start with your Mac.
- Turnbell uses the MacBook’s camera housing when available. An external-only setup gets a small floating panel below the menu bar. The panel respects Reduce Motion.

<img src="docs/preview-history.png" alt="The recent turns panel with Codex and Claude completions" width="560">

## Local data and removal

The helper records the provider, project folder’s name, completion time, event ID, and session ID when available. It discards prompt and response text. Turnbell runs locally, without API keys, a server, or a transcript reader.

Each connection adds one command to the provider’s existing Stop hooks. Codex uses `~/.codex/hooks.json` and Claude Code uses `~/.claude/settings.json`. The hook installer honors `CODEX_HOME` and `CLAUDE_CONFIG_DIR` when set in its environment. A Finder-launched app generally uses the defaults. For custom locations, invoke the bundled helper from the shell where those variables are set.

Turnbell stores its helper, incoming events and recent history in `~/Library/Application Support/Turnbell/`. To uninstall, disconnect both agents in **Connections**, turn off **Open at Login** if enabled, quit Turnbell, and remove the app and that folder.

## Build from source

Install the Xcode command line tools with Swift 6 or later, then run these commands from the checkout.

```sh
./scripts/build-app.sh
open dist/Turnbell.app
```

Use `./scripts/build-app.sh --universal` to build for both processor architectures. The app and its helper use Apple frameworks and have no external package dependencies.

```sh
swift test
/usr/bin/python3 Integrations/test_bridge.py dist/Turnbell.app/Contents/Helpers/turnbell-hook
```

## Credits

[Boring Notch](https://github.com/TheBoredTeam/boring.notch) inspired the expanding notch interaction. The cutout geometry and silhouette adapt Kai Azim’s [DynamicNotchKit](https://github.com/MrKai77/DynamicNotchKit/tree/cd0b3e52d537db115ad3a9d89601f20e0bee8d27). [Agent Notch](https://github.com/Forichok/Agent-Notch) provided another reference for showing agent activity beside the camera. Turnbell’s completion workflow, event store, connections UI and hooks were built for this app. [Turnbell license](LICENSE) · [DynamicNotchKit license](Licenses/DynamicNotchKit.txt)
