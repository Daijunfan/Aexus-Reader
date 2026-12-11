// Run after cargo build -p aexus-cli -p aexus-reader-desktop.
// Only debug headless hosts support AEXUS_PARITY_WEB_PORT. The probe is
// inserted in a private Vite output tree and never in the shipped bundle.
import { build } from "vite";
import { execFileSync, spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { createServer } from "node:http";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { once } from "node:events";
import { setTimeout as sleep } from "node:timers/promises";

const root = path.resolve(import.meta.dirname, "..");
const work = mkdtempSync(path.join(tmpdir(), "aexus-reader-webtest-"));
const output = path.join(work, "web");
const bin = path.resolve(root, process.env.CARGO_TARGET_DIR || "target", "debug");
const exe = name => path.join(bin, name + (process.platform === "win32" ? ".exe" : ""));
const db = path.join(work, "reader.sqlite");
const stop = path.join(work, "stop");
const token = "/" + randomUUID();
const env = {...process.env, AEXUS_READER_DB:db};
for (const name of ["AEXUS_READER_SOCK","AEXUS_READER_DEMO","AEXUS_HEADLESS_STOP_FILE"]) delete env[name];
const types = {".html":"text/html", ".js":"text/javascript", ".css":"text/css",
  ".wasm":"application/wasm", ".png":"image/png", ".woff2":"font/woff2", ".svg":"image/svg+xml"};
const done = Promise.withResolvers();
let child, ended;
const server = createServer((req,res) => {
  const fail = () => res.writeHead(404).end();
  if (req.headers.host !== "127.0.0.1:" + server.address().port) return fail();
  if (req.method === "POST" && req.url === token) {
    if (req.headers.origin !== "http://" + req.headers.host) return fail();
    let data = "";
    req.setEncoding("utf8");
    req.on("data", chunk => { data += chunk; if(data.length > 100000) req.destroy(); });
    req.on("end", () => { res.end("ok"); done.resolve(data); });
    return;
  }
  if (req.method !== "GET") return fail();
  try {
    const file = path.resolve(output, "." + (req.url === "/" ? "/index.html" : decodeURIComponent(req.url.split("?")[0])));
    if (!file.startsWith(output + path.sep)) return fail();
    const content = readFileSync(file);
    res.writeHead(200, {"Content-Type": types[path.extname(file)] || "application/octet-stream"});
    res.end(content);
  } catch { fail(); }
});

try {
  const result = JSON.parse(execFileSync(exe("aexus-reader"), ["--db",db,"--json","library","seed-demo"], {cwd:work,env,encoding:"utf8"}));
  if (!result.seeded) throw Error("Expected a fresh demo database");
  const probe = readFileSync(path.resolve(import.meta.dirname,"workspace-probe.js"),"utf8");
  await build({root,logLevel:"error",build:{outDir:output,emptyOutDir:true},plugins:[{
    name:"headless-workspace-acceptance",enforce:"pre",
    transform(code,id) {
      if (id.replaceAll("\\","/").endsWith("/src/main.tsx")) {
        return "import {api} from './api/tauri'; import {dispatchLiveCommand} from './store/liveCommands';\n" +
          "import {probeWorkspace} from 'virtual:probe-workspace';\n" + code +
          "\nprobeWorkspace(useAexusStore,dispatchLiveCommand,api," + JSON.stringify(token) + ");";
      }
    },
    resolveId(id) { if(id === "virtual:probe-workspace") return "\0" + id; },
    load(id) { if(id === "\0virtual:probe-workspace") return probe; },
    transformIndexHtml(html) {
      return html.replace("<head>", `<head><script>
        window.probeFaults=[];
        addEventListener("error",e=>probeFaults.push(String(e.message||e.error)));
        addEventListener("unhandledrejection",e=>probeFaults.push(String(e.reason)));
        const reportError=console.error;
        console.error=(...args)=>{probeFaults.push(args.map(String).join(" "));reportError(...args)};
      </script>`);
    }
  }]});
  server.listen(0,"127.0.0.1");
  await once(server,"listening");
  child = spawn(exe("aexus-reader-app"), ["--headless","--db",db,"--exit-on-stdin-eof","--stop-file",stop], {
    env:{...env, AEXUS_PARITY_WEB_PORT:String(server.address().port)},cwd:work,
    stdio:["pipe","inherit","inherit"],windowsHide:true,
  });
  ended = once(child,"exit");
  const timeout = setTimeout(()=>done.reject(Error("Hidden WebView timed out")),90000);
  let receipt;
  try {
    receipt = JSON.parse(await Promise.race([done.promise,ended.then(args=>{throw Error("Host exited early " + args)})]));
  } finally { clearTimeout(timeout); }
  console.log(JSON.stringify(receipt,null,2));
  if (receipt.error || receipt.faults.length || !receipt.complete) process.exitCode=1;
} finally {
  if (child && child.exitCode === null) {
    writeFileSync(stop,"");
    child.stdin.end();
    await Promise.race([ended,sleep(3000,null,{ref:false})]);
    if (child.exitCode === null && !child.signalCode) { child.kill(); await ended; }
  }
  server.close();
  rmSync(work,{recursive:true,force:true});
}
