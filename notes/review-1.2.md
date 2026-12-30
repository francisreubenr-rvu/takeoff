# Roast Loop: 2026-12-04 (converged)

Branch: `feature/insights-and-demo`. Scope: `Sources/TakeOff`, `docs/index.html`, `build.sh`.

| Round | New findings | Fixed | Result |
|---|---|---|---|
| 1 | 9 | 9 | crash path closed by the watchdog |
| 2 | 1 | 1 | |
| 3 | 0 | 0 | converged |

## Fixed
- [x] HIGH Switcher.swift `load`: window listing ran on the main thread with the event tap; a hung app stalled ⌘Tab and could get the tap disabled. Now on a background queue with a session token; quick release before the list arrives still switches, Tab pressed again shows the panel at once.
- [x] HIGH main.swift `poll`: Secure Event Input (password fields, Terminal secure keyboard entry) blinded the tap while the system switcher was off, so ⌘Tab did nothing. The system switcher is now handed back for as long as secure input is held.
- [x] HIGH main.swift `poll`: revoking Accessibility left ⌘Tab dead. The tap is now stopped, the system switcher restored and the permissions window shown.
- [x] HIGH Switcher.swift `applyLayout`: 20+ windows in preview mode overflowed the screen. Tile size now steps down (previews 212, icons 104, 84, 64) until the grid fits 80% of the screen height.
- [x] MEDIUM System.swift `Thumbnails.cache`: previews of closed windows are pruned on every index pass.
- [x] LOW System.swift `WindowIndex.lastUsed`: focus history of closed windows is pruned on every index pass.
- [x] LOW Switcher.swift `replace`: compares titles as well as IDs, so a renamed window updates while the panel is open.
- [x] LOW Views.swift `CaptionView`: app-only tiles show only the keys that work there (hide, quit, esc).
- [x] LOW (round 2) System.swift `WindowIndex.refresh`: every ⌘Tab listed windows twice; the second pass now runs only when new other-Space windows were found.
- [x] MEDIUM main.swift: a crash (trap) cannot run cleanup, so the system ⌘Tab stays disabled. Fixed: TakeOff starts a UI-less copy of itself (`--watchdog <pid>`) that waits for the parent to exit and then re-enables ⌘Tab and resumes any sleeping apps. Checked with `kill -9`; the hotkey call itself was not read back. TakeOff also still re-enables it at launch.

## Not verified
- Overflow layout with 20+ real windows: logic reviewed, not seen on screen (this machine had 5 apps open; opening 20 windows on the user's desktop was not done).
- Secure-input and revoked-Accessibility paths: logic reviewed, need a manual pass with the installed app.
