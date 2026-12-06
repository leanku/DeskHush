# DeskHush 代码规范

> 通用约束由根目录 `.editorconfig` 强制（UTF-8、LF、4 空格、文件末尾换行）。本文记录工具管不到的部分。

## 1. 通用原则（两端一致）

1. **零第三方依赖**：不引入任何包管理器依赖；需要的能力用平台原生 API 实现。
2. **一个模块一个文件**：文件名与主类型同名（对齐 DesktopDance 的 `Panel.swift` / `AppIndex.swift` 组织方式）。新增逻辑优先找现有模块落位，超过 300 行的文件允许按职责拆分，拆出的文件名保持 PascalCase。
3. **术语表**：两端同构概念必须用同一英文命名（见 tech-design §4）：`AppEntry`、`LayoutMode`、`TransitionEffect`、`HushView`、`State { normal ⇄ hushed }`。不造同义新词。
4. **魔法数字不留**：动画时长、图标尺寸、缓存上限一律提为常量并注释单位与来由。
5. **注释用中文 `///`**，解释"为什么"，不逐行翻译代码。

## 2. Swift（macOS 端，Swift 5.x，对齐 DesktopDance 风格）

### 格式

- 4 空格缩进，左花括号不换行（与 DesktopDance 现有代码一致）
- 单表达式函数允许写在一行：`func lerp(_ a: F, _ b: F, _ t: F) -> F { a + (b - a) * t }`

### 命名

| 对象 | 规则 | 示例 |
|------|------|------|
| 类型 / 协议 | UpperCamelCase | `PanelController`、`LayoutEngine` |
| 函数 / 变量 | camelCase | `desktopEntries()`、`hushView` |
| 常量 | `static let` + camelCase | `IconCache.maxEntries` |
| 全局缩写别名 | 仅限高频，集中定义在 Util.swift | `typealias F = CGFloat` |

### 健壮性

- 禁止 `!` 强制解包与 `try!`；可预期失败用 `guard let` + 注释说明失败时可接受的降级行为
- `@inline(__always)` 仅用于热路径小函数（对齐 DesktopDance 用法），不滥用
- 主线程只做 UI；扫描/缓存 IO 一律后台队列

### 平台注意（对应 tech-design）

- 覆盖窗必须设置 `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]` 与 `ignoresCycle`（不抢 `Cmd+Tab`）
- P/Invoke 类原生声明集中在使用它的模块内，不设公共 Native 池

## 3. C#（Windows 端，.NET，WPF）

### 格式

- 4 空格缩进；命名空间 `DeskHush`（不建子命名空间，模块靠文件划分）

### 命名

| 对象 | 规则 | 示例 |
|------|------|------|
| 类 / 结构 / 枚举 | PascalCase | `Overlay`、`AppIndex` |
| 公共成员 | PascalCase | `AppIndex.Entries` |
| 私有字段 | `_camelCase` | `_iconCache` |
| P/Invoke 声明 | 就近放在使用的类内 | `HotKeys.cs` 内 `RegisterHotKey` |

### 健壮性

- Win32 调用必须检查返回值，失败时记录到 `SelfTest` 日志路径而非静默吞掉
- `async void` 只允许事件处理器；其余用 `async Task`
- 文件 IO 与枚举放后台线程（`Task.Run`），UI 线程零阻塞

## 4. 配置与数据文件

- `settings.json` / `usage.json` / 图标缓存索引：字段一律 camelCase，键名两端一致
- 版本字段：每个 JSON 顶层带 `"schemaVersion"`，向后兼容优先于迁移脚本
- 落盘路径只允许两处：`~/Library/Application Support/DeskHush/`（Mac）、`%AppData%\DeskHush\`（Win）

## 5. 文档内代码约定

- PRD / tech-design 中的伪代码用 Swift 语法书写（作为两端对照基准），标注"两端同构"
