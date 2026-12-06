# DeskHush 文件与目录规范

> 配套：提交规范见 [../CONTRIBUTING.md](../CONTRIBUTING.md)，代码规范见 [code-style.md](code-style.md)。
>
> **本文档属内部文档**（随 `internal/` 独立仓库管理，不入公开库）。

## 0. 公开与内部的文档分流

| 目录 | 内容 | 版本管理 |
|------|------|----------|
| `docs/` | **公开文档**：用户指南、FAQ、发布说明、截图 | 主仓库，随开源发布 |
| `internal/` | **内部文档**：PRD、技术设计、代码/文件规范 | 独立本地 git 仓库，主仓库 .gitignore 排除，永不公开 |

- 内部文档改动在 `internal/` 仓库内提交；代码与内部文档不在同一提交（不同仓库），但属同一工作单元时须同日完成，不允许代码先行、文档滞后跨天。
- `docs/` 中任何公开文档不得泄露内部决策细节（里程碑人日、竞品对比等）。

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
├── windows/                # Windows 端（独立目录，含 csproj 与 src/）
│   ├── DeskHush.csproj
│   ├── app.manifest
│   └── src/                # C# 源码（PascalCase，一个模块一个文件）
│       ├── Program.cs
│       ├── Overlay.cs
│       └── ...
├── assets/                 # 双端共用的图标源文件（svg/icns/ico 源）
├── Localization/           # 文案本地化资源
├── docs/                   # 公开文档（小写连字符）：用户指南/发布说明等，随开源发布
│   └── img/                # 公开文档配图，kebab-case：m0-panel-mac.png
├── internal/               # 内部文档：PRD/技术设计/规范，独立 git 仓库，永不公开
│   ├── prd.md
│   ├── tech-design.md
│   ├── code-style.md
│   └── file-conventions.md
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
- 公开文档进 `docs/`，内部文档进 `internal/`（各自仓库提交）；两个 README 是唯一允许在根目录的大文档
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
