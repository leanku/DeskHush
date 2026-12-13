# 隐私说明 / Privacy

**中文**

「DeskHush」不收集、不保存、不上传你的任何数据。

- **不联网。** 程序里没有任何联网的代码，不包含广告或统计。双端（Windows / Mac）都不会发出网络请求。
- **桌面文件：** 只向系统要桌面上文件的名字和图标（和访达 / 资源管理器里显示的一样，图片、PDF 等会是一张内容缩略图），用来画会动的副本（跳舞 / 贪吃蛇等桌面动效）。程序自己不读取、不保存文件内容，不会移动、改名或删除任何文件。
- **应用列表：** 启动台需要列出你电脑上安装的应用。程序只读取应用的名称和图标（Mac 读取「应用程序」文件夹，Windows 读取开始菜单），不会执行或修改任何应用。
- **保存在你电脑上的东西：**
  - **Windows：** 设置与桌面钉选数据在 `%AppData%\DeskHush\`（`settings.json`、`desktop.json`）；启动索引与应用图标缓存、崩溃日志在 `%LocalAppData%\DeskHush\`（`index.json`、`icons\`、`crash.log`）。崩溃日志里可能包含文件路径（通常带电脑用户名）。开机自启动开关使用注册表 `HKCU\...\Run`（仅写自身路径）。
  - **Mac：** 设置存在标准的 `~/Library/Preferences/com.leanku.DeskHush.plist`。里面会有桌面图标和应用的名字。它们只在你的电脑上，删掉对应文件即可清除。
- **权限（Mac）：**
  - **「桌面」文件夹：** 程序可能请求访问。可以拒绝，拒绝后桌面动效会缺失，其余功能不受影响。
  - **屏幕录制：** 用于抓取桌面图标的画面来绘制桌面动效。可以拒绝，拒绝后桌面动效里没有图标，其余功能不受影响。抓取的画面只在内存中用于绘制，不保存、不上传。
  - **辅助功能（可选）：** 两个可选功能用到——收拢态桌面右键转发（把点击转发给 Finder 弹出原生桌面菜单）和贪吃蛇/俄罗斯方块的键盘接管。未授权时这些功能静默跳过，其余功能不受影响。
  - 不会申请麦克风或摄像头。Windows 版不会弹任何权限询问。

有问题可以在本仓库提 issue。

---

**English**

DeskHush does not collect, store or upload any of your data.

- **No network access.** The app contains no networking code, no ads and no analytics. Neither the Windows nor the Mac build makes any network request.
- **Desktop files:** it asks the system only for the names and icons of the files on your desktop (the same ones Finder / File Explorer shows; for images, PDFs and the like that is a small preview), to draw animated copies (the dance / snake desktop effects). The app itself never reads or stores file contents and never moves, renames or deletes anything.
- **App list:** the launcher needs to list the apps installed on your computer. It only reads app names and icons (from the Applications folder on Mac, the Start menu on Windows); it never executes or modifies any app.
- **What is stored on your computer:**
  - **Windows:** settings and desktop-pinning data in `%AppData%\DeskHush\` (`settings.json`, `desktop.json`); the launcher index with icon cache and the crash log in `%LocalAppData%\DeskHush\` (`index.json`, `icons\`, `crash.log`). The crash log may contain file paths, which usually include your Windows user name. The autostart toggle writes only its own path to the `HKCU\...\Run` registry key.
  - **Mac:** settings live in the standard `~/Library/Preferences/com.leanku.DeskHush.plist`. They include the names of your desktop icons and apps. These stay on your computer; delete the file to remove them.
- **Permissions (Mac):**
  - **Desktop folder:** the app may ask to access it. You can decline; the desktop effects are missing but everything else keeps working.
  - **Screen recording:** used to capture the appearance of your desktop icons for the desktop effects. You can decline; the desktop effects then show no icons, everything else keeps working. Captured frames live only in memory for drawing — never saved or uploaded.
  - **Accessibility (optional):** needed by two optional features — forwarding desktop right-clicks to Finder while tucked (so the native desktop menu appears) and the keyboard takeover for the snake / tetris modes. Without it those features are silently skipped; everything else keeps working.
  - It never asks for the microphone or the camera. The Windows version shows no permission prompts.

Questions are welcome as issues in this repository.
