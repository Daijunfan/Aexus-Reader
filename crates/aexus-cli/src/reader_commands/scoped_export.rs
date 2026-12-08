//! Scoped workbook exports share the native selection rules and the interactive renderer.
use super::*;
use aexus_mind::{Sheet, SvgExportOptions};
use std::path::Path;

#[derive(clap::Args)]
pub(super) struct Scope {
    #[arg(long)]
    studyset: Option<String>,
    #[arg(long, short = 'o', visible_alias = "output")]
    out: PathBuf,
    #[arg(long, visible_alias = "branch")]
    root: Option<String>,
    #[arg(long, visible_alias = "nodes", value_delimiter = ',')]
    selected: Vec<String>,
}
#[derive(clap::Args)]
pub(super) struct Text {
    #[command(flatten)]
    scope: Scope,
    #[arg(long)]
    doc: Option<String>,
}
#[derive(clap::Args)]
pub(super) struct Image {
    #[command(flatten)]
    scope: Scope,
    #[arg(long)]
    dark: bool,
    #[arg(long, default_value = "1")]
    scale: f32,
    #[arg(long)]
    theme: Option<String>,
}
pub(super) fn text(db: &AexusDatabase, out: &Output, args: Text, kind: &str) -> Result<()> {
    let scope = args.scope;
    let study = scope
        .studyset
        .as_deref()
        .map(|s| study_set(db, s, false).map(|s| s.id))
        .transpose()?;
    let doc = args
        .doc
        .as_deref()
        .map(|d| document(db, d, false).map(|d| d.id))
        .transpose()?;
    anyhow::ensure!(
        doc.is_some() || study.is_some(),
        "choose --studyset or --doc"
    );
    protect_output(db, &scope.out)?;
    let report = aexus_core::exporters::export_study_outline_scoped(
        db,
        study.as_deref().unwrap_or(""),
        &scope.out,
        kind,
        doc.as_deref(),
        scope.root.as_deref(),
        &scope.selected,
    )?;
    out.emit(&report, || {
        format!("Exported {kind} to {}", scope.out.display())
    })
}

fn trimmed(topic: &Topic, selected: &HashSet<String>) -> Topic {
    let mut t = topic.clone();
    t.children = topic
        .children
        .iter()
        .filter(|c| selected.contains(&c.id))
        .map(|c| trimmed(c, selected))
        .collect();
    if !t.children.is_empty() {
        t.collapsed = false;
    }
    t
}
fn gather(
    topic: &Topic,
    selected: &HashSet<String>,
    parent_selected: bool,
    heads: &mut Vec<Topic>,
) {
    let chosen = selected.contains(&topic.id);
    if chosen && !parent_selected {
        heads.push(trimmed(topic, selected));
    }
    for c in &topic.children {
        gather(c, selected, chosen, heads);
    }
}
fn project(mut book: Workbook, root: Option<&str>, selection: &[String]) -> Result<Workbook> {
    if root.is_none() && selection.is_empty() {
        return Ok(book);
    }
    let branch = root
        .map(|t| resolve_topic(&book, t).map(|x| x.1))
        .transpose()?;
    let selected = selection
        .iter()
        .map(|s| resolve_topic(&book, s).map(|x| x.1))
        .collect::<Result<HashSet<String>>>()?;
    let project_sheet = |mut sheet: Sheet| {
        let forest: Vec<&Topic> = if let Some(id) = &branch {
            vec![sheet.find(id)?]
        } else {
            std::iter::once(&sheet.root)
                .chain(&sheet.floating)
                .collect()
        };
        let mut heads = Vec::new();
        for t in forest {
            if selected.is_empty() {
                heads.push(t.clone())
            } else {
                gather(t, &selected, false, &mut heads)
            }
        }
        let mut heads = heads.into_iter();
        let mut root = heads.next()?;
        root.position = None;
        if Some(&root.id) == branch.as_ref() {
            root.collapsed = false;
        }
        sheet.skeleton = root.skeleton.unwrap_or(sheet.skeleton);
        sheet.root = root;
        sheet.floating = heads.collect();
        let mut kept = HashSet::new();
        sheet.root.collect_ids(&mut kept);
        for t in &sheet.floating {
            t.collect_ids(&mut kept);
        }
        sheet
            .relationships
            .retain(|v| kept.contains(&v.source) && kept.contains(&v.target));
        sheet
            .boundaries
            .retain(|v| !v.topics.is_empty() && v.topics.iter().all(|id| kept.contains(id)));
        sheet
            .summaries
            .retain(|v| !v.topics.is_empty() && v.topics.iter().all(|id| kept.contains(id)));
        Some(sheet)
    };
    book.sheets = book.sheets.into_iter().filter_map(project_sheet).collect();
    anyhow::ensure!(
        !book.sheets.is_empty(),
        "empty map scope; selection does not intersect the root"
    );
    Ok(book)
}
fn xml(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('"', "&quot;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}
fn stacked(book: &Workbook, dark: bool, scale: f32) -> Result<String> {
    let options = SvgExportOptions {
        dark_mode: dark,
        ..Default::default()
    };
    let headings = book.sheets.len() > 1;
    let gap = 24.;
    let mut width = 0.0f64;
    let mut height = 0.0f64;
    let mut body = String::new();
    for (index, sheet) in book.sheets.iter().enumerate() {
        let mut svg = aexus_mind::svg_export::export_workbook_sheet_layer_svg(book, sheet, &options);
        let attr = |key: &str| -> Result<f64> {
            let head = svg.split('>').next().context("invalid sheet SVG")?;
            let (_, tail) = head
                .split_once(&format!(" {key}=\""))
                .context("missing exported sheet dimension")?;
            Ok(tail
                .split('"')
                .next()
                .context("missing exported sheet dimension")?
                .parse()?)
        };
        let w = attr("width")?;
        let h = attr("height")?;
        anyhow::ensure!(
            w.is_finite() && h.is_finite() && w > 0. && h > 0.,
            "invalid sheet dimensions"
        );
        if !body.is_empty() {
            height += gap;
        }
        if headings {
            let palette = aexus_mind::themes::export_palette(&sheet.theme, sheet.options.background.as_deref(), dark);
            body.push_str(&format!("<rect x=\"0\" y=\"{height}\" width=\"{w}\" height=\"32\" fill=\"{}\"/><text x=\"16\" y=\"{}\" fill=\"{}\" font-size=\"15\" font-family=\"sans-serif\">{}</text>",xml(&palette.paper),height+20.,xml(&palette.ink),xml(&sheet.title)));
            svg = svg.replace("id=\"image-", &format!("id=\"s{index}-image-"))
                .replace("href=\"#image-", &format!("href=\"#s{index}-image-"));
            height += 32.;
        }
        body.push_str(&svg.replacen("<svg ", &format!("<svg x=\"0\" y=\"{height}\" "), 1));
        width = width.max(w);
        height += h;
    }
    let factor = f64::from(scale);
    Ok(format!("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{}\" height=\"{}\" viewBox=\"0 0 {width} {height}\"><rect width=\"100%\" height=\"100%\" fill=\"#FFFFFF\"/>{body}</svg>",width*factor,height*factor))
}
pub(super) fn image(db: &AexusDatabase, out: &Output, args: Image, kind: &str) -> Result<()> {
    let Image {
        scope,
        scale,
        dark,
        theme,
    } = args;
    anyhow::ensure!(
        scale.is_finite() && scale > 0.,
        "export scale must be positive and finite"
    );
    let study = study_set(
        db,
        scope
            .studyset
            .as_deref()
            .context("choose --studyset for a map export")?,
        false,
    )?;
    let wb = db.with_conn(|c| {
        let tx = c.transaction()?;
        let wb = aexus_core::db::snapshot_study_workbook(&tx, &study)?;
        tx.commit()?;
        Ok(wb)
    })?;
    let book = project(wb, scope.root.as_deref(), &scope.selected)?;
    // Authored workbooks carry their own paper. Only an explicit export option requests dark adaptation.
    let theme = theme
        .as_deref()
        .map(|v| ThemePreset::from_str_loose(v).context("unknown theme preset"))
        .transpose()?;
    let dark = dark || matches!(theme, Some(ThemePreset::DarkBlack));
    let svg = stacked(&book, dark, if kind == "svg" { scale } else { 1. })?;
    let bytes = if kind == "png" {
        super::mind_raster::render(&svg, "png", scale)?
    } else {
        svg.into_bytes()
    };
    let path = scope.out;
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    std::fs::create_dir_all(parent)?;
    protect_output(db, &path)?;
    let mut stage = tempfile::NamedTempFile::new_in(parent)?;
    stage.write_all(&bytes)?;
    stage.as_file().sync_all()?;
    stage.persist(&path)?;
    let report = json!({"ok":true,"format":kind,"studySetID":study.id,"studySetTitle":study.title,"out":path,"outputPath":path,"byteSize":bytes.len(),"itemCount":all_topics(&book).len(),"sheetCount":book.sheets.len()});
    out.emit(&report, || format!("Exported {kind} to {}", path.display()))
}

fn protect_output(db: &AexusDatabase, path: &Path) -> Result<()> {
    if let Ok(real) = path.canonicalize() {
        let protected = [
            db.managed_documents_dir(),
            db.media_dir(),
            db.db_path.clone(),
        ];
        anyhow::ensure!(
            !protected
                .iter()
                .filter_map(|p| p.canonicalize().ok())
                .any(|p| real.starts_with(p)),
            "output would replace library data"
        );
        for doc in db.list_documents(true)? {
            anyhow::ensure!(
                Path::new(&doc.file_path).canonicalize().ok().as_ref() != Some(&real),
                "output would replace a source document"
            );
        }
    }
    Ok(())
}
