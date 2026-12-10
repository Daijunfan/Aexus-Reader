#!/usr/bin/env node
// Capture completeness and file integrity only; visual equivalence is a separate audit.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createHash } from "node:crypto";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";

const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const DEFAULT_CATALOG = path.join(REPO, "Docs/audits/2026-12-10-v4-ui/reproduce/scenes.json");
// Frozen regression dimensions, not a production theme registry.
const THEMES = ["lightWhite", "darkBlack", "softGray", "warmParchment", "eyeCareGreen"];
const POINT_WIDTH = 1440, POINT_HEIGHT = 900, SCALE = 2;
const PIXEL_WIDTH = POINT_WIDTH * SCALE, PIXEL_HEIGHT = POINT_HEIGHT * SCALE;
const EXPECTED_COUNT = 780;
const PNG_SIGNATURE = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
const USAGE = "Usage: node scripts/capture-ui-matrix.mjs --reader PATH --host PATH " +
  "--out NEW_DIR [--catalog JSON]\n" +
  "       node scripts/capture-ui-matrix.mjs --verify-only --out EXISTING_DIR [--catalog JSON]";

function ensure(condition, message) {
  if (!condition) throw new Error(message);
}
function digest(bytes) {
  return createHash("sha256").update(bytes).digest("hex");
}
function readFile(file, limit = 16 * 1024 * 1024) {
  const stat = fs.lstatSync(file);
  ensure(stat.isFile() && !stat.isSymbolicLink(), "Expected an ordinary file: " + file);
  ensure(stat.size <= limit, "File exceeds the verification size limit: " + file);
  return fs.readFileSync(file);
}
function readJson(file, limit) {
  const bytes = readFile(file, limit);
  try { return { value: JSON.parse(bytes.toString("utf8")), sha256: digest(bytes) }; }
  catch (error) { throw new Error("Invalid JSON in " + file + ": " + error.message); }
}
function options(args) {
  if (args.includes("--help") || args.includes("-h")) return { help: true };
  const parsed = { verifyOnly: false, catalog: DEFAULT_CATALOG };
  const seen = new Set();
  for (let index = 0; index < args.length; index++) {
    const flag = args[index];
    ensure(!seen.has(flag), "Repeated argument: " + flag);
    seen.add(flag);
    if (flag === "--verify-only") { parsed.verifyOnly = true; continue; }
    ensure(["--reader", "--host", "--out", "--catalog"].includes(flag), "Unknown argument: " + flag + "\n" + USAGE);
    const value = args[++index];
    ensure(typeof value === "string" && value.length > 0 && !value.startsWith("--"), "Missing value for " + flag);
    parsed[flag.slice(2)] = path.resolve(value);
  }
  ensure(parsed.out, "--out is required\n" + USAGE);
  ensure(parsed.verifyOnly || (parsed.reader && parsed.host), "--reader and --host are required for capture\n" + USAGE);
  ensure(!parsed.verifyOnly || (!parsed.reader && !parsed.host), "--verify-only accepts no executable paths");
  return parsed;
}
function catalog(file) {
  const bytes = readFile(file);
  let scenes;
  try { scenes = JSON.parse(bytes.toString("utf8")); }
  catch (error) { throw new Error("Invalid scene catalog: " + error.message); }
  ensure(Array.isArray(scenes) && scenes.length === 156, "The frozen catalog must contain 156 scenes");
  ensure(scenes.every(scene => typeof scene === "string" && /^[a-z][a-z0-9-]{0,127}$/.test(scene)),
    "The catalog contains an invalid scene identifier");
  ensure(new Set(scenes).size === scenes.length, "The catalog contains duplicate scenes");
  ensure(scenes.length * THEMES.length === EXPECTED_COUNT, "Unexpected matrix size");
  return { scenes, bytes, sha256: digest(bytes) };
}
async function executable(file) {
  const real = fs.realpathSync(file);
  const stat = fs.statSync(real);
  ensure(stat.isFile(), "Executable is not a regular file: " + file);
  if (process.platform !== "win32") fs.accessSync(real, fs.constants.X_OK);
  const hash = createHash("sha256");
  for await (const chunk of fs.createReadStream(real)) hash.update(chunk);
  return { path: real, bytes: stat.size, sha256: hash.digest("hex") };
}
function basename(value) {
  return typeof value === "string" ? value.replace(/\\/g, "/").split("/").pop() : undefined;
}
function imageSize(bytes) {
  ensure(bytes.length >= 45 && bytes.subarray(0, 8).equals(PNG_SIGNATURE), "Invalid PNG signature");
  let offset = 8, width, height, dataBytes = 0;
  while (offset + 12 <= bytes.length) {
    const length = bytes.readUInt32BE(offset);
    ensure(length <= bytes.length - offset - 12, "Truncated PNG chunk");
    const type = bytes.toString("ascii", offset + 4, offset + 8);
    ensure(/^[a-zA-Z]{4}$/.test(type), "Invalid PNG chunk type");
    if (offset === 8) {
      ensure(type === "IHDR" && length === 13, "PNG must begin with a 13-byte IHDR");
      width = bytes.readUInt32BE(offset + 8);
      height = bytes.readUInt32BE(offset + 12);
    } else ensure(type !== "IHDR", "Repeated PNG IHDR");
    if (type === "IDAT") dataBytes += length;
    offset += length + 12;
    if (type === "IEND") {
      ensure(length === 0 && offset === bytes.length && dataBytes > 0, "Invalid or premature PNG IEND");
      return { width, height };
    }
  }
  throw new Error("PNG has no complete IEND");
}
function pairKey(scene, theme) {
  return scene + "__" + theme;
}
function verifyPair(out, scene, theme, seen, cliRows) {
  const stem = pairKey(scene, theme);
  const receiptName = stem + ".bounds.json";
  const pngName = stem + "@2x.png";
  const receipt = readJson(path.join(out, receiptName));
  const value = receipt.value;
  ensure(value && typeof value === "object" && !Array.isArray(value), "Receipt must be an object");
  ensure(value.scene === scene && value.theme === theme, "Receipt scene/theme does not match its filename");
  const key = pairKey(value.scene, value.theme);
  ensure(!seen.has(key), "Duplicate scene/theme receipt: " + key);
  seen.add(key);
  ensure(value.captureEvidenceVersion === 1, "Missing capture evidence version 1");
  ensure(value.pointWidth === POINT_WIDTH && value.pointHeight === POINT_HEIGHT &&
    value.scaleFactor === SCALE, "Receipt logical viewport or scale differs from 1440x900 at 2x");
  ensure(value.pixelWidth === PIXEL_WIDTH && value.pixelHeight === PIXEL_HEIGHT,
    "Receipt pixel size differs from 2880x1800");
  ensure(Number.isInteger(value.elementCount) && value.elementCount > 0 &&
    Array.isArray(value.elements) && value.elementCount === value.elements.length,
  "elementCount does not match nonempty measured elements");
  for (const element of value.elements) {
    ensure(element && ["x", "y", "width", "height"].every(field => Number.isFinite(element[field])) &&
      element.width >= 0 && element.height >= 0, "Receipt contains invalid measured element geometry");
  }
  ensure(Array.isArray(value.issues) && value.issues.length === 0, "Receipt reports geometry issues");
  ensure(Number.isFinite(value.nonUniformPixelRatio) && value.nonUniformPixelRatio > 0.005 &&
    value.nonUniformPixelRatio <= 1, "Receipt lacks nonblank-frame evidence");
  ensure(value.captureScope === "window" && value.requestedCaptureScope === "window",
    "Receipt does not confirm a window capture");
  ensure(value.window?.isVisible === false && value.windowChrome?.windowVisible === false,
    "Receipt does not confirm a hidden capture window");
  ensure(value.window.isKeyWindow !== true && value.windowChrome.keyWindow !== true,
    "Capture window obtained keyboard focus");
  ensure(basename(value.imagePath) === pngName && basename(value.boundsJSONPath) === receiptName,
    "Receipt refers to a different capture pair");
  ensure(typeof value.imageSHA256 === "string" && /^[a-fA-F0-9]{64}$/.test(value.imageSHA256),
    "Missing or malformed imageSHA256");
  const png = readFile(path.join(out, pngName), 64 * 1024 * 1024);
  const size = imageSize(png);
  ensure(size.width === PIXEL_WIDTH && size.height === PIXEL_HEIGHT, "Actual PNG IHDR differs from 2880x1800");
  const sha256 = digest(png);
  ensure(sha256 === value.imageSHA256.toLowerCase(), "Actual PNG SHA-256 disagrees with its receipt");
  if (cliRows) ensure(cliRows.get(key) === sha256, "CLI report and sidecar disagree on the image SHA-256");
  return { scene, theme, png: pngName, receipt: receiptName, imageSHA256: sha256,
    receiptSHA256: receipt.sha256, bytes: png.length, elementCount: value.elementCount };
}
function verifyMatrix(out, scenes, cliRows) {
  const expectedPng = new Set(), expectedReceipts = new Set();
  for (const scene of scenes) for (const theme of THEMES) {
    const stem = pairKey(scene, theme);
    expectedPng.add(stem + "@2x.png");
    expectedReceipts.add(stem + ".bounds.json");
  }
  const entries = fs.readdirSync(out, { withFileTypes: true });
  const pngs = entries.filter(entry => entry.name.toLowerCase().endsWith(".png"));
  const receipts = entries.filter(entry => entry.name.endsWith(".bounds.json"));
  const errors = [];
  if (pngs.length !== EXPECTED_COUNT) errors.push("Expected 780 PNGs; found " + pngs.length);
  if (receipts.length !== EXPECTED_COUNT) errors.push("Expected 780 receipts; found " + receipts.length);
  for (const entry of [...pngs, ...receipts]) {
    if (!entry.isFile() || (!expectedPng.has(entry.name) && !expectedReceipts.has(entry.name))) {
      errors.push("Unexpected or non-file capture entry: " + entry.name);
    }
  }
  for (const entry of entries) if (entry.name.startsWith(".aexus-frame-") && entry.name.endsWith(".pending")) {
    errors.push("Unfinished capture publication: " + entry.name);
  }
  const captures = [], seen = new Set();
  for (const scene of scenes) for (const theme of THEMES) {
    try { captures.push(verifyPair(out, scene, theme, seen, cliRows)); }
    catch (error) { errors.push(pairKey(scene, theme) + ": " + error.message); }
  }
  return { captures, errors, pngCount: pngs.length, receiptCount: receipts.length };
}
function cliReport(file, scenes) {
  const { value, sha256 } = readJson(file, 256 * 1024 * 1024);
  ensure(value?.passed === true && value.count === EXPECTED_COUNT &&
    Array.isArray(value.failures) && value.failures.length === 0 &&
    Array.isArray(value.snapshots) && value.snapshots.length === EXPECTED_COUNT,
  "CLI report does not confirm 780 successful captures");
  const allowedScenes = new Set(scenes), rows = new Map();
  for (const row of value.snapshots) {
    ensure(allowedScenes.has(row.scene) && THEMES.includes(row.theme), "Unexpected scene/theme in CLI report");
    const key = pairKey(row.scene, row.theme);
    ensure(!rows.has(key), "Duplicate scene/theme in CLI report: " + key);
    ensure(typeof row.imageSHA256 === "string" && /^[a-fA-F0-9]{64}$/.test(row.imageSHA256),
      "Missing image SHA-256 in CLI report: " + key);
    rows.set(key, row.imageSHA256.toLowerCase());
  }
  return { rows, sha256 };
}
// Only signal hosts whose DB and log are inside this invocation's private directory.
function requestOwnedStops(directory) {
  let entries;
  try { entries = fs.readdirSync(directory, { withFileTypes: true }); }
  catch (error) { if (error.code === "ENOENT") return; throw error; }
  for (const entry of entries) {
    if (entry.isDirectory()) requestOwnedStops(path.join(directory, entry.name));
  }
  if (fs.existsSync(path.join(directory, "reader.sqlite")) && fs.existsSync(path.join(directory, "desktop.log"))) {
    try { fs.writeFileSync(path.join(directory, "stop"), "", { flag: "wx" }); }
    catch (error) { if (error.code !== "EEXIST" && error.code !== "ENOENT") throw error; }
  }
}
async function capture(reader, host, out, work, scenes) {
  const temporary = path.join(work, "tmp");
  fs.mkdirSync(temporary);
  const database = path.join(work, "reader.sqlite");
  const env = { ...process.env, AEXUS_READER_DB: database, TMPDIR: temporary, TMP: temporary, TEMP: temporary };
  for (const key of ["AEXUS_PDFIUM_PATH", "AEXUS_READER_SOCK", "AEXUS_READER_DEMO",
    "AEXUS_SELFTEST_HOST", "AEXUS_HEADLESS_STOP_FILE"]) delete env[key];
  const args = ["--db", database, "--json", "ui-snapshot", "--headless-host", host,
    "--scene", scenes.join(","), "--theme", THEMES.join(","), "--size", "1440x900",
    "--scale", "2", "--demo", "--out", out];
  const stdout = fs.openSync(path.join(out, "cli-report.json"), "wx");
  let stderr;
  try {
    stderr = fs.openSync(path.join(out, "capture.stderr.log"), "wx");
    const child = spawn(reader, args, { cwd: work, env, windowsHide: true, stdio: ["ignore", stdout, stderr] });
    let interrupted = null, timer;
    const stop = signal => {
      if (interrupted) return;
      interrupted = signal;
      try { requestOwnedStops(work); } catch (error) { console.error(error.message); }
      timer = setTimeout(() => child.kill("SIGTERM"), 1500);
    };
    const interrupt = () => stop("SIGINT"), terminate = () => stop("SIGTERM");
    process.on("SIGINT", interrupt);
    process.on("SIGTERM", terminate);
    try {
      return await new Promise((resolve, reject) => {
        child.once("error", reject);
        child.once("close", (code, signal) => resolve({ code, signal, interrupted }));
      });
    } finally {
      clearTimeout(timer);
      process.removeListener("SIGINT", interrupt);
      process.removeListener("SIGTERM", terminate);
    }
  } finally {
    fs.closeSync(stdout);
    if (stderr !== undefined) fs.closeSync(stderr);
  }
}
async function main() {
  const opt = options(process.argv.slice(2));
  if (opt.help) { console.log(USAGE); return; }
  const frozen = catalog(opt.catalog);
  let reader, host;
  if (opt.verifyOnly) {
    ensure(fs.lstatSync(opt.out).isDirectory(), "--out must be an existing directory for verification");
  } else {
    reader = await executable(opt.reader);
    host = await executable(opt.host);
    // No recursive mkdir: neither an existing output nor its missing parents are overwritten.
    fs.mkdirSync(opt.out);
    opt.out = fs.realpathSync(opt.out);
    fs.writeFileSync(path.join(opt.out, "scenes.json"), frozen.bytes, { flag: "wx" });
  }
  const started = Date.now();
  const report = {
    schemaVersion: 1, scope: "Capture matrix completeness and encoded-file integrity",
    visualComparisonPerformed: false, mode: opt.verifyOnly ? "verify-only" : "capture",
    startedAt: new Date(started).toISOString(),
    catalog: { path: opt.catalog, sha256: frozen.sha256, sceneCount: frozen.scenes.length },
    themes: THEMES, expectedCount: EXPECTED_COUNT,
    pointWidth: POINT_WIDTH, pointHeight: POINT_HEIGHT, scaleFactor: SCALE,
    pixelWidth: PIXEL_WIDTH, pixelHeight: PIXEL_HEIGHT,
    reader, host, errors: [],
  };
  let work, cliRows;
  try {
    if (!opt.verifyOnly) {
      work = fs.mkdtempSync(path.join(os.tmpdir(), "aexus-ui-matrix-"));
      const beforeCapture = Date.now();
      report.cli = await capture(reader.path, host.path, opt.out, work, frozen.scenes);
      report.captureElapsedMs = Date.now() - beforeCapture;
      ensure(report.cli.code === 0 && !report.cli.signal && !report.cli.interrupted,
        "Capture CLI failed: " + JSON.stringify(report.cli));
      const receipt = cliReport(path.join(opt.out, "cli-report.json"), frozen.scenes);
      cliRows = receipt.rows;
      report.cliReportSHA256 = receipt.sha256;
    }
  } catch (error) {
    report.errors.push(error.message);
  } finally {
    if (work) {
      report.privateRoot = work;
      report.privateRootRemoved = false;
      report.cleanupPending = true;
      try {
        requestOwnedStops(work);
        // A successful CLI has returned through its HiddenHost shutdown/wait guard.
        // Failure or interruption does not prove that the hidden host has exited.
        if (report.cli?.code === 0 && !report.cli.signal && !report.cli.interrupted) {
          fs.rmSync(work, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 });
          report.privateRootRemoved = true;
          report.cleanupPending = false;
        } else {
          report.cleanupNote = "Capture failed. Private files and stop markers are retained; verify owned host exit before removing this root.";
        }
      } catch (error) { report.errors.push("Private session cleanup failed at " + work + ": " + error.message); }
    }
  }
  const beforeVerification = Date.now();
  try {
    const checked = verifyMatrix(opt.out, frozen.scenes, cliRows);
    report.pngCount = checked.pngCount;
    report.receiptCount = checked.receiptCount;
    report.verifiedCount = checked.captures.length;
    report.captures = checked.captures;
    report.errors.push(...checked.errors);
  } catch (error) {
    report.errors.push("Matrix verification failed: " + error.message);
  }
  report.verificationElapsedMs = Date.now() - beforeVerification;
  report.elapsedMs = Date.now() - started;
  report.passed = report.errors.length === 0 && report.verifiedCount === EXPECTED_COUNT;
  if (!opt.verifyOnly) {
    const summary = path.join(opt.out, "summary.json");
    fs.writeFileSync(summary, JSON.stringify(report, null, 2) + "\n", { flag: "wx" });
    const { captures, ...overview } = report;
    console.log(JSON.stringify({ ...overview, summary }, null, 2));
  } else {
    // This mode is read-only. Redirect stdout to retain its full verification artifact.
    console.log(JSON.stringify(report, null, 2));
  }
  if (!report.passed) process.exitCode = 1;
}

try { await main(); }
catch (error) {
  console.error("capture-ui-matrix: " + (error instanceof Error ? error.message : String(error)));
  process.exitCode = 1;
}
