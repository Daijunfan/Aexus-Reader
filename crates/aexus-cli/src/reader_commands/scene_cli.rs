use super::{
    selftest_cli::{
        snapshots::{NATIVE_SURFACES, SCENES, SIDE_BY_SIDE, THEMES},
        start_ready,
    },
    Output,
};
use aexus_core::{
    backup::clone_library_for_snapshot, presentation::request_control,
    showcase::seed_demo_workspace_if_empty, AexusDatabase, ThemePreset,
};
use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};
use std::{
    path::{Path, PathBuf},
    time::Duration,
};

#[path = "../capture_frame.rs"]
pub(crate) mod capture_frame;

#[derive(clap::Args)]
pub(super) struct Args {
    scene_name: Option<String>,
    #[arg(long,visible_aliases=["scenes","page","view"])]
    scene: Option<String>,
    #[arg(long, visible_alias = "themes")]
    theme: Option<String>,
    #[arg(long, visible_alias = "all")]
    all_scenes: bool,
    #[arg(long)]
    all_themes: bool,
    #[arg(long)]
    list_scenes: bool,
    #[arg(long)]
    scene_catalog: bool,
    #[arg(long)]
    supported_only: bool,
    #[arg(long, visible_alias = "resolution")]
    size: Option<String>,
    #[arg(long, default_value_t = 1320)]
    width: u32,
    #[arg(long, default_value_t = 840)]
    height: u32,
    #[arg(long, default_value_t = 2.0)]
    scale: f64,
    #[arg(long, visible_alias = "seed-demo")]
    demo: bool,
    #[arg(short='o',long,visible_aliases=["output","out-dir","output-dir"])]
    out: Option<PathBuf>,
    #[arg(long,visible_aliases=["geometry-out","bounds"])]
    bounds_out: Option<PathBuf>,
    #[arg(long)]
    headless_host: Option<PathBuf>,
}
impl Args {
    pub(super) fn read_only_catalog(&self) -> bool {
        self.list_scenes || self.scene_catalog || self.scene_name.as_deref() == Some("list-scenes")
    }
}

// The WebView uses this same registry to admit a prepared production scene.
const DESKTOP_CATALOG: &str = include_str!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../src/store/snapshotSceneCatalog.json"
));

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct DesktopScene<'a> {
    scene: &'a str,
    production_source: &'a str,
    category: &'a str,
    kind: &'a str,
}

fn available_entries() -> Result<Vec<Value>> {
    let desktop = serde_json::from_str::<Vec<DesktopScene<'_>>>(DESKTOP_CATALOG)?;
    let mut by_name = std::collections::BTreeMap::new();
    for entry in desktop {
        ensure!(
            !entry.production_source.is_empty()
                && !entry.category.is_empty()
                && !entry.kind.is_empty(),
            "desktop scene has incomplete metadata"
        );
        ensure!(
            by_name.insert(entry.scene, entry).is_none(),
            "duplicate desktop scene"
        );
    }
    let mut rows = Vec::with_capacity(SCENES.len() + NATIVE_SURFACES.len());
    for &name in SCENES {
        let entry = by_name
            .remove(name)
            .with_context(|| format!("desktop registry is missing {name}"))?;
        let arrangement = if matches!(name, "study-split-doc-top" | "study-split-map-top") {
            Some("stacked")
        } else if SIDE_BY_SIDE.contains(&name) {
            Some("side-by-side")
        } else {
            None
        };
        rows.push(json!({"scene":name,"category":entry.category,"kind":entry.kind,"availability":"renderable",
            "productionSource":entry.production_source,"presentationSites":[entry.production_source],
            "expectedPaneArrangement":arrangement,"themes":THEMES,"limitations":if entry.kind=="production-panel"{vec!["The panel and its geometry are measured in the isolated production WebView."]}else{vec![]}}));
    }
    ensure!(
        by_name.is_empty(),
        "desktop registry includes unknown native scene names"
    );
    for name in NATIVE_SURFACES {
        rows.push(json!({"scene":name,"category":"native","kind":"system-surface","availability":"unsupported","productionSource":"Native operating-system surface","presentationSites":[],"themes":THEMES,"limitations":["System-owned surfaces are excluded from headless WebView captures."]}));
    }
    Ok(rows)
}
pub(super) fn catalog(out: &Output, options: &Args) -> Result<()> {
    let mut rows = available_entries()?;
    if options.supported_only {
        rows.retain(|r| r["availability"] == "renderable");
    }
    if out.quiet {
        for row in rows {
            println!("{}", row["scene"].as_str().unwrap_or_default());
        }
        return Ok(());
    }
    out.emit(&rows, || {
        rows.iter()
            .map(|r| {
                format!(
                    "{}  {}  {}",
                    r["scene"].as_str().unwrap_or_default(),
                    r["category"].as_str().unwrap_or_default(),
                    r["availability"].as_str().unwrap_or_default()
                )
            })
            .collect::<Vec<_>>()
            .join("\n")
    })
}

pub(super) fn isolated(root: &Path, source: &Path, demo: bool) -> Result<(PathBuf, AexusDatabase)> {
    let dir = root.join("library");
    if demo {
        std::fs::create_dir_all(&dir)?;
        let db = AexusDatabase::open(dir.join("reader.sqlite"))?;
        seed_demo_workspace_if_empty(&db)?;
        Ok((dir, db))
    } else {
        let db = AexusDatabase::open(clone_library_for_snapshot(source, &dir)?)?;
        Ok((dir, db))
    }
}

fn selection(spec: &str, allowed: &[&str], themes: bool) -> Result<Vec<String>> {
    if spec == "all" {
        return Ok(allowed.iter().map(|s| (*s).to_owned()).collect());
    }
    let mut choices = Vec::new();
    for raw in spec.split(',').map(str::trim) {
        let name = if themes {
            ThemePreset::from_str_loose(raw)
                .context("unknown snapshot theme")?
                .as_str()
        } else {
            raw
        };
        ensure!(
            allowed.contains(&name),
            "unknown or excluded snapshot selector {name}"
        );
        if !choices.iter().any(|s| s == name) {
            choices.push(name.to_owned());
        }
    }
    Ok(choices)
}
pub(super) fn run_path(source: &Path, out: &Output, options: Args) -> Result<()> {
    if options.read_only_catalog() {
        return catalog(out, &options);
    }
    let scene = if options.all_scenes {
        "all"
    } else {
        options
            .scene
            .as_deref()
            .or(options.scene_name.as_deref())
            .unwrap_or("library-docs")
    };
    let theme = if options.all_themes {
        "all"
    } else {
        options.theme.as_deref().unwrap_or("lightWhite")
    };
    let scenes = selection(scene, SCENES, false)?;
    let themes = selection(theme, THEMES, true)?;
    let (width, height) = match options.size {
        Some(size) => {
            let v = size.to_ascii_lowercase();
            let (w, h) = v.split_once('x').context("size must be WIDTHxHEIGHT")?;
            (w.trim().parse()?, h.trim().parse()?)
        }
        None => (options.width.max(640), options.height.max(480)),
    };
    ensure!(
        (320..=8192).contains(&width)
            && (240..=8192).contains(&height)
            && options.scale.is_finite(),
        "invalid viewport size or scale"
    );
    let scale = options.scale.clamp(1.0, 3.0);
    ensure!(
        (f64::from(width) * scale).round() * (f64::from(height) * scale).round()
            <= 64.0 * 1024.0 * 1024.0,
        "capture exceeds the native pixel budget"
    );
    let output = options
        .out
        .unwrap_or_else(|| std::env::temp_dir().join("aexus_reader_snapshots"));
    let single = scenes.len() == 1 && themes.len() == 1;
    let file = output
        .extension()
        .is_some_and(|s| s.eq_ignore_ascii_case("png"));
    ensure!(
        single || !file,
        "a snapshot matrix requires an output directory"
    );
    ensure!(
        single || options.bounds_out.is_none(),
        "--bounds-out names a single capture"
    );
    let tmp = tempfile::tempdir()?;
    let mut standard_host = None;
    let mut empty_host = None;
    let mut reports = Vec::new();
    let mut failures = Vec::new();
    for scene in &scenes {
        let is_empty_scene = scene == "library-empty";
        let session = if is_empty_scene {
            &mut empty_host
        } else {
            &mut standard_host
        };
        if session.is_none() {
            let (dir, library) = if is_empty_scene {
                let dir = tmp.path().join("empty");
                std::fs::create_dir_all(&dir)?;
                let library = AexusDatabase::open(dir.join("reader.sqlite"))?;
                (dir, library)
            } else {
                isolated(tmp.path(), source, options.demo)?
            };
            let host = start_ready(&dir, options.headless_host.as_deref(), &library)?;
            *session = Some((host, library));
        }
        let (_, library) = session.as_ref().context("snapshot host unavailable")?;
        for theme in &themes {
            let png = if single && file {
                output.clone()
            } else {
                output.join(format!("{scene}__{theme}@{scale}x.png"))
            };
            let bounds = options.bounds_out.clone().unwrap_or_else(|| {
                if single && file {
                    png.with_extension("bounds.json")
                } else {
                    output.join(format!("{scene}__{theme}.bounds.json"))
                }
            });
            let mut request = |name: &str, args: Value| {
                request_control(library, name, args, Duration::from_secs(30))
            };
            let result = (|| -> Result<Value> {
                let observed=request("app.snapshot-prepare",json!({"scene":scene,"theme":theme,"width":width,"height":height,"scale":scale})).with_context(||format!("prepare {scene}/{theme}"))?;
                capture_frame::capture(
                    &mut request,
                    "window",
                    scene,
                    theme,
                    width,
                    height,
                    scale,
                    &png,
                    &bounds,
                    observed,
                )
                .with_context(|| format!("capture {scene}/{theme}"))
            })();
            match result {
                Ok(report) => reports.push(report),
                Err(error) if single => return Err(error),
                Err(error) => {
                    failures.push(json!({"scene":scene,"theme":theme,"error":format!("{error:#}")}))
                }
            }
        }
    }
    let value = if single {
        reports.remove(0)
    } else {
        json!({"count":reports.len(),"outputDirectory":output,"snapshots":reports,"failures":failures,"passed":failures.is_empty()})
    };
    if out.quiet {
        println!(
            "{}",
            value["imagePath"]
                .as_str()
                .or(value["outputDirectory"].as_str())
                .unwrap_or_default()
        );
    } else {
        out.emit(&value, || {
            serde_json::to_string_pretty(&value).unwrap_or_default()
        })?;
    }
    if !failures.is_empty() {
        return Err(
            super::ReportedFailure(format!("{} snapshot captures failed", failures.len())).into(),
        );
    }
    Ok(())
}
