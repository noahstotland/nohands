# Install NoHands

For anyone who wants to use NoHands without building it. Back to the [README](../README.md).

You need a Mac with Apple silicon (M1 or later) and macOS 14 Sonoma or later.

## 1. Download

Download `NoHands-<version>.dmg` from the [latest release](https://github.com/noahstotland/nohands/releases/latest) and open it.

## 2. Drag NoHands into Applications

A window opens with the NoHands icon and your Applications folder. Drag the icon onto the folder.

If you open NoHands straight from this window instead, it offers to move itself. macOS only remembers the permissions you give NoHands while it lives in Applications.

## 3. Open NoHands

Open NoHands from Applications. If macOS says it can't check NoHands for malicious software, see [If macOS blocks NoHands](#if-macos-blocks-nohands).

The Setup Assistant opens. It takes about two minutes:

1. **Permissions.** Click **Allow** for the Microphone. Click **Open Settings** for Accessibility, then turn on the switch next to NoHands. Each row turns green when it's done. Screen Recording is optional; it lets Claude see the window it's working in.
2. **Smart commands.** Built-in commands such as "open Safari" work with no setup. Requests such as "reply to Sam's last email" need an AI model. Pick one:
   - **Claude.** Best results. Paste an API key from the [Anthropic Console](https://console.anthropic.com/settings/keys) and click **Check and Save**. Anthropic charges for what you use.
   - **On this Mac.** Free and private. Click **Download and Set Up**. NoHands installs [Ollama](https://ollama.com) and downloads a model of about 2 to 8 GB, sized to your Mac's memory. It handles one request at a time that one of NoHands' skills covers (send a message it writes for you, answer from a thread, add a reminder, open a site), more slowly than Claude; it doesn't do longer tasks in an app.
   - **Not now.** You can set one up later from the NoHands menu.
3. **Ready.** NoHands downloads its speech engine, which takes about a minute the first time. Click **Start Using NoHands**.

NoHands lives in the menu bar at the top of the screen; click its face icon for settings. Say "open Safari" to try it, and say "stop" to halt anything it's doing. Every phrase is in [Voice commands](voice-commands.md).

To see the assistant again, choose **Setup Assistant…** from the NoHands menu.

## If macOS blocks NoHands

A NoHands release that isn't notarized by Apple is blocked the first time you open it. To open it anyway:

1. Click **Done** in the warning.
2. Open **System Settings > Privacy & Security**.
3. Scroll down to the message about NoHands and click **Open Anyway**.
4. Enter your password, then click **Open Anyway** again.

You only do this once.

## Uninstall

1. Quit NoHands from its menu.
2. Drag NoHands from Applications to the Trash.
3. To remove your settings too, delete the folder `~/.config/nohands`.

Ollama, if the assistant installed it, is a separate app in Applications. Remove it the same way.
