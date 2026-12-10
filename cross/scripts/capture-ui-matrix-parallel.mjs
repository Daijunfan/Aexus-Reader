#!/usr/bin/env node
// Parallel capture orchestration. The existing serial helper remains the PNG/receipt verifier.
// This verifies complete, authentic captures; it does not claim visual equivalence.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createHash } from "node:crypto";
import { spawn, execFile } from "node:child_process";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { performance } from "node:perf_hooks";

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(SCRIPT_DIR, "..");
const VERIFIER = path.join(SCRIPT_DIR, "capture-ui-matrix.mjs");
const DEFAULT_CATALOG = path.join(REPO, "Docs/audits/2026-12-10-v4-ui/reproduce/scenes.json");
const THEMES = ["lightWhite", "darkBlack", "softGray", "warmParchment", "eyeCareGreen"];
const EXPECTED_COUNT = 780;
const USAGE = "Usage: node scripts/capture-ui-matrix-parallel.mjs --reader PATH --host PATH " +
  "--out NEW_DIR [--catalog JSON] [--workers 1|2|3]\n" +
  "       node scripts/capture-ui-matrix-parallel.mjs --verify-only --out EXISTING_DIR [--catalog JSON]";
const executeFile = promisify(execFile);

const PROGRESS_POLL_MS = 5_000;
const NO_PROGRESS_MS = 300_000;
const CONTROL_DEADLINE_MS = 30_000;
const HOST_READY_ALLOWANCE_MS = 45_000; // Current CLI: 35s startup + 8s hidden-window check.
const STOP_GRACE_MS = 5_000;
function workerBudgetMs(worker) {
  // A worker may retain both ordinary and empty-library hosts. Each pair has
  // prepare + screenshot RPCs; allow another 10s for PNG decoding/publication.
  // This is an explicit watchdog budget, not a promised upper bound on disk IO.
  return 2 * HOST_READY_ALLOWANCE_MS
    + worker.expectedCount * (2 * CONTROL_DEADLINE_MS + 10_000) + 30_000;
}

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
function options(args) {
  if (args.includes("--help") || args.includes("-h")) return { help: true };
  const parsed = { verifyOnly: false, catalog: DEFAULT_CATALOG }, seen = new Set();
  for (let index = 0; index < args.length; index++) {
    const flag = args[index];
    ensure(!seen.has(flag), "Repeated argument: " + flag);
    seen.add(flag);
    if (flag === "--verify-only") { parsed.verifyOnly = true; continue; }
    ensure(["--reader", "--host", "--out", "--catalog", "--workers"].includes(flag),
      "Unknown argument: " + flag + "\n" + USAGE);
    const value = args[++index];
    ensure(typeof value === "string" && value.length > 0 && !value.startsWith("--"),
      "Missing value for " + flag);
    if (flag === "--workers") {
      ensure(/^[1-3]$/.test(value), "--workers must be 1, 2 or 3");
      parsed.workers = Number(value);
    } else parsed[flag.slice(2)] = path.resolve(value);
  }
  ensure(parsed.out, "--out is required\n" + USAGE);
  ensure(parsed.verifyOnly || (parsed.reader && parsed.host), "--reader and --host are required");
  ensure(!parsed.verifyOnly || (!parsed.reader && !parsed.host), "--verify-only accepts no executables");
  return parsed;
}
function writeJson(file, value) {
  fs.writeFileSync(file, JSON.stringify(value, null, 2) + "\n", { flag: "wx" });
}
function key(scene, theme) { return scene + "__" + theme; }
function basename(value) {
  return typeof value === "string" ? value.replace(/\\/g, "/").split("/").pop() : undefined;
}
function planFor(frozen, count) {
  ensure(Number.isInteger(count) && count >= 1 && count <= 3, "Invalid worker count in capture plan");
  return {
    schemaVersion: 1, catalogSHA256: frozen.sha256, workerCount: count, themes: THEMES,
    workers: Array.from({ length: count }, (_, index) => {
      const scenes = frozen.scenes.filter((_, sceneIndex) => sceneIndex % count === index);
      return { id: index + 1, scenes, expectedCount: scenes.length * THEMES.length,
        report: "cli-report-" + (index + 1) + ".json", stderr: "capture-" + (index + 1) + ".stderr.log" };
    }),
  };
}
// scene_cli creates <worker>/tmp/<tempdir>/{library,empty}. Never descend into
// browser profiles; a locked profile must not prevent a sibling host from stopping.
function requestOwnedStops(worker) {
  const errors = [];
  const visit = (directory, remaining) => {
    try {
      if (remaining > 0) {
        for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
          if (entry.isDirectory() && (remaining !== 1 || ["library", "empty"].includes(entry.name))) {
            visit(path.join(directory, entry.name), remaining - 1);
          }
        }
      } else if (["reader.sqlite", "desktop.log"].every(name => fs.lstatSync(path.join(directory, name)).isFile())) {
        fs.writeFileSync(path.join(directory, "stop"), "", { flag: "wx" });
      }
    } catch (error) {
      if (error.code !== "ENOENT" && error.code !== "EEXIST") errors.push(error.message);
    }
  };
  visit(path.join(worker, "tmp"), 2);
  return errors;
}
async function captureWorker(reader, host, out, root, worker) {
  const work = path.join(root, "worker-" + worker.id), temporary = path.join(work, "tmp");
  fs.mkdirSync(work);
  fs.mkdirSync(temporary);
  const database = path.join(work, "reader.sqlite");
  const env = { ...process.env, AEXUS_READER_DB: database, TMPDIR: temporary, TMP: temporary, TEMP: temporary };
  for (const name of ["AEXUS_PDFIUM_PATH", "AEXUS_READER_SOCK", "AEXUS_READER_DEMO",
    "AEXUS_SELFTEST_HOST", "AEXUS_HEADLESS_STOP_FILE",
    "WEBVIEW2_USER_DATA_FOLDER", "WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS"]) delete env[name];
  const args = ["--db", database, "--json", "ui-snapshot", "--headless-host", host,
    "--scene", worker.scenes.join(","), "--theme", THEMES.join(","), "--size", "1440x900",
    "--scale", "2", "--demo", "--out", out];
  const stdout = fs.openSync(path.join(out, worker.report), "wx"), started = performance.now();
  const deadlineMs = workerBudgetMs(worker);
  let stderr;
  try {
    stderr = fs.openSync(path.join(out, worker.stderr), "wx");
    const child = spawn(reader, args, { cwd: work, env, windowsHide: true, stdio: ["ignore", stdout, stderr] });
    const published = new Set(), stopErrors = [];
    let lastProgress = started, lastPublishedPair = null;
    let interrupted = null, termTimer, killTimer, progressTimer;
    const requestStop = () => {
      stopErrors.push(...requestOwnedStops(work));
    };
    const killOwnedCli = signal => {
      try { child.kill(signal); } catch (error) { stopErrors.push(signal + ": " + error.message); }
    };
    const stop = reason => {
      if (interrupted) return;
      interrupted = reason;
      // Keep stop files and DB/log evidence on abnormal exit. Terminating this
      // child cannot prove that all of its native hosts have exited.
      requestStop();
      termTimer = setTimeout(() => { requestStop(); killOwnedCli("SIGTERM"); }, STOP_GRACE_MS);
      killTimer = setTimeout(() => { requestStop(); killOwnedCli("SIGKILL"); }, 2 * STOP_GRACE_MS);
    };
    const inspectProgress = () => {
      if (interrupted) return;
      try {
        for (const scene of worker.scenes) for (const theme of THEMES) {
          const pair = key(scene, theme);
          if (published.has(pair)) continue;
          let stat;
          try { stat = fs.lstatSync(path.join(out, pair + ".bounds.json")); }
          catch (error) { if (error.code === "ENOENT") continue; throw error; }
          ensure(stat.isFile() && !stat.isSymbolicLink(), "Non-file progress receipt: " + pair);
          // Sidecars are published last by capture_frame::publish_pair. This only
          // measures forward progress; the full verifier still checks every byte.
          published.add(pair);
          lastPublishedPair = pair;
          lastProgress = performance.now();
        }
        const now = performance.now();
        if (now - started >= deadlineMs) stop("workerDeadline");
        else if (now - lastProgress >= NO_PROGRESS_MS) stop("noCaptureProgress");
      } catch (error) {
        stopErrors.push("Progress inspection: " + error.message);
        stop("progressInspectionFailed");
      }
    };
    const interrupt = () => stop("SIGINT"), terminate = () => stop("SIGTERM");
    process.on("SIGINT", interrupt);
    process.on("SIGTERM", terminate);
    progressTimer = setInterval(inspectProgress, PROGRESS_POLL_MS);
    try {
      // A failed signal also emits "error"; only "close" proves this CLI has exited.
      const status = await new Promise(resolve => {
        child.on("error", error => {
          stopErrors.push("CLI: " + error.message);
          stop("childError");
        });
        child.once("close", (code, signal) => {
          if (code !== 0 || signal || interrupted) requestStop();
          resolve({ code, signal, interrupted });
        });
      });
      return {
        id: worker.id, ...status, cliPid: child.pid, privateRoot: work,
        elapsedMs: Math.round(performance.now() - started), deadlineMs, noProgressBudgetMs: NO_PROGRESS_MS,
        observedPublishedPairCount: published.size, lastObservedPublishedPair: lastPublishedPair,
        lastProgressElapsedMs: Math.round(lastProgress - started), stopErrors,
      };
    } finally {
      clearTimeout(termTimer);
      clearTimeout(killTimer);
      clearInterval(progressTimer);
      process.removeListener("SIGINT", interrupt);
      process.removeListener("SIGTERM", terminate);
    }
  } finally {
    fs.closeSync(stdout);
    if (stderr !== undefined) fs.closeSync(stderr);
  }
}
async function capture(reader, host, out, plan) {
  const result = { schemaVersion: 1, workers: [], cleanupErrors: [], privateRootRemoved: false };
  let work;
  try {
    work = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "aexus-ui-matrix-parallel-")));
    result.privateRoot = work;
    const settled = await Promise.allSettled(plan.workers.map(worker =>
      captureWorker(reader, host, out, work, worker)));
    result.workers = settled.map((entry, index) => entry.status === "fulfilled" ? entry.value : {
      id: plan.workers[index].id, code: null, signal: null, interrupted: null,
      error: entry.reason instanceof Error ? entry.reason.message : String(entry.reason),
    });
  } catch (error) {
    result.startupError = error.message;
  } finally {
    if (work) {
      const allClosedCleanly = !result.startupError && result.workers.length === plan.workerCount
        && result.workers.every(worker => worker.code === 0 && worker.signal === null
          && worker.interrupted === null && !worker.error && worker.stopErrors?.length === 0);
      if (!allClosedCleanly) {
        for (const worker of plan.workers) {
          result.cleanupErrors.push(...requestOwnedStops(path.join(work, "worker-" + worker.id)));
        }
        result.cleanupErrors.push("Private root retained at " + work
          + "; at least one CLI did not close cleanly. Hidden-host exit is not verified."
          + " Stop markers remain in place; Manager must verify owned processes before removing this root.");
      } else {
        try {
          // Normal CLI return ran HiddenHost::drop, including child kill+wait.
          fs.rmSync(work, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 });
          result.privateRootRemoved = true;
        } catch (error) { result.cleanupErrors.push("Private cleanup failed at " + work + ": " + error.message); }
      }
    }
  }
  writeJson(path.join(out, "capture-results.json"), result);
}
function reportedRows(value, scenes) {
  const count = scenes.length * THEMES.length;
  ensure(value?.passed === true && value.count === count &&
    Array.isArray(value.failures) && value.failures.length === 0 &&
    Array.isArray(value.snapshots) && value.snapshots.length === count,
  "CLI did not report exactly " + count + " successful captures");
  const allowed = new Set(scenes), rows = new Map();
  for (const row of value.snapshots) {
    ensure(allowed.has(row.scene) && THEMES.includes(row.theme), "CLI reported a pair outside its worker bucket");
    const pair = key(row.scene, row.theme);
    ensure(!rows.has(pair), "Duplicate CLI pair: " + pair);
    ensure(typeof row.imageSHA256 === "string" && /^[a-fA-F0-9]{64}$/.test(row.imageSHA256),
      "Missing CLI SHA-256: " + pair);
    ensure(basename(row.imagePath) === pair + "@2x.png" &&
      basename(row.boundsJSONPath) === pair + ".bounds.json", "CLI output names disagree: " + pair);
    rows.set(pair, row);
  }
  // Unique valid pairs with the exact Cartesian-product count cannot omit a pair.
  return rows;
}
function evidence(out, plan, errors) {
  const rows = new Map(), reports = [];
  let results;
  try {
    results = readJson(path.join(out, "capture-results.json"));
    const value = results.value;
    ensure(value?.schemaVersion === 1 && Array.isArray(value.workers) &&
      value.workers.length === plan.workerCount && Array.isArray(value.cleanupErrors),
    "Capture exit/cleanup results are incomplete");
    if (value.privateRootRemoved !== true) errors.push("Private capture directory cleanup not confirmed");
    if (value.startupError) errors.push("Capture startup: " + value.startupError);
    errors.push(...value.cleanupErrors.map(error => "Capture cleanup: " + String(error)));
    for (const worker of plan.workers) {
      const matches = value.workers.filter(status => status.id === worker.id);
      ensure(matches.length === 1, "Missing or duplicate process status for worker " + worker.id);
      const status = matches[0];
      ensure(status.code === 0 && status.signal === null && status.interrupted === null && !status.error &&
        Array.isArray(status.stopErrors) && status.stopErrors.length === 0,
        "Worker " + worker.id + " did not exit cleanly: " + JSON.stringify(status));
    }
  } catch (error) { errors.push("Process evidence: " + error.message); }
  const expected = new Set(plan.workers.map(worker => worker.report));
  for (const name of fs.readdirSync(out)) if (/^cli-report-\d+\.json$/.test(name) && !expected.has(name)) {
    errors.push("Unexpected worker report: " + name);
  }
  for (const worker of plan.workers) {
    const metadata = { id: worker.id, file: worker.report, expectedCount: worker.expectedCount };
    reports.push(metadata);
    try {
      const raw = readJson(path.join(out, worker.report), 256 * 1024 * 1024);
      metadata.sha256 = raw.sha256;
      metadata.count = raw.value?.count;
      metadata.passed = raw.value?.passed;
      metadata.failures = raw.value?.failures;
      for (const [pair, row] of reportedRows(raw.value, worker.scenes)) {
        ensure(!rows.has(pair), "Pair repeated between workers: " + pair);
        rows.set(pair, row);
      }
    } catch (error) {
      metadata.validationError = error.message;
      errors.push(worker.report + ": " + error.message);
    }
  }
  ensure(rows.size <= EXPECTED_COUNT, "Worker reports exceeded the matrix");
  if (rows.size !== EXPECTED_COUNT) errors.push("Validated CLI pairs: " + rows.size + "; expected 780");
  return { rows, reports, results: results?.value, resultsSHA256: results?.sha256 };
}
async function verifyFiles(out, catalogPath) {
  // Reuse the installed serial verifier's PNG structure, SHA, viewport, geometry and hidden-window checks.
  let stdout = "", stderr = "", processError;
  try {
    ({ stdout, stderr } = await executeFile(process.execPath,
      [VERIFIER, "--verify-only", "--out", out, "--catalog", catalogPath],
      { windowsHide: true, maxBuffer: 16 * 1024 * 1024 }));
  } catch (error) {
    stdout = error.stdout || "";
    stderr = error.stderr || "";
    processError = error.message;
  }
  let value;
  try { value = JSON.parse(stdout); }
  catch { throw new Error("File verifier did not return JSON: " + (stderr || processError || stdout)); }
  ensure(value?.schemaVersion === 1 && Array.isArray(value.errors) && Array.isArray(value.captures),
    "File verifier returned an incompatible report");
  if (processError && value.passed === true) value.errors.push("Verifier process failed: " + processError);
  return { value, stdout, stderr };
}
async function main() {
  const opt = options(process.argv.slice(2));
  if (opt.help) { console.log(USAGE); return; }
  const frozen = catalog(opt.catalog), verifierSHA256 = digest(readFile(VERIFIER));
  let plan, reader, host;
  if (opt.verifyOnly) {
    const stat = fs.lstatSync(opt.out);
    ensure(stat.isDirectory() && !stat.isSymbolicLink(), "--out must be an ordinary existing directory");
    opt.out = fs.realpathSync(opt.out);
    const saved = readJson(path.join(opt.out, "capture-plan.json"));
    plan = planFor(frozen, opt.workers ?? saved.value?.workerCount);
    ensure(JSON.stringify(saved.value) === JSON.stringify(plan), "Capture plan differs from catalog/worker partition");
  } else {
    [reader, host] = await Promise.all([executable(opt.reader), executable(opt.host)]);
    plan = planFor(frozen, opt.workers ?? 3);
    fs.mkdirSync(opt.out); // Refuse an existing directory; do not overwrite any capture or metadata.
    opt.out = fs.realpathSync(opt.out);
    fs.writeFileSync(path.join(opt.out, "scenes.json"), frozen.bytes, { flag: "wx" });
    writeJson(path.join(opt.out, "capture-plan.json"), plan);
  }
  const started = Date.now(), errors = [];
  if (!opt.verifyOnly) {
    try { await capture(reader.path, host.path, opt.out, plan); }
    catch (error) { errors.push("Capture orchestration: " + error.message); }
  }
  const observed = evidence(opt.out, plan, errors);
  let files;
  try {
    files = await verifyFiles(opt.out, opt.catalog);
    errors.push(...files.value.errors);
    ensure(files.value.expectedCount === EXPECTED_COUNT && files.value.verifiedCount === EXPECTED_COUNT &&
      files.value.pngCount === EXPECTED_COUNT && files.value.receiptCount === EXPECTED_COUNT &&
      files.value.passed === true, "File verifier did not validate the full 780-pair matrix");
    const seen = new Set();
    for (const item of files.value.captures) {
      const pair = key(item.scene, item.theme), row = observed.rows.get(pair);
      ensure(!seen.has(pair) && row && row.imageSHA256.toLowerCase() === item.imageSHA256,
        "Worker CLI and actual file verifier disagree: " + pair);
      seen.add(pair);
    }
    ensure(seen.size === EXPECTED_COUNT, "File verifier omitted a CLI pair");
  } catch (error) { errors.push("File verification: " + error.message); }
  let aggregateSHA256;
  if (opt.verifyOnly) {
    try {
      const aggregate = readJson(path.join(opt.out, "cli-report.json"), 256 * 1024 * 1024);
      const rows = reportedRows(aggregate.value, frozen.scenes);
      for (const [pair, row] of rows) ensure(
        JSON.stringify(row) === JSON.stringify(observed.rows.get(pair)),
        "Aggregated CLI row differs from its original worker report: " + pair);
      ensure(JSON.stringify(aggregate.value.workerReports) === JSON.stringify(observed.reports),
        "Aggregate worker provenance differs from the original reports");
      aggregateSHA256 = aggregate.sha256;
    } catch (error) { errors.push("Aggregate verification: " + error.message); }
  } else if (errors.length === 0) {
    // Only aggregate complete, validated source reports; never manufacture a missing worker's rows or failures.
    const snapshots = frozen.scenes.flatMap(scene => THEMES.map(theme => observed.rows.get(key(scene, theme))));
    const aggregate = { count: snapshots.length, outputDirectory: opt.out, snapshots,
      failures: [], passed: true, workerReports: observed.reports };
    const bytes = JSON.stringify(aggregate, null, 2) + "\n";
    fs.writeFileSync(path.join(opt.out, "cli-report.json"), bytes, { flag: "wx" });
    aggregateSHA256 = digest(bytes);
  }
  const report = {
    ...files?.value, schemaVersion: 1, scope: "Parallel capture completeness and encoded-file integrity",
    visualComparisonPerformed: false, mode: opt.verifyOnly ? "verify-only" : "capture",
    startedAt: new Date(started).toISOString(), elapsedMs: Date.now() - started,
    workerCount: plan.workerCount, catalog: { path: opt.catalog, sha256: frozen.sha256, sceneCount: frozen.scenes.length },
    themes: THEMES, expectedCount: EXPECTED_COUNT, reader, host, verifierSHA256,
    workers: observed.results, workerResultsSHA256: observed.resultsSHA256,
    workerReports: observed.reports, cliReportSHA256: aggregateSHA256,
    errors, passed: errors.length === 0 && files?.value.verifiedCount === EXPECTED_COUNT,
  };
  if (opt.verifyOnly) console.log(JSON.stringify(report, null, 2));
  else {
    if (files) {
      fs.writeFileSync(path.join(opt.out, "file-verification.json"), files.stdout, { flag: "wx" });
      if (files.stderr) fs.writeFileSync(path.join(opt.out, "file-verification.stderr.log"), files.stderr, { flag: "wx" });
    }
    const summary = path.join(opt.out, "summary.json");
    writeJson(summary, report);
    const { captures, ...overview } = report;
    console.log(JSON.stringify({ ...overview, summary }, null, 2));
  }
  if (!report.passed) process.exitCode = 1;
}

try { await main(); }
catch (error) {
  console.error("capture-ui-matrix-parallel: " + (error instanceof Error ? error.message : String(error)));
  process.exitCode = 1;
}
