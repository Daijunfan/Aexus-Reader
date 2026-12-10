#!/usr/bin/env node
// Same interface: node scripts/compare-reader-perf.mjs BASELINE_CLI CANDIDATE_CLI PDF > report.json
// One bounded ABBA comparison of the existing CLI contract; no desktop host is launched.
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { copyFileSync, mkdtempSync, mkdirSync, readFileSync, realpathSync, rmSync, statSync } from "node:fs";
import { tmpdir, release } from "node:os";
import path from "node:path";

const BLOCKS = 5, NODES = 2000, QUERIES = 100, COMMAND_TIMEOUT_MS = 120000;
const TERMS = ["Theorem", "R-Tree", "FSRS", "Chapter", "精读"];
const PATTERN = ["baseline", "candidate", "candidate", "baseline"];
const started = Date.now(), initialCwd = process.cwd();
const report = {
  schemaVersion: 2, startedAt: new Date(started).toISOString(),
  scope: {
    corpus: "One byte-identical private PDF copy, imported into a private database per variant. OS filesystem caches are not flushed.",
    layout: "First compute_sheet_layout call in each fresh bench CLI process; stress-sheet construction and process startup are outside layoutTreeRightMs. No same-process warm layout or frame pacing is measured.",
    fts: "100 sequential queries per bench process over five fixed terms. Summaries compare per-process query p50/p95; they are not percentiles pooled across all queries.",
    offlinePng: "Wall time of a separate render-page CLI invocation, including process startup, PDF render, PNG encoding and file writing; excludes this harness reading and verifying the PNG.",
    provenance: "CLI hashes identify the measured binaries. rustc and build-related environment below describe this measurement environment, not a proven build toolchain or build flags for either packaged binary.",
  },
  plan: { blocks: BLOCKS, pattern: "ABBA", roles: { A: "baseline", B: "candidate" },
    nodes: NODES, queries: QUERIES, expectedBenchCalls: BLOCKS * PATTERN.length, expectedRunsPerVariant: BLOCKS * 2 },
  statisticsMethod: {
    median: "Sorted middle value, or arithmetic mean of the two middle values for even sample counts.",
    p50NearestRank: "Sorted sample at ceil(0.5 * count), retained separately for comparison with the previous script.",
    mad: "Unscaled median absolute deviation from the standard median.",
  },
  runtime: { node: process.version, nodeExecutable: process.execPath, platform: process.platform,
    arch: process.arch, osRelease: release(), cwd: initialCwd,
    environment: Object.fromEntries(["RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS", "CARGO_BUILD_TARGET",
      "RUSTUP_TOOLCHAIN", "RAYON_NUM_THREADS", "AEXUS_PDFIUM_PATH"].map(key => [key, process.env[key] ?? null])) },
  terms: TERMS, binaries: {}, results: {}, equivalentHits: {},
  hitComparison: "Exact ordered [kind, pageIndex-or-null] lists for the five fixed queries; all original search JSON is retained in commands.",
  commands: [], comparison: {}, errors: [],
};
let root, fixture;
const tasks = {};
const digest = bytes => createHash("sha256").update(bytes).digest("hex");
function ensure(condition, message) { if (!condition) throw new Error(message); }
function fingerprint(file) {
  const resolved = realpathSync(file), stat = statSync(resolved);
  ensure(stat.isFile(), "Expected a regular file: " + file);
  return { path: resolved, bytes: stat.size, sha256: digest(readFileSync(resolved)) };
}
function median(values) {
  const sorted = [...values].sort((a, b) => a - b), middle = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
}
function summarize(values) {
  if (!values.length) return { count: 0, median: null, p50NearestRank: null, min: null, max: null, mad: null };
  const sorted = [...values].sort((a, b) => a - b), center = median(sorted);
  return { count: sorted.length, median: center, p50NearestRank: sorted[Math.ceil(sorted.length / 2) - 1],
    min: sorted[0], max: sorted[sorted.length - 1], mad: median(sorted.map(value => Math.abs(value - center))) };
}
function list(value) {
  if (Array.isArray(value)) return value;
  const rows = value && typeof value === "object" && Object.values(value).find(Array.isArray);
  ensure(Array.isArray(rows), "Expected a JSON row array from the CLI");
  return rows;
}
function execute(program, argv, context, options) {
  const entry = { sequence: report.commands.length + 1, ...context, program, argv: argv.map(String),
    cwd: options.cwd, timeoutMs: options.timeout ?? COMMAND_TIMEOUT_MS, startedAt: new Date().toISOString() };
  report.commands.push(entry);
  const tick = process.hrtime.bigint();
  try {
    const result = spawnSync(program, entry.argv, { encoding: "utf8", maxBuffer: 64 << 20,
      timeout: entry.timeoutMs, windowsHide: true, cwd: options.cwd, env: options.env ?? process.env });
    entry.elapsedMs = Number(process.hrtime.bigint() - tick) / 1e6;
    entry.status = result.status;
    entry.signal = result.signal;
    entry.stdout = result.stdout ?? "";
    entry.stderr = result.stderr ?? "";
    if (result.error) entry.error = { message: result.error.message, code: result.error.code ?? null };
  } catch (error) {
    entry.elapsedMs = Number(process.hrtime.bigint() - tick) / 1e6;
    entry.status = null;
    entry.signal = null;
    entry.stdout = "";
    entry.stderr = "";
    entry.error = { message: error.message, code: error.code ?? null };
  }
  entry.finishedAt = new Date().toISOString();
  return entry;
}
function call(id, phase, command, detail = {}) {
  const task = tasks[id];
  const entry = execute(task.bin, ["--db", task.db, "--json", ...command],
    { variant: id, phase, ...detail }, { cwd: task.root, env: task.env });
  ensure(!entry.error && entry.status === 0 && !entry.signal,
    "Command " + entry.sequence + " failed (" + id + " " + phase + "); original output is retained.");
  try { entry.json = JSON.parse(entry.stdout.trim()); }
  catch (error) {
    entry.parseError = error.message;
    throw new Error("Command " + entry.sequence + " returned invalid JSON; original output is retained.");
  }
  return { value: entry.json, execution: entry };
}

try {
  const args = process.argv.slice(2);
  ensure(args.length === 3, "Expected BASELINE_CLI CANDIDATE_CLI PDF; redirect stdout to a JSON file.");
  const [baseline, candidate, pdf] = args.map(file => path.resolve(file));
  for (const file of [baseline, candidate]) ensure(/^aexus-reader(?:\.exe)?$/i.test(path.basename(file)),
    "Pass a packaged aexus-reader CLI, not a desktop application.");
  report.binaries.baseline = fingerprint(baseline);
  report.binaries.candidate = fingerprint(candidate);
  report.pdf = fingerprint(pdf);
  report.sha256 = report.pdf.sha256;
  report.bytes = report.pdf.bytes;
  ensure(readFileSync(report.pdf.path).subarray(0, 5).equals(Buffer.from("%PDF-")), "Expected a PDF file.");
  root = realpathSync(mkdtempSync(path.join(tmpdir(), "aexus-reader-benchmark-")));
  const fixtures = path.join(root, "fixture");
  mkdirSync(fixtures);
  fixture = path.join(fixtures, path.basename(report.pdf.path));
  copyFileSync(report.pdf.path, fixture);
  ensure(fingerprint(fixture).sha256 === report.pdf.sha256, "PDF changed while preparing the private fixture.");
  report.pdf.benchmarkPath = fixture;
  const rustc = execute("rustc", ["--version", "--verbose"], { phase: "environment" },
    { cwd: initialCwd, timeout: 15000 });
  report.runtime.rustc = { commandSequence: rustc.sequence,
    available: !rustc.error && rustc.status === 0 && !rustc.signal,
    provenance: "Compiler available through PATH at measurement time; binary build provenance remains unspecified." };

  for (const id of ["baseline", "candidate"]) {
    const privateRoot = path.join(root, id), temporary = path.join(privateRoot, "tmp");
    mkdirSync(privateRoot);
    mkdirSync(temporary);
    const db = path.join(privateRoot, "reader.sqlite");
    const overrides = { AEXUS_READER_DB: db, TMPDIR: temporary, TMP: temporary, TEMP: temporary };
    const env = { ...process.env, ...overrides };
    const removed = ["AEXUS_READER_SOCK", "AEXUS_READER_DEMO", "AEXUS_SELFTEST_HOST", "AEXUS_HEADLESS_STOP_FILE"];
    for (const key of removed) delete env[key];
    tasks[id] = { bin: report.binaries[id].path, root: privateRoot, db, env };
    report.results[id] = { runs: [], render: [], environmentOverrides: overrides, removedEnvironment: removed };
    const imported = call(id, "import", ["doc", "import", fixture]).value;
    const doc = imported?.id ? imported : list(imported)[0];
    ensure(doc?.id && Number.isInteger(doc.pageCount) && doc.pageCount > 0, id + " import failed.");
    tasks[id].docId = doc.id;
    report.results[id].pageCount = doc.pageCount;
    report.results[id].hits = Object.fromEntries(TERMS.map(term => {
      const rows = list(call(id, "search", ["search", "query", term, "--limit", "50"], { term }).value);
      return [term, rows.map(row => [row.kind, row.pageIndex ?? null])];
    }));
  }
  const pageCount = report.results.baseline.pageCount;
  ensure(pageCount === report.results.candidate.pageCount, "Imported PDF page counts differ.");
  for (const term of TERMS) report.equivalentHits[term] =
    JSON.stringify(report.results.baseline.hits[term]) === JSON.stringify(report.results.candidate.hits[term]);
  ensure(Object.values(report.equivalentHits).every(Boolean), "Ordered PDF search hits differ; performance comparison is not equivalent.");

  for (let block = 0; block < BLOCKS; block++) for (const [position, id] of PATTERN.entries()) {
    const { value, execution } = call(id, "bench",
      ["bench", "run", "--nodes", NODES, "--queries", QUERIES], { block: block + 1, position: position + 1 });
    ensure(value.nodeCount === NODES && value.ftsQuerySampleCount === QUERIES &&
      [value.ftsQueryP50Ms, value.ftsQueryP95Ms, value.layoutTreeRightMs].every(number => Number.isFinite(number) && number >= 0),
    id + " returned an invalid benchmark report at command " + execution.sequence);
    report.results[id].runs.push({ block: block + 1, position: position + 1, commandSequence: execution.sequence,
      ftsP50Ms: value.ftsQueryP50Ms, ftsP95Ms: value.ftsQueryP95Ms, layoutMs: value.layoutTreeRightMs });
  }

  const pages = [...new Set([0, 1, Math.floor(pageCount / 4), Math.floor(pageCount / 2), pageCount - 1]
    .filter(page => page >= 0 && page < pageCount))];
  report.renderPages = pages;
  for (const [index, page] of [...pages, ...[...pages].reverse()].entries()) {
    for (const id of index % 2 ? ["candidate", "baseline"] : ["baseline", "candidate"]) {
      const task = tasks[id], output = path.join(task.root, "page.png");
      rmSync(output, { force: true });
      const { execution } = call(id, "render",
        ["doc", "render-page", task.docId, "--page", page, "--scale", "1.5", "--theme", "lightWhite", "--out", output],
        { page, renderRound: index + 1 });
      const png = readFileSync(output);
      ensure(png.length >= 33 && png.subarray(0, 8).equals(Buffer.from("89504e470d0a1a0a", "hex")) &&
        png.readUInt32BE(8) === 13 && png.toString("ascii", 12, 16) === "IHDR", "Invalid rendered PNG.");
      const width = png.readUInt32BE(16), height = png.readUInt32BE(20);
      ensure(width > 0 && height > 0, "Rendered PNG has empty dimensions.");
      report.results[id].render.push({ page, commandSequence: execution.sequence, elapsedMs: execution.elapsedMs,
        width, height, bytes: png.length, sha256: digest(png) });
    }
  }
} catch (error) {
  report.errors.push(error instanceof Error ? error.message : String(error));
} finally {
  for (const [id, result] of Object.entries(report.results)) {
    result.statistics = Object.fromEntries(["ftsP50Ms", "ftsP95Ms", "layoutMs"]
      .map(metric => [metric, summarize(result.runs.map(run => run[metric]))]));
    result.statistics.offlinePngMs = summarize(result.render.map(run => run.elapsedMs));
    result.medians = Object.fromEntries(Object.entries(result.statistics).map(([metric, value]) => [metric, value.median]));
    result.p50NearestRank = Object.fromEntries(Object.entries(result.statistics).map(([metric, value]) => [metric, value.p50NearestRank]));
    try {
      result.binaryAfter = fingerprint(report.binaries[id].path);
      result.binaryUnchanged = result.binaryAfter.sha256 === report.binaries[id].sha256 &&
        result.binaryAfter.bytes === report.binaries[id].bytes;
      if (!result.binaryUnchanged) report.errors.push(id + " binary changed during measurement.");
    } catch (error) { report.errors.push(id + " final binary check: " + error.message); }
  }
  const a = report.results.baseline?.statistics, b = report.results.candidate?.statistics;
  if (a && b) for (const metric of ["ftsP50Ms", "ftsP95Ms", "layoutMs", "offlinePngMs"]) {
    const before = a[metric].median, after = b[metric].median;
    if (before !== null && after !== null) report.comparison[metric] = {
      baselineMedianMs: before, candidateMedianMs: after, deltaMs: after - before,
      deltaPercent: before === 0 ? null : (after / before - 1) * 100,
    };
  }
  if (fixture) try {
    ensure(fingerprint(fixture).sha256 === report.pdf.sha256, "Private PDF bytes changed during measurement.");
  } catch (error) { report.errors.push(error.message); }
  if (root) try { rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 }); }
  catch (error) { report.errors.push("Private benchmark cleanup failed at " + root + ": " + error.message); }
  report.elapsedMs = Date.now() - started;
  report.completedAt = new Date().toISOString();
  report.measurementComplete = report.errors.length === 0 && ["baseline", "candidate"].every(id =>
    report.results[id]?.runs.length === BLOCKS * 2 &&
    report.results[id]?.render.length === report.renderPages?.length * 2);
  report.performanceVerdict = "Descriptive comparison for the existing M2-005 layout regression review; measurement completeness is not a performance pass.";
  console.log(JSON.stringify(report, null, 2));
  if (!report.measurementComplete) process.exitCode = 1;
}
