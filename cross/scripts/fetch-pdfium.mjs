#!/usr/bin/env node
import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

const revision = "7543"; // ABI selected by pdfium-render 0.8.37 in Cargo.lock.
const targets = {
  "darwin-arm64": ["pdfium-mac-arm64.tgz", "lib/libpdfium.dylib", "41c269723b4711793de70ff34e65c00fa79907d6c023741837579e906b846faa"],
  "darwin-x64": ["pdfium-mac-x64.tgz", "lib/libpdfium.dylib", "2510460ac106f14b884598a0da3f53a99e23d79512acf027c5e101c2bb2f26cb"],
  "win32-arm64": ["pdfium-win-arm64.tgz", "bin/pdfium.dll", "bb4a00113494e25bbee52d3d63b7f4ecf0de2d277b7de75ba9a1d5b987a74509"],
  "win32-x64": ["pdfium-win-x64.tgz", "bin/pdfium.dll", "0b08b606792a6cc593426efdefc6622611bce446d9e0270743846956ea1554ca"],
};
const key = [process.argv[2] || process.platform, process.argv[3] || process.arch].join("-");
if (!Object.hasOwn(targets, key)) throw new Error(`Unsupported PDFium target: ${key}`);
const [asset, library, archiveDigest] = targets[key];
const directory = process.argv[4] ? path.resolve(process.argv[4]) : path.resolve(import.meta.dirname, "../src-tauri/resources/pdfium");
fs.mkdirSync(directory, { recursive: true });
const destination = path.join(directory, path.basename(library));
const receipt = path.join(directory, `.${path.basename(library)}.json`);
const hash = (bytes) => createHash("sha256").update(bytes).digest("hex");
if (fs.existsSync(receipt) && fs.existsSync(destination)) {
  let recorded;
  try { recorded = JSON.parse(fs.readFileSync(receipt, "utf8")); } catch { /* refetch */ }
  if (recorded?.archive === archiveDigest && recorded.library === hash(fs.readFileSync(destination))) {
    console.log(`PDFium ${revision} verified for ${key}`);
    process.exit(0);
  }
}

const temporary = fs.mkdtempSync(path.join(directory, ".fetch-"));
try {
  const url = `https://github.com/bblanchon/pdfium-binaries/releases/download/chromium/${revision}/${asset}`;
  const archive = path.join(temporary, asset);
  const curl = process.platform === "win32" ? "curl.exe" : "curl";
  try {
    execFileSync(curl, ["--fail", "--location", "--silent", "--show-error", "--retry", "1",
      "--connect-timeout", "10", "--max-time", "55", "--proto", "=https", "--output", archive, url],
      { stdio: "inherit" });
  } catch (downloadError) {
    // GitHub's asset API also works on networks that block the public release redirect.
    fs.rmSync(archive, { force: true });
    try {
      execFileSync("gh", ["release", "download", "chromium/" + revision, "--repo", "bblanchon/pdfium-binaries",
        "--pattern", asset, "--output", archive], { stdio: "inherit", env: { ...process.env, GH_PROMPT_DISABLED: "1" } });
    } catch (apiError) {
      throw new AggregateError([downloadError, apiError], "Unable to download " + asset);
    }
  }
  if (hash(fs.readFileSync(archive)) !== archiveDigest) throw new Error(`SHA-256 mismatch for ${asset}`);
  const entries = execFileSync("tar", ["-tzf", archive], { encoding: "utf8" }).split(/\r?\n/);
  const entry = entries.find((name) => name.replace(/^\.\//, "") === library);
  if (!entry) throw new Error(`Missing ${library} in ${asset}`);
  execFileSync("tar", ["-xzf", archive, "-C", temporary, entry]);
  const extracted = path.join(temporary, library);
  const libraryDigest = hash(fs.readFileSync(extracted));
  fs.renameSync(extracted, destination);
  fs.writeFileSync(receipt, JSON.stringify({ revision, archive: archiveDigest, library: libraryDigest }));
  console.log(`Installed PDFium ${revision} for ${key}: ${destination}`);
} finally {
  fs.rmSync(temporary, { recursive: true, force: true });
}
