**English** | [中文](README.zh-CN.md)

# DeskHush — quiet your desktop, with a launcher

**Press a key and your desktop goes quiet. Press it again and everything is back.**

`Ctrl+Option+H` lets a sheet of wallpaper fall over your desktop — every icon visually vanishes. Finder is untouched, no settings change, always reversible. Click the DeskHush icon in your Dock (or press `F4`) and a frosted-glass launcher drops down: your desktop files and all apps laid out in a clean grid — search, hit Return, done. Press `Esc` and everything is exactly as it was.

- **Desktop tidying** — by default every desktop icon visually vanishes into the launcher; nothing is ever deleted, renamed or moved
- **Launcher options** — DeskHush lives in your Dock; one click summons the launcher, with several layouts to choose from
- **Files too** — desktop files, images and apps live together in one grid with QuickLook thumbnails
- **Your desktop can play, too** — the tucked wallpaper can come alive: icons can sit in static formations, dance, or play Snake and Tetris
- **macOS + Windows**, source-available under the PolyForm Noncommercial License (no commercial use)

> Inspired by [DesktopDance](https://github.com/jiafufang63-cpu/DesktopDance), which makes your desktop icons *dance*. DeskHush does the opposite: it makes your desktop *quiet*. An independent, original project — no code is shared between the two.

## Download

Grab the archive for your platform from the [Releases](../../releases) page — unzip and run. No sign-up, no login.

- **Mac** needs macOS 14.2 or later. To check: click the Apple logo in the top-left corner → "About This Mac".
- **Windows** needs 64-bit Windows 10 or 11. The release zip is fully self-contained (~55 MB) — **no** .NET or other runtimes needed.

> The Mac build is ad-hoc signed (no paid Apple developer signature), so the first launch shows "can't be opened because Apple cannot check it" — the normal prompt for unsigned software. Click **Done** (**not** "Move to Trash"), then go to System Settings → Privacy & Security → Security and click **Open Anyway**. Only needed the first time.

## macOS: how to use

1. Download `DeskHush-mac-*.zip` from Releases and double-click it to unzip — you get `DeskHush.app`
2. Double-click `DeskHush.app` to launch (the first time macOS shows "cannot check the developer" — follow the steps in the Download section above to click **Open Anyway**)
3. Drag it into your Applications folder — it lives in your Dock, and clicking the DeskHush Dock icon summons the launcher from then on

Everyday actions (all hotkeys are customizable in settings):

- `Ctrl+Option+H` — tidy / restore the desktop
- `F4` or click the DeskHush Dock icon — summon / dismiss the launcher; just type to search, Return to launch, `Esc` to dismiss
- Launching it again while it runs toggles the launcher — never a second instance
- The DeskHush menu bar icon: launcher, tidy, settings, quit

**Optional permission — desktop right-click while tucked**: right-clicking the desktop while it is tucked forwards the click to Finder so the native desktop menu still appears. This needs **Accessibility** permission (System Settings → Privacy & Security → Accessibility → add DeskHush). Without it the forwarding is silently skipped — everything else keeps working.

## Windows: how to use

Requires Windows 10/11 (64-bit).

1. Download `DeskHush-win-*.zip` from Releases and extract it anywhere (no installation; deleting the folder uninstalls it)
2. Run `DeskHush.exe` — it lives in the system tray
3. Pin it to the taskbar if you like: right-click `DeskHush.exe` → **Pin to taskbar** (clicking the pinned icon while running toggles the launcher, just like the tray icon)

Everyday actions (all hotkeys are customizable in settings):

- `Ctrl+Alt+H` — tidy / restore the desktop
- `Ctrl+Alt+Space` or the tray icon — summon / dismiss the launcher; just type to search, Return to launch
- Launching it again while it runs toggles the launcher — never a second instance

> **SmartScreen note**: the binary is not code-signed yet, so the first launch may show "Windows protected your PC" — click **More info → Run anyway**, only needed the first time. Some antivirus tools may also flag unsigned new software; if you'd rather not trust it, build from source (see the end of this file).

## Settings

Settings on both platforms are **applied and saved instantly** — no restart needed; the interface language supports follow-system / 中文 / English.

| Setting | What it does |
| --- | --- |
| Tidy / launcher hotkeys | Both hotkeys can be re-recorded |
| Desktop presentation | What the icons do while tucked: static formations (default) / dance / games |
| Dance move | For dance: flash step / line / free demo; for games: Snake / Tetris |
| Amplitude / speed / icon count | Swing size, tempo and number of icons taking part in the desktop motion |
| Icon name labels | Whether icons show names below; static formations and dance / games are **separate toggles** (turn off for cleaner screen recordings) |
| Launcher layout & icon size | Layout (Windows: grid / honeycomb / ring / shelf / sphere) and three icon sizes |
| Tidy on launch (macOS) | Tuck the desktop automatically when DeskHush starts |
| Autostart (Windows) | Writes only its own path to the `HKCU\...\Run` registry key — the desktop is already tucked after boot |
| Dimming (Windows) | How much the tucked wallpaper is dimmed |
| Menu bar icon (macOS) | Show / hide the menu bar icon |
| Hide apps without a desktop shortcut (Windows) | The launcher then shows only apps that have a desktop shortcut |
| Interface language | Follow system / 中文 / English |

## FAQ

**Will it mess with or delete anything on my desktop?**
No. Tucking just lays a sheet of wallpaper over the desktop and draws copies of the icons on top of it — your real files never move. Even if the app crashes or the computer freezes, the desktop is unchanged after a restart.

**Right-clicking the tucked desktop does nothing (macOS)?**
That needs the Accessibility permission: System Settings → Privacy & Security → Accessibility → add DeskHush. Without it the forwarding is silently skipped; everything else keeps working.

**After replacing the app with a new build, macOS asks for permissions again (macOS)?**
That's expected. A self-built app is ad-hoc signed, and macOS ties permissions to a specific build: after rebuilding or replacing the app, Screen Recording and Accessibility may need to be granted again.

**Some desktop icons are missing on Windows?**
Since v1.0.0 the common desktop (`C:\Users\Public\Desktop`, where many installers place shortcuts) is indexed and deduplicated. If "hide apps without a desktop shortcut" is on, such apps are hidden — turn that toggle off.

**How do I remove it?**
Mac: drag `DeskHush.app` to the Trash. Windows: delete `DeskHush.exe`. It installs nothing else; it only leaves a small settings-and-cache folder (locations in [PRIVACY.md](PRIVACY.md)) — delete it to remove everything.

## Tested Environments

| Platform | Environment | Status |
|----------|-------------|--------|
| macOS 14.2+ | Intel Mac | ✅ Tested |
| Windows 11 (64-bit) | Intel PC | ✅ Tested |
| macOS 14.2+ | M-series Mac (Apple Silicon) | ⚠️ Not tested |

The Mac bundle ships native Apple Silicon support (a universal2 binary), so M-series Macs should work out of the box without Rosetta. I don't own an M-series machine, so **this path is untested** — if you have one, please give it a try and [report back](../../issues); I'll follow up on any problems right away.

## How it keeps your desktop safe

The app **never moves, hides, renames or deletes a real icon, and never changes any Finder / Explorer or system setting**. It does one thing: it opens its own window just above the desktop icon layer, lays a sheet of wallpaper over the real icons, and draws copies of the icons inside it.

- The window exists only inside the app's process. Normal quit, crash, force kill, power loss — once the process is gone, so is the window, and the real desktop is simply there again. There is no persistent state to restore.
- The tucked-state right-click forwarding on macOS (showing Finder's native menu) only hands the click over to Finder — it does nothing on Finder's behalf; the right-click menu on icons (pinning etc.) is DeskHush's own, and the two never interfere.
- Single-instance protection (macOS: detection + wake-up; Windows: named mutex): a second instance only wakes the existing one — never a second set of panels and engines.

## Troubleshooting

**Windows:**
- Crash logs live in `%LocalAppData%\DeskHush\crash.log` (only records what the app itself did; may contain file paths — scrub your user name before posting publicly)
- Settings and pinning data are in `%AppData%\DeskHush\` (`settings.json`, `desktop.json`) — delete to reset; the launcher index and icon cache are in `%LocalAppData%\DeskHush\` (`index.json`, `icons\`)

**macOS:**
- Settings live in the standard `~/Library/Preferences/com.leanku.DeskHush.plist` — delete to reset

## Build from source

**macOS**: only the Xcode Command Line Tools are needed (`xcode-select --install`), not full Xcode:

```bash
./build.sh          # produces build/DeskHush.app (for distribution) + build/DeskHush (terminal diagnostics)
./build/DeskHush --self-test   # logic self-test; the last line should read SELF-TEST PASS
```

> The extension-less `build/DeskHush` is a bare Unix executable — double-clicking it in Finder opens Terminal (normal macOS behavior). It is meant for diagnostics from the terminal; for everyday use, stick to `build/DeskHush.app`.

**Windows**: requires the .NET 8 SDK. Development build:

```bash
dotnet build windows/DeskHush.csproj -c Release
```

A self-contained single-file exe you can hand to others (runs without any .NET installed):

```bash
cd windows
dotnet publish DeskHush.csproj -c Release -r win-x64 --self-contained true \
  -p:PublishSingleFile=true -p:DebugType=none -p:DebugSymbols=false
# the result is ≈ 60 MB; a few hundred KB means --self-contained was forgotten — a broken build
```

## Customizing

**Settings and hotkeys** can all be changed in the settings UI — no code needed. To change behavior itself, the two codebases mirror each other:

| What to change | macOS (`Sources/`) | Windows (`windows/src/`) |
| --- | --- | --- |
| Launcher layout, paging | [Layout.swift](Sources/Layout.swift) | [Layouts.cs](windows/src/Layouts.cs) |
| Desktop dance moves | [Dance.swift](Sources/Dance.swift), [DanceClip.swift](Sources/DanceClip.swift) | [Choreo.cs](windows/src/Choreo.cs), [MotionClip.cs](windows/src/MotionClip.cs) |
| Snake | [SnakeGame.swift](Sources/SnakeGame.swift) | [SnakeGame.cs](windows/src/SnakeGame.cs) |
| Tetris | [TetrisGame.swift](Sources/TetrisGame.swift) | [TetrisGame.cs](windows/src/TetrisGame.cs) |
| Tucking, wallpaper overlay | [Tidy.swift](Sources/Tidy.swift) | [Wallpaper.cs](windows/src/Wallpaper.cs), [Overlay.cs](windows/src/Overlay.cs) |
| App & file index, search | [AppIndex.swift](Sources/AppIndex.swift), [Search.swift](Sources/Search.swift) | [AppIndex.cs](windows/src/AppIndex.cs), [LauncherModel.cs](windows/src/LauncherModel.cs) |
| Settings | [Settings.swift](Sources/Settings.swift) | [Settings.cs](windows/src/Settings.cs) |
| Panels & windows | [Panel.swift](Sources/Panel.swift), [main.swift](Sources/main.swift) | [Program.cs](windows/src/Program.cs), [LauncherView.cs](windows/src/LauncherView.cs), [SettingsWindow.cs](windows/src/SettingsWindow.cs) |

**Dance moves**: the flash step is **motion capture** — 17 joint positions (nose, neck, shoulders/elbows/wrists, hips, knees, ankles, ears) were extracted frame by frame from a video of a real person and stored in [flash-step-motion.json](Sources/Resources/flash-step-motion.json) (302 frames / 10 s @30 fps). The figure replays that data in a loop. On load the program fills gaps, smooths and normalizes by height; if the file is missing or broken it **falls back to a procedural gait** — it never crashes.

- The file contains **joint coordinates only** (in units of body height), no video frames; low-confidence frames are filled in automatically.
- **Swapping the move**: extract a new `*-motion.json` from a video with a compatible tool (e.g. DesktopDance's `--extract-pose`; one person, full body in frame, single camera angle, H.264/HEVC video), then replace `Sources/Resources/flash-step-motion.json` (macOS) and `windows/motions/flash-step-motion.json` (Windows, embedded into the exe at build time) and rebuild — no code changes needed.
- **Tuning without touching the data**: the amplitude / speed settings change how exaggerated and how fast the figure moves. The line and free-demo modes are **procedurally generated** (no motion capture); their formation and gait parameters live in `Dance.swift` (macOS) / `Choreo.cs` (Windows).

Adding a desktop motion mode: register it in macOS `Dance.swift` / Windows `Choreo.cs` (both platforms, keeping semantics aligned) — the dance-move menu in settings picks it up automatically.

Self-tests and diagnostics (run the self-test after any change):

```bash
./build/DeskHush --self-test        # macOS logic self-test
./build/DeskHush --dance-probe      # macOS live-state probe (also --open-probe, --pause-probe, ...)
DeskHush.exe --selftest <output-dir>   # Windows logic self-test (from the publish output)
```

## Privacy

No network requests, no telemetry, no accounts. Everything stays on your machine. See [PRIVACY.md](PRIVACY.md) for details.

## Third-party notices

No third-party components are bundled on either platform. See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

Enjoying DeskHush? A ⭐ means a lot! Questions, ideas, or just saying hi — feel free to open an [issue](../../issues).

## License

© 2026 Leanku. Licensed under [PolyForm Noncommercial 1.0.0](LICENSE): free to use, modify and share for personal and noncommercial purposes, keeping the attribution and license notice; **commercial use of any kind is not permitted** (including selling it, charging for copies, or bundling it into a paid product or service). For a commercial license, open an issue in this repository to contact the author.
