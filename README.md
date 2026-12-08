<div align="center">
  <img src="assets/logo.png" alt="Lite Gemini logo" width="128" height="128">

  <h1>Lite Gemini</h1>

  <p><b>Gemini as a real Mac app. Native SwiftUI chat, a quick bar that opens over any app with <kbd>⌥</kbd> <kbd>Space</kbd>, and the Google account you already use. No API key.</b></p>

  <p>
    <a href="https://github.com/TDHSC/lite-gemini/releases/latest"><img src="https://img.shields.io/badge/Download_for_macOS-000000?style=for-the-badge&logo=apple&logoColor=white" alt="Download for macOS" height="36"></a>
  </p>

  <p>
    <a href="https://github.com/TDHSC/lite-gemini/releases/latest"><img src="https://img.shields.io/github/v/release/TDHSC/lite-gemini?style=flat-square&label=version" alt="Latest version"></a>
    <img src="https://img.shields.io/badge/macOS-14%2B-blue?style=flat-square&logo=apple" alt="macOS 14+">
    <img src="https://img.shields.io/badge/Apple_silicon_%2B_Intel-universal-blue?style=flat-square" alt="Universal binary">
    <a href="./LICENSE"><img src="https://img.shields.io/github/license/TDHSC/lite-gemini?style=flat-square" alt="MIT license"></a>
  </p>

  <p><b>English</b> · <a href="./README_CN.md">简体中文</a></p>
</div>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/main-dark.png">
    <img src="assets/screenshots/main-light.png" width="760" alt="Lite Gemini main window showing a reply with a typeset formula and a highlighted Swift code block">
  </picture>
</p>

Lite Gemini is an unofficial, open-source Gemini client for macOS. You sign in with Google once. A hidden WebKit page talks to gemini.google.com, and the app draws the conversation in native SwiftUI views. When Gemini adds something the native view doesn't support yet, <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>M</kbd> switches to the plain web page and back.

## Why Lite Gemini

- **Native chat, not a web page in a frame.** Replies render as real Mac text. Math is typeset, code blocks are syntax-highlighted, and you can drag-select across a whole reply and copy it as Markdown-style plain text.
- **Ask from anywhere.** <kbd>⌥</kbd> <kbd>Space</kbd> opens a Spotlight-style bar over any app, including fullscreen ones. Send a question and it grows into a small pinned window. <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>Space</kbd> brings back your last quick chat.
- **Your account, your plan.** There's no API key and no separate billing. Whatever you get on gemini.google.com, free or paid, you get here. Multiple Google accounts are supported, each with its own history.
- **Runs on Macs the official app skips.** Google's Gemini app needs macOS 15 and Apple silicon. Lite Gemini runs on macOS 14 Sonoma and on Intel Macs.
- **Talks only to Google.** The only other server it contacts is GitHub, to check for updates. No analytics, no telemetry.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/quick-bar-dark.png">
    <img src="assets/screenshots/quick-bar-light.png" width="520" alt="Quick Mode bar floating over other windows">
  </picture>
  <br>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/quick-answer-dark.png">
    <img src="assets/screenshots/quick-answer-light.png" width="400" alt="Quick Mode mini window after Gemini answered">
  </picture>
</p>
<p align="center"><sub><kbd>⌥</kbd> <kbd>Space</kbd> opens the bar over any app. Send a question and it becomes a small window you can keep on screen.</sub></p>

## Install

1. Download `LiteGemini-vX.X.X.dmg` from [Releases](https://github.com/TDHSC/lite-gemini/releases/latest). It is a universal build for Apple silicon and Intel.
2. Drag **Lite Gemini** into Applications.
3. The app is not notarized, so macOS blocks the first launch. Open **System Settings → Privacy & Security** and click **Open Anyway**, or run:

   ```bash
   xattr -dr com.apple.quarantine "/Applications/Lite Gemini.app"
   ```

Requires macOS 14 Sonoma or later. Updates arrive in the app through Sparkle.

## Getting started

1. Launch Lite Gemini and sign in with your Google account.
2. Press <kbd>⌃</kbd> <kbd>`</kbd> from any app to show or hide the main window.
3. Press <kbd>⌥</kbd> <kbd>Space</kbd> for a quick question without leaving what you're doing.

Every shortcut can be changed or turned off in **Settings → Shortcuts**.

## Features

### Reading replies

- LaTeX math typeset natively, and syntax-highlighted code blocks with their own Copy button
- Drag-select across paragraphs, lists and quotes, then copy them as plain Markdown-shaped text
- Canvas opens beside the chat, with a sandboxed live preview for HTML and SVG
- Deep Research: confirm the research plan, then read the finished report in the app
- Read replies aloud with Gemini's cloud voices

### Working with a conversation

- Select text in a reply and press <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>'</kbd> to quote it in your next message
- **Btw** side panel (`/btw` or <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>B</kbd>) for a quick aside that stays out of the main thread
- Branch a conversation at any turn, and flip between regenerated answers
- <kbd>⌘</kbd> <kbd>K</kbd> searches your local cache and Gemini's own history together
- Share a public link, or export to Markdown, PDF, Google Docs, Gmail or Colab
- Upload files and whole code folders; build folders and dependencies are filtered out
- Temporary Chat, plus a setting to start every new chat as temporary

### Living on your Mac

- Liquid Glass on macOS 26, standard materials on macOS 14 and 15
- Classic Web Mode (<kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>M</kbd>) whenever you want the full gemini.google.com page
- Recent chats open instantly from a per-account local cache, then refresh in the background
- Correct input for Chinese, Japanese and other IME languages
- Launch at login, Always on Top, and an option to keep running in the background without a Dock icon
- Start a fresh chat automatically after the window has been hidden for a while
- English and Simplified Chinese interface

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| <kbd>⌃</kbd> <kbd>`</kbd> | Show or hide the main window |
| <kbd>⌥</kbd> <kbd>Space</kbd> | New quick chat |
| <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>Space</kbd> | Reopen the last quick chat |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>N</kbd> | New chat |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>M</kbd> | Switch between native and Classic Web Mode |
| <kbd>⌘</kbd> <kbd>K</kbd> | Search conversations |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>'</kbd> | Quote the selected text |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>B</kbd> | Open the Btw side panel |
| <kbd>⌘</kbd> <kbd>R</kbd> | Reload the session |
| <kbd>⌘</kbd> <kbd>[</kbd> / <kbd>⌘</kbd> <kbd>]</kbd> | Back / forward (Classic Web Mode) |
| <kbd>⌘</kbd> <kbd>W</kbd> | Hide the window |
| <kbd>⌘</kbd> <kbd>,</kbd> | Settings |

The first four are global and can be rebound in Settings.

<details>
<summary><b>All settings and their defaults</b></summary>

| Setting | What it does | Default |
| --- | --- | --- |
| Background Timeout | Start a new chat after the window has been hidden this long | 10 min |
| New Chats Start as Temporary Chats | Open new main-window chats in Temporary Chat | Off |
| Launch at Login | Start when you log in | Off |
| Keep Running in Background | Closing the window hides it; no Dock icon | Off |
| Always on Top | Keep the window above other windows | Off |
| Window Animation | Fade the window in and out | On |
| Use Native Interface | Native UI instead of Classic Web Mode | On |
| Language | Interface language | System |
| User-Agent | Browser identity sent to Google | Your installed Safari's |
| Clear Browsing Data | Remove cookies, cache and the local conversation store | — |
| Auto Check for Updates | Check for new versions | On |

</details>

## FAQ

<details>
<summary><b>Is this made by Google?</b></summary>

No. Lite Gemini is an independent project and is not affiliated with, endorsed by, or sponsored by Google.

</details>

<details>
<summary><b>Why not use Google's official Gemini app?</b></summary>

If you're on macOS 15 with Apple silicon and it does what you need, use it. Lite Gemini exists for Macs it doesn't support (macOS 14, Intel), for people who want an open-source client they can read and build themselves, and for the extras listed above, such as the Btw panel, branching, Canvas and Classic Web Mode.

</details>

<details>
<summary><b>Is my Google account safe?</b></summary>

You sign in on Google's own page, loaded in Apple's WebKit. The app never sees your password. Your session lives in WebKit's cookie store, and the conversation cache lives in `~/Library/Application Support/LiteGemini/Cache`. **Settings → Clear Browsing Data** removes both. The source is all here if you want to check.

</details>

<details>
<summary><b>Something broke after Gemini changed its website.</b></summary>

The native interface depends on how gemini.google.com behaves, so a change on Google's side can break a feature until the app is updated. Press <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>M</kbd> to keep working in Classic Web Mode, and please [open an issue](https://github.com/TDHSC/lite-gemini/issues).

</details>

<details>
<summary><b>macOS says the app "cannot be verified" or is damaged.</b></summary>

That is Gatekeeper reacting to an app that isn't notarized. See step 3 of [Install](#install).

</details>

## Build from source

You need macOS 14 or later and Xcode 26.1 or later (the app icon is an Icon Composer file).

```bash
git clone https://github.com/TDHSC/lite-gemini.git
cd lite-gemini
open LiteGemini.xcodeproj
```

Pick the **Lite Gemini** scheme and press <kbd>⌘</kbd> <kbd>R</kbd>. Tests live in `scripts/` (start with `scripts/run_swift_tests.sh`); [docs/testing.md](docs/testing.md) covers the headless CLI that tests the app against a live account without opening a window. `scripts/make_readme_screenshots.sh` regenerates the screenshots above from a demo build with a fake account.

Built with SwiftUI and WebKit, plus [Sparkle](https://github.com/sparkle-project/Sparkle) for updates, [swift-markdown](https://github.com/apple/swift-markdown), [SwiftMath](https://github.com/mgriebling/SwiftMath) and [HighlightSwift](https://github.com/appstefan/HighlightSwift).

Bug reports and pull requests are welcome.

## Credits

Lite Gemini started as a fork of [Gemini Next Desktop](https://github.com/Jraaay/Gemini-Next-Desktop) by [Jray](https://github.com/Jraaay), released under the MIT License.

## License

[MIT](./LICENSE). Gemini and the Gemini logo are trademarks of Google LLC.
