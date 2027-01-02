use super::PdfExportWork;
use crate::models::*;
use crate::AexusDatabase;
use anyhow::{bail, ensure, Context, Result};
use lopdf::{Document, ObjectId};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use tempfile::{NamedTempFile, TempDir};

mod marks;
mod reading;
pub(crate) use reading::{write_quickstart,write_reading_blocks,write_reading_pdf,ReadingBlock,ReadingRun};
mod page;
pub use page::{inherited as inherited_pdf_page_attribute, Geometry as PdfPageGeometry};
mod panel;
mod publish;
pub(super) use publish::ensure_distinct;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PdfExportMode {
    Flattened,
    Editable,
    Source,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct PdfExportOptions {
    pub mode: PdfExportMode,
    pub pages: String,
    pub margin_column: bool,
    pub margin_width: f64,
    pub include_excerpts: bool,
    pub include_annotations: bool,
    pub include_popup_notes: bool,
    pub theme: String,
}
impl Default for PdfExportOptions {
    fn default() -> Self {
        Self {
            mode: PdfExportMode::Flattened,
            pages: "all".into(),
            margin_column: true,
            margin_width: 260.,
            include_excerpts: true,
            include_annotations: true,
            include_popup_notes: true,
            theme: "lightWhite".into(),
        }
    }
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PdfExportSummary {
    pub output_path: String,
    pub source_document_title: String,
    pub exported_page_count: usize,
    pub baked_excerpt_count: usize,
    pub baked_stroke_count: usize,
    pub included_margin_column: bool,
    pub byte_size: u64,
}

#[derive(Clone, Copy)]
struct ExportPage<'a> {
    id: ObjectId,
    geometry: &'a page::Geometry,
    fonts: &'a page::Fonts,
    options: &'a PdfExportOptions,
    work: &'a PdfExportWork,
}

pub fn export_document_pdf(
    db: &AexusDatabase,
    document_id: Option<&str>,
    study_set_id: Option<&str>,
    out: &Path,
    options: &PdfExportOptions,
) -> Result<PdfExportSummary> {
    export_document_pdf_with_work(db, document_id, study_set_id, out, options, &PdfExportWork::default())
}

/// Controlled exports publish internal staging PDFs; the caller owns its final commit gate.
pub(crate) fn export_document_pdf_with_work(
    db: &AexusDatabase,
    document_id: Option<&str>,
    study_set_id: Option<&str>,
    out: &Path,
    options: &PdfExportOptions,
    execution: &PdfExportWork,
) -> Result<PdfExportSummary> {
    execution.check()?;
    ensure!(options.margin_width.is_finite(), "invalid margin width");
    let theme = ThemePreset::from_str_loose(&options.theme).context("unknown PDF export theme")?;
    let study = study_set_id
        .map(|id| {
            db.get_study_set(id)?
                .filter(|s| !s.is_trashed)
                .context("study set is unavailable")
        })
        .transpose()?;
    let document = resolve_document(db, document_id, study.as_ref())?;
    let storage = db.storage_root();
    let data = Records::load(db, &document, study.as_ref(), execution)?;
    execution.check()?;
    let placement = panel::Placement::load(db)?;
    execution.check()?;
    let work = TempDir::new()?;
    let mut protected = vec![];
    let source = reading_source(
        db,
        &document,
        work.path(),
        &mut HashSet::new(),
        &mut protected,
        execution,
    )?;
    for path in data
        .notes
        .iter()
        .flat_map(|n| &n.blocks)
        .filter_map(|b| b.image_path.as_deref())
        .chain(data.excerpts.iter().filter_map(|e| e.image_path.as_deref()))
        .chain(
            data.nodes
                .iter()
                .flat_map(|n| &n.comments)
                .filter_map(|b| b.image_path.as_deref()),
        )
    {
        execution.check()?;
        if let Ok(p) = panel::media_path(&storage, path) {
            protected.push(p);
        }
    }
    let out = publish::destination(out, &protected)?;
    let mut stage = NamedTempFile::new_in(out.parent().context("missing output directory")?)?;
    let mut doc = Document::load(&source).context("read source PDF")?;
    execution.check()?;
    ensure!(!doc.is_encrypted(), "source PDF is locked");
    let pages = doc.get_pages();
    ensure!(!pages.is_empty(), "source PDF has no pages");
    let selected = select_pages(&options.pages, pages.len(), &data)?;
    let mut summary = PdfExportSummary {
        output_path: out.to_string_lossy().into_owned(),
        source_document_title: document.title,
        exported_page_count: selected.len(),
        baked_excerpt_count: 0,
        baked_stroke_count: 0,
        included_margin_column: options.mode != PdfExportMode::Source && options.margin_column,
        byte_size: 0,
    };
    if options.mode == PdfExportMode::Source && pages.len() == selected.len() {
        execution.copy(&mut fs::File::open(&source)?, stage.as_file_mut())?;
    } else {
        let discard = pages
            .keys()
            .copied()
            .filter(|p| !selected.contains(p))
            .collect::<Vec<_>>();
        doc.delete_pages(&discard);
        if options.mode != PdfExportMode::Source {
            let font = page::make_fonts(&mut doc)?;
            let mut ordered = Vec::new();
            for num in &selected {
                execution.check()?;
                let id = pages[num];
                let ix = i32::try_from(*num - 1)?;
                let g = page::Geometry::read(&doc, id)?;
                let target = ExportPage { id, geometry: &g, fonts: &font, options, work: execution };
                let excerpts = data
                    .excerpts
                    .iter()
                    .filter(|e| options.include_excerpts && e.page_index == ix)
                    .collect::<Vec<_>>();
                let anns = data
                    .annotations
                    .iter()
                    .filter(|a| options.include_annotations && a.page_index == ix);
                let notes = data
                    .notes
                    .iter()
                    .filter(|n| n.page_index == ix)
                    .collect::<Vec<_>>();
                g.isolate(&mut doc, id)?;
                let queries = excerpts
                    .iter()
                    .filter(|e| {
                        e.rects.is_empty()
                            && data
                                .node(e)
                                .and_then(|n| n.highlight_rect.as_ref())
                                .is_none()
                            && !e.text.trim().is_empty()
                    })
                    .map(|e| e.text.clone())
                    .collect();
                let fallback = marks::located(&source, ix, queries, execution)?;
                let mut items = Vec::new();
                for ex in excerpts {
                    execution.check()?;
                    let node = data.node(ex);
                    let mut rects = ex.rects.clone();
                    if rects.is_empty() {
                        if let Some(r) = node.and_then(|n| n.highlight_rect) {
                            rects.push(r);
                        }
                    }
                    if rects.is_empty() && !ex.text.trim().is_empty() {
                        rects = fallback.get(&ex.text).cloned().unwrap_or_default();
                    }
                    let rects = rects
                        .iter()
                        .map(|r| g.rect(r))
                        .collect::<Result<Vec<_>>>()?;
                    marks::excerpt(&mut doc, target, ex, node, &rects)?;
                    items.push((ex, node, rects));
                    summary.baked_excerpt_count += 1;
                }
                for ann in anns {
                    execution.check()?;
                    if marks::stroke(&mut doc, target, ann)? {
                        summary.baked_stroke_count += 1;
                    }
                }
                execution.check()?;
                ordered.extend(panel::compose(
                    &mut doc, target, theme, &storage, &items, &notes, &placement,
                )?);
                execution.check()?;
            }
            summary.exported_page_count = ordered.len();
            page::install_order(&mut doc, &ordered)?;
        }
        execution.check()?;
        doc.prune_objects();
        if options.mode == PdfExportMode::Flattened {
            publish::flatten(&mut doc, execution)?;
        }
        execution.check()?;
        doc.save_to(stage.as_file_mut())?;
    }
    execution.check()?;
    stage.as_file().sync_all()?;
    execution.check()?;
    summary.byte_size = stage.as_file().metadata()?.len();
    ensure!(summary.byte_size > 0, "PDF writer produced no data");
    super::evict_document(&out);
    stage
        .persist(&out)
        .with_context(|| format!("publish {}", out.display()))?;
    execution.check()?;
    Ok(summary)
}

fn resolve_document(
    db: &AexusDatabase,
    id: Option<&str>,
    study: Option<&StudySet>,
) -> Result<AexusDocument> {
    if let Some(id) = id {
        ensure!(
            study.is_none_or(|s| s.document_ids.iter().any(|d| d == id)),
            "requested PDF is not mounted in this study"
        );
        return db
            .get_document(id)?
            .filter(|d| d.format == DocumentFormat::Pdf && !d.is_trashed)
            .context("requested PDF is unavailable");
    }
    let study = study.context("a document or study set is required")?;
    for id in study.active_document_id.iter().chain(&study.document_ids) {
        if !study.document_ids.contains(id) {
            continue;
        }
        if let Some(d) = db
            .get_document(id)?
            .filter(|d| d.format == DocumentFormat::Pdf && !d.is_trashed)
        {
            return Ok(d);
        }
    }
    bail!("study set has no mounted PDF")
}
fn reading_source(
    db: &AexusDatabase,
    document: &AexusDocument,
    work: &Path,
    visiting: &mut HashSet<String>,
    protected: &mut Vec<PathBuf>,
    execution: &PdfExportWork,
) -> Result<PathBuf> {
    execution.check()?;
    let stored = PathBuf::from(&document.file_path);
    let stored = if stored.is_absolute() {
        stored
    } else {
        db.storage_root().join(stored)
    };
    protected.push(stored.clone());
    if let Some(s) = &document.original_file_path {
        protected.push(PathBuf::from(s));
    }
    let Some(layout) = &document.virtual_pdf else {
        return Ok(stored);
    };
    ensure!(
        visiting.insert(document.id.clone()),
        "virtual PDF source cycle"
    );
    let mut paths = HashMap::new();
    for p in &layout.pages {
        execution.check()?;
        if paths.contains_key(&p.document_id) {
            continue;
        }
        let d = db
            .get_document(&p.document_id)?
            .filter(|d| d.format == DocumentFormat::Pdf && !d.is_trashed)
            .context("virtual PDF source is unavailable")?;
        paths.insert(
            p.document_id.clone(),
            reading_source(db, &d, work, visiting, protected, execution)?,
        );
    }
    visiting.remove(&document.id);
    let path = work.join(format!("{}.pdf", uuid::Uuid::new_v4()));
    super::materialize_virtual_pdf_with_work(layout, &paths, &path, execution)?;
    Ok(path)
}

struct Records {
    excerpts: Vec<Excerpt>,
    annotations: Vec<PageAnnotation>,
    notes: Vec<panel::Paper>,
    nodes: Vec<MindMapNode>,
}
impl Records {
    fn load(db: &AexusDatabase, d: &AexusDocument, study: Option<&StudySet>, execution: &PdfExportWork) -> Result<Self> {
        execution.check()?;
        let mut scopes = Vec::new();
        if let Some(s) = study {
            scopes.push((
                s.id.clone(),
                s.ink_layers_by_document
                    .as_ref()
                    .and_then(|m| m.get(&d.id))
                    .cloned(),
            ));
        } else {
            scopes.push((
                String::new(),
                Some(d.ink_layers.clone().unwrap_or_default()),
            ));
            for s in db.list_study_sets(false)? {
                execution.check()?;
                let layer = s
                    .ink_layers_by_document
                    .as_ref()
                    .and_then(|m| m.get(&d.id))
                    .cloned()
                    .unwrap_or_default();
                scopes.push((s.id, Some(layer)));
            }
        }
        let mut out = Self {
            excerpts: Vec::new(),
            annotations: Vec::new(),
            notes: Vec::new(),
            nodes: Vec::new(),
        };
        db.with_conn(|conn| {
            let mut ex=conn.prepare("SELECT payload_json FROM excerpts WHERE coalesce(study_set_id,'')=? AND document_id=? AND payload_json IS NOT NULL ORDER BY page_index,created_at,id")?;
            let mut ann=conn.prepare("SELECT payload_json FROM page_annotations WHERE coalesce(study_set_id,'')=? AND document_id=? AND payload_json IS NOT NULL ORDER BY page_index,created_at,id")?;
            let mut nodes=conn.prepare("SELECT payload_json FROM mindmap_nodes WHERE study_set_id=? AND payload_json IS NOT NULL")?;
            for (sid,layers) in scopes {
                execution.check()?;
                for row in ex.query_map([&sid,&d.id],|r|r.get::<_,String>(0))?{execution.check()?;out.excerpts.push(serde_json::from_str(&row?)?);}
                let mut reference=Vec::new();let mut active=Vec::new();
                for row in ann.query_map([&sid,&d.id],|r|r.get::<_,String>(0))? {
                    execution.check()?;
                    let mut mark:PageAnnotation=serde_json::from_str(&row?)?;
                    if let Some(layers)=&layers {
                        let id=mark.ink_layer_id.as_deref().or_else(||(mark.kind!=AnnotationKind::Textbox).then_some("default"));
                        if id.is_some() && id!=Some(layers.active_id.as_str()){
                            if id==layers.reference_id.as_deref(){mark.opacity*=0.35;reference.push(mark);}
                            continue;
                        }
                    }
                    active.push(mark);
                }
                out.annotations.extend(reference);out.annotations.extend(active);
                out.notes.extend(panel::notes_in(conn, &sid, &d.id)?);
                for row in nodes.query_map([&sid],|r|r.get::<_,String>(0))?{execution.check()?;out.nodes.push(serde_json::from_str(&row?)?);}
            }
            Ok(())
        })?;
        Ok(out)
    }
    fn node(&self, ex: &Excerpt) -> Option<&MindMapNode> {
        self.nodes
            .iter()
            .find(|n| Some(n.id.as_str()) == ex.linked_node_id.as_deref())
            .or_else(|| {
                self.nodes.iter().find(|n| {
                    n.excerpt_id.as_deref() == Some(ex.id.as_str())
                        || n.merged_excerpt_ids.contains(&ex.id)
                })
            })
    }
}
fn select_pages(raw: &str, count: usize, records: &Records) -> Result<BTreeSet<u32>> {
    let count = u32::try_from(count)?;
    let input = raw.trim();
    if input.eq_ignore_ascii_case("all") {
        return Ok((1..=count).collect());
    }
    if input.eq_ignore_ascii_case("annotated") {
        let p = records
            .excerpts
            .iter()
            .map(|x| x.page_index)
            .chain(records.annotations.iter().map(|x| x.page_index))
            .chain(records.notes.iter().map(|x| x.page_index))
            .filter_map(|i| u32::try_from(i).ok()?.checked_add(1))
            .filter(|p| *p <= count)
            .collect::<BTreeSet<_>>();
        ensure!(!p.is_empty(), "no annotated pages in the selected scope");
        return Ok(p);
    }
    let expr = input
        .chars()
        .map(|c| match c {
            '０'..='９' => char::from_u32(c as u32 - '０' as u32 + 48).unwrap_or(c),
            '，' | '、' | ';' | '；' => ',',
            '–' | '—' | '−' | '－' => '-',
            c => c,
        })
        .collect::<String>();
    let number = |s: &str| -> Result<u32> {
        let s = s.trim();
        ensure!(
            !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit()),
            "invalid page expression {input}"
        );
        let n = s.parse()?;
        ensure!((1..=count).contains(&n), "page out of range: {s}");
        Ok(n)
    };
    let mut pages = BTreeSet::new();
    for part in expr.split(',') {
        let (lo, hi) = part.split_once('-').unwrap_or((part, part));
        let lo = number(lo)?;
        let hi = number(hi)?;
        ensure!(lo <= hi, "descending page range");
        pages.extend(lo..=hi);
    }
    Ok(pages)
}

#[cfg(test)]
mod tests {
    use super::*;
    use lopdf::{dictionary, Stream};

    fn write_two_page_pdf(path: &Path) -> Result<()> {
        let mut document = Document::new();
        let tree = document.new_object_id();
        let mut kids = Vec::new();
        for _ in 0..2 {
            let content = document.add_object(Stream::new(dictionary! {}, Vec::new()));
            let page = document.add_object(dictionary! {
                "Type" => "Page", "Parent" => tree,
                "MediaBox" => vec![0.into(), 0.into(), 400.into(), 600.into()],
                "Resources" => dictionary! {}, "Contents" => content,
            });
            kids.push(lopdf::Object::Reference(page));
        }
        document.objects.insert(
            tree,
            dictionary! { "Type" => "Pages", "Count" => 2, "Kids" => kids }.into(),
        );
        let root = document.add_object(dictionary! { "Type" => "Catalog", "Pages" => tree });
        document.trailer.set("Root", root);
        document.save(path)?;
        Ok(())
    }

    #[test]
    fn document_level_annotated_export_includes_live_study_extended_notes_and_skips_trashed() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let source = dir.path().join("source.pdf");
        write_two_page_pdf(&source)?;
        let out = dir.path().join("export.pdf");

        let db = AexusDatabase::open(dir.path().join("reader.sqlite"))?;
        let doc = AexusDocument::new("Test", source.to_string_lossy(), DocumentFormat::Pdf, 2, 0);
        db.upsert_document(&doc)?;

        let live_study = StudySet::new("Live Study", vec![doc.id.clone()]);
        let mut trashed_study = StudySet::new("Trashed Study", vec![doc.id.clone()]);
        trashed_study.is_trashed = true;
        db.upsert_study_set(&live_study)?;
        db.upsert_study_set(&trashed_study)?;

        let live_note = PdfExtendedNote {
            document_id: doc.id.clone(),
            study_set_id: live_study.id.clone(),
            page_index: 1,
            blocks: vec![CommentBlock {
                id: "b1".into(),
                kind: CommentBlockKind::PlainText,
                content: "LIVE_EXTENDED_NOTE_TEXT".into(),
                image_path: None,
                drawing_strokes: Vec::new(),
                created_at: 1000.0,
            }],
            ..Default::default()
        };
        db.upsert_extended_note(&live_note)?;

        let trashed_note = PdfExtendedNote {
            document_id: doc.id.clone(),
            study_set_id: trashed_study.id.clone(),
            page_index: 0,
            blocks: vec![CommentBlock {
                id: "b2".into(),
                kind: CommentBlockKind::PlainText,
                content: "TRASHED_EXTENDED_NOTE_TEXT".into(),
                image_path: None,
                drawing_strokes: Vec::new(),
                created_at: 1000.0,
            }],
            ..Default::default()
        };
        db.upsert_extended_note(&trashed_note)?;

        let summary = export_document_pdf(
            &db,
            Some(&doc.id),
            None,
            &out,
            &PdfExportOptions {
                mode: PdfExportMode::Editable,
                pages: "annotated".into(),
                ..Default::default()
            },
        )?;
        assert_eq!(summary.exported_page_count, 1);
        let exported = Document::load(&out)?;
        let pages = exported.get_pages();
        assert_eq!(pages.len(), 1);
        let page_id = *pages.values().next().context("missing exported page")?;
        let contents: Vec<String> = exported
            .get_page_annotations(page_id)?
            .into_iter()
            .filter_map(|dict| dict.get(b"Contents").ok().and_then(|o| o.as_str().ok()).map(|bytes| {
                if bytes.starts_with(&[0xfe, 0xff]) {
                    let units: Vec<u16> = bytes[2..]
                        .chunks_exact(2)
                        .map(|c| u16::from_be_bytes([c[0], c[1]]))
                        .collect();
                    String::from_utf16_lossy(&units)
                } else {
                    String::from_utf8_lossy(bytes).into_owned()
                }
            }))
            .collect();
        let combined = contents.join("");
        assert!(combined.contains("LIVE_EXTENDED_NOTE_TEXT"));
        assert!(!combined.contains("TRASHED_EXTENDED_NOTE_TEXT"));
        Ok(())
    }
}
