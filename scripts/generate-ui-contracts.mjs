#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import { createHash } from "node:crypto";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const SELF = fileURLToPath(import.meta.url);
const GENERATOR = "scripts/generate-ui-contracts.mjs";
// Fast checks cover these declared inputs. Update this list when registry modules
// move or acquire another source dependency; CI --check always runs the Rust export.
const INPUTS = [
  "Cargo.toml",
  "Cargo.lock",
  "crates/aexus-core/Cargo.toml",
  "crates/aexus-core/src/models/theme.rs",
  "crates/aexus-core/src/tokens.rs",
  "crates/aexus-core/examples/export_ui_contracts.rs",
  "crates/aexus-mind/Cargo.toml",
  "crates/aexus-mind/src/model.rs",
  GENERATOR,
].sort();
const OUTPUTS = ["contracts/ui.generated.ts", "contracts/themes.generated.css"];
const MANIFEST = "contracts/manifest.json";
const MODES = ["--write", "--check", "--check-sources"];
const CSS_FIELDS = [
  ["windowBackground", "--window-bg"],
  ["sidebarBackground", "--sidebar-bg"],
  ["toolbarBackground", "--toolbar-bg"],
  ["readerBackdrop", "--reader-backdrop"],
  ["readerPaperBackground", "--reader-paper-bg"],
  ["readerPaperInk", "--reader-paper-ink"],
  ["mindMapBackground", "--mindmap-bg"],
  ["cardBackground", "--card-bg"],
  ["cardElevatedBackground", "--card-elevated"],
  ["cardBorder", "--card-border"],
  ["primaryText", "--primary-text"],
  ["secondaryText", "--secondary-text"],
  ["mutedText", "--muted-text"],
  ["divider", "--divider"],
  ["accent", "--accent"],
  ["sidebarSelectionPill", "--sidebar-selection"],
  ["docTabStripBackground", "--doc-tab-bg"],
  ["mindMapSubbarBackground", "--mindmap-subbar-bg"],
];
const HIGHLIGHT_FIELDS = [
  "index", "name", "englishName", "base", "cardHeader", "cardTintLight",
  "cardTintDark", "headerBandLight", "headerBandDark", "branchWire",
];
const USAGE = "Usage: node scripts/generate-ui-contracts.mjs " +
  "(--write | --check | --check-sources) [--repo PATH]";

function ensure(condition, message) {
  if (!condition) throw new Error(message);
}
function sha256(bytes) {
  return createHash("sha256").update(bytes).digest("hex");
}
function json(value) {
  return JSON.stringify(value, null, 2) + "\n";
}
function read(file, label = file) {
  try { return fs.readFileSync(file); }
  catch (error) { throw new Error("Cannot read " + label + ": " + error.message); }
}
function parseJson(bytes, label) {
  try { return JSON.parse(bytes.toString("utf8")); }
  catch (error) { throw new Error("Invalid JSON from " + label + ": " + error.message); }
}
function exactKeys(value, keys, label) {
  ensure(value !== null && typeof value === "object" && !Array.isArray(value),
    label + " must be an object");
  const actual = Object.keys(value);
  ensure(actual.length === keys.length && actual.every(key => keys.includes(key)),
    label + " fields must be exactly: " + keys.join(", ") + "; received: " + actual.join(", "));
}
function nonempty(value, label) {
  ensure(typeof value === "string" && value.trim().length > 0 && !value.includes("\0"),
    label + " must be a nonempty string");
}
function key(value, label) {
  ensure(typeof value === "string" && /^[a-z][a-zA-Z0-9]*$/.test(value),
    label + " is not a canonical key");
}
function unique(values, label) {
  const seen = new Set();
  for (const value of values) {
    ensure(!seen.has(value), "Duplicate " + label + ": " + value);
    seen.add(value);
  }
}
function count(value, size, label) {
  ensure(Array.isArray(value) && value.length === size,
    label + " must contain exactly " + size + " entries for schemaVersion 1");
}
function normalizeAlias(value) {
  return value.trim().replace(/[A-Z]/g, letter => letter.toLowerCase()).replace(/[-_ ]/g, "");
}
function rgba(value) {
  const match = /^rgba\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d*\.?\d+)\s*\)$/.exec(value);
  if (!match) return null;
  const parts = match.slice(1).map(Number);
  return parts.slice(0, 3).every(channel => channel <= 255) && parts[3] <= 1 ? parts : null;
}
function color(value, label) {
  ensure(typeof value === "string" &&
    (/^#[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$/.test(value) || rgba(value) !== null),
  label + " must be an RGB/RGBA hex color or bounded rgba() color");
}
function cssColor(value) {
  if (value.startsWith("#")) return value.toUpperCase();
  const [red, green, blue, alpha] = rgba(value);
  // Keep the existing CSS's byte-alpha representation without copying its colors.
  return "#" + [red, green, blue, Math.round(alpha * 255)]
    .map(channel => channel.toString(16).padStart(2, "0")).join("").toUpperCase();
}

function validateContract(value) {
  exactKeys(value, ["schemaVersion", "defaultTheme", "themes", "highlights", "skeletonKeys"], "Rust contract");
  ensure(value.schemaVersion === 1, "Unsupported Rust contract schemaVersion: " + value.schemaVersion);
  count(value.themes, 5, "themes");
  count(value.highlights, 16, "highlights");
  count(value.skeletonKeys, 23, "skeletonKeys");
  const aliases = [];
  const themes = value.themes.map((theme, index) => {
    const label = "themes[" + index + "]";
    exactKeys(theme, ["key", "aliases", "palette"], label);
    key(theme.key, label + ".key");
    ensure(Array.isArray(theme.aliases) && theme.aliases.length > 0, label + ".aliases must not be empty");
    for (const alias of theme.aliases) {
      nonempty(alias, label + ".alias");
      ensure(alias === normalizeAlias(alias), label + ".alias is not normalized: " + alias);
      aliases.push(alias);
    }
    ensure(theme.aliases.includes(normalizeAlias(theme.key)), label + " lacks its canonical alias");
    exactKeys(theme.palette, ["preset", "isDark", ...CSS_FIELDS.map(([field]) => field)], label + ".palette");
    ensure(theme.palette.preset === theme.key, label + ".palette.preset does not match its key");
    ensure(typeof theme.palette.isDark === "boolean", label + ".palette.isDark must be boolean");
    for (const [field] of CSS_FIELDS) color(theme.palette[field], label + ".palette." + field);
    return { key: theme.key, aliases: [...theme.aliases], palette: theme.palette };
  });
  unique(themes.map(theme => theme.key), "theme key");
  unique(aliases, "theme alias");
  ensure(themes.some(theme => theme.key === value.defaultTheme), "defaultTheme is not in themes");
  const highlights = value.highlights.map((swatch, index) => {
    const label = "highlights[" + index + "]";
    exactKeys(swatch, HIGHLIGHT_FIELDS, label);
    ensure(swatch.index === index, label + ".index must equal its stable array position " + index);
    nonempty(swatch.name, label + ".name");
    nonempty(swatch.englishName, label + ".englishName");
    for (const field of HIGHLIGHT_FIELDS.slice(3)) color(swatch[field], label + "." + field);
    return Object.fromEntries(HIGHLIGHT_FIELDS.map(field => [field, swatch[field]]));
  });
  value.skeletonKeys.forEach((value, index) => key(value, "skeletonKeys[" + index + "]"));
  unique(value.skeletonKeys, "skeleton key");
  return { defaultTheme: value.defaultTheme, themes, highlights, skeletonKeys: [...value.skeletonKeys] };
}

function parseOptions(args) {
  if (args.includes("--help") || args.includes("-h")) return { help: true };
  let mode;
  let repo = path.resolve(path.dirname(SELF), "..");
  let repoProvided = false;
  for (let index = 0; index < args.length; index++) {
    const argument = args[index];
    if (MODES.includes(argument)) {
      ensure(mode === undefined, "Choose exactly one mode. " + USAGE);
      mode = argument;
    } else if (argument === "--repo" || argument.startsWith("--repo=")) {
      ensure(!repoProvided, "--repo may only be specified once");
      const value = argument === "--repo" ? args[++index] : argument.slice(7);
      ensure(typeof value === "string" && value.length > 0 && !value.startsWith("--"), "--repo requires a path");
      repo = path.resolve(value);
      repoProvided = true;
    } else {
      throw new Error("Unknown argument: " + argument + ". " + USAGE);
    }
  }
  ensure(mode !== undefined, USAGE);
  return { mode, repo };
}
function snapshotInputs(repo) {
  return Object.fromEntries(INPUTS.map(relative => [
    relative, sha256(read(relative === GENERATOR ? SELF : path.join(repo, relative), "declared input " + relative)),
  ]));
}
function hashDifferences(expected, actual) {
  return [...new Set([...Object.keys(expected), ...Object.keys(actual)])].sort()
    .filter(file => expected[file] !== actual[file])
    .map(file => file + ": expected " + (expected[file] ?? "<missing>") +
      ", found " + (actual[file] ?? "<missing>"));
}
function assertHashes(expected, actual, label) {
  const differences = hashDifferences(expected, actual);
  ensure(differences.length === 0, label + " SHA-256 drift:\n" + differences.join("\n"));
}
function manifestFor(inputs, files) {
  return {
    schemaVersion: 1,
    algorithm: "sha256",
    inputs,
    outputs: Object.fromEntries(OUTPUTS.map(file => [file, sha256(files.get(file))])),
  };
}
function readArtifacts(repo) {
  return new Map(OUTPUTS.map(file => [file, read(path.join(repo, file), file)]));
}
function checkSources(repo, inputs) {
  const manifestBytes = read(path.join(repo, MANIFEST), MANIFEST);
  const manifest = parseJson(manifestBytes, MANIFEST);
  exactKeys(manifest, ["schemaVersion", "algorithm", "inputs", "outputs"], MANIFEST);
  ensure(manifest.schemaVersion === 1 && manifest.algorithm === "sha256", "Unsupported contract manifest schema");
  exactKeys(manifest.inputs, INPUTS, MANIFEST + ".inputs");
  exactKeys(manifest.outputs, OUTPUTS, MANIFEST + ".outputs");
  for (const [file, digest] of Object.entries({ ...manifest.inputs, ...manifest.outputs })) {
    ensure(typeof digest === "string" && /^[0-9a-f]{64}$/.test(digest), "Invalid SHA-256 for " + file);
  }
  assertHashes(manifest.inputs, inputs, "Declared input");
  const expected = manifestFor(inputs, readArtifacts(repo));
  assertHashes(manifest.outputs, expected.outputs, "Generated artifact");
  ensure(manifestBytes.equals(Buffer.from(json(expected))), MANIFEST + " is not in its generated canonical form");
}
function exportContract(repo) {
  const result = spawnSync("cargo", [
    "run", "--quiet", "--locked", "-p", "aexus-core", "--example", "export_ui_contracts",
  ], { cwd: repo, encoding: "utf8", maxBuffer: 4 * 1024 * 1024, stdio: ["ignore", "pipe", "pipe"] });
  if (result.error) throw new Error("Cannot run Rust contract exporter: " + result.error.message);
  const status = result.signal ?? ("exit " + result.status);
  ensure(result.status === 0, "Rust contract exporter failed (" + status + "):\n" + (result.stderr ?? "").trim());
  if (result.stderr) process.stderr.write(result.stderr);
  return validateContract(parseJson(result.stdout, "Rust exporter stdout"));
}
function renderContract(contract, inputs) {
  const themes = contract.themes.map(theme => ({
    key: theme.key, aliases: theme.aliases, isDark: theme.palette.isDark,
  }));
  const ts = "// Generated by " + GENERATOR + ". Do not edit.\n\n" +
    "export const DOMAIN_THEMES = " + JSON.stringify(themes, null, 2) + " as const;\n\n" +
    "export const DEFAULT_THEME = " + JSON.stringify(contract.defaultTheme) + " as const;\n\n" +
    "export const HIGHLIGHT_PALETTE = " + JSON.stringify(contract.highlights, null, 2) + " as const;\n\n" +
    "export const SKELETON_KEYS = " + JSON.stringify(contract.skeletonKeys, null, 2) + " as const;\n";
  const css = "/* Generated by " + GENERATOR + ". Do not edit. */\n\n" +
    contract.themes.map(theme => (theme.key === contract.defaultTheme ? ":root,\n" : "") +
      '[data-theme="' + theme.key + '"] {\n' +
      CSS_FIELDS.map(([field, variable]) => "  " + variable + ": " + cssColor(theme.palette[field]) + ";").join("\n") +
      "\n}").join("\n\n") + "\n";
  const files = new Map([[OUTPUTS[0], Buffer.from(ts)], [OUTPUTS[1], Buffer.from(css)]]);
  files.set(MANIFEST, Buffer.from(json(manifestFor(inputs, files))));
  return files;
}
function compareArtifacts(repo, expected) {
  const differences = [];
  for (const [file, bytes] of expected) {
    const actual = read(path.join(repo, file), file);
    if (!actual.equals(bytes)) differences.push(file + ": expected SHA-256 " +
      sha256(bytes) + ", found " + sha256(actual));
  }
  ensure(differences.length === 0, "Generated contracts differ from the Rust export:\n" + differences.join("\n"));
}
function writeArtifacts(repo, files, inputs) {
  const directory = path.join(repo, "contracts");
  fs.mkdirSync(directory, { recursive: true });
  const staging = fs.mkdtempSync(path.join(directory, ".generate-ui-contracts-"));
  try {
    for (const [file, bytes] of files) fs.writeFileSync(path.join(staging, path.basename(file)), bytes, { flag: "wx" });
    assertHashes(inputs, snapshotInputs(repo), "Declared input changed before publication");
    // Publish the manifest last: a partial publication cannot satisfy the fast gate.
    for (const file of files.keys()) fs.renameSync(path.join(staging, path.basename(file)), path.join(repo, file));
  } finally {
    fs.rmSync(staging, { recursive: true, force: true });
  }
}
function main() {
  const options = parseOptions(process.argv.slice(2));
  if (options.help) { console.log(USAGE); return; }
  const { repo, mode } = options;
  const inputs = snapshotInputs(repo);
  if (mode === "--check-sources") {
    checkSources(repo, inputs);
    assertHashes(inputs, snapshotInputs(repo), "Declared input changed during check");
    console.log("ui-contracts: declared inputs and generated artifact SHA-256 values match.");
    return;
  }
  const contract = exportContract(repo);
  assertHashes(inputs, snapshotInputs(repo), "Declared input changed during Rust export");
  const files = renderContract(contract, inputs);
  if (mode === "--write") writeArtifacts(repo, files, inputs);
  else {
    compareArtifacts(repo, files);
    assertHashes(inputs, snapshotInputs(repo), "Declared input changed during check");
  }
  console.log("ui-contracts: " + (mode === "--write" ? "wrote " : "verified ") + [...files.keys()].join(", "));
}

try { main(); }
catch (error) {
  console.error("ui-contracts: " + (error instanceof Error ? error.message : String(error)));
  process.exitCode = 1;
}
