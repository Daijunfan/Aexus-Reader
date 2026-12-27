#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import ts from "typescript";

const ROOT = path.resolve(import.meta.dirname, "..");

const WORKSPACE_LINE_RATCHETS = new Map([
  ["src/components/mindmap/MindMapWorkspace.tsx", 1940],
  ["src/components/reader/DocumentReaderPane.tsx", 1765],
  ["src/components/study/StudyWorkspace.tsx", 1585],
  ["src/components/mindmap/GraphSurface.tsx", 1450],
  ["src/components/library/LibraryWorkspace.tsx", 1360],
  ["src/components/review/ReviewWorkspace.tsx", 1245],
]);

// Existing non-shell files above 800 lines are grandfathered at their exact ceiling;
// any NEW .ts/.tsx file under src/ must stay <= 800 lines to enforce clean module decoupling.
const DEFAULT_NEW_TS_MAX_LINES = 800;
const GRANDFATHERED_TS_CEILINGS = new Map([
  ["src/types/aexus.ts", 810],
]);

const RUST_ALLOW_BASELINE_MAX = 8;

const violations = [];

function walkFiles(dir, exts, out = []) {
  if (!fs.existsSync(dir)) return out;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name === "node_modules" || entry.name === "target" || entry.name === "dist" || entry.name === ".git") {
      continue;
    }
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      walkFiles(full, exts, out);
    } else if (exts.has(path.extname(entry.name))) {
      out.push(full);
    }
  }
  return out;
}

function relPath(full, base = ROOT) {
  return path.relative(base, full).split(path.sep).join("/");
}

// 1. TypeScript discipline, console.log, boundary rules, and decoupling line ratchets
const tsFiles = walkFiles(path.join(ROOT, "src"), new Set([".ts", ".tsx"]));
const TS_FORBIDDEN = [
  {
    regex: /@ts-ignore\b/,
    fix: "Remove @ts-ignore; fix the underlying type with a boundary parser or discriminated union (pstack: type-system-discipline).",
  },
  {
    regex: /@ts-nocheck\b/,
    fix: "Remove @ts-nocheck; all src/ files must type-check cleanly.",
  },
  {
    regex: /@ts-expect-error\b/,
    fix: "Remove @ts-expect-error in production src/; model the contract explicitly in types.",
  },
  {
    regex: /\bas\s+any\b/,
    fix: "Replace 'as any' with 'unknown' + boundary type guard or 'satisfies' (pstack: typescript-best-practices).",
  },
  {
    regex: /:\s*any\b/,
    fix: "Replace ': any' with a domain type or 'unknown' parsed at the boundary.",
  },
  {
    regex: /\bconsole\.log\s*\(/,
    fix: "Remove console.log from shipped src/ code; use structured diagnostics or delete debug output.",
  },
];

function checkRangeCapture(file, text) {
  if (!text.includes("setPointerCapture") || !text.includes("range")) return;
  const options = { jsx: ts.JsxEmit.Preserve, noResolve: true, noLib: true, types: [] };
  const program = ts.createProgram([file], options);
  const source = program.getSourceFile(file);
  const checker = program.getTypeChecker();
  const refs = new Set(), handlers = new Set(), calls = [];
  const declaration = id => checker.getSymbolAtLocation(id)?.valueDeclaration;
  function collect(node) {
    if ((ts.isJsxOpeningElement(node) || ts.isJsxSelfClosingElement(node)) && node.tagName.getText() === "input") {
      const props = node.attributes.properties.filter(ts.isJsxAttribute);
      const type = props.find(p => p.name.getText() === "type")?.initializer;
      const value = type && ts.isJsxExpression(type) ? type.expression : type;
      if (value && ts.isStringLiteralLike(value) && value.text === "range") {
        for (const prop of props) {
          if (!prop.initializer || !ts.isJsxExpression(prop.initializer)) continue;
          const expr = prop.initializer.expression;
          if (!expr) continue;
          const key = prop.name.getText();
          if (key === "ref" && ts.isIdentifier(expr)) {
            const ref = declaration(expr);
            if (ref) refs.add(ref);
          }
          if (!/^on[A-Z]/.test(key)) continue;
          const handler = ts.isIdentifier(expr) ? declaration(expr) : expr;
          const fn = handler && ts.isVariableDeclaration(handler) ? handler.initializer : handler;
          if (fn) handlers.add(fn);
        }
      }
    }
    if (ts.isCallExpression(node) && ts.isPropertyAccessExpression(node.expression)
        && node.expression.name.text === "setPointerCapture") calls.push(node);
    ts.forEachChild(node, collect);
  }
  collect(source);
  for (const call of calls) {
    const receiver = call.expression.expression;
    const ref = ts.isPropertyAccessExpression(receiver) && receiver.name.text === "current" && ts.isIdentifier(receiver.expression)
      && refs.has(declaration(receiver.expression));
    let fn = call.parent;
    while (fn && !ts.isFunctionLike(fn)) fn = fn.parent;
    if (!ref && !handlers.has(fn)) continue;
    const line = source.getLineAndCharacterOfPosition(call.getStart()).line + 1;
    violations.push(`${relPath(file)}:${line}: forbidden setPointerCapture on <input type="range"> (breaks macOS WKWebView Shadow DOM thumb/track dragging) -> Remove setPointerCapture from range inputs and use window pointerup/pointercancel/blur listeners instead.`);
  }
}

function jsxAttrString(node, source, name) {
  for (const prop of node.attributes.properties) {
    if (!ts.isJsxAttribute(prop) || prop.name.getText(source) !== name) continue;
    if (!prop.initializer) return "";
    if (ts.isStringLiteral(prop.initializer)) return prop.initializer.text;
    if (ts.isJsxExpression(prop.initializer) && prop.initializer.expression && ts.isStringLiteral(prop.initializer.expression)) {
      return prop.initializer.expression.text;
    }
    return prop.initializer.getText(source);
  }
  return null;
}

const NON_TEXT_INPUT_TYPES = new Set(["checkbox", "radio", "range", "file", "hidden", "button", "submit", "reset", "color"]);

function checkDialogImeGuard(file, text) {
  if (!file.endsWith(".tsx")) return;
  if (!text.includes("<dialog") && !text.includes('role="dialog"') && !text.includes("role='dialog'")) return;
  const source = ts.createSourceFile(file, text, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
  let dialogLine = 0;
  let hasTextInput = false;
  let usesGuard = false;
  let hasCompositionWiring = false;
  function visit(node) {
    if (ts.isJsxOpeningElement(node) || ts.isJsxSelfClosingElement(node)) {
      const tag = node.tagName.getText(source);
      const isNativeDialog = tag === "dialog";
      const isModalOverlay = jsxAttrString(node, source, "role") === "dialog"
        && jsxAttrString(node, source, "aria-modal") === "true";
      if ((isNativeDialog || isModalOverlay) && !dialogLine) {
        dialogLine = source.getLineAndCharacterOfPosition(node.getStart(source)).line + 1;
      }
      if (tag === "textarea") {
        hasTextInput = true;
      } else if (tag === "input") {
        const inputType = jsxAttrString(node, source, "type");
        if (!inputType || !NON_TEXT_INPUT_TYPES.has(inputType.toLowerCase())) hasTextInput = true;
      }
      for (const prop of node.attributes.properties) {
        if (!ts.isJsxAttribute(prop)) continue;
        const name = prop.name.getText(source);
        if (name === "contentEditable") hasTextInput = true;
        if (name === "onCompositionStartCapture" || name === "onCompositionEndCapture" || name === "onCompositionStart" || name === "onCompositionEnd") {
          hasCompositionWiring = true;
        }
      }
    }
    if (ts.isCallExpression(node) && ts.isIdentifier(node.expression) && node.expression.text === "useDialogImeGuard") {
      usesGuard = true;
    }
    ts.forEachChild(node, visit);
  }
  visit(source);
  if (dialogLine && hasTextInput && (!usesGuard || !hasCompositionWiring)) {
    violations.push(
      `${relPath(file)}:${dialogLine}: modal dialog with text input omits useDialogImeGuard or composition capture wiring -> Wire useDialogImeGuard from src/components/common/useDialogImeGuard.ts (onCompositionStartCapture/onCompositionEndCapture) to guard IME Escape / compositionend grace.`
    );
  }
}

for (const file of tsFiles) {
  const rel = relPath(file);
  const text = fs.readFileSync(file, "utf8");
  checkRangeCapture(file, text);
  checkDialogImeGuard(file, text);
  const lines = text.split(/\r?\n/);

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    for (const rule of TS_FORBIDDEN) {
      if (rule.regex.test(line)) {
        violations.push(`${rel}:${i + 1}: forbidden pattern ${rule.regex} -> ${rule.fix}`);
      }
    }
    // DEV-01 boundary guardrail: forbid ad-hoc devicePixelRatio division on drag-drop payloads outside libraryDragDrop.ts
    if (
      rel !== "src/components/library/libraryDragDrop.ts" &&
      /dragDrop|drag-drop|payload\.position/i.test(line) &&
      /\/\s*(?:window\.)?devicePixelRatio\b|\/\s*dpr\b/.test(line)
    ) {
      violations.push(
        `${rel}:${i + 1}: raw devicePixelRatio division on drag-drop coordinates (DEV-01) -> Use dragDropPositionToCss() from src/components/library/libraryDragDrop.ts.`
      );
    }
  }

  const maxLines =
    WORKSPACE_LINE_RATCHETS.get(rel) ??
    GRANDFATHERED_TS_CEILINGS.get(rel) ??
    DEFAULT_NEW_TS_MAX_LINES;
  if (lines.length > maxLines) {
    violations.push(
      `${rel}: ${lines.length} lines exceeds decoupling ratchet (${maxLines}) -> Extract pure domain/state/geometry logic into a dedicated module instead of growing this file (pstack: boundary-discipline, minimize-reader-load).`
    );
  }
}

// 2. Rust #[allow(dead_code)] / #[allow(clippy::...)] ratchet across crates/ and src-tauri/src/
const rustFiles = [
  ...walkFiles(path.join(ROOT, "crates"), new Set([".rs"])),
  ...walkFiles(path.join(ROOT, "src-tauri", "src"), new Set([".rs"])),
];
const rustAllows = [];
for (const file of rustFiles) {
  const rel = relPath(file);
  const lines = fs.readFileSync(file, "utf8").split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    if (lines[i].includes("allow(dead_code)") || lines[i].includes("allow(clippy::")) {
      rustAllows.push(`${rel}:${i + 1}`);
    }
  }
}
if (rustAllows.length > RUST_ALLOW_BASELINE_MAX) {
  violations.push(
    `Rust lint suppressions increased to ${rustAllows.length} (ratchet max ${RUST_ALLOW_BASELINE_MAX}) -> Refactor or delete dead code instead of adding #[allow(dead_code)] / #[allow(clippy::...)] (pstack: comment-sicko, subtract-before-you-add). Found: ${rustAllows.join(", ")}`
  );
}

// 3. Internal Development Mistake Ledger integrity check (Docs/DEV_MISTAKES.tsv)
const ledgerPath = path.join(ROOT, "Docs", "DEV_MISTAKES.tsv");
const EXPECTED_HEADER =
  "id\tdate\tcategory\tmistake\troot_cause\tpstack_principle\tenforcement_level\tdeterministic_gate\tstatus";
if (!fs.existsSync(ledgerPath)) {
  violations.push("Docs/DEV_MISTAKES.tsv is missing -> Restore the internal development mistake ledger.");
} else {
  const rawLines = fs.readFileSync(ledgerPath, "utf8").trimEnd().split(/\r?\n/);
  if (rawLines[0] !== EXPECTED_HEADER) {
    violations.push(
      `Docs/DEV_MISTAKES.tsv header mismatch -> Expected exact 9-column header: ${EXPECTED_HEADER}`
    );
  }
  const seenIds = new Set();
  for (let i = 1; i < rawLines.length; i++) {
    const cols = rawLines[i].split("\t");
    if (cols.length !== 9) {
      violations.push(
        `Docs/DEV_MISTAKES.tsv:${i + 1}: expected 9 TSV columns, got ${cols.length} -> Keep cells single-line tab-separated.`
      );
      continue;
    }
    const [id, date, category, mistake, rootCause, principle, level, gate, status] = cols;
    if (!/^DEV-\d{2,}$/.test(id)) {
      violations.push(`Docs/DEV_MISTAKES.tsv:${i + 1}: invalid id '${id}' -> Use DEV-XX format.`);
    } else if (seenIds.has(id)) {
      violations.push(`Docs/DEV_MISTAKES.tsv:${i + 1}: duplicate id '${id}'.`);
    }
    seenIds.add(id);
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) {
      violations.push(`Docs/DEV_MISTAKES.tsv:${i + 1}: invalid ISO date '${date}'.`);
    }
    if (!category || !mistake || !rootCause || !principle || !level || !gate || !status) {
      violations.push(`Docs/DEV_MISTAKES.tsv:${i + 1}: empty required cell in '${id}'.`);
    }
  }
}

const testsDir = path.join(ROOT, "tests");
const indexPath = path.join(testsDir, "index.js");
if (!fs.existsSync(indexPath)) {
  violations.push("tests/index.js is missing -> Restore the entry point for node --test tests/.");
} else {
  const index = ts.createSourceFile(indexPath, fs.readFileSync(indexPath, "utf8"), ts.ScriptTarget.Latest);
  const imports = new Set(index.statements.filter(ts.isImportDeclaration).map(node => node.moduleSpecifier.text));
  for (const file of walkFiles(testsDir, new Set([".mjs"]))) {
    if (!file.endsWith(".test.mjs")) continue;
    const specifier = "./" + relPath(file, testsDir);
    if (!imports.has(specifier)) {
      violations.push(relPath(file) + " is unregistered -> Add import " + JSON.stringify(specifier) + " to tests/index.js.");
    }
  }
}

if (violations.length > 0) {
  console.error("Engineering hygiene gate FAILED:");
  for (const v of violations) console.error("  - " + v);
  process.exit(1);
}

console.log(
  `Engineering hygiene gate passed (${tsFiles.length} TS/TSX files, ${rustFiles.length} Rust files, ${rustAllows.length}/${RUST_ALLOW_BASELINE_MAX} Rust allows, ledger valid).`
);
