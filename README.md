# MacBook notch

See when Codex or Claude Code is working without switching windows. A small provider icon appears beside the camera while a local turn runs. When it finishes, click the reminder to read the result, then press **⌘Return** to send a follow-up to the same conversation.

## Install

On macOS 13 or later (Apple silicon or Intel), paste this command into Terminal to install and open the latest release. Run it again to update. It checks GitHub’s SHA-256 checksum and the app signature before replacing an existing copy.

```sh
curl -fsSL https://raw.githubusercontent.com/g4nesh/notch-app/main/scripts/install.sh | /bin/bash
```

To install manually, unzip the [latest macOS download](https://github.com/g4nesh/notch-app/releases/latest/download/Notch-macOS.zip), move **Notch.app** to Applications, and open it. It runs in the menu bar without a Dock icon. If macOS blocks this ad hoc signed build, open **System Settings → Privacy & Security** and choose **Open Anyway** after attempting to launch it. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)

To build from source with Swift 6 or later, run `./scripts/build-app.sh` from the repository root and open `dist/Notch.app`. Pass `--universal` to build for both architectures.

## Use the notch

Hover over the camera or click the menu-bar icon to open the panel. Move the pointer away or click **×** to close the panel. To quit the app, click the power button beside Settings or right-click the notch and choose **Quit Notch**. On a display without a camera cutout, hover over the handle at the top center. Right-click the menu-bar icon for **Settings & diagnostics**, **Open at Login**, and reminder controls. In **Settings & diagnostics → Appearance**, choose an accent preset or a custom color, toggle playback animation independently, or use **Reset** to restore the defaults.

The notch unfolds from the camera and closes back into it. While sessions run or music plays, the compact notch stays one row tall. Codex, Claude, and the playing app sit to the left of the camera, with animated playback bars on the right. As menu items move closer, the indicators fit into the available space. Hover over the camera for the full Activity and Sound views. Menu buttons such as Slack remain clickable throughout the animation. On external displays the floating panel stays clear of the menu bar and Dock.

| Tab | What you can do |
| --- | --- |
| Activity | See each running session’s project, elapsed time, and latest tool activity. Open a recent result to read it or reply. Unsent drafts stay with their sessions. |
| Sound | Control Spotify or Apple Music and adjust supported output devices. During playback, the compact notch shows a small waveform. Identified players such as Spotify have an app icon alongside it. |
| Shelf | Drop files onto the notch, then drag them into another app or reveal them in Finder. Removing a shelf entry keeps the original file. |
| Apps (bell) | See upcoming calendar events and the latest visible notification banner, including Messages. Open Google Calendar, Messages, or a configured ChatGPT Dot from the panel. |

## Connect your apps

- **Codex** reads local desktop and CLI sessions automatically from `$CODEX_HOME/sessions`, usually `~/.codex/sessions`. For **Claude Code**, click **Connect** in settings, then start a new local session to load the hooks. Replies use the installed agent client and your signed-in account.
- **Spotify and Apple Music** may request macOS Automation permission for playback controls. On macOS 14.2 or later, the notch also identifies other apps playing audio. For faster YouTube pause updates, choose **YouTube in Chrome → Set up** in settings. In Chrome, enable **Developer mode** and choose **Load unpacked** using the folder path provided. Repeat for each Chrome profile you use.
- **Calendar** needs Calendar access. To show Google events, sync the account with macOS Calendar. **App notification banners** require Accessibility access and follow your macOS preview and Focus settings.

Recent result excerpts and shelf references are stored on this Mac. The latest notification banner stays in memory.

## Credits and license

The cutout shape and top-anchored reveal adapt Kai Azim’s DynamicNotchKit. [DynamicNotchKit](https://github.com/MrKai77/DynamicNotchKit) · [Third-party MIT license](Licenses/DynamicNotchKit.txt)

Boring Notch inspired the hover motion and compact music controls. Agent Notch informed the placement of agent activity beside the camera. [Boring Notch](https://github.com/TheBoredTeam/boring.notch) · [Agent Notch](https://github.com/Forichok/Agent-Notch)

This project uses the [MIT license](LICENSE).
