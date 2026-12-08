**English** | [中文](README.zh-CN.md)

# DeskHush

**Press a key and your desktop goes quiet. Press it again and everything is back.**

`Ctrl+Option+H` lets a sheet of wallpaper fall over your desktop — every icon visually vanishes. Finder is untouched, no settings change, always reversible. Click the DeskHush icon in your Dock (or press `F4`) and a frosted-glass launcher drops down: your desktop files and all apps laid out in a clean grid — search, hit Return, done. Press `Esc` and everything is exactly as it was.

- 🧹 **Desktop tidying** — icons vanish visually; nothing is ever deleted, renamed or moved
- 🚪 **Entry lives in the Dock** — DeskHush sits in your Dock; one click summons the launcher
- ⌨️ **Keyboard-first** — fuzzy search (Chinese, full pinyin, initials), arrow keys, Return to launch
- 📄 **Files too** — desktop files, images and apps live together in one grid with QuickLook thumbnails
- 💻 **macOS + Windows** (Windows in development), open source under MIT

> Inspired by [DesktopDance](https://github.com/jiafufang63-cpu/DesktopDance), which makes your desktop icons *dance*. DeskHush does the opposite: it makes your desktop *quiet*. An independent, original project — no code is shared between the two.

## Usage

Requires macOS 14+ and the Xcode Command Line Tools. Build and run from source:

```bash
./build.sh && ./build/DeskHush
```

- `Ctrl+Option+H` tidy / restore the desktop
- `F4` or click the DeskHush Dock icon to summon the launcher
- In the launcher: just type to search, scroll / drag / click the page dots to flip pages, Return to launch, `Esc` to dismiss

## Privacy

No network requests, no telemetry, no accounts. Everything stays on your machine.

## License

[MIT](LICENSE) · Leanku
