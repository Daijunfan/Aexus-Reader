#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import https from "node:https";
import { execSync } from "node:child_process";

const ROOT = path.resolve(import.meta.dirname, "..");
const OUT_DIR = path.join(ROOT, "src-tauri", "resources", "pdfium");
fs.mkdirSync(OUT_DIR, { recursive: true });

const platform = process.argv[2] || process.platform;
const arch = process.argv[3] || process.arch;

const ASSET_MAP = {
  "darwin-arm64": {
    asset: "pdfium-mac-arm64.tgz",
    libSrc: "lib/libpdfium.dylib",
    libDst: "libpdfium.dylib",
  },
  "darwin-x64": {
    asset: "pdfium-mac-x64.tgz",
    libSrc: "lib/libpdfium.dylib",
    libDst: "libpdfium.dylib",
  },
  "win32-x64": {
    asset: "pdfium-win-x64.tgz",
    libSrc: "bin/pdfium.dll",
    libDst: "pdfium.dll",
  },
  "win32-arm64": {
    asset: "pdfium-win-arm64.tgz",
    libSrc: "bin/pdfium.dll",
    libDst: "pdfium.dll",
  },
};

const key = `${platform}-${arch}`;
const spec = ASSET_MAP[key];
if (!spec) {
  console.error(`Unsupported platform/arch for PDFium: ${key}`);
  process.exit(1);
}

const dstPath = path.join(OUT_DIR, spec.libDst);
if (fs.existsSync(dstPath) && fs.statSync(dstPath).size > 1_000_000) {
  console.log(`PDFium already present at ${dstPath}`);
  process.exit(0);
}

const url = `https://github.com/bblanchon/pdfium-binaries/releases/latest/download/${spec.asset}`;
const tmpDir = fs.mkdtempSync(path.join(OUT_DIR, ".tmp-"));
const tgzPath = path.join(tmpDir, spec.asset);

function download(targetUrl, dest, redirects = 0) {
  return new Promise((resolve, reject) => {
    if (redirects > 8) return reject(new Error("Too many redirects"));
    https
      .get(targetUrl, { headers: { "User-Agent": "Aexus-Reader-Build" } }, (res) => {
        if (res.statusCode >= 300 && res.statusCode < 400 && res.headers.location) {
          res.resume();
          return resolve(download(res.headers.location, dest, redirects + 1));
        }
        if (res.statusCode !== 200) {
          res.resume();
          return reject(new Error(`HTTP ${res.statusCode} downloading ${targetUrl}`));
        }
        const file = fs.createWriteStream(dest);
        res.pipe(file);
        file.on("finish", () => file.close(resolve));
        file.on("error", reject);
      })
      .on("error", reject);
  });
}

try {
  console.log(`Downloading PDFium (${key}) from ${url} ...`);
  await download(url, tgzPath);
  try {
    execSync(`tar -xzf "${tgzPath}" -C "${tmpDir}"`, { stdio: "inherit" });
  } catch {
    console.log("System tar unavailable; falling back to Python tarfile...");
    const pyBin = process.platform === "win32" ? "python" : "python3";
    execSync(
      `${pyBin} -c "import tarfile, sys; tarfile.open(sys.argv[1]).extractall(sys.argv[2])" "${tgzPath}" "${tmpDir}"`,
      { stdio: "inherit" }
    );
  }
  const extracted = path.join(tmpDir, spec.libSrc);
  if (!fs.existsSync(extracted)) {
    throw new Error(`Expected ${spec.libSrc} in archive`);
  }
  fs.copyFileSync(extracted, dstPath);
  console.log(`Installed PDFium binary to ${dstPath}`);
} finally {
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
