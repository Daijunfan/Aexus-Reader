use super::pdf_commands::{ocr_page, ReaderPage};
use aexus_core::{
    import::import_local_document,
    models::{DocumentFormat, Excerpt, ExcerptKind, StudySet, ThemePreset},
    AexusDatabase,
};
use aexus_mind::{
    compute_sheet_layout, export_sheet_svg, Sheet, SheetLayout, Skeleton, SvgExportOptions, Topic,
    Workbook,
};
use anyhow::{ensure, Context, Result};
use resvg::{tiny_skia, usvg};
use serde_json::{json, Value};
use std::{
    collections::{BTreeSet, HashMap},
    fs,
    path::{Path, PathBuf},
    time::Instant,
};

#[derive(clap::Args, Clone, Debug)]
pub(super) struct ProbeOptions {
    #[arg(long, alias = "fixtures")]
    pub(super) fixture_dir: Option<PathBuf>,
    #[arg(long, alias = "require-extensions", value_delimiter = ',')]
    pub(super) require_ext: Vec<String>,
    #[arg(long, default_value_t = 500)]
    pub(super) pages: usize,
    #[arg(long, default_value_t = 2000)]
    pub(super) nodes: usize,
    #[arg(long, default_value_t = 120)]
    pub(super) samples: usize,
    #[arg(long, default_value_t = 120)]
    pub(super) warmup: usize,
    #[arg(long, default_value_t = 0.5)]
    pub(super) zoom: f64,
    #[arg(long)]
    pub(super) min_visible: Option<usize>,
    #[arg(long)]
    pub(super) no_motion: bool,
    #[arg(long, num_args=0..=1, default_missing_value="true", conflicts_with="no_motion")]
    pub(super) motion: Option<bool>,
    #[arg(long, default_value_t = 8.33)]
    pub(super) budget_ms: f64,
    #[arg(long, default_value_t = 300.0)]
    pub(super) max_rss_mib: f64,
}

fn elapsed(start: Instant) -> f64 {
    start.elapsed().as_secs_f64() * 1000.0
}
fn extension(path: &Path) -> String {
    path.extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase()
}

fn fixture_files(root: &Path) -> Result<Vec<PathBuf>> {
    let root =
        fs::canonicalize(root).with_context(|| format!("open fixture path {}", root.display()))?;
    let providers = aexus_core::document_ops::document_formats();
    let mut supported = HashMap::new();
    for row in providers
        .as_array()
        .context("document provider catalog is missing")?
    {
        let ext = row["fileExtension"]
            .as_str()
            .context("document provider has no extension")?;
        supported.insert(ext, row["directoryPackage"].as_bool().unwrap_or(false));
    }
    let mut files = Vec::new();
    let mut pending = vec![root];
    while let Some(path) = pending.pop() {
        let ext = extension(&path);
        let package = supported.get(ext.as_str()).copied();
        if path.is_dir() && package != Some(true) {
            for entry in fs::read_dir(&path)? {
                let entry = entry?;
                if entry.file_name().to_string_lossy().starts_with('.')
                    || entry.file_type()?.is_symlink()
                {
                    continue;
                }
                pending.push(entry.path());
            }
        } else if package.is_some() && (path.is_file() || path.is_dir()) {
            files.push(path);
        }
    }
    files.sort();
    Ok(files)
}

pub(super) fn formats(options: &ProbeOptions) -> Result<Value> {
    let root = options
        .fixture_dir
        .as_deref()
        .context("selftest formats requires --fixture-dir PATH with real documents")?;
    let required: BTreeSet<String> = if options.require_ext.is_empty() {
        [
            "pdf", "epub", "md", "txt", "rtf", "html", "docx", "csv", "png",
        ]
        .into_iter()
        .map(str::to_owned)
        .collect()
    } else {
        options
            .require_ext
            .iter()
            .map(|s| s.trim().trim_matches('.').to_ascii_lowercase())
            .collect()
    };
    ensure!(!required.contains(""), "empty required extension");
    let files = fixture_files(root)?;
    let found = files.iter().map(|p| extension(p)).collect::<BTreeSet<_>>();
    let missing = required.difference(&found).collect::<Vec<_>>();
    let work = tempfile::tempdir()?;
    let db_path = work.path().join("reader.sqlite");
    let db = AexusDatabase::open(&db_path)?;
    let mut records = Vec::new();
    for path in files {
        let start = Instant::now();
        let mut record = json!({"path":path,"fileExtension":extension(&path),"passed":false,"pageCount":0,
            "converted":false, "originalPreserved":false, "usedVisionOCR":false,"usedOfflineOCR":false,
            "extractedCharacterCount":0,"renderedPixelWidth":0,"renderedPixelHeight":0,
            "excerptPersisted":false,"nodePersisted":false,"reviewCardCount":0,"warnings":[]});
        match fixture_roundtrip(&db, &db_path, &path, work.path(), &mut record) {
            Ok(()) => record["passed"] = true.into(),
            Err(err) => record["error"] = format!("{err:#}").into(),
        }
        record["elapsedMs"] = elapsed(start).into();
        records.push(record);
    }
    let passed =
        !records.is_empty() && missing.is_empty() && records.iter().all(|r| r["passed"] == true);
    Ok(
        json!({"passed":passed,"requiredExtensions":required,"missingExtensions":missing,"fixtures":records,
        "scope":"Isolated SQLite and managed source copies. Each fixture reopens through the offline reader, extracts text or uses system OCR, encodes and reopens a 2x PNG, and verifies a persisted excerpt, reciprocal map link and generated review card."}),
    )
}

fn fixture_roundtrip(
    db: &AexusDatabase,
    db_path: &Path,
    path: &Path,
    temporary: &Path,
    record: &mut Value,
) -> Result<()> {
    let imported = import_local_document(db, path, None)?;
    let doc = db
        .get_document(&imported.id)?
        .context("imported document is missing")?;
    record["renderingFamily"] = doc.format.as_str().into();
    record["pageCount"] = doc.page_count.into();
    record["warnings"] = json!(doc.conversion_warnings.as_deref().unwrap_or_default());
    ensure!(
        Path::new(&doc.file_path).is_file() && doc.page_count > 0,
        "missing reading file or empty document"
    );
    let original = doc
        .original_file_path
        .as_deref()
        .map(Path::new)
        .unwrap_or(path);
    ensure!(
        original.is_file() || original.is_dir(),
        "original source disappeared"
    );
    record["originalPreserved"] = true.into();
    record["converted"] = (extension(original) != extension(Path::new(&doc.file_path))).into();
    let reader = ReaderPage::new(db, doc.clone())?;
    let mut page = 0;
    let mut text = String::new();
    for i in 0..doc.page_count.min(8) {
        let (raw, _) = db.get_document_page_text(&doc.id, i)?;
        let native = reader.raw(i, &raw)?;
        if !native.trim().is_empty() {
            page = i;
            text = native.trim().to_owned();
            break;
        }
    }
    let use_ocr =
        text.is_empty() && matches!(doc.format, DocumentFormat::Image | DocumentFormat::Pdf);
    if use_ocr {
        record["usedOfflineOCR"] = true.into();
        record["usedVisionOCR"] = cfg!(target_os = "macos").into();
        text = ocr_page(&reader, 0, &["en-US".to_string(), "zh-Hans".to_string()])?
            .trim()
            .to_owned();
    }
    ensure!(!text.is_empty(), "no text extracted from fixture");
    record["extractedCharacterCount"] = text.chars().count().into();
    let (pixels, _, _) = reader.image(page, 2., ThemePreset::LightWhite)?;
    let png = temporary.join(format!("page-{}.png", doc.id));
    pixels.save(&png)?;
    let (w, h) = image::image_dimensions(&png)?;
    ensure!(
        w > 0 && h > 0 && fs::metadata(&png)?.len() > 0,
        "empty rendered PNG"
    );
    record["renderedPixelWidth"] = w.into();
    record["renderedPixelHeight"] = h.into();
    let study = StudySet::new(format!("Acceptance {}", doc.title), vec![doc.id.clone()]);
    let sheet = Sheet::new(&study.title, Topic::new(&study.title));
    db.create_study_with_workbook(&study, &Workbook::single_sheet(sheet))?;
    let mut excerpt = Excerpt::new(
        &study.id,
        &doc.id,
        page,
        text.chars().take(500).collect::<String>(),
        0,
    );
    if use_ocr {
        excerpt.kind = ExcerptKind::OcrText;
        excerpt.ocr_text = Some(text);
    }
    let excerpt = db.capture_excerpt(excerpt, Some(true), 0, None)?;
    db.sync_flashcards_from_study(&study.id)?;
    let persisted = AexusDatabase::open(db_path)?;
    let e = persisted
        .list_excerpts(Some(&study.id), Some(&doc.id))?
        .into_iter()
        .find(|e| e.id == excerpt.id)
        .context("excerpt missing after reopening database")?;
    let node_id = e
        .linked_node_id
        .as_deref()
        .context("excerpt has no linked node")?;
    ensure!(
        e.text == excerpt.text && e.linked_node_id == excerpt.linked_node_id,
        "excerpt changed after re-open"
    );
    record["excerptPersisted"] = true.into();
    let (_, book) = persisted
        .get_study_workbook(&study.id)?
        .context("study has no persisted map")?;
    let node = book
        .sheets
        .iter()
        .find_map(|s| s.find(node_id))
        .context("linked node is missing")?;
    ensure!(
        node.excerpt_id() == Some(e.id.as_str()),
        "map node lost its excerpt backlink"
    );
    record["nodePersisted"] = true.into();
    let cards = persisted.list_flashcards(Some(&study.id), None)?;
    record["reviewCardCount"] = cards.len().into();
    ensure!(!cards.is_empty(), "no review cards generated for fixture");
    Ok(())
}

pub(super) fn stress_pdf(out: &Path, pages: usize) -> Result<()> {
    use lopdf::{dictionary, Document, Object, Stream};
    ensure!(
        (2..=10_000).contains(&pages),
        "--pages must be in 2..=10000"
    );
    let mut pdf = Document::with_version("1.5");
    let tree = pdf.new_object_id();
    let font =
        pdf.add_object(dictionary! {"Type"=>"Font","Subtype"=>"Type1","BaseFont"=>"Helvetica"});
    let resources = pdf.add_object(dictionary! {"Font"=>dictionary!{"F1"=>font}});
    let mut kids = Vec::with_capacity(pages);
    for i in 1..=pages {
        let mut stream = format!("BT /F1 19 Tf 52 780 Td (Aexus Reader research notes - page {i}) Tj 0 -38 Td /F1 11 Tf 20 TL\n");
        for line in 1..=28 {
            stream.push_str(&format!(
                "(Experiment {i}.{line}: observe, annotate and review the indexed result.) Tj T*\n"
            ));
        }
        stream.push_str("ET\n");
        let content = pdf.add_object(Stream::new(dictionary! {}, stream.into_bytes()));
        let id = pdf.add_object(dictionary! {"Type"=>"Page","Parent"=>tree,"Contents"=>content});
        kids.push(Object::Reference(id));
    }
    pdf.objects.insert(
        tree,
        Object::Dictionary(
            dictionary! {"Type"=>"Pages","Count"=>pages as i64,"Kids"=>kids,
            "MediaBox"=>vec![0.into(),0.into(),595.into(),842.into()],"Resources"=>resources},
        ),
    );
    let catalog = pdf.add_object(dictionary! {"Type"=>"Catalog","Pages"=>tree});
    pdf.trailer.set("Root", catalog);
    pdf.compress();
    pdf.save(out)?;
    Ok(())
}

pub(super) fn stress_sheet(nodes: usize, pages: usize) -> Sheet {
    let mut forest: Vec<Option<Topic>> = (0..nodes)
        .map(|i| {
            let mut t = Topic::new(if i == 0 {
                "Performance root".to_owned()
            } else {
                format!("Concept {i}")
            });
            t.notes = format!(
                "Viewport sample {i} · local document excerpt, page {}.",
                i % pages + 1
            );
            Some(t)
        })
        .collect();
    for i in (1..nodes).rev() {
        let mut child = forest[i].take().unwrap();
        child.children.reverse();
        let parent = if i <= 16 { 0 } else { (i - 1) / 4 };
        forest[parent].as_mut().unwrap().children.push(child);
    }
    let mut root = forest[0].take().unwrap();
    root.children.reverse();
    let mut sheet = Sheet::new("Performance", root);
    sheet.skeleton = Skeleton::Tree;
    sheet
}

#[cfg(target_os = "macos")]
fn resident_bytes() -> Option<u64> {
    use std::ffi::c_void;
    #[link(name = "proc")]
    unsafe extern "C" {
        fn proc_pidinfo(pid: i32, flavor: i32, arg: u64, buffer: *mut c_void, size: i32) -> i32;
    }
    // Darwin PROC_PIDTASKINFO starts with virtual size and resident size (both uint64_t).
    let mut data = [0u64; 64];
    let used = unsafe {
        proc_pidinfo(
            std::process::id() as i32,
            4,
            0,
            data.as_mut_ptr().cast(),
            std::mem::size_of_val(&data) as i32,
        )
    };
    (used >= 16 && data[1] > 0).then_some(data[1])
}

#[cfg(target_os = "windows")]
fn resident_bytes() -> Option<u64> {
    use std::ffi::c_void;
    #[repr(C)]
    #[derive(Default)]
    struct Counters {
        cb: u32,
        faults: u32,
        peak_working_set: usize,
        working_set: usize,
        pool_paged_peak: usize,
        pool_paged: usize,
        pool_nonpaged_peak: usize,
        pool_nonpaged: usize,
        pagefile: usize,
        peak_pagefile: usize,
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetCurrentProcess() -> *mut c_void;
    }
    #[link(name = "psapi")]
    unsafe extern "system" {
        fn GetProcessMemoryInfo(handle: *mut c_void, counters: *mut Counters, size: u32) -> i32;
    }
    let size = std::mem::size_of::<Counters>() as u32;
    let mut c = Counters {
        cb: size,
        ..Default::default()
    };
    let ok = unsafe { GetProcessMemoryInfo(GetCurrentProcess(), &mut c, size) };
    (ok != 0 && c.working_set > 0).then_some(c.working_set as u64)
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
fn resident_bytes() -> Option<u64> {
    let status = fs::read_to_string("/proc/self/status").ok()?;
    status
        .lines()
        .find_map(|l| l.strip_prefix("VmRSS:"))?
        .split_whitespace()
        .next()?
        .parse::<u64>()
        .ok()?
        .checked_mul(1024)
}

const VIEW_WIDTH: u32 = 1320;
const VIEW_HEIGHT: u32 = 840;
const BACKING: u32 = 2;
const TILE: i32 = 384;

fn dense_view(layout: &SheetLayout, zoom: f64) -> (f64, f64, usize) {
    let width = f64::from(VIEW_WIDTH) / zoom;
    let height = f64::from(VIEW_HEIGHT) / zoom;
    let mut best = (0., 0., 0);
    for center in layout
        .nodes
        .iter()
        .step_by((layout.nodes.len() / 128).max(1))
    {
        let x = center.x + center.width / 2. - width / 2.;
        let y = center.y + center.height / 2. - height / 2.;
        let visible = layout
            .nodes
            .iter()
            .filter(|n| {
                n.x + n.width > x && n.x < x + width && n.y + n.height > y && n.y < y + height
            })
            .count();
        if visible > best.2 {
            best = (x, y, visible);
        }
    }
    best
}

struct Viewport<'a> {
    tree: &'a usvg::Tree,
    cache: HashMap<(i32, i32), tiny_skia::Pixmap>,
    frame: tiny_skia::Pixmap,
    x: f64,
    y: f64,
    scale: f64,
}
/// Both pixmaps contain premultiplied RGBA. At integer offsets a Source blit
/// copies identical bytes, including fully transparent pixels, into the intersection.
fn copy_visible_tile(frame: &mut tiny_skia::Pixmap, tile: &tiny_skia::Pixmap, dx: i32, dy: i32) {
    let (dx, dy) = (i64::from(dx), i64::from(dy));
    let left = dx.max(0);
    let top = dy.max(0);
    let right = (dx + i64::from(tile.width())).min(i64::from(frame.width()));
    let bottom = (dy + i64::from(tile.height())).min(i64::from(frame.height()));
    if left >= right || top >= bottom {
        return;
    }
    let row_bytes = (right - left) as usize * 4;
    let src_stride = tile.width() as usize * 4;
    let dst_stride = frame.width() as usize * 4;
    let mut src = (top - dy) as usize * src_stride + (left - dx) as usize * 4;
    let mut dst = top as usize * dst_stride + left as usize * 4;
    let source = tile.data();
    let target = frame.data_mut();
    for _ in top..bottom {
        target[dst..dst + row_bytes].copy_from_slice(&source[src..src + row_bytes]);
        src += src_stride;
        dst += dst_stride;
    }
}

impl Viewport<'_> {
    fn draw(&mut self, frame: usize, motion: bool) -> Result<()> {
        let phase = if motion {
            (frame % 60) as f64 * std::f64::consts::TAU / 60.
        } else {
            0.
        };
        let left = (self.x + 18. * phase.sin() * f64::from(BACKING)).round() as i32;
        let top = (self.y + 12. * (1. - phase.cos()) * f64::from(BACKING)).round() as i32;
        let right = left + self.frame.width() as i32 - 1;
        let bottom = top + self.frame.height() as i32 - 1;
        for y in top.div_euclid(TILE)..=bottom.div_euclid(TILE) {
            for x in left.div_euclid(TILE)..=right.div_euclid(TILE) {
                let entry = self.cache.entry((x, y));
                let tile = match entry {
                    std::collections::hash_map::Entry::Occupied(e) => e.into_mut(),
                    std::collections::hash_map::Entry::Vacant(e) => {
                        let mut tile = tiny_skia::Pixmap::new(TILE as u32, TILE as u32)
                            .context("offscreen tile allocation failed")?;
                        tile.fill(tiny_skia::Color::WHITE);
                        let matrix = tiny_skia::Transform::from_row(
                            self.scale as f32,
                            0.,
                            0.,
                            self.scale as f32,
                            -((x * TILE) as f32),
                            -((y * TILE) as f32),
                        );
                        resvg::render(self.tree, matrix, &mut tile.as_mut());
                        e.insert(tile)
                    }
                };
                copy_visible_tile(&mut self.frame, tile, x * TILE - left, y * TILE - top);
            }
        }
        std::hint::black_box(self.frame.data());
        Ok(())
    }
}

fn check_graph_surface(
    report: &Value,
    study: &StudySet,
    sheet: &Sheet,
    doc: &aexus_core::models::AexusDocument,
    options: &ProbeOptions,
    min_visible: usize,
) -> Result<()> {
    ensure!(
        report["kind"] == "render"
            && report["studySetID"].as_str() == Some(study.id.as_str())
            && report["activeSheetID"].as_str() == Some(sheet.id.as_str()),
        "renderer did not confirm the generated study and sheet"
    );
    let count = |key: &str| {
        report[key]
            .as_u64()
            .with_context(|| format!("missing GraphSurface field {key}"))
    };
    let number = |key: &str| {
        report[key]
            .as_f64()
            .filter(|n| n.is_finite())
            .with_context(|| format!("missing GraphSurface field {key}"))
    };
    ensure!(
        count("sampleCount")? == options.samples as u64
            && count("warmupFrames")? == options.warmup as u64,
        "renderer sample or warmup count mismatch"
    );
    ensure!(
        count("layoutNodeCount")? == options.nodes as u64
            && count("totalTopicCount")? == options.nodes as u64,
        "renderer did not load the complete stress workbook"
    );
    let visible = count("visibleNodeCount")?;
    ensure!(
        visible >= min_visible as u64 && visible <= options.nodes as u64,
        "actual renderer viewport has {visible} visible nodes; expected at least {min_visible}"
    );
    let width = count("pixelWidth")?;
    let height = count("pixelHeight")?;
    let dpr = number("backingScale")?;
    ensure!(
        dpr > 0.
            && number("viewportWidthPoints")? == f64::from(VIEW_WIDTH)
            && number("viewportHeightPoints")? == f64::from(VIEW_HEIGHT)
            && width == (f64::from(VIEW_WIDTH) * dpr).ceil() as u64
            && height == (f64::from(VIEW_HEIGHT) * dpr).ceil() as u64,
        "renderer did not paint the requested viewport"
    );
    ensure!(
        width.checked_mul(height).and_then(|px| px.checked_mul(4))
            == Some(count("framebufferBytes")?),
        "renderer backing-store dimensions disagree"
    );
    ensure!(
        (number("zoom")? - options.zoom).abs() < 1e-9
            && report["motionEnabled"].as_bool()
                == Some(options.motion.unwrap_or(!options.no_motion)),
        "renderer zoom or motion differs from requested options"
    );
    let times = [
        number("p50Ms")?,
        number("p95Ms")?,
        number("p99Ms")?,
        number("maxMs")?,
    ];
    ensure!(
        times[0] >= 0. && times.windows(2).all(|t| t[0] <= t[1]),
        "invalid renderer time distribution"
    );
    let rect = &report["viewportWorldRect"];
    let origin = &report["viewportOrigin"];
    let coherent_origin = ["x", "y"].iter().all(|&axis| {
        origin[axis].as_f64().is_some_and(f64::is_finite) && origin[axis] == rect[axis]
    });
    ensure!(
        report["preferDenseViewport"].as_bool() == Some(true)
            && coherent_origin
            && rect["width"]
                .as_f64()
                .is_some_and(|w| (w * options.zoom - f64::from(VIEW_WIDTH)).abs() < 1e-6)
            && rect["height"]
                .as_f64()
                .is_some_and(|h| (h * options.zoom - f64::from(VIEW_HEIGHT)).abs() < 1e-6),
        "renderer did not confirm the requested dense world viewport"
    );
    let view = &report["readerViewport"];
    ensure!(
        view["documentID"].as_str() == Some(doc.id.as_str())
            && view["pageCount"].as_u64() == Some(options.pages as u64)
            && view["source"] == "renderer",
        "companion PDF viewport did not confirm the generated document"
    );
    ensure!(
        times[1] <= options.budget_ms,
        "GraphSurface p95 {:.3} ms exceeds {:.3} ms",
        times[1],
        options.budget_ms
    );
    Ok(())
}

pub(super) fn perf(options: &ProbeOptions, host: Option<&Path>) -> Result<Value> {
    let motion = options.motion.unwrap_or(!options.no_motion);
    let min_visible = options.min_visible.unwrap_or(options.nodes.min(16));
    ensure!(
        (2..=10_000).contains(&options.pages),
        "--pages must be in 2..=10000"
    );
    ensure!(
        (10..=50_000).contains(&options.nodes),
        "--nodes must be in 10..=50000"
    );
    ensure!(
        (1..=10_000).contains(&options.samples) && (1..=1000).contains(&options.warmup),
        "--samples must be in 1..=10000 and --warmup in 1..=1000"
    );
    ensure!(
        (0.15..=4.).contains(&options.zoom) && (1..=options.nodes).contains(&min_visible),
        "invalid --zoom or --min-visible for node count"
    );
    ensure!(
        options.budget_ms.is_finite()
            && options.budget_ms > 0.
            && options.max_rss_mib.is_finite()
            && options.max_rss_mib > 0.,
        "time and RSS budgets must be finite and positive"
    );

    let tmp = tempfile::tempdir()?;
    let file = tmp.path().join("stress.pdf");
    stress_pdf(&file, options.pages)?;
    let pdf = lopdf::Document::load(&file)?;
    let page_count = pdf.get_pages().len();
    ensure!(
        page_count == options.pages,
        "stress PDF reopened with incorrect page count"
    );
    let tile = aexus_core::pdf_engine::render_pdf_page_png(&file, 0, 1., false, None)?;
    let displayed_page =
        image::load_from_memory(&aexus_mind::decode_resource(&tile.png_base64)?)?.into_rgba8();
    ensure!(
        displayed_page.width() > 0 && displayed_page.height() > 0,
        "PDF page viewport is empty"
    );
    let rss_with_pdf = resident_bytes();
    let db = AexusDatabase::open(tmp.path().join("reader.sqlite"))?;
    let doc = aexus_core::models::AexusDocument::new(
        "Performance PDF".to_string(),
        file.to_string_lossy().into_owned(),
        DocumentFormat::Pdf,
        i32::try_from(page_count)?,
        i64::try_from(file.metadata()?.len())?,
    );
    db.upsert_document(&doc)?;
    let study = StudySet::new("Performance canvas", vec![doc.id.clone()]);
    let mut sheet = stress_sheet(options.nodes, options.pages);
    sheet
        .root
        .extras
        .insert("aexusDocumentID".into(), json!(doc.id));
    db.create_study_with_workbook(&study, &Workbook::single_sheet(sheet))?;
    let (_, book) = db
        .get_study_workbook(&study.id)?
        .context("could not reopen stress workbook")?;
    let sheet = book.sheets.first().context("missing stress sheet")?;
    let started = Instant::now();
    let layout = compute_sheet_layout(sheet, false);
    let layout_ms = elapsed(started);
    let (x, y, visible) = dense_view(&layout, options.zoom);
    let svg_options = SvgExportOptions::default();
    let svg = export_sheet_svg(sheet, &svg_options);
    let mut parse = usvg::Options::default();
    parse.fontdb_mut().load_system_fonts();
    let tree = usvg::Tree::from_data(svg.as_bytes(), &parse).context("parse production SVG")?;
    drop(svg);
    let scale = options.zoom * f64::from(BACKING);
    let mut canvas = Viewport {
        tree: &tree,
        cache: HashMap::new(),
        frame: tiny_skia::Pixmap::new(VIEW_WIDTH * BACKING, VIEW_HEIGHT * BACKING)
            .context("viewport allocation failed")?,
        x: (x - layout.bounds_min_x + svg_options.padding) * scale,
        y: (y - layout.bounds_min_y + svg_options.padding) * scale,
        scale,
    };
    let rss_before = resident_bytes();
    let mut rss_peak = rss_before.into_iter().chain(rss_with_pdf).max();
    let mut sample_rss = || {
        let now = resident_bytes();
        rss_peak = rss_peak.into_iter().chain(now).max();
        now
    };
    let start = Instant::now();
    canvas.draw(0, motion)?;
    let cold = elapsed(start);
    sample_rss();
    let mut warm_ms = 0.;
    for i in 0..options.warmup {
        let start = Instant::now();
        canvas.draw(i, motion)?;
        warm_ms += elapsed(start);
        if i % 12 == 0 {
            sample_rss();
        }
    }
    let rss_warm = sample_rss();
    let warm_tiles = canvas.cache.len();
    let mut timings = Vec::with_capacity(options.samples);
    for i in 0..options.samples {
        let start = Instant::now();
        canvas.draw(i + options.warmup, motion)?;
        timings.push(elapsed(start));
        if i % 12 == 0 {
            sample_rss();
        }
    }
    let rss_after = sample_rss();
    let new_tiles = canvas.cache.len() - warm_tiles;
    std::hint::black_box((&pdf, &displayed_page));
    timings.sort_by(f64::total_cmp);
    let percentile =
        |p: f64| timings[((timings.len() as f64 * p).ceil() as usize).saturating_sub(1)];
    let p95 = percentile(0.95);
    let ink = canvas
        .frame
        .data()
        .chunks_exact(4)
        .step_by(16)
        .any(|px| px[0].min(px[1]).min(px[2]) < 140 && px[3] > 0);
    let mut issues = Vec::new();
    if p95 > options.budget_ms {
        issues.push(format!(
            "Offscreen p95 {p95:.3} ms exceeds {:.3} ms.",
            options.budget_ms
        ));
    }
    if new_tiles > 0 {
        issues.push(format!(
            "{new_tiles} new raster tiles were needed after warmup."
        ));
    }
    if visible < min_visible {
        issues.push(format!(
            "Initial viewport contains {visible} nodes, below required {min_visible}."
        ));
    }
    if layout.nodes.len() != options.nodes {
        issues.push("Reopened layout has the wrong node count.".into());
    }
    if !ink {
        issues.push("Measured viewport contains no painted foreground.".into());
    }
    match rss_peak {
        Some(n) if n as f64 / 1_048_576. > options.max_rss_mib => {
            issues.push("Sampled resident memory exceeds the configured budget.".into())
        }
        None => issues.push("Resident memory measurement unavailable.".into()),
        _ => {}
    }
    let canvas_report = json!({"sampleCount":options.samples,"warmupFrames":options.warmup,
        "viewportWidth":VIEW_WIDTH,"viewportHeight":VIEW_HEIGHT,"backingScale":BACKING,
        "zoomScale":options.zoom,"motionEnabled":motion,"totalNodeCount":layout.nodes.len(),
        "visibleNodeCount":visible,"p50Ms":percentile(0.5),"p95Ms":p95,"p99Ms":percentile(0.99),"maxMs":timings.last(),
        "layoutMs":layout_ms,"coldDrawMs":cold,"warmupTotalMs":warm_ms,"cacheWarmupComplete":new_tiles==0,
        "cachedTileCount":canvas.cache.len(),"tileByteCost":canvas.cache.len()*TILE as usize*TILE as usize*4,
        "measuredRasterizationCount":new_tiles,"warmupRasterizationCount":warm_tiles,"foregroundDetected":ink,
        "rssBeforeBytes":rss_before,"rssAfterWarmupBytes":rss_warm,"rssAfterSamplesBytes":rss_after,"rssSampledPeakBytes":rss_peak});
    let cpu_passed = issues.is_empty();
    let graph_surface = match super::bench_cli::sample_graph_surface(
        tmp.path(),
        &db,
        &study.id,
        host,
        VIEW_WIDTH,
        VIEW_HEIGHT,
        options.zoom,
        motion,
        options.warmup,
        options.samples,
        true,
    ) {
        Ok(mut report) => {
            match check_graph_surface(&report, &study, sheet, &doc, options, min_visible) {
                Ok(()) => report["passed"] = true.into(),
                Err(e) => {
                    let message = e.to_string();
                    report["passed"] = false.into();
                    report["error"] = message.clone().into();
                    issues.push(message);
                }
            }
            report
        }
        Err(e) => {
            let message = format!("GraphSurface measurement failed: {e:#}");
            issues.push(message.clone());
            json!({"passed":false,"error":message})
        }
    };
    std::hint::black_box((&pdf, &displayed_page));
    Ok(
        json!({"passed":issues.is_empty(),"pdfPageCount":page_count,"requestedNodeCount":options.nodes,
        "budgetMilliseconds":options.budget_ms,"rssLimitMiB":options.max_rss_mib,"rssWithPDFMiB":rss_with_pdf.map(|n|n as f64/1_048_576.),
        "cpuCanvasPassed":cpu_passed,"canvas":canvas_report,"graphSurface":graph_surface,"issues":issues,
        "scope":"Separate p95 gates cover the CPU raster-tile viewport and the isolated production GraphSurface canvas painting the same study. A PDFium-rendered page and parsed source PDF remain resident in the CLI. RSS samples apply only to the CLI process. GraphSurface sample times cover Canvas2D painting with bitmap readback, excluding IPC, display composition and physical refresh."}),
    )
}

#[cfg(test)]
mod tile_tests {
    use super::{copy_visible_tile, tiny_skia};

    #[test]
    fn clipped_integer_blits_match_source_paint() {
        let mut tile = tiny_skia::Pixmap::new(7, 5).unwrap();
        for (i, pixel) in tile.data_mut().chunks_exact_mut(4).enumerate() {
            let alpha = ((i * 19) % 256) as u8;
            pixel.copy_from_slice(&[alpha / 2, alpha / 3, alpha / 4, alpha]);
        }
        let paint = tiny_skia::PixmapPaint {
            blend_mode: tiny_skia::BlendMode::Source,
            ..Default::default()
        };
        for (dx, dy) in [
            (0, 0),
            (-3, -1),
            (8, 5),
            (-4, 4),
            (7, -3),
            (-7, 0),
            (10, 7),
            (4, 1),
        ] {
            let mut expected = tiny_skia::Pixmap::new(10, 7).unwrap();
            expected.fill(tiny_skia::Color::WHITE);
            let mut actual = expected.clone();
            expected.draw_pixmap(
                dx,
                dy,
                tile.as_ref(),
                &paint,
                tiny_skia::Transform::identity(),
                None,
            );
            copy_visible_tile(&mut actual, &tile, dx, dy);
            // tiny-skia pads a negatively translated image by repeating its edge
            // outside the source rectangle. Those pixels belong to adjacent tiles.
            // Verify each destination pixel against the finite source rectangle as
            // well as the previous painter inside the intersection.
            for y in 0..7i32 {
                for x in 0..10i32 {
                    let source_x = x - dx;
                    let source_y = y - dy;
                    let dest = (y * 10 + x) as usize * 4;
                    let pixel = &actual.data()[dest..dest + 4];
                    if (0..7).contains(&source_x) && (0..5).contains(&source_y) {
                        let src = (source_y * 7 + source_x) as usize * 4;
                        assert_eq!(
                            pixel,
                            &tile.data()[src..src + 4],
                            "source pixel {x},{y} at {dx},{dy}"
                        );
                        assert_eq!(
                            pixel,
                            &expected.data()[dest..dest + 4],
                            "painted pixel {x},{y} at {dx},{dy}"
                        );
                    } else {
                        assert_eq!(
                            pixel, &[255; 4],
                            "outside the tile at {x},{y} for {dx},{dy}"
                        );
                    }
                }
            }
        }
    }
    #[test]
    fn moving_viewport_matches_contiguous_source_across_tile_seams() {
        let world_pixel = |x: i32, y: i32| -> [u8; 4] {
            let a = (x * 19 + y * 23).rem_euclid(256) as u8;
            [a / 2, a / 3, a / 5, a]
        };
        for (left, top) in [
            (-8i32, -6i32),
            (-3, -1),
            (-1, 0),
            (0, 0),
            (6, 4),
            (7, 5),
            (11, -7),
        ] {
            let mut frame = tiny_skia::Pixmap::new(12, 9).unwrap();
            frame.fill(tiny_skia::Color::WHITE);
            for source_y in top.div_euclid(5)..=(top + 8).div_euclid(5) {
                for source_x in left.div_euclid(7)..=(left + 11).div_euclid(7) {
                    let mut tile = tiny_skia::Pixmap::new(7, 5).unwrap();
                    for (pixel, rgba) in tile.data_mut().chunks_exact_mut(4).enumerate() {
                        rgba.copy_from_slice(&world_pixel(
                            source_x * 7 + pixel as i32 % 7,
                            source_y * 5 + pixel as i32 / 7,
                        ));
                    }
                    copy_visible_tile(&mut frame, &tile, source_x * 7 - left, source_y * 5 - top);
                }
            }
            for (pixel, rgba) in frame.data().chunks_exact(4).enumerate() {
                assert_eq!(
                    rgba,
                    &world_pixel(left + pixel as i32 % 12, top + pixel as i32 / 12),
                    "pixel {pixel} for viewport {left},{top}"
                );
            }
        }
    }
}
