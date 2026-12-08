# Contributing to Aexus Reader

感谢你关注并参与 **Aexus Reader**！无论你是报告 Bug、提出功能建议、完善文档还是提交代码 PR，我们都非常欢迎。

Thank you for your interest in contributing to **Aexus Reader**! Bug reports, feature proposals, documentation improvements, and pull requests are all welcome.

---

## Development Environment

- **macOS 14.0+** (Apple Silicon recommended)
- **Xcode 26+ / Swift 6.2+** (targets macOS 14.0+ runtime)
- **Python 3** (used by packaging & DMG scripts)

## Quick Dev Workflow

```bash
# 1. Clone the repository
git clone https://github.com/Daijunfan/Aexus-Reader.git
cd Aexus-Reader

# 2. Build all targets (GUI app + multicall CLI + mind-map CLI)
swift build

# 3. Run the full headless test suite (never steals window focus or touches your personal library)
AEXUS_HEADLESS_TEST=1 AEXUS_CLI_BIN="$PWD/.build/debug/aexus-reader" swift test

# 4. Build and install Reader.app into /Applications (optional)
./Scripts/package_app.sh

# 5. Build a distributable macOS DMG installer
./Scripts/build_dmg.sh
```

## Module Overview

| Target | Responsibility |
| --- | --- |
| `AexusCore` | Domain models, SQLite WAL + FTS5 storage, repositories, preferences, IPC contracts |
| `ReaderEngine` | PDF / EPUB / Media / Office / Markdown rendering, ink layers, extended notes, page folding |
| `MindMapEngine` | Study-set mind-map coordination, layout bridge, outline & cross-links |
| `MindMapCore` / `MindMapCodec` / `MindMapCanvas` / `MindMapUI` | Native multi-skeleton workbook engine, AppKit canvas, Live Code (Markdown / Mermaid), presentation |
| `ReviewEngine` | FSRS v5 & SM-2 schedulers, cloze cards, Anki `.apkg` / Markdown / PDF / OPKG exporters |
| `AexusUI` | Main library shell, study split workspace, toolbars, themes, drawers & sheets |
| `AexusCLI` | Unified `aexus-reader` CLI parser, formatters & command orchestration |
| `AexusApp` | macOS application lifecycle, multicall entry (`Reader` / `aexus-reader`) & live IPC |

## Pull Request Guidelines

1. Keep changes focused and original — **do not** include any third-party commercial assets, personal library databases, or absolute local paths (`/Users/...`).
2. Run `AEXUS_HEADLESS_TEST=1 AEXUS_CLI_BIN="$PWD/.build/debug/aexus-reader" swift test` and ensure all tests pass before opening a PR.
3. For UI or rendering changes, include before/after screenshots captured against demo/synthetic data.
4. Keep bilingual strings (`zh_CN` & `en`) consistent whenever adding new user-facing controls.

## Code of Conduct

Be respectful, constructive, and collaborative in all issues, discussions, and code reviews.
