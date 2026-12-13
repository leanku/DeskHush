# Contributing to DeskHush

Thanks for your interest in contributing! This guide covers the conventions used in this repository.

## 1. Commit Convention (Conventional Commits 1.0)

### Format

```
<type>(<scope>): <subject>

[optional body: explain why, not what]

[optional footer: BREAKING CHANGE: / Refs: #issue]
```

### type (required, lowercase)

| type | meaning |
|------|---------|
| `feat` | new feature |
| `fix` | bug fix |
| `docs` | documentation only |
| `style` | formatting that does not affect logic |
| `refactor` | refactoring (no feature, no bug fix) |
| `perf` | performance improvement |
| `test` | tests / self-test coverage |
| `build` | build scripts, project files, dependencies |
| `ci` | CI configuration |
| `chore` | everything else that does not touch source or docs |
| `revert` | rollback (body must reference the reverted commit) |

### scope (recommended: platform / module)

`mac` / `win` / `docs` / `build`. Omit when a change spans both platforms.

### subject

- English preferred, imperative mood, no more than 50 characters, no trailing period
- Real examples from this repository:
  - `feat(mac): refined dance playback, tetris mode and tucked right-click forwarding`
  - `feat(win): port dance v2 semantics, tetris mode and common-desktop indexing`
  - `fix(win): WPF tray context menu and hotkey re-registration`
  - `docs: expand readme and privacy notes for v1.0.0`
  - `chore: ignore local publish output`

### Rules

1. **One commit does one thing.** Never mix formatting with logic changes.
2. Any commit that touches source code on either platform must pass the built-in self-test first (`--self-test`), and note the result in the body.
3. Behavior changes are documented **before** code: update the relevant docs in the same change, never let docs lag behind code.

## 2. Branches

| branch | purpose | naming |
|--------|---------|--------|
| `master` | stable line | — |
| feature branch | one feature per branch | `feature/short-name` |
| fix branch | bug fixes | `fix/short-description` |
| docs branch | large documentation rework | `docs/short-name` |

- Prefer fast-forward merges.
- Versions follow semver; a release merge to `master` is tagged (`v1.0.0`, `v1.1.0`, pre-release `v1.1.0-beta.1`).

## 3. Licensing & Third-Party Code

- This project is licensed under **PolyForm Noncommercial 1.0.0**, copyright Leanku. It is an independently developed work; DesktopDance is acknowledged as a design inspiration only, with no affiliation and no shared code.
- **Do not copy code from other projects into this one.** You may study publicly documented behavior and design ideas, but implementations must be original.
- Before importing any third-party code, verify its license is compatible with PolyForm Noncommercial 1.0.0, note the origin and license in the file header, and record it in the README acknowledgments.
- The project's standing principle is **zero third-party dependencies** (native frameworks only) — avoid introducing new ones.

## 4. Pre-Commit Checklist

- [ ] `--self-test` passes (for any source change on either platform)
- [ ] Docs are updated for any behavior change
- [ ] No new third-party dependencies introduced
- [ ] No local paths, machine names, or other sensitive information
