use aexus_core::presentation::NamedEndpoint;
use aexus_mind::{Sheet, Topic, Workbook};
use anyhow::{bail, ensure, Context, Result};
use clap::Args;
use serde_json::{json, Value};
use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    thread::sleep,
    time::{Duration, Instant},
};
#[derive(Args)]
pub(super) struct Input {
    #[arg(conflicts_with = "input")]
    file: Option<PathBuf>,
    #[arg(long = "file", alias = "input")]
    input: Option<PathBuf>,
    /// Production desktop executable in a nonstandard installation.
    #[arg(long)]
    host: Option<PathBuf>,
}
impl Input {
    fn path(&self) -> Option<&Path> {
        self.file.as_deref().or(self.input.as_deref())
    }
}
#[derive(Args)]
pub(super) struct Headless {
    #[command(flatten)]
    source: Input,
    #[arg(long, alias = "socket")]
    sock: Option<String>,
}
#[derive(Args)]
pub(super) struct Snapshot {
    #[command(flatten)]
    source: Input,
    #[arg(long,alias="view",default_value="map",value_parser=["home","documents","gallery","welcome","map","style","skeleton","theme","insert","marker","outline","code","code-mermaid","pitch","pitch-notes","zen","search","mixed","tasks","notes","details","image","media","equation","links","task","task-details"])]
    scene: String,
    #[arg(long, short = 'o')]
    output: PathBuf,
    #[arg(long)]
    geometry: Option<PathBuf>,
    #[arg(long,default_value="light",value_parser=["light","dark"])]
    appearance: String,
    #[arg(long, default_value_t = 1440)]
    width: u32,
    #[arg(long, default_value_t = 900)]
    height: u32,
    #[arg(long, default_value_t = 2)]
    scale: u32,
    #[arg(long)]
    sheet: Option<usize>,
    #[arg(long)]
    template: Option<String>,
    #[arg(long)]
    select: Option<String>,
    #[arg(long)]
    focus: Option<String>,
    #[arg(long)]
    zoom: Option<f64>,
    #[arg(long)]
    minimap: bool,
    #[arg(long)]
    actions_file: Option<PathBuf>,
    #[arg(long)]
    workspace_actions_file: Option<PathBuf>,
    #[arg(long,conflicts_with_all=["actions_file","workspace_actions_file"])]
    document_actions_file: Option<PathBuf>,
    #[arg(long,num_args=0..=1,require_equals=true,default_missing_value="true",action=clap::ArgAction::Set)]
    native_chrome: Option<bool>,
    #[arg(long,value_parser=clap::value_parser!(u32).range(1..=240))]
    benchmark_frames: Option<u32>,
    #[arg(long,value_parser=clap::value_parser!(u32).range(1..=240))]
    benchmark_render: Option<u32>,
    #[arg(long,value_parser=clap::value_parser!(u32).range(1..=240))]
    benchmark_layout: Option<u32>,
    #[arg(long, default_value_t = 0.)]
    idle_seconds: f64,
}
struct Owned {
    child: Child,
    name: String,
    _root: tempfile::TempDir,
    endpoint: Option<NamedEndpoint>,
    ready: Value,
}
impl Drop for Owned {
    fn drop(&mut self) {
        self.child.stdin.take();
        for _ in 0..20 {
            if matches!(self.child.try_wait(), Ok(Some(_))) {
                return;
            }
            sleep(Duration::from_millis(75));
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
fn executable(hint: Option<&Path>) -> Result<PathBuf> {
    if let Some(p) = hint {
        return p
            .canonicalize()
            .with_context(|| format!("desktop executable {}", p.display()));
    }
    let exe = std::env::current_exe()?;
    let bin = exe.parent().context("CLI binary directory missing")?;
    let mut dirs = vec![bin.to_owned()];
    if let Some(contents) = bin
        .ancestors()
        .find(|p| p.file_name().is_some_and(|n| n == "Contents"))
    {
        dirs.insert(0, contents.join("MacOS"));
    }
    for dir in dirs {
        for name in ["aexus-reader-app", "Aexus-Reader-cross"] {
            let p = dir.join(format!("{name}{}", std::env::consts::EXE_SUFFIX));
            if p.is_file() {
                return Ok(p);
            }
        }
    }
    bail!("cannot locate the bundled desktop executable; use --host PATH")
}
impl Owned {
    fn start(
        input: Option<&Path>,
        book: Option<Workbook>,
        requested: Option<&str>,
        host: Option<&Path>,
        private_copy: bool,
    ) -> Result<Self> {
        let root = tempfile::Builder::new()
            .prefix("aexus-mind-session-")
            .tempdir()?;
        let base = root.path().canonicalize()?;
        let db = base.join("workspace.sqlite");
        let name = requested
            .map(str::to_owned)
            .unwrap_or_else(|| base.join("mind.sock").to_string_lossy().into_owned());
        ensure!(
            Path::new(&name).is_absolute() && !Path::new(&name).exists(),
            "use a fresh absolute mind endpoint"
        );
        ensure!(
            !name.starts_with("/tmp/aexus-mind-") || requested.is_none(),
            "choose a private endpoint outside the reserved default prefix"
        );
        let file = if let Some(path) = input {
            let origin = path.canonicalize()?;
            let ext = super::extension(&origin);
            ensure!(
                matches!(ext.as_str(), "xmind" | "json"),
                "supported standalone inputs are XMind and workbook JSON"
            );
            if private_copy {
                let directory = base.join("input");
                fs::create_dir(&directory)?;
                let dst = directory.join(origin.file_name().context("document name missing")?);
                fs::copy(&origin, &dst)?;
                dst
            } else {
                origin
            }
        } else {
            let wb = book.unwrap_or_else(|| {
                let mut sheet = Sheet::blank_mind_map("Sheet 1", "Central Topic");
                for (i, t) in sheet.root.children.iter_mut().enumerate() {
                    t.title = format!("Main Topic {}", i + 1);
                }
                Workbook::new(vec![sheet])
            });
            let path = base.join("session.xmind");
            super::OutputTarget::New.write_xmind(&path, &wb)?;
            path
        };
        let mut cmd = Command::new(executable(host)?);
        cmd.arg("--headless")
            .arg("--db")
            .arg(&db)
            .arg("--sock")
            .arg(&name)
            .arg("--mind-workbook")
            .arg(&file)
            .arg("--exit-on-stdin-eof")
            .arg("--stop-file")
            .arg(base.join("stop"))
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::inherit());
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            cmd.creation_flags(0x08000000);
        }
        let child = cmd.spawn().context("launch hidden workbook editor")?;
        let mut owned = Self {
            child,
            name,
            _root: root,
            endpoint: None,
            ready: Value::Null,
        };
        let deadline = Instant::now() + Duration::from_secs(30);
        let mut last = String::new();
        while Instant::now() < deadline {
            if let Some(status) = owned.child.try_wait()? {
                bail!("standalone host exited before the editor was ready: {status}; {last}");
            }
            if owned.endpoint.is_none() {
                if let Ok(endpoint) = NamedEndpoint::resolve(&owned.name) {
                    let actual = endpoint.database_path().canonicalize()?;
                    let expected = db
                        .canonicalize()
                        .context("the endpoint name is already owned by a different host")?;
                    ensure!(
                        actual == expected,
                        "endpoint name is already owned by a different host"
                    );
                    owned.endpoint = Some(endpoint);
                }
            }
            if let Some(endpoint) = &owned.endpoint {
                match endpoint.request_control("mind.status", json!({}), Duration::from_secs(2)) {
                    Ok(v) => {
                        let ready = v["standalone"] == true
                            && v.get("studySetID").is_some_and(Value::is_null)
                            && v["sessionID"].as_str().is_some_and(|s| !s.is_empty())
                            && v["sheetIndex"].as_u64().is_some()
                            && v["revision"].as_u64().is_some()
                            && v["isDirty"].is_boolean()
                            && v["mode"].is_string();
                        if ready {
                            let opened = v["filePath"]
                                .as_str()
                                .context("standalone status omitted input file")?;
                            ensure!(
                                Path::new(opened).canonicalize()? == file,
                                "host opened a different workbook"
                            );
                            owned.ready = v;
                            return Ok(owned);
                        }
                        last = "workbook route has not mounted".into();
                    }
                    Err(e) => last = e.to_string(),
                }
            }
            sleep(Duration::from_millis(100));
        }
        bail!("standalone editor did not become ready: {last}")
    }
    fn request(&self, cmd: &str, args: Value) -> Result<Value> {
        let budget = aexus_core::presentation::control_timeout(cmd, &args);
        self.endpoint
            .as_ref()
            .context("missing endpoint")?
            .request_control(cmd, args, budget)
    }
}
impl Headless {
    pub(super) fn run(&self, json_mode: bool, quiet: bool) -> Result<()> {
        let name = self
            .sock
            .clone()
            .or_else(|| std::env::var("AEXUS_MIND_SOCKET").ok())
            .context("set AEXUS_MIND_SOCKET or --sock to a fresh absolute endpoint")?;
        let mut host = Owned::start(
            self.source.path(),
            None,
            Some(&name),
            self.source.host.as_deref(),
            false,
        )?;
        let mut ready = host.ready.clone();
        ready["ok"] = json!(true);
        ready["message"] = json!("Headless session ready");
        ready["socket"] = json!(name);
        if json_mode {
            println!("{}", serde_json::to_string(&ready)?);
        } else if !quiet {
            println!("Headless session ready at {name}");
        }
        std::io::stdout().flush()?;
        // Child::wait closes attached stdin. Keep this pipe open until the host
        // exits so that waiting for the session does not itself signal EOF.
        let keepalive = host
            .child
            .stdin
            .take()
            .context("missing standalone host lifetime pipe")?;
        let code = host.child.wait()?;
        drop(keepalive);
        ensure!(code.success(), "standalone host exited: {code}");
        Ok(())
    }
}
fn normalize_paths(value: &mut Value, base: &Path) -> Result<()> {
    match value {
        Value::Array(rows) => {
            for row in rows {
                normalize_paths(row, base)?;
            }
        }
        Value::Object(fields) => {
            for (key, item) in fields {
                if matches!(key.as_str(), "path" | "filePath") {
                    if let Some(raw) = item.as_str().filter(|s| !s.is_empty()) {
                        let p = Path::new(raw);
                        let expanded = if let Ok(rest) = p.strip_prefix("~") {
                            dirs::home_dir()
                                .context("cannot resolve user home")?
                                .join(rest)
                        } else {
                            p.to_path_buf()
                        };
                        let path = if expanded.is_absolute() {
                            expanded
                        } else {
                            base.join(expanded)
                        };
                        *item = json!(std::path::absolute(path)?);
                    }
                } else {
                    normalize_paths(item, base)?;
                }
            }
        }
        _ => {}
    }
    Ok(())
}

fn script(path: &Path, kind: &str) -> Result<(String, usize)> {
    ensure!(
        fs::metadata(path)?.len() <= 2 * 1024 * 1024,
        "action file exceeds 2 MiB"
    );
    let raw = fs::read_to_string(path)?;
    let mut value: Value = serde_json::from_str(&raw)?;
    let base = if kind == "documentActions" {
        path.canonicalize()?
            .parent()
            .context("script directory missing")?
            .to_owned()
    } else {
        std::env::current_dir()?
    };
    normalize_paths(&mut value, &base)?;
    let steps = value
        .as_array()
        .or_else(|| value.get("steps").and_then(Value::as_array))
        .or_else(|| value.get("actions").and_then(Value::as_array))
        .context("action script must contain an array of steps")?;
    ensure!(
        !steps.is_empty() && steps.len() <= 4096,
        "invalid action step count"
    );
    if kind == "documentActions" {
        for row in steps.iter().filter(|s| s["action"] == "lifecycle-soak") {
            let cycles = row["cycles"]
                .as_u64()
                .filter(|n| (1..=1000).contains(n))
                .context("lifecycle-soak cycles must be an integer in 1..=1000")?;
            if let Some(warmup) = row.get("warmup") {
                ensure!(
                    warmup.as_u64().is_some_and(|n| n < cycles),
                    "lifecycle-soak warmup must be in 0..<cycles"
                );
            }
        }
    }
    Ok((serde_json::to_string(&value)?, steps.len()))
}
impl Snapshot {
    pub(super) fn run(self) -> Result<Value> {
        let min = if self.scene == "gallery" { 560 } else { 604 };
        ensure!(
            (1010..=4096).contains(&self.width)
                && (min..=2160).contains(&self.height)
                && (1..=3).contains(&self.scale)
                && u64::from(self.width) * u64::from(self.height) * u64::from(self.scale).pow(2)
                    <= 60_000_000,
            "invalid snapshot dimensions"
        );
        ensure!(
            (0.0..=10.).contains(&self.idle_seconds)
                && self.zoom.is_none_or(|v| (0.002..=4.).contains(&v)),
            "invalid idle duration or zoom"
        );
        ensure!(
            self.native_chrome != Some(false),
            "native chrome is required"
        );
        ensure!(
            self.source.path().is_none() || self.template.is_none(),
            "choose FILE or --template"
        );
        let blank = if self.source.path().is_some() {
            None
        } else if let Some(id) = self
            .template
            .as_deref()
            .or((self.scene == "mixed").then_some("mixed-launch-plan"))
        {
            Some(super::catalog::template(id)?.1)
        } else {
            let children = [
                ("Ideas", ["Capture", "Explore"]),
                ("Plan", ["Milestones", "Priorities"]),
                ("Create", ["Design", "Build"]),
                ("Review", ["Reflect", "Refine"]),
            ]
            .into_iter()
            .map(|(name, rows)| {
                Topic::with_children(name, rows.into_iter().map(Topic::new).collect())
            })
            .collect();
            let mut book = Workbook::new(vec![
                Sheet::new("Welcome", Topic::with_children("Aexus Reader", children)),
                Sheet::new("Sheet 2", Topic::new("Central Topic")),
            ]);
            book.sheets[0].theme = if self.appearance == "dark" {
                "midnight"
            } else {
                "frost"
            }
            .into();
            if self.scene == "pitch-notes" && book.sheets[0].root.notes.is_empty() {
                book.sheets[0].root.notes =
                    "# Presenter notes\nA clear opening gives the audience a useful overview."
                        .into();
            }
            Some(book)
        };
        let mut args = json!({"scene":self.scene,"appearance":self.appearance,"width":self.width,"height":self.height,"scale":self.scale,"minimap":self.minimap.to_string()});
        for (key, val) in [
            ("sheet", self.sheet.map(|n| n.to_string())),
            ("select", self.select),
            ("focus", self.focus),
            ("zoom", self.zoom.map(|n| n.to_string())),
        ] {
            if let Some(val) = val {
                args[key] = json!(val);
            }
        }
        // Document scripts inspect the real open-document identity and explicitly request saves.
        let private_copy = self.document_actions_file.is_none();
        let mut scripts = Vec::new();
        for (kind, path) in [
            ("actions", self.actions_file),
            ("workspaceActions", self.workspace_actions_file),
            ("documentActions", self.document_actions_file),
        ] {
            if let Some(path) = path {
                let (raw, count) = script(&path, kind)?;
                args[format!("{kind}JSON")] = json!(raw);
                scripts.push((kind, count));
            }
        }
        for (k, n) in [
            ("benchmarkRender", self.benchmark_render),
            ("benchmarkLayout", self.benchmark_layout),
        ] {
            if let Some(n) = n {
                args[k] = json!(n);
            }
        }
        let host = Owned::start(
            self.source.path(),
            blank,
            None,
            self.source.host.as_deref(),
            private_copy,
        )?;
        let scene = host.request("mind.snapshot-scene", args)?;
        ensure!(
            scene["scene"] == self.scene && scene["appearance"] == self.appearance,
            "editor mounted a different scene or appearance"
        );
        for (kind, n) in scripts {
            ensure!(
                scene[kind]["passed"] == true
                    && scene[kind]["stepCount"].as_u64() == Some(n as u64)
                    && scene[kind]["steps"].as_array().is_some_and(
                        |rows| rows.len() == n && rows.iter().all(|r| r["passed"] == true)
                    ),
                "missing actual {kind} replay receipt"
            );
        }
        for (key, n) in [
            ("renderSamplesMs", self.benchmark_render),
            ("layoutSamplesMs", self.benchmark_layout),
        ] {
            if let Some(n) = n {
                ensure!(
                    scene[key].as_array().is_some_and(|a| a.len() == n as usize
                        && a.iter()
                            .all(|v| v.as_f64().is_some_and(|x| x.is_finite() && x >= 0.))),
                    "missing actual {key} timing samples"
                );
            }
        }
        if self.idle_seconds > 0. {
            sleep(Duration::from_secs_f64(self.idle_seconds));
        }
        let mut detail = scene.clone();
        detail["theme"] = json!(self.appearance);
        detail["elements"] = scene["geometry"]["elements"].clone();
        if let Some(n) = self.benchmark_frames {
            let frame = host._root.path().join("benchmark.png");
            let mut samples = Vec::new();
            for _ in 0..n {
                let start = Instant::now();
                host.request("app.screenshot", json!({"outputPath":frame,"captureScope":"content"}))?;
                samples.push(start.elapsed().as_secs_f64() * 1000.);
                let (w, h) = image::image_dimensions(&frame)?;
                ensure!(
                    w == self.width * self.scale && h == self.height * self.scale,
                    "benchmark frame dimensions differ"
                );
                fs::remove_file(&frame)?;
            }
            detail["captureSamplesMs"] = json!(samples);
        }
        super::capture_frame::capture(
            |cmd, args| host.request(cmd, args),
            "content",
            &self.scene,
            &self.appearance,
            self.width,
            self.height,
            f64::from(self.scale),
            &self.output,
            &self
                .geometry
                .unwrap_or_else(|| self.output.with_extension("json")),
            detail,
        )
    }
}
