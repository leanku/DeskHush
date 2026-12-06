# DeskHush 文件与目录规范

> 配套：提交规范见 [CONTRIBUTING.md](../CONTRIBUTING.md)，代码规范见 [code-style.md](code-style.md)。

## 1. 目录结构（目标态）

```
DeskHush/
├── README.md               # 英文为主（M1 收尾时创建）
├── README.zh-CN.md         # 中文版（与 README.md 同步维护）
├── LICENSE                 # MIT（已就位）
├── CONTRIBUTING.md         # 提交规范（已就位）
├── .gitignore              # 已就位
├── .editorconfig           # 已就位
├── build.sh                # Mac 构建脚本（M0 引入）
├── release.sh              # 双端发布打包脚本（M2 引入）
├── Package.swift           # Mac SwiftPM 工程（M0 引入）
├── Sources/                # Mac 源码（Swift，文件名 = 模块名，PascalCase）
│   ├── main.swift
│   ├── Panel.swift
│   ├── HotKeys.swift
│   ├── AppIndex.swift
│   ├── Layout.swift
│   ├── Effects.swift
│   ├── Search.swift
│   ├── Settings.swift
│   └── SelfTest.swift
├── windows/                # Windows 端（对齐 DesktopDance 的 windows/ 布局）
│   ├── DeskHush.csproj
│   ├── app.manifest
│   └── src/                # C# 源码（PascalCase，一个模块一个文件）
│       ├── Program.cs
│       ├── Overlay.cs
│       └── ...
├── assets/                 # 双端共用的图标源文件（svg/icns/ico 源）
├── Localization/           # 文案本地化资源
├── docs/                   # 文档与小写连字符命名（唯一允许的文档目录）
│   ├── prd.md
│   ├── tech-design.md
│   ├── code-style.md
│   ├── file-conventions.md
│   └── img/                # 文档配图，kebab-case：m0-panel-mac.png
└── tools/                  # 开发辅助脚本（自检辅助、缓存清理等）
```

## 2. 命名规则汇总

| 对象 | 规则 | 示例 |
|------|------|------|
| docs/ 文档 | 小写连字符 kebab-case | `release-checklist.md` |
| Swift 文件 | UpperCamelCase，与模块同名 | `AppIndex.swift` |
| C# 文件 | UpperCamelCase，与主类同名 | `Overlay.cs` |
| 文档配图 | kebab-case，放 `docs/img/` | `honeycomb-layout.png` |
| 分支 | 见 CONTRIBUTING §2 | `feature/m0-panel` |
| tag | `v<semver>` | `v1.0.0` |
| 构建产物 | 一律 `build/` 目录，不入库 | `build/DeskHush.app` |

## 3. 根目录纪律

- 根目录**只放**社区标准文件 + 工程入口文件（Package.swift / csproj / 构建脚本），不放自创命名的散文档
- 新文档一律进 `docs/`；两个 README 是唯一允许在根目录的大文档
- 任何新文档必须在 README 或所属文档中挂上链接，不允许孤儿文档

## 4. 不入库内容（.gitignore 已覆盖）

- 系统噪音：`.DS_Store`、`Thumbs.db`
- 构建产物：`build/`、`.build/`、`DerivedData/`、`bin/`、`obj/`
- IDE 私有：`.idea/`、`.vs/`、`*.xcscheme_*`、`xcuserdata/`
- 本地工作数据：`.workbuddy/`（WorkBuddy 项目记忆，仅本机）
- 临时与缓存：`*.log`、`*.swp`、`dist/`

## 5. 资源文件规范

- 图标源文件放 `assets/`（svg 为源，导出 icns/ico 产物进 `build/`，不入库）
- 本地化文案进 `Localization/`，键名 camelCase，中英文文件成对提交
- 音频/演示 gif 等大文件放 `docs/img/`，单个文件超过 2MB 需在提交 body 说明必要性
