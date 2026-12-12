# Contributing to Aexus Reader

感谢你关注并参与 **Aexus Reader**！无论你是报告 Bug、提出功能建议、完善文档还是提交代码 PR，我们都非常欢迎。

Thank you for your interest in contributing to **Aexus Reader**! Bug reports, feature proposals, documentation improvements, and pull requests are all welcome.

---

## Development and verification

The desktop app uses Tauri, React and Rust. Follow the [build instructions](README.en.md) and the toolchain in [CI](.github/workflows/ci.yml). The Swift reference is archived at `v3.12.1`.

```sh
npm ci
npm run fetch-pdfium
npm run check:contracts:full
npm run build
cargo test --workspace --locked
cargo clippy --workspace --all-targets --locked -- -D warnings
```

For reader, map and review interactions, build the debug host and both CLIs before running the isolated WebView checks.

```sh
cargo build --locked -p aexus-reader-desktop -p aexus-cli
node scripts/verify-headless-workspace.mjs
```

## Module overview

| Location | Responsibility |
| --- | --- |
| `crates/aexus-core` | SQLite, import, PDFium, search, version history and backups |
| `crates/aexus-mind` | Workbook model, layout and codecs |
| `crates/aexus-review` | Scheduling, cloze and review calculations |
| `crates/aexus-cli` | Reader and mind map commands |
| `src-tauri` | Native window, platform services and desktop commands |
| `src` | Workspace UI, canvas rendering and input |
| `contracts` | Generated UI registries. Regenerate with `npm run contracts:generate` |

## Pull Request Guidelines

1. Keep changes focused and original — **do not** include any third-party commercial assets, personal library databases, or absolute local paths (`/Users/...`).
2. Run the checks above before opening a PR.
3. For UI or rendering changes, include before/after screenshots captured against demo/synthetic data.
4. Keep bilingual strings (`zh_CN` & `en`) consistent whenever adding new user-facing controls.

## Code of Conduct

Be respectful, constructive, and collaborative in all issues, discussions, and code reviews.
