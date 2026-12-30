# TakeOff 1.2 roadmap (branch `feature/insights-and-demo`)

`main` stays the stable 1.1 release. Everything below lands in this branch's PR.

## Status

| # | Item | Status |
|---|---|---|
| 0 | Roast-loop bug fixes (see review-1.2.md) | done, in this branch |
| 1 | App insights in the panel (CPU, memory, GPU, uptime, idle time) | done, unverified on 20+ real windows |
| 2 | Overflow tiers for 20+ apps | done (list tier, group by app), unverified on 20+ real windows |
| 3 | Idle app management (detect, suggest, act) | built (A: notify-only). Detection, dimming, tag, menu, notification code compiled; the notification banner and the 2 h threshold were not observed end to end (see section 3) |
| 4 | Sleep / wake an app (freeze in place) | built (B: ship it). SIGSTOP/SIGCONT of the process tree verified with `ps` on a test tree; panel Cmd+S and tile rendering not exercised on a real third-party app |
| 5 | Website "Try it" demo | done (C: Option+Tab plus on-screen keys), verified in Chromium dark and light, desktop and 390px |
| 6 | Crash watchdog that restores system ⌘Tab | done, verified: `kill -9` of the parent made the helper resume the frozen tree and exit. The symbolic hotkey itself was not read back (WindowServer state), only the call was made |
| 7 | Build 1.2.0 DMG, verify, push | pending |

Decisions (user, 2026-12-04): A notify-only, never auto-quit. B ship sleep with the stated trade-offs. C Option+Tab inside the stage plus on-screen keycaps.

## 1. Insights: filling the empty space

The caption row becomes a quiet stats strip. Real numbers only, sampled while the panel is open.

| Metric | Scope | Source | Feasible |
|---|---|---|---|
| CPU % | system and per app | `host_processor_info` deltas; per app `proc_pid_rusage` summed over the app's process tree (Chrome helpers counted with Chrome) | yes |
| Memory | per app, plus system pressure | `proc_pid_rusage` phys_footprint; `DISPATCH_SOURCE_TYPE_MEMORYPRESSURE` | yes |
| GPU % | system only | IOKit `IOAccelerator` › PerformanceStatistics › Device Utilization | yes |
| GPU % | per app | no public API (Activity Monitor uses private ones) | no, not shown |
| Uptime | per app | `NSRunningApplication.launchDate` | yes |
| Idle time | per app | last activation, already tracked for ordering | yes |
| Thermal state | system | `ProcessInfo.thermalState` | yes |

Layout: selected app on the left (`SAFARI · 3 WINDOWS · 412 MB · 2% CPU · UP 3H · IDLE 40M`), hairline, system on the right (`CPU 18% · GPU 6% · MEM NORMAL`). Tiles get a thin usage bar under the icon only when an app is above a threshold, so the panel stays calm.

## 2. Overflow: 20+ apps

| Count that fits | Tier | Tile |
|---|---|---|
| fits at 212 x 150 | Previews | thumbnail + badge icon |
| fits at 104 / 84 / 64 | Icons | icon only (done in this branch) |
| still does not fit | List | multi-column rows: icon, title, app, memory, CPU; selection scrolls into view |

Plus an optional "Group by app" toggle: one tile per app with a window-count badge; Tab cycles apps, the backtick key cycles that app's windows.

## 3. Idle app management

- Idle means: not frontmost for longer than a threshold (default 2 h, per-app overrides) and CPU below 1% over that time. Audio playing, downloads and apps on an allow-list never count.
- Idle apps get a dimmed tile and an `IDLE 2H` tag in the panel, and a one-key action: `⌘S` sleep, `⌘Q` quit.
- Optional automation, off by default: after the threshold, either notify ("Figma idle 3 h · Sleep · Quit · Keep"), or act automatically.
- Quit is always a normal quit (`terminate`), so apps still ask to save. Never force-quit.

**Decision A (user): notify-only.** TakeOff never sleeps or quits an app on its own.

Status (implemented in `Idle.swift`, `Freezer.swift`, `Views.swift`, `main.swift`):

| Piece | State |
|---|---|
| Idle rule | not frontmost for longer than the threshold AND no pass with 1% or more CPU (process tree, cumulative `proc_pid_rusage` time, one pass per 60 s) for the whole threshold. Time TakeOff has not been watching does not count, so nothing can be idle until TakeOff has run for a full threshold |
| Threshold | Prefs value, menu: 30 min, 1 h, 2 h (default), 4 h, Off |
| Never idle | frontmost app, TakeOff, Finder, apps that are asleep, apps ticked in the "Never mark idle" submenu, apps with active audio I/O |
| Audio | CoreAudio process objects (`kAudioProcessPropertyIsRunning`, public since macOS 14.2). Checked: while `afplay` played, its pid appeared in the list. The flag is also set for apps holding the microphone, which errs toward "not idle". It says audio I/O is running, not that sound is audible, and not downloads. Below macOS 14.2 only the CPU rule applies |
| Panel | idle tiles dimmed, `IDLE 3H` in the caption stats, `⌘S` sleep (or wake) and `⌘Q` quit in the key hints |
| Notify | Prefs toggle "Notify about idle apps", default off. Permission is requested only when it is switched on. One notification per idle episode: "<App> idle 3h" with Sleep, Quit, Keep. Quit is `terminate()`. Keep ignores the app until it is next activated |
| Not verified | the notification banner and its action buttons (needs the installed, signed app and a user grant); a real 2 h idle period |

## 4. Sleep and wake

- Sleep sends `SIGSTOP` to the app and its helper processes: zero CPU and zero wakeups, memory stays and macOS compresses or swaps it over time. Wake sends `SIGCONT`; the app continues exactly where it was, open documents intact.
- Real hibernation to disk for arbitrary apps is not possible on macOS; freeze plus memory compression is the closest equivalent.
- Trade-offs to accept: a sleeping app's windows beachball if clicked (TakeOff wakes it first when you switch to it); network connections and calls drop; audio stops. Apple system apps and the frontmost app are never frozen.
- In the panel: sleeping tiles show a frost overlay and `ASLEEP`; selecting one wakes it automatically.

**Decision B (user): ship sleep with these trade-offs.**

Status:

| Piece | State |
|---|---|
| Sleep | `SIGSTOP` to the app and its descendants (process tree read when sleeping), pids kept in memory and mirrored to `~/Library/Application Support/TakeOff/sleeping.json` |
| Wake | `SIGCONT` to the same set. Triggers: selecting or committing to the tile (before any Accessibility call), the app becoming frontmost by any route, `⌘S` again, menu "Wake all", TakeOff quitting |
| Never frozen | frontmost app, TakeOff, Finder, Dock, WindowServer, loginwindow, SystemUIServer, ControlCenter, any `com.apple.*` app, non-regular (background) apps |
| AX safety | window listing and the window-index refresh skip sleeping pids; a sleeping app is shown from its last listing. Close, minimize, hide and quit wake the app first |
| Panel | frost overlay and `ASLEEP` on the tile and in the caption |
| Cleanup | quit, SIGTERM, SIGINT, SIGHUP resume every sleeping pid (signal handler reads a plain C array, no locks). A crash is covered by the watchdog (section 6). Launch also resumes anything a previous run left in the state file |
| Limits | processes spawned between the tree scan and the stop are not frozen. Apps sleeping for a long time lose network connections and timers. Sleeping does not free memory |
| Verified | tree stop and resume with `ps` (state `T` while asleep, `S` after wake), state file contents, SIGTERM path, tile and caption rendering with injected state |
| Not verified | `⌘S` on a real third-party GUI app through the event tap; Cmd+Tab selection waking a real app (the only non-Apple GUI apps running here were the user's own, which were not frozen) |

## 5. Website "Try it" demo

Browsers never receive ⌘Tab (macOS takes it first), so the demo uses keys a page can catch:

- A square stage on the site: a miniature desktop (menu bar, wallpaper, a few app windows, a dock).
- Click the stage to enter: page scroll locks, a hint appears. Hold **⌥ Option** (or Ctrl) and tap **Tab** inside the stage to drive a real web version of the panel: same fluted glass, liquid rim, iridescent edge, ordering, and release-to-switch. Esc or clicking outside exits.
- Touch and mouse: on-screen **⌘** and **Tab** keycaps (press and hold ⌘, tap Tab), so it works on phones too.
- Windows in the demo are illustrative and labelled as a demo; this is the one place the site shows non-real content.

**Decision C:** ⌥Tab plus on-screen keys as above, or click-only?

## 6. Crash watchdog

A tiny helper launched alongside TakeOff re-enables the system ⌘Tab and resumes sleeping apps if the main process dies without cleanup. Closes the last item in review-1.2.md.

| Piece | State |
|---|---|
| Design | TakeOff starts a second copy of its own executable as `TakeOff --watchdog <pid>` (no UI, no `NSApplication`, `dispatchMain` only). It waits on a `DispatchSource` process-exit source for the parent, then calls the same `setNativeSwitcher(enabled: true)` and sends `SIGCONT` to every pid in `sleeping.json` |
| Start rules | exits at once if the parent is already gone; started once per run; not started in `--demo` |
| Clean quit | TakeOff stops the helper (SIGTERM) so it does not repeat the restore after a later relaunch |
| Verified | `kill -9` of a process holding a frozen tree: helper resumed both pids, cleared the state file, logged to stderr, exited. `--watchdog 999999` exits 0 immediately. SIGTERM of the parent: pids resumed by the handler, helper gone without a restore. Real `TakeOff.app` launched and killed with -9: helper present, then restored and exited. `--demo`: no helper |
| Not verified | that the system hotkey is re-enabled (the setting lives in WindowServer, not in `com.apple.symbolichotkeys`); only the call is made. If a second TakeOff is running when the first crashes, the helper would re-enable the system switcher under it |
