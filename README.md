**English** | [中文](README.zh-CN.md)

# DeskHush

**Press a key and your desktop goes quiet. Press it again and everything is back.**

`Ctrl+Option+H` lets a sheet of wallpaper fall over your desktop — every icon visually vanishes. Finder is untouched, no settings change, always reversible. Click the DeskHush icon in your Dock (or press `F4`) and a frosted-glass launcher drops down: your desktop files and all apps laid out in a clean grid — search, hit Return, done. Press `Esc` and everything is exactly as it was.

- 🧹 **Desktop tidying** — icons vanish visually; nothing is ever deleted, renamed or moved
- 🚪 **Entry lives in the Dock** — DeskHush sits in your Dock; one click summons the launcher
- ⌨️ **Keyboard-first** — fuzzy search (Chinese, full pinyin, initials), arrow keys, Return to launch
- 📄 **Files too** — desktop files, images and apps live together in one grid with QuickLook thumbnails
- 💻 **macOS + Windows**, source-available under the PolyForm Noncommercial License (no commercial use)

> Inspired by [DesktopDance](https://github.com/jiafufang63-cpu/DesktopDance), which makes your desktop icons *dance*. DeskHush does the opposite: it makes your desktop *quiet*. An independent, original project — no code is shared between the two.

## Usage

Requires macOS 14+ and the Xcode Command Line Tools. Build and run from source:

```bash
./build.sh && ./build/DeskHush
```

- `Ctrl+Option+H` tidy / restore the desktop
- `F4` or click the DeskHush Dock icon to summon the launcher
- In the launcher: just type to search, scroll / drag / click the page dots to flip pages, Return to launch, `Esc` to dismiss

## Windows

Requires Windows 10/11 (64-bit). No runtime installation needed — the release zip is fully self-contained:

1. Download `DeskHush-publish-*.zip` from Releases and extract it anywhere
2. Run `DeskHush.exe` — it lives in the system tray
3. Pin it to the taskbar if you like: right-click `DeskHush.exe` → **Pin to taskbar** (clicking the pinned icon while running toggles the launcher, just like the tray icon)

**SmartScreen note**: the binary is not code-signed yet. If Windows SmartScreen shows "Windows protected your PC", click **More info → Run anyway**. The app is source-available — you can also build it yourself:

```bash
dotnet build windows/DeskHush.csproj -c Release
```

Features:

- `Ctrl+Alt+H` tidy / restore the desktop — a wallpaper overlay hides the icons, regular windows stay untouched
- `Ctrl+Alt+Space` or the tray icon to summon the launcher (second launch = toggle, safe to pin & click)
- Type to search apps and files by name; Return to launch
- **Five layouts** for the launcher: grid / honeycomb / ring / shelf / sphere, with transition effects and three icon sizes
- **Desktop pinning layer**: pinned apps & desktop files float on the tidy overlay (optional motion effects: idle breathing + cursor disturbance)
- Tray icon with settings (display mode, layouts, dimming, autostart); right-click the desktop still works while tucked

## Privacy

No network requests, no telemetry, no accounts. Everything stays on your machine. See [PRIVACY.md](PRIVACY.md) for details.

## Third-party notices

No third-party components are bundled on either platform. See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## License

© 2026 Leanku. Licensed under [PolyForm Noncommercial 1.0.0](LICENSE): free to use, modify and share for personal and noncommercial purposes, keeping the attribution and license notice; **commercial use of any kind is not permitted** (including selling it, charging for copies, or bundling it into a paid product or service). For a commercial license, open an issue in this repository to contact the author.
