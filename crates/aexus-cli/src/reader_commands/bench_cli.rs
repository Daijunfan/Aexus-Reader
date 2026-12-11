use super::{
    scene_cli,
    selftest_cli::start_ready,
    selftest_probes::{stress_pdf, stress_sheet},
    Output,
};
use aexus_core::{
    now_millis, pdf_engine::inspect_pdf, presentation::request_control, AexusDatabase,
    AexusDocument, DocumentFormat, StudySet,
};
use aexus_mind::{compute_sheet_layout, Boundary, Relationship, Topic, Workbook};
use aexus_review::{FSRSv5Scheduler, Flashcard, ReviewAlgorithm, ReviewRating};
use anyhow::{ensure, Context, Result};
use clap::{Args as ClapArgs, Subcommand};
use rusqlite::{params, Connection, TransactionBehavior};
use serde_json::{json, Value};
use std::{
    fs,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

#[derive(ClapArgs)]
pub(super) struct Args {
    #[command(subcommand)]
    action: Option<Action>,
}
impl Args {
    pub(super) fn mutates_history(&self) -> bool {
        matches!(self.action, Some(Action::SeedStress { .. }))
    }
    pub(super) fn requires_explicit_db(&self) -> bool {
        matches!(self.action, Some(Action::Render(_)))
    }
}
#[derive(Subcommand)]
enum Action {
    #[command(visible_alias = "seed")]
    SeedStress {
        #[arg(long, default_value_t = 500)]
        pages: usize,
        #[arg(long, default_value_t = 2000)]
        nodes: usize,
        #[arg(long)]
        out_pdf: Option<PathBuf>,
        #[arg(long)]
        title: Option<String>,
    },
    #[command(visible_alias = "perf")]
    Run {
        #[arg(long, default_value_t = 2000)]
        nodes: usize,
        #[arg(long, default_value_t = 30)]
        queries: usize,
    },
    Render(Render),
}
#[derive(ClapArgs)]
struct Render {
    #[arg(long)]
    studyset: String,
    #[arg(long, default_value_t = 60)]
    samples: usize,
    #[arg(long, default_value_t = 8)]
    warmup: usize,
    #[arg(long, default_value_t = 1320.0)]
    width: f64,
    #[arg(long, default_value_t = 840.0)]
    height: f64,
    #[arg(long, default_value_t = 0.75)]
    zoom: f64,
    #[arg(long)]
    motion: bool,
    #[arg(long)]
    headless_host: Option<PathBuf>,
}
fn millis(start: Instant) -> f64 {
    start.elapsed().as_secs_f64() * 1000.0
}
fn percentile(times: &[f64], p: f64) -> f64 {
    times[((times.len() as f64 * p).ceil() as usize).saturating_sub(1)]
}

fn components(db: &AexusDatabase, nodes: usize, queries: usize) -> Result<Value> {
    ensure!(
        (100..=100_000).contains(&nodes) && (5..=10000).contains(&queries),
        "nodes must be in 100..100000 and queries in 5..10000"
    );
    let sheet = stress_sheet(nodes, 500);
    let started = Instant::now();
    let layout = compute_sheet_layout(&sheet, false);
    let layout_ms = millis(started);
    ensure!(
        layout.nodes.len() == nodes && layout.topic_count == nodes,
        "stress layout did not include all requested nodes"
    );
    let mut spatial = Connection::open_in_memory()?;
    spatial.execute_batch("CREATE VIRTUAL TABLE frames USING rtree(id,x0,x1,y0,y1)")?;
    let tx = spatial.transaction()?;
    {
        let mut insert = tx.prepare("INSERT INTO frames VALUES(?1,?2,?3,?4,?5)")?;
        for (index, n) in layout.nodes.iter().enumerate() {
            insert.execute(params![
                index as i64,
                n.x,
                n.x + n.width,
                n.y,
                n.y + n.height
            ])?;
        }
    }
    tx.commit()?;
    // Keep the cold field comparable with existing CLI reports. Release its geometry
    // before sampling so even the largest fixture needs only one output at a time.
    drop(layout);
    let samples = (2_000_000 / nodes).clamp(20, 60);
    let mut layouts = Vec::with_capacity(samples);
    for _ in 0..samples {
        let start = Instant::now();
        let frame = std::hint::black_box(compute_sheet_layout(&sheet, false));
        layouts.push(millis(start));
        ensure!(frame.nodes.len() == nodes, "layout sample lost nodes");
    }
    layouts.sort_by(f64::total_cmp);
    let layout_p95 = percentile(&layouts, 0.95);

    let mut q = spatial
        .prepare("SELECT count(*) FROM frames WHERE x1>=0 AND x0<=1440 AND y1>=0 AND y0<=900")?;
    let mut culls = [0.0; 120];
    let mut visible = 0i64;
    for elapsed in &mut culls {
        let start = Instant::now();
        visible = std::hint::black_box(q.query_row([], |r| r.get(0))?);
        *elapsed = millis(start);
    }
    culls.sort_by(f64::total_cmp);
    let cull_p95 = percentile(&culls, 0.95);
    let terms = ["Theorem", "R-Tree", "FSRS", "Chapter", "精读"];
    let mut hits = 0usize;
    let mut times = Vec::with_capacity(queries);
    for i in 0..queries {
        let start = Instant::now();
        let rows = std::hint::black_box(db.search_full_text(terms[i % terms.len()], 50)?);
        times.push(millis(start));
        hits += usize::from(!rows.is_empty());
    }
    times.sort_by(f64::total_cmp);
    let card = Flashcard::new("bench", "bench", "Q", "Q", "A");
    let scheduler = FSRSv5Scheduler::new(ReviewAlgorithm::Fsrs, 0.9);
    let ratings = [
        ReviewRating::Again,
        ReviewRating::Hard,
        ReviewRating::Good,
        ReviewRating::Easy,
    ];
    let start = Instant::now();
    let now = now_millis();
    for i in 0..1000 {
        std::hint::black_box(scheduler.schedule(&card, ratings[i % 4], None, 0, now));
    }
    let fsrs = millis(start);
    let fts_p95 = percentile(&times, 0.95);
    Ok(json!({
        "targetFrameBudgetMs": 8.33,
        "nodeCount": nodes,
        "layoutTreeRightMs": layout_ms,
        "layoutSampleCount": samples,
        "layoutP50Ms": percentile(&layouts, 0.50),
        "layoutP95Ms": layout_p95,
        "layoutMaxMs": layouts.last(),
        "viewportCullPerFrameMs": culls.iter().sum::<f64>() / culls.len() as f64,
        "viewportCullP95Ms": cull_p95,
        "visibleNodesIn1440x900": visible,
        "ftsQueryP50Ms": percentile(&times, 0.50),
        "ftsQueryP95Ms": fts_p95,
        "ftsQueriesWithHits": hits,
        "ftsQuerySampleCount": queries,
        "fsrs1000CardsMs": fsrs,
        "passes120HzBudget": false,
        "fullFrameRenderingMeasured": false,
        "passesComponentThresholds": layout_p95 < 8.3 && cull_p95 < 8.33
            && visible > 0 && hits > 0 && fts_p95 < 10.0,
        "percentileMethod": "nearest-rank: ceil(p * samples)",
        "timingScopes": {
            "layout": "layoutTreeRightMs is the first production tree layout. Percentiles use subsequent full layouts of the same synthetic tree, excluding result destruction.",
            "cull": "120 stationary SQLite R-tree viewport counts, excluding index construction",
            "fts": "Sequential searches over five terms in selected database, including misses. A run with no hits cannot pass.",
            "fsrs": "1000 scheduler computations from the same card",
            "unmeasured": "IPC, canvas rendering, display/compositor frame pacing"
        }
    }))
}

fn add_sources(topic: &mut Topic, doc: &str, pages: usize, ids: &mut Vec<String>) {
    let n = ids.len();
    ids.push(topic.id.clone());
    topic.set_source_metadata(
        None,
        Some(doc),
        Some((n % pages) as i32),
        Some((n % 16) as i32),
    );
    if n.checked_rem(5) == Some(0) {
        topic.notes = format!(
            "Key theorem {n}: {{{{c1::O(log N + K)}}}} on page {}.",
            n % pages + 1
        );
    }
    if n.checked_rem(7) == Some(0) {
        topic.labels.push("formula".into());
    }
    for child in &mut topic.children {
        add_sources(child, doc, pages, ids);
    }
}

/// Only freshly generated records enter this private staging DB. Publish its
/// document, FTS index, workbook and cards in a single target-library transaction.
fn publish_seed(db: &AexusDatabase, fixture: &Path) -> Result<()> {
    let mut conn =
        Connection::open_with_flags(&db.db_path, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)?;
    conn.busy_timeout(Duration::from_secs(8))?;
    conn.pragma_update(None, "foreign_keys", true)?;
    conn.execute(
        "ATTACH DATABASE ?1 AS bench_seed",
        [fixture.to_str().context("fixture path must be UTF-8")?],
    )?;
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    for table in [
        "documents",
        "document_pages",
        "study_sets",
        "study_mind_maps",
        "flashcards",
        "aexus_fts",
    ] {
        let mut stmt =
            tx.prepare("SELECT name FROM pragma_table_info(?1, 'bench_seed') ORDER BY cid")?;
        let cols = stmt
            .query_map([table], |row| row.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        ensure!(
            !cols.is_empty()
                && cols
                    .iter()
                    .all(|s| s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')),
            "invalid private staging schema"
        );
        drop(stmt);
        let fields = cols.join(",");
        tx.execute(
            &format!("INSERT INTO main.{table}({fields}) SELECT {fields} FROM bench_seed.{table}"),
            [],
        )?;
    }
    tx.commit()?;
    Ok(())
}

fn seed(
    db: &AexusDatabase,
    pages: usize,
    nodes: usize,
    out_pdf: Option<PathBuf>,
    title: Option<String>,
) -> Result<Value> {
    ensure!(
        (10..=10_000).contains(&pages) && (10..=50_000).contains(&nodes),
        "pages must be 10..10000 and nodes 10..50000"
    );
    let title = title.unwrap_or_else(|| format!("Stress Benchmark ({pages}p · {nodes}n)"));
    let target = out_pdf.unwrap_or_else(|| {
        db.media_dir()
            .join(format!("stress_{pages}p_{}.pdf", uuid::Uuid::new_v4()))
    });
    let parent = target
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    fs::create_dir_all(parent)?;
    let parent = parent.canonicalize()?;
    let target = parent.join(target.file_name().context("missing PDF filename")?);
    ensure!(
        !target.exists(),
        "output PDF already exists: {}",
        target.display()
    );
    let stage = tempfile::Builder::new()
        .prefix(".aexus-bench-")
        .tempdir_in(&parent)?;
    let local = tempfile::NamedTempFile::new_in(&parent)?.into_temp_path();
    let start = Instant::now();
    stress_pdf(&local, pages)?;
    let pdf_ms = millis(start);
    let (count, _, toc, text) = inspect_pdf(&local)?;
    ensure!(
        count == pages as i32,
        "generated page count disagrees with the requested fixture"
    );
    let page_rows = text
        .into_iter()
        .enumerate()
        .map(|(i, s)| (i as i32, format!("Page {}", i + 1), s))
        .collect::<Vec<_>>();
    let mut doc = AexusDocument::new(
        &title,
        target.to_str().context("output path must be UTF-8")?,
        DocumentFormat::Pdf,
        count,
        local.metadata()?.len() as i64,
    );
    doc.tags = vec!["benchmark".into(), "stress".into()];
    doc.custom_toc = Some(toc);
    let mut study = StudySet::new(&title, vec![doc.id.clone()]);
    study.tags = vec!["benchmark".into(), "120hz".into()];
    study.active_document_id = Some(doc.id.clone());
    let start = Instant::now();
    let mut sheet = stress_sheet(nodes, pages);
    sheet.title = title.clone();
    sheet.root.title = title;
    let mut ids = Vec::with_capacity(nodes);
    add_sources(&mut sheet.root, &doc.id, pages, &mut ids);
    for (i, branch) in sheet.root.children.iter().take(8).enumerate() {
        let mut group = vec![branch.id.clone()];
        group.extend(branch.children.iter().map(|t| t.id.clone()));
        sheet
            .boundaries
            .push(Boundary::new(group, format!("Cluster Frame #{}", i + 1)));
    }
    for i in 0..(nodes / 20).min(24) {
        sheet.relationships.push(Relationship::new(
            &ids[(i * 15 + 2).min(nodes - 1)],
            &ids[(i * 15 + 9).min(nodes - 1)],
            format!("Cross-Ref #{}", i + 1),
        ));
    }
    let frames = sheet.boundaries.len();
    let links = sheet.relationships.len();
    let fixture = stage.path().join("seed.sqlite");
    let source = AexusDatabase::open(&fixture)?;
    source.import_document_with_pages(&doc, &page_rows)?;
    source.create_study_with_workbook(&study, &Workbook::single_sheet(sheet))?;
    source.sync_flashcards_from_study(&study.id)?;
    let cards = source.list_flashcards(Some(&study.id), None)?.len();
    drop(source);
    // The completed PDF becomes visible only after the fixture is fully prepared.
    local.persist_noclobber(&target)?;
    if let Err(error) = publish_seed(db, &fixture) {
        fs::remove_file(&target)?;
        return Err(error);
    }
    Ok(
        json!({"documentID":doc.id,"pdfPath":target,"pageCount":count,"studySetID":study.id,"nodeCount":nodes,"frameCount":frames,"crossLinkCount":links,"flashcardCount":cards,"pdfGenerationMs":pdf_ms,"sqliteCommitMs":millis(start),"timingScopes":{"pdfGenerationMs":"PDF creation only","sqliteCommitMs":"build, stage and commit the whole benchmark dataset including card generation"}}),
    )
}

fn render(source: &Path, opts: Render) -> Result<Value> {
    ensure!(
        (1..=10000).contains(&opts.samples)
            && (1..=1000).contains(&opts.warmup)
            && opts.zoom.is_finite()
            && opts.zoom > 0.0
            && opts.width.is_finite()
            && opts.width > 0.0
            && opts.width <= 16384.0
            && opts.height.is_finite()
            && opts.height > 0.0
            && opts.height <= 16384.0
            && opts.width * opts.height <= 60_000_000.0,
        "invalid frame sample counts or viewport"
    );
    let tmp = tempfile::tempdir()?;
    let (root, library) = scene_cli::isolated(tmp.path(), source, false)?;
    let study = super::study_set(&library, &opts.studyset, false)?;
    ensure!(
        study.id == opts.studyset,
        "bench render requires a complete study ID"
    );
    sample_graph_surface(
        &root,
        &library,
        &study.id,
        opts.headless_host.as_deref(),
        opts.width,
        opts.height,
        opts.zoom,
        opts.motion,
        opts.warmup,
        opts.samples,
        false,
    )
}
#[allow(clippy::too_many_arguments)]
pub(super) fn sample_graph_surface(
    root: &Path,
    library: &AexusDatabase,
    study_id: &str,
    host: Option<&Path>,
    width: impl Into<f64>,
    height: impl Into<f64>,
    zoom: f64,
    motion: bool,
    warmup: usize,
    samples: usize,
    prefer_dense: bool,
) -> Result<Value> {
    let (width, height) = (width.into(), height.into());
    let study = super::study_set(library, study_id, false)?;
    let view = if prefer_dense {
        aexus_core::StudyViewMode::SplitDocAndMindMap
    } else {
        aexus_core::StudyViewMode::MindMapOnly
    };
    // Both callers supply a private library. Its saved workspace may have hidden the map.
    if study.view_mode != view {
        super::patch_study(library, &study, json!({"viewMode":view}))?;
    }
    let _host = start_ready(root, host, library)?;
    let call =
        |name: &str, args: Value| request_control(library, name, args, Duration::from_secs(30));
    call("app.open", json!({"studySetID":study_id}))?;
    let wait_for = |name: &str, args: Value, accept: &dyn Fn(&Value) -> bool| -> Result<Value> {
        let deadline = Instant::now() + Duration::from_secs(25);
        loop {
            let observation = request_control(library, name, args.clone(), Duration::from_secs(2));
            match observation {
                Ok(v) if accept(&v) => return Ok(v),
                Ok(_) if Instant::now() >= deadline => {
                    anyhow::bail!("{name} did not confirm the requested workspace")
                }
                Err(error) if Instant::now() >= deadline => {
                    return Err(error).with_context(|| format!("waiting for {name}"))
                }
                _ => std::thread::sleep(Duration::from_millis(120)),
            }
        }
    };
    let map = wait_for("mind.status", json!({}), &|v| {
        v["studySetID"] == study_id
            && v["activeSheetID"].as_str().is_some_and(|x| !x.is_empty())
            && v["nodeCount"].as_u64().is_some_and(|n| n > 0)
            && v["viewport"].is_object()
    })?;
    let reader = if prefer_dense {
        let doc = study
            .active_document_id
            .as_ref()
            .or(study.document_ids.first())
            .context("stress study has no document")?;
        let reply = wait_for("reader.viewport", json!({}), &|v| {
            let viewport = v.get("viewport").unwrap_or(v);
            viewport["source"] == "renderer"
                && viewport["documentID"].as_str() == Some(doc.as_str())
                && viewport["pageCount"].as_u64().is_some_and(|n| n > 0)
        })?;
        Some(reply.get("viewport").cloned().unwrap_or(reply))
    } else {
        None
    };
    let mut offset = 0usize;
    let mut timing = |n: usize| -> Result<(Vec<f64>, Value)> {
        let mut result = Vec::with_capacity(n);
        let mut last = Value::Null;
        while result.len() < n {
            let batch = (n - result.len()).min(12);
            let mut args = json!({"studySetID":study_id,"samples":batch,"offset":offset,"motion":motion,"width":width,"height":height,"zoom":zoom});
            if prefer_dense {
                args["preferDenseViewport"] = json!(true);
            }
            last = call("mind.bench-render", args)?;
            ensure!(
                last["kind"] == "render"
                    && last["studySetID"] == study_id
                    && last["activeSheetID"] == map["activeSheetID"]
                    && last["samples"].as_u64() == Some(batch as u64)
                    && last["viewportWidthPoints"].as_f64() == Some(width)
                    && last["viewportHeightPoints"].as_f64() == Some(height),
                "renderer changed the measured study, sheet or framebuffer geometry"
            );
            let frames = last["milliseconds"]
                .as_array()
                .context("renderer did not return actual frame times")?;
            ensure!(frames.len() == batch, "renderer frame count mismatch");
            for v in frames {
                result.push(
                    v.as_f64()
                        .filter(|n| n.is_finite() && *n >= 0.0)
                        .context("invalid measured frame time")?,
                );
            }
            offset += batch;
        }
        Ok((result, last))
    };
    let cold = timing(1)?.0[0];
    let (warm, _) = timing(warmup)?;
    let (mut measured, mut report) = timing(samples)?;
    measured.sort_by(f64::total_cmp);
    report
        .as_object_mut()
        .context("invalid canvas report")?
        .remove("milliseconds");
    if let Some(viewport) = reader {
        report["readerViewport"] = viewport;
    }
    // The desktop owner returns one batch at a time. All public timing fields
    // describe the complete measured run, even when its final batch is shorter.
    let p50 = percentile(&measured, 0.50);
    let p95 = percentile(&measured, 0.95);
    report["samples"] = json!(samples);
    report["sampleCount"] = json!(samples);
    report["framesPerScenario"] = json!(samples);
    report["totalMeasuredFrames"] = json!(samples);
    report["warmupFrames"] = json!(warmup);
    report["warmupFramesPerScenario"] = json!(warmup);
    report["firstWarmupFrameMilliseconds"] = json!(warm.first());
    report["warmupTotalMs"] = json!(warm.iter().sum::<f64>());
    report["coldDrawMs"] = json!(cold);
    report["meanMs"] = json!(measured.iter().sum::<f64>() / samples as f64);
    report["p50Ms"] = json!(p50);
    report["p95Ms"] = json!(p95);
    report["p99Ms"] = json!(percentile(&measured, 0.99));
    report["maxMs"] = json!(measured.last());
    if !motion {
        report["stationaryP50Milliseconds"] = json!(p50);
        report["stationaryP95Milliseconds"] = json!(p95);
        report["stationaryMinMilliseconds"] = json!(measured.first());
        report["stationaryMaxMilliseconds"] = json!(measured.last());
    }
    report["scope"] = json!("Wall time returned by the real GraphSurface painting the isolated study. CLI transport, compositor and physical display pacing are outside these frame samples.");
    Ok(report)
}
pub(super) fn render_path(source: &Path, out: &Output, args: Args) -> Result<()> {
    let Some(Action::Render(options)) = args.action else {
        anyhow::bail!("expected bench render");
    };
    let report = render(source, options)?;
    out.emit(&report, || {
        serde_json::to_string_pretty(&report).unwrap_or_default()
    })
}
pub(super) fn run(db: &AexusDatabase, out: &Output, args: Args) -> Result<()> {
    let report = match args.action.unwrap_or(Action::Run {
        nodes: 2000,
        queries: 30,
    }) {
        Action::Run { nodes, queries } => components(db, nodes, queries)?,
        Action::SeedStress {
            pages,
            nodes,
            out_pdf,
            title,
        } => seed(db, pages, nodes, out_pdf, title)?,
        Action::Render(opts) => render(&db.db_path, opts)?,
    };
    out.emit(&report, || {
        serde_json::to_string_pretty(&report).unwrap_or_default()
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn component_benchmark_distinguishes_cold_layout_and_empty_search() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let db = AexusDatabase::open(dir.path().join("empty.sqlite"))?;
        let report = components(&db, 100, 5)?;
        assert_eq!(report["nodeCount"], 100);
        assert_eq!(report["layoutSampleCount"], 60);
        assert!(report["layoutTreeRightMs"].is_number());
        let p50 = report["layoutP50Ms"].as_f64().context("layout median")?;
        let p95 = report["layoutP95Ms"].as_f64().context("layout P95")?;
        let max = report["layoutMaxMs"].as_f64().context("layout maximum")?;
        assert!(p50 <= p95 && p95 <= max);
        assert_eq!(report["ftsQueriesWithHits"], 0);
        assert_eq!(report["passesComponentThresholds"], false);
        assert_eq!(report["passes120HzBudget"], false);
        assert_eq!(report["fullFrameRenderingMeasured"], false);
        Ok(())
    }
}
