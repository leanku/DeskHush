[English](README.md) | **中文**

# DeskHush · 桌面收拢启动台，让桌面安静下来

**按一下热键，桌面"收"起来；再按一下，一切原样回来。**

按 `Ctrl+Option+H`，一块壁纸轻轻落下，桌面上所有图标"消失"——Finder 不动、设置不改，随时可逆。点程序坞里的 DeskHush 图标（或按 `F4`），一个毛玻璃启动台落下：桌面文件和所有应用排成整齐的网格，搜一下、回车即启动。按 `Esc`，一切回到原样。

- **桌面收拢** —— 默认桌面图标视觉上全部消失，收到启动台，不删、不改名、不移动任何文件
- **启动台效果可选** —— DeskHush 常驻程序坞，点一下就弹出启动台，启动台效果有多种排列方式可选
- **文件也进启动台** —— 桌面上的文件、图片和应用排在一起，QuickLook 缩略图
- **桌面也能玩起来** —— 收拢的壁纸可以是活的：图标可以静态排列，也会跳舞，也能玩贪吃蛇、俄罗斯方块
- **Mac 和 Windows 双端**，采用 PolyForm Noncommercial 源码开放协议（禁止商用）

> 灵感致敬 [DesktopDance](https://github.com/jiafufang63-cpu/DesktopDance)（它让桌面图标*跳舞*）。DeskHush 反其道而行：让桌面*安静下来*。独立原创项目，两者不共享任何代码。

觉得还不错？点个 Star ⭐ 支持一下吧！有问题、建议或者只是想打个招呼，欢迎提

## 下载

到本仓库的 [Releases](../../releases) 页面下载对应平台的压缩包，解压即用，不用注册、不用登录。

- **Mac** 需要 macOS 14.2 或更新。查看方法：点屏幕左上角的苹果图标 →「关于本机」。
- **Windows** 需要 64 位的 Windows 10 或 Windows 11。发布 zip 完全自包含（约 55 MB），**不用**另外安装 .NET 或任何运行库。

> Mac 包是 ad-hoc 签名（没有向苹果付费的开发者签名），第一次打开会弹「无法打开，因为无法确认开发者」——这是苹果对所有未签名软件的正常提示。点「完成」（**不要点「移到废纸篓」**），然后到 系统设置 → 隐私与安全性 → 安全性，点「仍要打开」。只有第一次需要这样。

## Mac：怎么用

1. 从 Releases 下载 `DeskHush-mac-*.zip`，双击解压，得到 `DeskHush.app`
2. 双击 `DeskHush.app` 打开（第一次会弹「无法确认开发者」，按上面「下载」里的说明点「仍要打开」）
3. 把它拖进「应用程序」文件夹，它常驻程序坞——以后点程序坞里的 DeskHush 图标就能呼出启动台

日常操作（热键均可在设置里自定义）：

- `Ctrl+Option+H` 收拢 / 还原桌面
- `F4` 或点程序坞里的 DeskHush 图标，呼出 / 收起启动台；启动台里直接打字搜索，回车启动，`Esc` 收起
- 已在运行时再启动一次 = 呼出 / 收起启动台，不会多开
- 菜单栏的 DeskHush 图标：启动台、收拢、设置、退出

**可选权限——收拢时桌面右键**：收拢状态下右键桌面会把点击转发给 Finder，让原生桌面菜单照常弹出。这需要**辅助功能**权限（系统设置 → 隐私与安全性 → 辅助功能 → 添加 DeskHush）。未授权时转发会静默跳过，其余功能不受影响。

## Windows：怎么用

需要 Windows 10/11（64 位）。

1. 从 Releases 下载 `DeskHush-win-*.zip`，解压到任意目录（免安装，删掉文件夹即卸载）
2. 运行 `DeskHush.exe`——程序常驻系统托盘
3. 可固定到任务栏：右键 `DeskHush.exe` → **固定到任务栏**（已运行时点击任务栏图标 = 呼出/收起启动台，与托盘左键一致）

日常操作（热键均可在设置里自定义）：

- `Ctrl+Alt+H` 收拢 / 还原桌面
- `Ctrl+Alt+Space` 或点托盘图标，呼出 / 收起启动台；直接打字搜索，回车启动
- 已在运行时再启动一次 = 呼出 / 收起启动台，不会多开

> **SmartScreen 提示**：程序尚未做代码签名，首次运行可能弹「Windows 已保护你的电脑」——点 **更多信息 → 仍要运行** 即可，只有第一次需要。个别杀毒软件对未签名的新程序也可能报警，不放心可以自己从源码构建（见文末）。

## 设置

双端设置都**即改即存**，不用重启；界面语言支持跟随系统 / 中文 / English。

| 设置 | 作用 |
| --- | --- |
| 收拢 / 呼出热键 | 两组热键均可录制改绑 |
| 桌面呈现方式 | 收拢后图标做什么：静态排列（默认）/ 跳舞 / 游戏 |
| 幅度 / 速度 / 图标数量 | 桌面动效的摆动大小、节奏快慢、上场图标个数 |
| 图标名称标签 | 图标下方带不带名字；静态排列与跳舞 / 游戏**分开**控制（录视频建议关掉，画面更干净） |
| 启动台排列与图标大小 | 排列方式（网格 / 蜂窝 / 圆环 / 搁架 / 星球）与三档图标大小 |
| 默认收起（Mac） | 启动 DeskHush 时自动收拢桌面 |
| 开机自启（Windows） | 写注册表 `HKCU\...\Run`（只写自身路径），开机桌面直接是收好的 |
| 背景压暗（Windows） | 收拢壁纸的压暗程度 |
| 菜单栏常驻（Mac） | 菜单栏图标显示 / 隐藏 |
| 隐藏无桌面快捷方式的应用（Windows） | 启动台里只显示在桌面有快捷方式的应用 |
| 界面语言 | 跟随系统 / 中文 / English |

## 常见问题

**它会弄乱或删掉我桌面上的东西吗？**
不会。收拢只是在桌面上方盖一层壁纸、只改变了显示，你真实的文件一直待在原地。就算程序崩溃、电脑死机，重新开机后桌面也是原样。

**收拢后在桌面右键没反应（Mac）？**
需要辅助功能权限：系统设置 → 隐私与安全性 → 辅助功能 → 添加 DeskHush。没授权时这个转发会静默跳过，其余功能不受影响。

**换了新包之后，之前给过的权限又要重新给（Mac）？**
正常现象。自构建的 app 是 ad-hoc 签名，macOS 把权限绑在"某一次构建"上：重新构建或换了包，系统会把屏幕录制、辅助功能等权限再问一遍。

**Windows 上桌面图标少了几个？**
v1.0.0 起已把公用桌面（`C:\Users\Public\Desktop`，很多安装器把快捷方式写在这里）并入索引并去重。如果开了「隐藏无桌面快捷方式的应用」，没有桌面快捷方式的应用会被隐藏，关掉这个开关即可。

**怎么删掉它？**
Mac：把 `DeskHush.app` 拖进废纸篓。Windows：删掉 `DeskHush.exe`。它不会在电脑里安装别的东西，只会留下很小的设置和缓存文件（位置见[隐私说明](PRIVACY.md)），删掉即彻底清除。

## 实测环境

| 平台 | 环境 | 状态 |
|------|------|------|
| macOS 14.2+ | Intel 处理器的 MacBook | ✅ 实测通过 |
| Windows 11 (64-bit) | Intel 处理器的电脑 | ✅ 实测通过 |
| macOS 14.2+ | M 系列 Mac（Apple Silicon） | ⚠️ 未实测 |

Mac 安装包内置 Apple Silicon 原生支持（universal2 通用二进制），M 系列 Mac 理论上开箱即用、无需 Rosetta。但我手上没有 M 系列的机器，这部分**未经真机验证**——如果你用 M 系列 Mac，欢迎试用并[反馈结果](../../issues)，遇到问题我会第一时间跟进。

## 它怎么保证桌面不出事

程序**从不移动、隐藏、改名或删除任何真实图标，也不改任何 Finder / 资源管理器或系统设置**。它做的只有一件事：在桌面图标层正上方开一个属于自己的窗口，铺一层壁纸把真实图标盖住，再在里面画图标的副本。

- 这个窗口只活在本进程里。正常退出、崩溃、强制结束、断电重启——只要进程没了，窗口就没了，真实桌面原样露出来。没有任何需要"恢复"的东西留在系统里。
- Mac 上的收拢态右键转发（弹 Finder 原生菜单）只是把点击转交给 Finder，不代它做任何事；图标上的右键菜单（钉选等）是 DeskHush 自己的，两者互不干扰。
- 单实例保护（Mac 检测 + 唤醒 / Windows 命名互斥）：第二个实例只负责唤醒已有实例，不会开出第二份面板和引擎。

## 出问题时

**Windows：**
- 崩溃日志在 `%LocalAppData%\DeskHush\crash.log`（只记录程序自己做了什么，可能包含文件路径，公开前可先抹掉用户名）
- 设置与钉选数据在 `%AppData%\DeskHush\`（`settings.json`、`desktop.json`），删掉即恢复默认；索引与图标缓存在 `%LocalAppData%\DeskHush\`（`index.json`、`icons\`）

**Mac：**
- 设置存在标准的 `~/Library/Preferences/com.leanku.DeskHush.plist`，删掉即恢复默认

## 从源码构建

**Mac**：只需要 Xcode 命令行工具（`xcode-select --install`），不需要完整 Xcode：

```bash
./build.sh          # 产出 build/DeskHush.app（分发用）+ build/DeskHush（终端诊断直跑用）
./build/DeskHush --self-test   # 逻辑自检，期望末行 SELF-TEST PASS
```

> `build/DeskHush` 是不带扩展名的裸二进制，Finder 双击会被终端打开（系统对 Unix 可执行文件的默认行为）——它是给终端跑诊断用的，日常使用请认准 `build/DeskHush.app`。

**Windows**：需要 .NET 8 SDK。开发构建：

```bash
dotnet build windows/DeskHush.csproj -c Release
```

打可以发给别人的自包含单文件 exe（不需要 .NET 环境就能跑）：

```bash
cd windows
dotnet publish DeskHush.csproj -c Release -r win-x64 --self-contained true \
  -p:PublishSingleFile=true -p:DebugType=none -p:DebugSymbols=false
# 产物 ≈ 60 MB；几百 KB 说明忘了 --self-contained，是个错包
```

## 怎么改

**设置与热键改动**在设置界面里就能完成，不用动代码。想改行为本身的话，双端代码是对称的：

| 想改什么 | Mac（`Sources/`） | Windows（`windows/src/`） |
| --- | --- | --- |
| 启动台布局、翻页 | [Layout.swift](Sources/Layout.swift) | [Layouts.cs](windows/src/Layouts.cs) |
| 桌面动效舞步 | [Dance.swift](Sources/Dance.swift)、[DanceClip.swift](Sources/DanceClip.swift) | [Choreo.cs](windows/src/Choreo.cs)、[MotionClip.cs](windows/src/MotionClip.cs) |
| 贪吃蛇 | [SnakeGame.swift](Sources/SnakeGame.swift) | [SnakeGame.cs](windows/src/SnakeGame.cs) |
| 俄罗斯方块 | [TetrisGame.swift](Sources/TetrisGame.swift) | [TetrisGame.cs](windows/src/TetrisGame.cs) |
| 桌面收拢、壁纸遮罩 | [Tidy.swift](Sources/Tidy.swift) | [Wallpaper.cs](windows/src/Wallpaper.cs)、[Overlay.cs](windows/src/Overlay.cs) |
| 应用与文件索引、搜索 | [AppIndex.swift](Sources/AppIndex.swift)、[Search.swift](Sources/Search.swift) | [AppIndex.cs](windows/src/AppIndex.cs)、[LauncherModel.cs](windows/src/LauncherModel.cs) |
| 设置项 | [Settings.swift](Sources/Settings.swift) | [Settings.cs](windows/src/Settings.cs) |
| 面板与窗口 | [Panel.swift](Sources/Panel.swift)、[main.swift](Sources/main.swift) | [Program.cs](windows/src/Program.cs)、[LauncherView.cs](windows/src/LauncherView.cs)、[SettingsWindow.cs](windows/src/SettingsWindow.cs) |

**跳舞动作**：**动作捕捉**——用 macOS 自带的人体姿态识别从一段真人视频里逐帧提取 17 个关节的位置（鼻、颈、双肩 / 肘 / 腕、髋、膝、踝、耳），存成 [flash-step-motion.json](Sources/Resources/flash-step-motion.json)（302 帧 / 10 秒 @30fps），小人照着这份数据动，循环回放。加载时程序自动补洞、平滑、身高归一化；文件缺失或损坏时**回落程序化步态**，不会崩。

- 这个文件里**只有关节坐标**（身高为单位），不含任何视频画面；识别不到的低置信度帧由程序按洞补齐。
- **换动作**：用兼容格式的提取工具（如 DesktopDance 的 `--extract-pose`，单人、全身入镜、单机位，视频 H.264/HEVC）从新视频提取出 `*-motion.json`，替换 `Sources/Resources/flash-step-motion.json`（Mac）和 `windows/motions/flash-step-motion.json`（Windows，构建时内嵌进 exe），重新构建即可，不用改代码。
- **不改数据也能调**：设置里的幅度 / 速度改变小人动作的夸张程度与节奏。列队、自由演示两个模式是**程序化生成**的（不走动作捕捉），队形与步态参数在 `Dance.swift`（Mac）/ `Choreo.cs`（Windows）。

新增桌面动效模式：在 Mac `Dance.swift` / Windows `Choreo.cs` 里注册（两端都要加，语义保持对齐），设置里的舞动作菜单会自动多一项。

自检与诊断（改完先跑自检）：

```bash
./build/DeskHush --self-test        # Mac 逻辑自检
./build/DeskHush --dance-probe      # Mac 真实运行态探针（还有 --open-probe、--pause-probe 等）
windows 产物下运行 DeskHush.exe --selftest 输出目录   # Windows 逻辑自检
```

## 隐私

不联网、不收集数据、无账号。所有数据只存在你电脑本地。详见 [PRIVACY.md](PRIVACY.md)。

## 第三方组件声明

双端均未打包任何第三方组件。详见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。

觉得还不错？点个 Star ⭐ 支持一下吧！有问题、建议或者只是想打个招呼，欢迎提 [issue](../../issues)。

## 协议

© 2026 Leanku。基于 [PolyForm Noncommercial 1.0.0](LICENSE) 授权：允许个人与非商业目的自由使用、修改和分享（须保留署名与协议声明）；**禁止任何形式的商业用途**（包括出售、收费分发或捆绑进付费产品/服务）。需要商业授权请在本仓库提 issue 联系作者。
