# Aexus Reader Engineering Charter (`pstack`)

Every contributor and coding agent in this repository operates under `pstack` (Lauren Tan / `@poteto`) software engineering discipline: fewer lines, deeper understanding, strict module decoupling, zero tech debt, zero anti-patterns, and deterministic verification.

## Core Design Philosophy

1. **Deep First, Minimal Diff (`Laziness Protocol` & `Foundational Thinking`)** — Trace call chains (`/how`) and domain invariants before editing. Choose the smallest clean structural change; consolidate shared decisions behind one source of truth.
2. **Subtract Before You Add (`Subtract Before You Add` & `Migrate Callers Then Delete Legacy APIs`)** — Remove dead branches, legacy compatibility layers, and unused wrappers first, then build on the simpler base. Migrate callers and delete old internal APIs in the same wave.
3. **Model the Domain (`Model the Domain` & `Redesign From First Principles`)** — Encode state in discriminated unions, state machines, tables, or reducers instead of scattered booleans and growing `if/else` chains. Redesign cleanly when a new requirement breaks an old assumption; never bolt on workarounds.
4. **Strict Module Decoupling (`Boundary Discipline` & `Minimize Reader Load`)** — Parse and validate external inputs (Tauri IPC, OS drag payloads, SQLite rows, CLI args, filesystem) once at system boundaries. Inside the app, trust typed domain models and keep core logic in pure, framework-free modules (`src/components/library/libraryDragDrop.ts`, `src/components/mindmap/GraphKeyboardNavigation.ts`, `crates/aexus-*`). UI components stay thin shells. Collapse one-caller wrappers and shrink mutable scope.
5. **Type System Discipline (`Type System Discipline`)** — Make illegal states unrepresentable. Zero `any`, zero `@ts-ignore` / `@ts-expect-error` / `@ts-nocheck`, exhaustive `never` checks on variants, `unknown` at boundaries, `satisfies` over unsafe `as` casts.
6. **Root Cause Only (`Fix Root Causes` & `Separate Before Serializing Shared State`)** — Fix the first place the system made a wrong decision. Never hide impossible states with defensive clamps, silent catches, or retries. Eliminate shared mutable state before adding locks. Make lifecycle/command operations idempotent.
7. **Zero Slop (`comment-sicko` & `no-prose`)** — No narration comments, no commented-out code, no redundant defensive checks on internal types, no `console.log`, no new Rust `#[allow(...)]` suppressions. Comments survive only for public API contracts or proven external platform/vendor constraints.
8. **Evidence Over Claims (`Test Behavior Not Implementation` & `Prove It Works`)** — Tests assert user-observable behavior through public interfaces, never internal helpers. UI/UX changes require headless runtime + visual verification, never "it compiles" or unit mocks alone.

## Internal Development Mistake Compilation (`/correct` + `Encode Lessons in Structure`)

Every engineering mistake made during development, refactoring, CI, or review (not just external user issues) MUST be:
1. Appended to [Docs/DEV_MISTAKES.tsv](Docs/DEV_MISTAKES.tsv).
2. Eliminated at the **highest deterministic level** that works:
   - **L1 Architecture** — Single owner of state, decoupled pure module, delete old ways an agent might copy.
   - **L2 Types / Lint / CI** — Compiler error or automated script (`npm run check:eng`, `tsc`, `clippy`, `contracts`) whose message names the exact fix.
   - **L3 Behavioral Test** — Real behavior or structural invariant test (`npm run test:js`, `cargo test`, headless verification).
   - **L4 Rule / Doc** — Only for judgment calls that cannot be encoded structurally. If an L4 mistake repeats once, escalate it to L1–L3 in the same change. Drop a rule once the mistake becomes impossible.

## Mandatory Rule Enforcement Table

| Rule | Enforced By |
|---|---|
| Zero TypeScript `any`, `@ts-ignore`, `@ts-expect-error`, `@ts-nocheck`, `console.log` in `src/` | `npm run check:eng` (`scripts/check-engineering-hygiene.mjs`) + CI |
| Single boundary normalizer for Tauri drag-drop coordinates (no raw `devicePixelRatio` division) | `src/components/library/libraryDragDrop.ts` + `npm run check:eng` + `tests/library_drag_drop.test.mjs` |
| No God-file growth on workspace shells; new `src/` TS/TSX modules `<= 800` lines | `npm run check:eng` (line ratchets) + CI |
| No new Rust `#[allow(dead_code)]` / `#[allow(clippy::...)]` suppressions | `npm run check:eng` + `cargo clippy --workspace --all-targets --locked -- -D warnings` |
| UI contracts synced with Rust domain registries | `npm run check:contracts:full` + `npm run build` + CI |
| Mind map directional traversal 100% strong connectivity + mode-driven drag-drop | `npm run test:js` (`tests/mindmap_r10.test.mjs`, `tests/library_drag_drop.test.mjs`) + CI |
| Brand & local-path hygiene | `npm run check:brand` + CI |
| Valid internal development mistake ledger (`Docs/DEV_MISTAKES.tsv`) | `npm run check:eng` + CI |
| Cross-platform Rust correctness (macOS arm64 + Windows x64) | `cargo test --workspace --locked` + `aexus-reader selftest` in CI |
| End-user visual & interactive parity (no proxy acceptance) | Black-box headless verification against [Docs/ACCEPTANCE_MISS_LEDGER.md](Docs/ACCEPTANCE_MISS_LEDGER.md) |

## Pre-Commit Verification Gate

Run locally before any commit or push (identical commands run in CI):

```bash
npm run check:eng && npm run check:brand && npm run check:contracts:full && npm run test:js && npm run build && cargo test --workspace --locked && cargo clippy --workspace --all-targets --locked -- -D warnings
```
