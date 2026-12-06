# DeskHush 贡献指南

## 1. 提交规范（Conventional Commits 1.0）

### 格式

```
<type>(<scope>): <subject>

[可选 body：解释为什么改，而不是改了什么]

[可选 footer：BREAKING CHANGE: / Refs: #issue]
```

### type（必填，小写）

| type | 含义 |
|------|------|
| `feat` | 新功能 |
| `fix` | 缺陷修复 |
| `docs` | 文档（含 PRD / tech-design 更新） |
| `style` | 不影响逻辑的格式调整 |
| `refactor` | 重构（不加功能不修 bug） |
| `perf` | 性能优化 |
| `test` | 测试 / SelfTest 相关 |
| `build` | 构建脚本、工程文件、依赖 |
| `ci` | CI 配置 |
| `chore` | 杂项（不改动源码与文档的其他事务） |
| `revert` | 回滚（body 注明回滚哪个提交） |

### scope（建议填，平台/模块）

`mac` / `win` / `docs` / `build`，跨两端时不填。

### subject

- 中文或英文均可，祈使语气，不超过 50 字，结尾不加句号
- 示例（与里程碑对应）：
  - `feat(mac): 全屏覆盖窗出现/消失与禅模式切换`
  - `feat(mac): AppIndex 枚举与图标缓存`
  - `fix(win): 过滤开始菜单卸载器快捷方式`
  - `docs: 更新 PRD 多屏分工与热键决策`
  - `build(mac): SwiftPM 工程与 release 脚本`

### 其他规则

1. **一次提交只做一件事**；不把格式化和逻辑改动混在同一提交。
2. 里程碑收尾提交（M0/M1/M2…完成时）必须先跑通 `--self-test` 再提交，body 注明自检结果。
3. 涉及 PRD / tech-design 行为变更的改动，须同步更新 `internal/` 内对应文档并在其**独立 git 仓库**提交（与主仓库不同库）；同一工作单元内完成，不允许代码先行、文档滞后跨天。

## 2. 分支规范

| 分支 | 用途 | 命名 |
|------|------|------|
| `main` | 稳定线，每个里程碑收尾合并 | — |
| 功能分支 | 一个里程碑/一个功能一条 | `feature/m0-panel`、`feature/honeycomb-layout` |
| 修复分支 | bug 修复 | `fix/win-blur-flicker` |
| 文档分支 | 大规模文档改动 | `docs/prd-v1.1` |

- 合并用 fast-forward 优先；里程碑合并到 `main` 时打 tag。
- tag 命名遵循语义化版本：`v1.0.0`、`v1.1.0`（预发布 `v1.1.0-beta.1`）。

## 3. 代码引入与协议注意

- 本项目 LICENSE 为 **MIT**，版权人 Leanku，是**独立开发的作品**；与 DesktopDance 仅存在"灵感参考"关系，作者无任何关联。
- **禁止从 DesktopDance 复制任何代码**：其采用 PolyForm Noncommercial 1.0.0（非商业许可），与本项目 MIT 分发不兼容。可以参考的是它公开文档描述的**行为与设计思想**（覆盖层方案、小模块组织等），实现一律原创。
- 引入**任何第三方**代码前需确认其协议与 MIT 兼容（GPL/AGPL 系列、Noncommercial 系列均不可），并在文件头注明出处与协议。
- 所有外部参考在 PRD 的"灵感致敬"章节登记，不遗漏。

## 4. 提交前自检清单

- [ ] `--self-test` 通过（涉及两端任一代码改动时）
- [ ] PRD 行为有变的，文档已同步
- [ ] 不引入新的第三方依赖（本项目原则：零依赖原生）
- [ ] 不包含用户敏感路径、机器名等本地信息
