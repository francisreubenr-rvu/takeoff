<p align="center">
  <img src="docs/assets/icon.png" width="96" alt="TakeOff icon">
</p>

<h1 align="center">TAKEOFF</h1>

<p align="center"><b>EVERY WINDOW, ONE ⌘TAB AWAY.</b><br>
A free, open-source window switcher for macOS, in a pane of frosted glass.</p>

<p align="center">
  <a href="https://github.com/francisreubenr-rvu/takeoff/releases/latest/download/TakeOff.dmg"><b>DOWNLOAD FOR MAC</b></a>
  &nbsp;·&nbsp;
  <a href="https://francisreubenr-rvu.github.io/takeoff/"><b>WEBSITE</b></a>
  &nbsp;·&nbsp;
  <a href="LICENSE"><b>MIT LICENSE</b></a>
</p>

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/panel-light.png">
  <img alt="The TakeOff switcher panel: window tiles on fluted frosted glass." src="docs/assets/panel-dark.png">
</picture>

---

macOS ⌘Tab switches apps, not windows. With two windows of the same app open, you can never ⌘Tab to the other one. TakeOff replaces it with a switcher that lists **every window on every desktop, in the order you used them**.

## What it does

| | |
|---|---|
| **Windows, not apps** | Two Chrome windows are two tiles. ⌘Tab goes to the window you were just in. |
| **Every desktop** | Windows on other Spaces and in full screen are listed, and choosing one takes you to its Space. |
| **True recent order** | Focus is tracked in every app, so the order is the order you worked in. |
| **Tinted by your wallpaper** | The two dominant hues of your desktop picture become the light inside the glass. |
| **Act without switching** | Close, minimize, hide or quit the selected window from the panel. |
| **See what an app costs** | Memory, CPU, uptime and idle time for the selected app, with your Mac's own load beside it. |
| **Put an app to sleep** | Freeze an idle app so it uses no CPU. Pick it again and it carries on where it was. |
| **Idle apps stand out** | Apps you haven't touched for two hours fade in the panel. You choose the time, and TakeOff never quits anything by itself. |
| **Room for crowds** | With too many windows for tiles, the panel turns into a list. You can also group windows by app. |
| **Live previews** | Optional window thumbnails via ScreenCaptureKit. |
| **Two finishes** | Fluted smoked glass in dark mode, a milky iridescent slab in light mode, with an edge that moves like water. |

<img alt="The panel tinted navy by a navy wallpaper." src="docs/assets/panel-wallpaper.png">

## Keys

| Keys | Action |
|---|---|
| `⌘ Tab` / `⌘ ⇧ Tab` | Next / previous window |
| Release `⌘` | Switch to the selected window |
| Quick tap | Jump back to the last window, no panel |
| Arrows | Move the selection |
| `⌘ W` / `⌘ M` | Close / minimize window |
| `⌘ H` / `⌘ Q` | Hide / quit app |
| `⌘ S` | Put the app to sleep, or wake it |
| `Esc` | Cancel |

## Install

1. Download [TakeOff.dmg](https://github.com/francisreubenr-rvu/takeoff/releases/latest/download/TakeOff.dmg), open it and drag TakeOff into Applications.
2. TakeOff is not notarized, so macOS blocks the first launch. Open **System Settings › Privacy & Security** and click **Open Anyway**, or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/TakeOff.app
   ```
3. Grant **Accessibility** when asked (required: catches ⌘Tab and raises the exact window).
4. Optional: grant **Screen Recording** for live previews, then quit and reopen.

The system switcher is turned off while TakeOff runs and restored when it quits, and a small helper restores it even after a crash. Settings live in the menu bar icon: previews, apps without windows, match wallpaper, idle time, launch at login.

> [!NOTE]
> A sleeping app keeps its documents and memory but drops calls and network connections. TakeOff won't freeze Apple's apps or the one you're using.

**Requirements:** Apple silicon, macOS 14 or later. Liquid Glass refraction on macOS 26+.

## Build from source

```bash
git clone https://github.com/francisreubenr-rvu/takeoff
cd takeoff && ./build.sh
```

Produces `build/TakeOff.app` and `dist/TakeOff.dmg`. Builds are ad-hoc signed by default, so Accessibility must be granted again after each rebuild. To keep the grant, sign with your own identity: `SIGN_IDENTITY="Apple Development: ..." ./build.sh` (list yours with `security find-identity -v -p codesigning`). `TakeOff --demo` shows the panel cycling on its own for visual checks.

## How it works

| Piece | Approach |
|---|---|
| Catching ⌘Tab | A session event tap, with the system switcher's symbolic hotkey disabled while running |
| Windows on other Spaces | Accessibility elements resolved per app in the background, ordered by focus history |
| Switching Spaces | Fronting the exact window, then raising it through Accessibility |
| Glass | SwiftUI over a behind-window blur, Liquid Glass where available, a procedurally displaced edge |
| Wallpaper tint | The desktop picture downsampled and binned by hue, weighted by vividness |
| Sleep and wake | `SIGSTOP` and `SIGCONT` to the app and its helper processes |
| Crash watchdog | A second copy of TakeOff that watches the first, restores ⌘Tab and wakes sleeping apps |

```text
Sources/TakeOff/    the app, in Swift
scripts/            draws the icon
docs/               the website
notes/              roadmap, checkpoint and review for 1.2
build.sh            builds the app and the disk image
```

## License

[MIT](LICENSE)
