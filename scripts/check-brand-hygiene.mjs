#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";

const ROOT = path.resolve(import.meta.dirname, "..");
const IGNORE_DIRS = new Set([".git", "node_modules", "target", "dist", "gen", ".vite", "icons"]);
const ALLOWED_EXT_CONTEXT = [
  /\.xmind\b/i,
  /\.marginnotes\b/i,
  /\.marginpkg\b/i,
  /\.apkg\b/i,
  /\.opkg\b/i,
];
const FORBIDDEN_PATTERNS = [
  /\bMarginNote\b/i,
  /\bMarginReader\b/i,
  /\bMN4\b/,
  /\bMN3\b/,
  /\bXmind\b/,
  /\/Users\/[A-Za-z0-9_.-]+\//,
  /[A-Z]:\\Users\\[A-Za-z0-9_.-]+\\/,
];

const violations = [];

function scan(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (IGNORE_DIRS.has(entry.name)) continue;
    const full = path.join(dir, entry.name);
    const rel = path.relative(ROOT, full);
    if (entry.isDirectory()) {
      scan(full);
      continue;
    }
    if (rel === "scripts/check-brand-hygiene.mjs" || rel.endsWith(".png") || rel.endsWith(".icns") || rel.endsWith(".ico") || rel.endsWith(".dylib") || rel.endsWith(".dll")) {
      continue;
    }
    let text;
    try {
      text = fs.readFileSync(full, "utf8");
    } catch {
      continue;
    }
    const lines = text.split("\n");
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      // Allow README independent non-affiliation disclaimer line
      if ((rel === "README.md" || rel === "README.en.md") && (line.includes("非关联声明") || line.includes("Non-Affiliation"))) {
        continue;
      }
      for (const pat of FORBIDDEN_PATTERNS) {
        if (pat.test(line)) {
          violations.push(`${rel}:${i + 1}: matched ${pat} -> ${line.trim().slice(0, 120)}`);
        }
      }
    }
  }
}

scan(ROOT);
if (violations.length > 0) {
  console.error("Brand & path hygiene violations found:");
  for (const v of violations) console.error("  " + v);
  process.exit(1);
}
console.log("Brand & path hygiene check passed (0 violations).");
