import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

const root = path.resolve(import.meta.dirname, "..");
const target = process.env.TAURI_ENV_TARGET_TRIPLE || (process.arch === "arm64" ? "aarch64-apple-darwin" : "x86_64-apple-darwin");
const arch = { "aarch64-apple-darwin": "arm64", "x86_64-apple-darwin": "x64" }[target];
if (!arch) throw Error("Build the macOS application for aarch64-apple-darwin or x86_64-apple-darwin.");
const dest = path.join(root, "src-tauri/resources/cli");
fs.mkdirSync(dest, { recursive: true });
// A bundler may already be reading the previous release's files. Publish each
// completed copy by rename so its old file descriptor remains valid.
function stageFile(source, destination, mode) {
  const temp = fs.mkdtempSync(path.join(root, "src-tauri/resources/.mac-stage-"));
  try {
    const staged = path.join(temp, path.basename(destination));
    fs.copyFileSync(source, staged);
    if (mode !== undefined) fs.chmodSync(staged, mode);
    fs.renameSync(staged, destination);
  } finally {
    fs.rmSync(temp, {recursive: true, force: true});
  }
}

const runtime = path.join(root, "src-tauri/resources/native-pdfium");
fs.mkdirSync(runtime, { recursive: true });
const library = path.join(runtime, "libpdfium.dylib");
const supplied = process.env.AEXUS_PDFIUM_PATH;
if (supplied) {
  const file = fs.statSync(supplied).isDirectory() ? path.join(supplied, "libpdfium.dylib") : supplied;
  execFileSync("lipo", [file, "-verify_arch", arch === "x64" ? "x86_64" : "arm64"], { stdio: "inherit" });
  const same = fs.existsSync(library) && fs.realpathSync(file) === fs.realpathSync(library);
  if (!same) stageFile(file, library);
} else {
  execFileSync(process.execPath, [path.join(root, "scripts/fetch-pdfium.mjs"), "darwin", arch, runtime], { stdio: "inherit" });
}
const targetDir = path.resolve(root, process.env.CARGO_TARGET_DIR || "target");
execFileSync("cargo", ["build", "--locked", "--release", "--target", target, "--target-dir", targetDir, "-p", "aexus-cli", "--bins"], { cwd: root, stdio: "inherit" });
for (const name of ["aexus-reader", "aexus-mind"]) {
  const output = path.join(dest, name);
  stageFile(path.join(targetDir, target, "release", name), output, 0o755);
}
