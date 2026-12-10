#!/usr/bin/env node
// Verify the mounted bundle from an isolated cwd, without source-tree fallbacks.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const [appArgument, receiptArgument] = process.argv.slice(2);
const receiptPath = receiptArgument ? path.resolve(receiptArgument) : undefined;
let app, work, options, lastCommand;
let workRemoved = false, phase = "prepare";
const run = (file, args) => {
  lastCommand = { file, args: [...args] };
  return execFileSync(file, args, options);
};
const json = (file, args) => JSON.parse(run(file, args).trim());
const digest = file => createHash("sha256").update(fs.readFileSync(file)).digest("hex");

// Visit only this invocation's fresh private root. Directory symlinks are not
// followed; a stop marker is considered only beside this host's ordinary DB/log.
function requestOwnedStops(directory, requested) {
  let entries;
  try { entries = fs.readdirSync(directory, { withFileTypes: true }); }
  catch (error) { if (error.code === "ENOENT") return; throw error; }
  for (const entry of entries) if (entry.isDirectory()) {
    requestOwnedStops(path.join(directory, entry.name), requested);
  }
  const ordinary = name => {
    try {
      const stat = fs.lstatSync(path.join(directory, name));
      return stat.isFile() && !stat.isSymbolicLink();
    } catch (error) { if (error.code === "ENOENT") return false; throw error; }
  };
  if (ordinary("reader.sqlite") && ordinary("desktop.log")) {
    const stop = path.join(directory, "stop");
    try { fs.writeFileSync(stop, "", { flag: "wx" }); requested.push(stop); }
    catch (error) {
      if (error.code === "EEXIST") requested.push(stop);
      else if (error.code !== "ENOENT") throw error;
    }
  }
}
function failureDetails(error) {
  return {
    name: error?.name, message: error instanceof Error ? error.message : String(error),
    stack: error?.stack, code: error?.code, status: error?.status,
    signal: error?.signal, pid: error?.pid,
    stdout: error?.stdout?.toString(), stderr: error?.stderr?.toString(),
    actual: error?.actual, expected: error?.expected,
  };
}

try {
  if (!appArgument || process.platform !== "darwin") {
    throw Error("Usage: node scripts/verify-macos-bundle.mjs APP_PATH [RECEIPT_JSON] on macOS");
  }
  app = fs.realpathSync(appArgument);
  assert.equal(path.basename(app), "Aexus-Reader-cross.app");
  const desktop = path.join(app, "Contents/MacOS/aexus-reader-app");
  const reader = path.join(app, "Contents/MacOS/aexus-reader");
  const mind = path.join(app, "Contents/MacOS/aexus-mind");
  const pdfium = path.join(app, "Contents/Resources/resources/pdfium/libpdfium.dylib");
  work = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "aexus-cross-bundle-smoke-")));
  const temporary = path.join(work, "tmp");
  fs.mkdirSync(temporary);
  const env = { ...process.env, AEXUS_READER_DB: path.join(work, "reader.sqlite"),
    TMPDIR: temporary, TMP: temporary, TEMP: temporary };
  delete env.AEXUS_PDFIUM_PATH;
  options = { cwd: work, env, encoding: "utf8", timeout: 180_000, maxBuffer: 32 << 20 };
  phase = "bundle";
  for (const file of [desktop, reader, mind, pdfium]) {
    assert.ok(fs.statSync(file).isFile(), "Missing bundle file: " + path.relative(app, file));
    run("lipo", [file, "-verify_arch", "arm64"]);
  }
  assert.equal(fs.realpathSync(pdfium), pdfium, "Bundled PDFium must remain inside its expected resource path");
  for (const candidate of [
    path.join(path.dirname(reader), "libpdfium.dylib"),
    path.join(path.dirname(reader), "resources/pdfium/libpdfium.dylib"),
  ]) {
    assert.equal(fs.existsSync(candidate), false, "Unexpected higher-priority bundled PDFium candidate: " + candidate);
  }
  run("codesign", ["--verify", "--deep", "--strict", app]);
  const identifier = run("/usr/libexec/PlistBuddy", ["-c", "Print :CFBundleIdentifier", path.join(app, "Contents/Info.plist")]).trim();
  assert.equal(identifier, "com.aexus.reader.cross");
  const minimumSystemVersion = run("/usr/libexec/PlistBuddy", ["-c", "Print :LSMinimumSystemVersion", path.join(app, "Contents/Info.plist")]).trim();
  const commands = run("otool", ["-l", desktop]).split(/\nLoad command \d+\n/);
  const buildVersion = commands.find(command => /\bcmd LC_BUILD_VERSION\b/.test(command));
  const binaryMinimum = buildVersion?.match(/\bminos (\d+(?:\.\d+){0,2})/)?.[1];
  const normalizedVersion = version => version.split(".").map(Number).concat([0, 0]).slice(0, 3);
  assert.ok(binaryMinimum, "Desktop Mach-O has no minimum macOS version");
  assert.deepEqual(normalizedVersion(binaryMinimum), normalizedVersion(minimumSystemVersion),
    "Desktop Mach-O and bundle minimum macOS versions differ");
  const binaryMinimums = { [path.relative(app, desktop)]: binaryMinimum };
  for (const file of [reader, mind, pdfium]) {
    const loads = run("otool", ["-arch", "arm64", "-l", file]).split(/\nLoad command \d+\n/);
    const modern = loads.find(command => /\bcmd LC_BUILD_VERSION\b/.test(command));
    const legacy = loads.find(command => /\bcmd LC_VERSION_MIN_MACOSX\b/.test(command));
    const minimum = modern?.match(/\bminos (\d+(?:\.\d+){0,2})/)?.[1]
      ?? legacy?.match(/\bversion (\d+(?:\.\d+){0,2})/)?.[1];
    assert.ok(minimum, "Bundled Mach-O has no minimum macOS version: " + path.relative(app, file));
    const required = normalizedVersion(minimum), supported = normalizedVersion(minimumSystemVersion);
    let order = 0;
    for (let index = 0; index < 3 && order === 0; index++) order = required[index] - supported[index];
    assert.ok(order <= 0, path.relative(app, file) + " requires macOS " + minimum
      + ", newer than the bundle minimum " + minimumSystemVersion);
    binaryMinimums[path.relative(app, file)] = minimum;
  }
  for (const framework of ["Translation", "_Translation_SwiftUI"]) {
    const load = commands.find(command => command.includes("/" + framework + ".framework/"));
    assert.ok(load && /\bcmd LC_LOAD_WEAK_DYLIB\b/.test(load), framework + " must remain weak-linked");
  }
  const runtimePaths = commands.filter(command => /\bcmd LC_RPATH\b/.test(command))
    .map(command => command.match(/\bpath (.+) \(offset/)?.[1]);
  const linkedLibraries = commands.filter(command => /\bcmd LC_LOAD_(?:WEAK_)?DYLIB\b/.test(command))
    .map(command => command.match(/\bname (.+) \(offset/)?.[1]);
  for (const location of [...runtimePaths, ...linkedLibraries]) {
    assert.ok(location && !/^\/(?:Applications|Users|Library\/Developer)\//.test(location),
      "Bundle depends on a build-machine runtime path: " + location);
  }
  phase = "reader-selftest";
  const selftest = json(reader, ["--db", env.AEXUS_READER_DB, "--json", "selftest"]);
  assert.equal(selftest.ok, true, "Installed reader selftest failed");
  assert.equal(selftest.pdfiumAvailable, true, "Installed reader cannot load bundled PDFium");
  phase = "mind-cli";
  const skeletons = json(mind, ["skeletons", "--json"]);
  assert.ok(Array.isArray(skeletons) ? skeletons.length > 0 : Object.keys(skeletons).length > 0);
  phase = "interaction";
  const interaction = json(reader, ["--json", "selftest", "interaction", "--headless-host", desktop]);
  assert.equal(interaction.passed, true, "Invisible installed WebView interaction failed");
  phase = "snapshots";
  const out = path.join(work, "snapshots");
  json(reader, ["--db", env.AEXUS_READER_DB, "--json", "ui-snapshot",
    "--headless-host", desktop, "--scene", "library-docs,study-split,review-front",
    "--theme", "lightWhite,darkBlack", "--size", "1320x840", "--scale", "2",
    "--demo", "--out", out]);
  const receipts = fs.readdirSync(out).filter(name => name.endsWith(".bounds.json"));
  assert.equal(receipts.length, 6, "Expected three scenes in both appearances");
  const captures = receipts.map(name => {
    const file = path.join(out, name);
    const receipt = JSON.parse(fs.readFileSync(file, "utf8"));
    assert.equal(receipt.pixelWidth, 2640);
    assert.equal(receipt.pixelHeight, 1680);
    assert.ok(receipt.elementCount > 0);
    const png = path.join(out, name.replace(".bounds.json", "@2x.png"));
    assert.equal(receipt.imageSHA256.toLowerCase(), digest(png));
    return { scene: receipt.scene, theme: receipt.theme, sha256: digest(png) };
  });
  const report = {
    passed: true, identifier, architecture: "arm64", bundledPdfium: true,
    minimumSystemVersion, binaryMinimum, binaryMinimums, translationWeakLinked: true, runtimePaths, linkedLibraries,
    signatureVerified: true, selftest, interaction,
    binaries: Object.fromEntries([desktop, reader, mind, pdfium].map(file => [
      path.relative(app, file), { bytes: fs.statSync(file).size, sha256: digest(file) },
    ])), captures,
  };
  phase = "cleanup";
  // All synchronous CLI calls have actually returned zero and their HiddenHost
  // guards have performed shutdown/kill+wait. Only this success path removes work.
  fs.rmSync(work, { recursive: true, force: true });
  workRemoved = true;
  report.privateRoot = work;
  report.privateRootRemoved = true;
  report.cleanupPending = false;
  phase = "receipt";
  if (receiptPath) fs.writeFileSync(receiptPath, JSON.stringify(report, null, 2) + "\n");
  console.log(JSON.stringify(report, null, 2));
} catch (error) {
  const stopFiles = [], cleanupErrors = [], receiptErrors = [];
  const cleanupPending = Boolean(work && !workRemoved);
  if (cleanupPending) {
    try { requestOwnedStops(work, stopFiles); }
    catch (stopError) { cleanupErrors.push(stopError.message); }
  }
  const failed = {
    passed: false, phase, app: app ?? appArgument ?? null,
    failedAt: new Date().toISOString(), error: failureDetails(error), lastCommand,
    privateRoot: work ?? null, privateRootRemoved: workRemoved, cleanupPending, stopFiles,
    cleanupNote: cleanupPending
      ? "Smoke failed. Private files and stop markers are retained; hidden-host exit is not verified. Manager must verify owned processes before removing this root."
      : "No private root remains to clean.",
    cleanupErrors, receiptErrors,
  };
  // The requested receipt must replace any stale successful receipt with passed:false.
  // A second copy inside the retained root keeps evidence when the requested path fails.
  const destinations = [...new Set([
    receiptPath, ...(cleanupPending ? [path.join(work, "failure.json")] : []),
  ].filter(Boolean))];
  for (const destination of destinations) {
    try { fs.writeFileSync(destination, JSON.stringify(failed, null, 2) + "\n"); }
    catch (receiptError) {
      receiptErrors.push({ path: destination, error: receiptError.message });
    }
  }
  try { console.log(JSON.stringify(failed, null, 2)); }
  catch (outputError) {
    // Preserve the original failure even if the caller has closed stdout.
    receiptErrors.push({ path: "stdout", error: outputError.message });
  }
  throw error;
}
