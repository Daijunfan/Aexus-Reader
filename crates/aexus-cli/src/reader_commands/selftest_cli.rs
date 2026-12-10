use super::{
    selftest_probes::{self, ProbeOptions},
    Output,
};
use aexus_core::{import::import_local_document, presentation::request_control, AexusDatabase};
use anyhow::{bail, ensure, Context, Result};
use clap::{Args, ValueEnum};
use serde_json::{json, Value};
use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    thread::sleep,
    time::{Duration, Instant},
};

#[path = "selftest_snapshots.rs"]
pub(super) mod snapshots;

#[derive(Clone, Copy, ValueEnum)]
pub(super) enum Group {
    #[value(alias = "interactions")]
    Interaction,
    #[value(alias = "reader")]
    Scroll,
    #[value(alias = "clicks")]
    Click,
    #[value(alias = "format")]
    Formats,
    #[value(alias = "performance")]
    Perf,
    #[value(alias = "visual")]
    Snapshots,
    All,
}

#[derive(Args)]
pub(super) struct Options {
    #[arg(value_enum)]
    pub(super) group: Option<Group>,
    #[command(flatten)]
    probes: ProbeOptions,
    #[arg(long, visible_alias = "snapshots")]
    snapshot_dir: Option<PathBuf>,
    #[arg(long, visible_alias = "scenes", value_delimiter = ',')]
    scene: Vec<String>,
    #[arg(long, visible_alias = "themes", value_delimiter = ',')]
    theme: Vec<String>,
    #[arg(long, visible_alias = "output")]
    out: Option<PathBuf>,
    /// Override the installed desktop executable used for isolated --headless acceptance.
    #[arg(long)]
    headless_host: Option<PathBuf>,
}

pub(super) fn run(options: &Options, output: &Output) -> Result<()> {
    let checks: &[&str] = match options.group.unwrap_or(Group::Interaction) {
        Group::Interaction => &["scroll", "click"],
        Group::Scroll => &["scroll"],
        Group::Click => &["click"],
        Group::Formats => &["formats"],
        Group::Perf => &["perf"],
        Group::Snapshots => &["snapshots"],
        Group::All => &["scroll", "click", "formats", "perf", "snapshots"],
    };
    let mut tests = Vec::new();
    let mut failed = Vec::new();
    for &name in checks {
        let start = Instant::now();
        let evidence = match name {
            "formats" => selftest_probes::formats(&options.probes),
            "perf" => selftest_probes::perf(&options.probes, options.headless_host.as_deref()),
            "snapshots" => options
                .snapshot_dir
                .as_deref()
                .context(
                    "selftest snapshots requires --snapshot-dir with PNG and .bounds.json files",
                )
                .and_then(|dir| snapshots::audit(dir, &options.scene, &options.theme)),
            "scroll" | "click" => interact(name, options),
            _ => bail!("unsupported selftest check: {name}"),
        }
        .unwrap_or_else(|e| json!({"passed":false,"error":format!("{e:#}")}));
        let passed = evidence["passed"] == true;
        if !passed {
            failed.push(name);
        }
        tests.push(json!({
            "name": name,
            "passed": passed,
            "elapsedMs": start.elapsed().as_secs_f64() * 1000.0,
            "evidence": evidence,
        }));
    }
    let passed = failed.is_empty();
    let report = json!({
        "passed": passed,
        "tests": tests,
        "scope": concat!(
            "Isolated local acceptance. Scroll and click use an invisible production WebView ",
            "and real host acknowledgements. Formats, CPU rendering and screenshot matrix ",
            "validation report their separate measurement scopes.",
        ),
    });
    if let Some(path) = &options.out {
        let parent = path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new("."));
        fs::create_dir_all(parent)?;
        let mut file = tempfile::NamedTempFile::new_in(parent)?;
        serde_json::to_writer_pretty(&mut file, &report)?;
        writeln!(file)?;
        file.as_file().sync_all()?;
        file.persist(path)?;
    }
    if output.quiet {
        println!("{}", if passed { "passed" } else { "failed" });
    } else {
        output.emit(&report, || {
            tests
                .iter()
                .map(|t| {
                    format!(
                        "{}  {}  {:.1} ms",
                        t["name"].as_str().unwrap_or_default(),
                        if t["passed"] == true { "PASS" } else { "FAIL" },
                        t["elapsedMs"].as_f64().unwrap_or_default()
                    )
                })
                .collect::<Vec<_>>()
                .join("\n")
        })?;
    }
    if !passed {
        return Err(
            super::ReportedFailure(format!("selftest failed: {}", failed.join(", "))).into(),
        );
    }
    Ok(())
}

pub(super) struct HiddenHost {
    // Child owns the pipe writer until shutdown. An abrupt CLI exit closes it
    // even when Drop cannot write the isolated stop marker.
    child: Child,
    stop_file: PathBuf,
}

impl Drop for HiddenHost {
    fn drop(&mut self) {
        const SHUTDOWN_POLLS: usize = 15;
        const POLL_INTERVAL: Duration = Duration::from_millis(100);

        let _ = fs::File::create_new(&self.stop_file);
        drop(self.child.stdin.take());
        for _ in 0..SHUTDOWN_POLLS {
            if matches!(self.child.try_wait(), Ok(Some(_))) {
                return;
            }
            sleep(POLL_INTERVAL);
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn desktop_executable(selected: Option<&Path>) -> Result<PathBuf> {
    let exe = std::env::current_exe()?;
    let bin = exe.parent().context("missing CLI binary directory")?;
    let selected = selected
        .map(Path::to_path_buf)
        .or_else(|| std::env::var_os("AEXUS_SELFTEST_HOST").map(PathBuf::from));
    let mut locations = vec![bin.to_owned()];
    if let Some(contents) = bin
        .ancestors()
        .find(|dir| dir.file_name().is_some_and(|n| n == "Contents"))
    {
        locations.insert(0, contents.join("MacOS"));
    }
    let suffix = std::env::consts::EXE_SUFFIX;
    let desktop = selected
        .or_else(|| {
            locations
                .iter()
                .flat_map(|dir| {
                    ["aexus-reader-app", "Aexus-Reader-cross"]
                        .into_iter()
                        .map(move |name| dir.join(format!("{name}{suffix}")))
                })
                .find(|path| path.is_file())
        })
        .context(concat!(
            "could not locate the installed Aexus desktop; ",
            "use --headless-host to identify the matching product executable",
        ))?;
    desktop
        .canonicalize()
        .context("cannot locate the specified desktop executable")
}

fn launch(root: &Path, selected: Option<&Path>) -> Result<HiddenHost> {
    let path = desktop_executable(selected)?;
    let database = root.join("reader.sqlite");
    let stop_file = root.join("stop");
    let log = fs::File::create(root.join("desktop.log"))?;
    let mut cmd = Command::new(path);
    cmd.arg("--headless")
        .arg("--db")
        .arg(&database)
        .arg("--exit-on-stdin-eof")
        .arg("--stop-file")
        .arg(&stop_file)
        .current_dir(root)
        .env("AEXUS_READER_DB", &database)
        .env_remove("AEXUS_READER_SOCK")
        .env_remove("AEXUS_READER_DEMO")
        .stdin(Stdio::piped())
        .stdout(Stdio::from(log.try_clone()?))
        .stderr(Stdio::from(log));
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
    let child = cmd.spawn().context("start isolated hidden desktop")?;
    Ok(HiddenHost { child, stop_file })
}

fn invoke(db: &AexusDatabase, name: &str, args: Value) -> Result<Value> {
    request_control(db, name, args, Duration::from_secs(8))
}

pub(super) fn start_ready(
    root: &Path,
    selected: Option<&Path>,
    database: &AexusDatabase,
) -> Result<HiddenHost> {
    let mut host = launch(root, selected)?;
    let deadline = Instant::now() + Duration::from_secs(35);
    loop {
        if let Some(status) = host.child.try_wait()? {
            // The per-run directory is removed on return, so retain the product's
            // startup error while the diagnostic log still exists.
            let detail = (|| -> std::io::Result<String> {
                use std::io::{Read, Seek, SeekFrom};
                let mut file = fs::File::open(root.join("desktop.log"))?;
                let length = file.metadata()?.len();
                file.seek(SeekFrom::Start(length.saturating_sub(4096)))?;
                let mut tail = Vec::new();
                file.take(4096).read_to_end(&mut tail)?;
                Ok(String::from_utf8_lossy(&tail)
                    .lines()
                    .filter(|line| !line.trim().is_empty())
                    .map(|line| line.chars().filter(|c| !c.is_control()).collect::<String>())
                    .collect::<Vec<_>>()
                    .join("\n"))
            })()
            .unwrap_or_default();
            if detail.is_empty() {
                bail!("isolated desktop exited before responding: {status}");
            }
            bail!("isolated desktop exited before responding: {status}\n{detail}");
        }
        match request_control(database, "app.ping", json!({}), Duration::from_millis(1200)) {
            Ok(_) => break,
            Err(error) if Instant::now() >= deadline => {
                return Err(error).context("isolated WebView did not acknowledge startup");
            }
            Err(_) => {}
        }
        sleep(Duration::from_millis(200));
    }
    let window = invoke(database, "app.list-controls", json!({}))?;
    ensure!(
        window.pointer("/window/isVisible").and_then(Value::as_bool) == Some(false),
        "acceptance host did not confirm an invisible native window"
    );
    Ok(host)
}

fn interact(check: &str, options: &Options) -> Result<Value> {
    let root = tempfile::tempdir()?;
    let database = AexusDatabase::open(root.path().join("reader.sqlite"))?;
    let document = if check == "scroll" {
        let path = root.path().join("scroll.pdf");
        selftest_probes::stress_pdf(&path, options.probes.pages)?;
        Some(import_local_document(&database, &path, None)?)
    } else {
        None
    };
    let _host = start_ready(root.path(), options.headless_host.as_deref(), &database)?;
    if let Some(doc) = document {
        invoke(&database, "app.open", json!({"documentID":doc.id,"page":0}))
            .context("scroll selftest: open the imported stress PDF at its cover")?;
        let count = options.probes.pages;
        ensure!(count >= 2, "scroll selftest needs at least two PDF pages");
        let mut evidence = json!({
            "passed": false,
            "documentID": doc.id,
            "pageCount": doc.page_count,
        });
        let steps = [
            ("initial", "reader.viewport", json!({}), 0),
            ("next", "reader.page", json!({"value":"next"}), 1),
            ("last", "reader.scroll", json!({"direction":"last"}), count - 1),
            ("first", "reader.scroll", json!({"direction":"first"}), 0),
        ];
        for (stage, command, args, expected_page) in steps {
            let started = Instant::now();
            let result = invoke(&database, command, args.clone()).and_then(|reply| {
                let viewport = reply.get("viewport").unwrap_or(&reply);
                evidence[stage] = viewport.clone();
                ensure!(
                    viewport["source"] == "renderer"
                        && viewport["documentID"] == doc.id
                        && viewport["pageCount"].as_u64() == Some(count as u64),
                    "viewport does not identify the actual stress PDF"
                );
                ensure!(
                    viewport["pageIndex"].as_u64() == Some(expected_page as u64),
                    "expected page index {expected_page}, observed {}",
                    viewport["pageIndex"]
                );
                if matches!(stage, "last" | "first") {
                    let y = viewport["scrollY"]
                        .as_f64()
                        .filter(|v| v.is_finite())
                        .context("renderer did not report a finite scroll offset")?;
                    let maximum = viewport["scrollableHeight"]
                        .as_f64()
                        .filter(|v| v.is_finite() && *v >= 0.0)
                        .context("renderer did not report a valid scrollable height")?;
                    if stage == "last" {
                        ensure!(
                            (maximum - y).abs() <= 1.0,
                            "last page is active but physical scroll offset {y} is not at the \
                             bottom {maximum}"
                        );
                    } else {
                        ensure!(
                            viewport["isAtCover"] == true && y.abs() <= 1.0,
                            "scroll did not restore the cover at its top edge (offset {y})"
                        );
                    }
                }
                Ok(())
            });
            if let Err(error) = result {
                evidence["failedStage"] = json!(stage);
                evidence["command"] = json!(command);
                evidence["arguments"] = args;
                evidence["expectedPageIndex"] = json!(expected_page);
                evidence["stageElapsedMs"] = json!(started.elapsed().as_secs_f64() * 1000.0);
                evidence["error"] = json!(format!("{stage} ({command}): {error:#}"));
                // Observe where the failed action left the renderer. Do not replay
                // navigation or use this observation to turn a failure into a pass.
                let observed = request_control(
                    &database,
                    "reader.viewport",
                    json!({}),
                    Duration::from_secs(2),
                );
                match observed {
                    Ok(reply) => {
                        evidence["viewportAfterFailure"] =
                            reply.get("viewport").cloned().unwrap_or(reply);
                    }
                    Err(error) => {
                        evidence["viewportAfterFailureError"] = json!(format!("{error:#}"));
                    }
                }
                return Ok(evidence);
            }
        }
        evidence["passed"] = json!(true);
        evidence["scope"] = json!(concat!(
            "Real PDF imported into a temporary library. Verified native page advance, ",
            "end/cover scroll and measured viewport.",
        ));
        return Ok(evidence);
    }
    invoke(&database, "app.open", json!({"section":"documents"}))?;
    let mut clicks = Vec::new();
    for (id, section) in [
        ("reader.sidebar.row.studysets", "studySets"),
        ("reader.sidebar.row.documents", "documents"),
    ] {
        let inventory = invoke(&database, "app.list-controls", json!({"filter":id}))?;
        ensure!(
            inventory
                .pointer("/controlsInventory/controls")
                .and_then(Value::as_array)
                .is_some_and(|items| items
                    .iter()
                    .any(|c| c["accessibilityID"] == id && c["hitTestable"] == true)),
            "missing actionable control {id}"
        );
        let activation = invoke(&database, "app.click", json!({"id":id}))?;
        ensure!(
            activation.pointer("/clickResult/clicked") == Some(&Value::Bool(true))
                && activation
                    .pointer("/clickResult/targetID")
                    .and_then(Value::as_str)
                    == Some(id),
            "control activation was not confirmed"
        );
        let route = invoke(&database, "app.ping", json!({}))?;
        ensure!(
            route
                .pointer("/activeRoute/section")
                .and_then(Value::as_str)
                == Some(section),
            "click did not navigate to {section}"
        );
        clicks.push(json!({
            "control": id,
            "route": route["activeRoute"],
            "bounds": activation.pointer("/clickResult/frame"),
        }));
    }
    Ok(json!({
        "passed": true,
        "clicks": clicks,
        "scope": concat!(
            "Production library hit-testing, enabled controls and observed route changes ",
            "in an isolated hidden WebView.",
        ),
    }))
}
