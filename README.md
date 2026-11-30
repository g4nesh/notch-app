# Personal MacBook notch

A running Codex or Claude Code turn shows its provider mark beside the camera, even with the notch closed. Hover over the mark to see the active sessions. While music plays, the closed notch shows the player’s icon on the left and four animated bars on the right. Hover over the camera cutout to see your local Codex and Claude Code sessions. Click a finish reminder or a recent turn to read the result. Type a follow-up and press **⌘Return** to continue that same conversation inside the notch.

<img src="docs/compact-playback.gif" alt="Spotify’s icon beside the camera and four animated playback bars on the opposite side" width="560">

## Open it

Download the universal app from the [latest release](https://github.com/g4nesh/notch-app/releases/latest), unzip it, move **Notch.app** into Applications, and open it. It supports macOS 13 or later on Apple silicon and Intel. The downloadable build has an ad hoc signature. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)

- **Hover** over the camera housing for a short, scrollable Activity preview. Use the expand arrows for a taller history view. Hover over either playback wing to see Sound. Move away to collapse. On a display without a camera cutout, use the top-center handle.
- **Click** the notch, the little screen icon in the menu bar, or the Dock icon to open the panel. The panel closes after the pointer leaves, including after clicking a result or switching tabs. A menu or Dock opening gives you time to reach it. Right-click the menu-bar icon for enable, pause reminders, and open-at-login controls.
- **Activity** shows each running project's elapsed time and latest tool step, plus the 40 most recent completions. Hover opens the panel without taking keyboard focus. Clicking a finished turn opens its result and editor. Unsent text stays with the turn when you move away. Return adds a line, and **⌘Return** or the send arrow submits.
- **Replies** use the installed Codex or Claude Code client, with the original conversation and project. When an open Codex window owns a conversation, the notch can queue the message with that window and wait for its answer. If you later switch back to a Claude terminal that stayed open, resume the session there to load your notch turns before typing again. [Claude Code session behavior](https://code.claude.com/docs/en/sessions#branch-a-session)
- **Sound** shows the current song and artist from Spotify or Apple Music, with previous, play/pause, and next controls. macOS may ask to let the notch control the player the first time you connect. Click the player icon or bars to open Sound. When playback pauses or stops, the bars settle and the wings start retracting as soon as the player or macOS reports the change. If another app is still playing, its icon takes over. On macOS 14.2 or later Chrome, ChatGPT and other identifiable audio apps appear with their own icons. Open Sound to see simultaneous sources. Connect YouTube in Chrome for immediate pause and resume updates on macOS 14.2 or later. Other browser sources follow the lifetime of their macOS audio stream. Unidentified output uses a speaker icon. With Reduce Motion enabled the playback bars stay still. The output row controls the current device’s volume and mute when the hardware supports them.
- **Apps** (the bell) shows upcoming calendar events and the latest visible app banner. Its shortcuts open ChatGPT Dots, Messages, and Google Calendar. In settings, paste a conversation link from Squire to open that Dot directly.
- **Shelf** holds files for later. Drag files from Finder to the notch, or use **Choose files**. Drag an item out, reveal it in Finder, or remove its reference with the × button. The shelf persists across launches.
- Closing the lid or switching away from your macOS session hides the panel. When you return, it checks the current display and audio output, reopens in its compact state and refreshes agent activity. A draft in a finished turn is still there when you reopen it.
- The battery indicator shows the Mac’s own charge level. The panel respects Reduce Motion and keeps keyboard focus in your current app when opened by hovering.

## Connections and verification

Open the sliders in the notch or right-click its menu-bar icon and choose **Settings & diagnostics**.

| Agent | Where to check |
| --- | --- |
| Codex | Enabled on launch. **Reading local sessions** confirms the notch can see the local Codex session directory. Connect or disconnect it here. |
| Claude Code | Start a fresh local Code session or check `/hooks` in the CLI after connecting. |

In **Settings & diagnostics → Apps**, connect **Calendar** and allow calendar access. The bell shows timed events in the next 24 hours and gives a reminder five minutes before each one. Click a reminder to open the event in Calendar. If your Google account is only in Chrome, use **Set up a Google calendar account** and enable Calendars for that account in macOS Internet Accounts. [Google Calendar sync instructions](https://support.google.com/calendar/answer/99358)

Connect **App notification banners** and allow **Notch** under **System Settings → Privacy & Security → Accessibility**. The notch mirrors new visible macOS banners, including Messages, ChatGPT, and apps such as Slack. The app reads the preview text macOS exposes and keeps the latest banner in memory. Focus, per-app banner settings, and hidden previews still apply. The original macOS banners follow your system settings.

To start both macOS permission requests from the installed app when it is quit, use `open -a Notch --args --connect-apps`.

With Spotify open, choose **Sound → Connect** to authorize playback controls. To open the same setup on a fresh launch from Terminal, use `open -a Notch --args --connect-spotify`.

For **YouTube in Chrome** on macOS 14.2 or later, open **Settings & diagnostics → Apps → YouTube in Chrome → Set up…**. Complete these steps once in each Chrome profile where you play audio.

1. Under Chrome’s **Extensions → Manage Extensions**, turn on **Developer mode** and click **Load unpacked**.
2. Press **⌘⇧G**, enter `~/Library/Application Support/Turnbell/YouTube`, press Return, and choose **Select**.
3. The notch settings will show **Receiving playback signals**. With the pointer away from the notch, play a YouTube video and pause it. The bars stop and the wings close when the last audible source pauses. Another playing tab or app keeps them open.

The extension listens to YouTube and YouTube Music and also checks whether another tab is audible. The native helper receives playback flags, a YouTube tab count and a stop time. The helper adds the local browser process ID, bundle ID and update time so the notch can identify the right audio stream. Audio samples, tab URLs, titles and browsing history stay out of these messages. [Chrome’s guide to loading an unpacked extension](https://developer.chrome.com/docs/extensions/get-started/tutorial/hello-world#load-unpacked)

Settings show the Codex reader, Claude Code hook installation, the latest actual agent signal, and when the camera last detected your pointer. **Run check** sends temporary activity and finish events through both providers’ local helper paths. The live app must observe them before the check can pass. Test events stay out of activity and history. Actual provider approval and delivery are reported separately.

Codex activity comes directly from the local Desktop and CLI session files. On launch, recent results appear quietly in Activity. New turns update as their files change. Claude Code sends local lifecycle hooks when a prompt starts, a tool runs, or an agent finishes. Each finished turn has one row, including when an existing Codex hook also fires. These connections cover sessions with local records on this Mac. [Claude Code hooks](https://code.claude.com/docs/en/hooks)

<img src="docs/preview-sound.png" alt="Spotify playback and speaker volume in the Sound tab" width="560">

<img src="docs/hover.gif" alt="Hovering over the camera opens Activity" width="560">

<img src="docs/preview-reply.png" alt="A finished turn with its result and a follow-up written in the notch" width="560">

## Local data

Recent turns store a short excerpt of the agent’s final answer, its provider, project directory, session identifier, and timing on this Mac. Live tool updates use a short category. Opening an older completion without a saved excerpt looks up the matching result in that session’s local log. A follow-up you send uses your configured agent and account. File shelf entries are local file references.

The Codex reader watches `$CODEX_HOME/sessions` (normally `~/.codex/sessions`). Connecting Claude Code merges its hook commands into `~/.claude/settings.json` or `$CLAUDE_CONFIG_DIR/settings.json`. Older Codex hook installations remain compatible. Music metadata stays in memory. The sound indicator reads system audio activity without recording audio. The original application-support directory (`~/Library/Application Support/Turnbell/`) and bundle identifier are retained for existing settings, history, and hook approvals.

To remove the app, disconnect both providers in settings, turn off **Open at Login** if enabled, quit, then remove the app and its application-support folder. If you connected YouTube, also remove the extension in Chrome and delete `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.g4nesh.notch.youtube.json`.

## Build and test

Use Xcode Command Line Tools with Swift 6 or later.

```sh
swift test
node --test Integrations/test_chrome_extension.js
./scripts/build-app.sh --universal
/usr/bin/python3 Integrations/test_chrome_host.py dist/Notch.app/Contents/Helpers/notch-chrome-host
/usr/bin/python3 Integrations/test_bridge.py dist/Notch.app/Contents/Helpers/turnbell-hook
open dist/Notch.app
```

To measure the installed app after a fresh launch, run `open -g --stdout /tmp/notch-latency.jsonl -a Notch --args --background --measure-responsiveness`. For 30 seconds it writes timestamped main-thread response times to that file, then continues running normally. You can hover, open settings or connect a device during the measurement.

## Credits

[DynamicNotchKit’s NotchView](https://github.com/MrKai77/DynamicNotchKit/blob/cd0b3e52d537db115ad3a9d89601f20e0bee8d27/Sources/DynamicNotchKit/Views/NotchView.swift) is the basis for the top-anchored content reveal. The cutout geometry, animated shoulders and lower corners also adapt Kai Azim’s MIT-licensed implementation. [Boring Notch’s hover transition](https://github.com/TheBoredTeam/boring.notch/blob/b7611bbf32c627a3427408fc142486900d71a23f/boringNotch/ContentView.swift#L123-L128) informed the separate opening and closing motion. Its [closed music layout](https://github.com/TheBoredTeam/boring.notch/blob/b7611bbf32c627a3427408fc142486900d71a23f/boringNotch/ContentView.swift#L389-L484) and [four-bar visualizer](https://github.com/TheBoredTeam/boring.notch/blob/b7611bbf32c627a3427408fc142486900d71a23f/boringNotch/components/Music/MusicVisualizer.swift#L28-L102) informed the compact playback wings. Player icons come from the music applications installed on the Mac. [Agent Notch](https://github.com/Forichok/Agent-Notch) provided a reference for agent activity beside the camera. [License](LICENSE) · [DynamicNotchKit license](Licenses/DynamicNotchKit.txt)
