use crate::db::AexusDatabase;
use crate::models::{AexusDocument, Excerpt, StudySet};
use aexus_mind::{export_sheet_svg, serialize_live_code, write_xmind_bytes, LiveCodeFormat, Sheet, SvgExportOptions, Topic, Workbook};
use aexus_review::{export_apkg, ApkgExportOptions, Flashcard};
use anyhow::{anyhow, Context, Result};
use chrono::Utc;
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::{Read, Write};
use std::path::Path;
use zip::write::SimpleFileOptions;
use zip::{ZipArchive, ZipWriter};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AexusPackageBundle {
    pub format_version: i32,
    pub exported_at: String,
    pub app_version: String,
    pub study_set: StudySet,
    pub documents: Vec<AexusDocument>,
    pub excerpts: Vec<Excerpt>,
    pub flashcards: Vec<Flashcard>,
    pub workbook: Option<Workbook>,
}

/// Exports a study set's mind map and excerpts as clean Markdown.
pub fn export_study_markdown(db: &AexusDatabase, study_set_id: &str, out_path: &Path) -> Result<()> {
    let study = db
        .get_study_set(study_set_id)?
        .ok_or_else(|| anyhow!("study set not found"))?;
    let mut md = format!("# {}\n\n", study.title);
    if let Some((_, wb)) = db.get_study_workbook(study_set_id)? {
        for sheet in &wb.sheets {
            md.push_str(&serialize_live_code(sheet, LiveCodeFormat::Markdown));
            md.push_str("\n\n");
        }
    }
    let excerpts = db.list_excerpts(Some(study_set_id), None)?;
    if !excerpts.is_empty() {
        md.push_str("## 原文摘录索引\n\n");
        for ex in &excerpts {
            md.push_str(&format!("- [P.{}] {}\n", ex.page_index + 1, ex.text));
        }
    }
    std::fs::write(out_path, md)?;
    Ok(())
}

/// Exports a study set's mind map as standard OPML 2.0 XML.
pub fn export_study_opml(db: &AexusDatabase, study_set_id: &str, out_path: &Path) -> Result<()> {
    let study = db
        .get_study_set(study_set_id)?
        .ok_or_else(|| anyhow!("study set not found"))?;
    let mut xml = String::from("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"2.0\">\n");
    xml.push_str(&format!("  <head><title>{}</title></head>\n  <body>\n", esc(&study.title)));
    if let Some((_, wb)) = db.get_study_workbook(study_set_id)? {
        for sheet in &wb.sheets {
            write_opml_topic(&mut xml, &sheet.root, 2);
        }
    }
    xml.push_str("  </body>\n</opml>\n");
    std::fs::write(out_path, xml)?;
    Ok(())
}

fn write_opml_topic(out: &mut String, topic: &Topic, indent: usize) {
    let pad = "  ".repeat(indent);
    if topic.children.is_empty() {
        out.push_str(&format!("{pad}<outline text=\"{}\" />\n", esc(&topic.title)));
    } else {
        out.push_str(&format!("{pad}<outline text=\"{}\">\n", esc(&topic.title)));
        for c in &topic.children {
            write_opml_topic(out, c, indent + 1);
        }
        out.push_str(&format!("{pad}</outline>\n"));
    }
}

/// Exports a study set's active mind map sheet as crisp SVG vector graphics.
pub fn export_study_svg(
    db: &AexusDatabase,
    study_set_id: &str,
    out_path: &Path,
    dark_mode: bool,
) -> Result<()> {
    let (_, wb) = db
        .get_study_workbook(study_set_id)?
        .ok_or_else(|| anyhow!("study workbook not found"))?;
    let sheet = wb.sheets.first().ok_or_else(|| anyhow!("empty workbook"))?;
    let svg = export_sheet_svg(
        sheet,
        &SvgExportOptions {
            dark_mode,
            ..Default::default()
        },
    );
    std::fs::write(out_path, svg)?;
    Ok(())
}

/// Exports a study set as an Open Study Package (`.opkg`) combining native bundle + `.xmind` + Anki `.apkg` payload.
pub fn export_study_opkg(db: &AexusDatabase, study_set_id: &str, out_path: &Path) -> Result<()> {
    let study = db
        .get_study_set(study_set_id)?
        .ok_or_else(|| anyhow!("study set not found"))?;
    let mut docs = Vec::new();
    for did in &study.document_ids {
        if let Some(d) = db.get_document(did)? {
            docs.push(d);
        }
    }
    let excerpts = db.list_excerpts(Some(study_set_id), None)?;
    let flashcards = db.list_flashcards(Some(study_set_id), None)?;
    let workbook = db.get_study_workbook(study_set_id)?.map(|(_, w)| w);

    let bundle = AexusPackageBundle {
        format_version: 1,
        exported_at: Utc::now().to_rfc3339(),
        app_version: crate::models::APP_VERSION.to_string(),
        study_set: study.clone(),
        documents: docs,
        excerpts,
        flashcards: flashcards.clone(),
        workbook: workbook.clone(),
    };

    let f = File::create(out_path).with_context(|| format!("create {}", out_path.display()))?;
    let mut zip = ZipWriter::new(f);
    let opts = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);

    let opkg_manifest = serde_json::json!({
        "packageFormat": "aexus-opkg",
        "formatVersion": 1,
        "exportedAt": Utc::now().to_rfc3339(),
        "studySetID": study.id,
        "title": study.title
    });
    zip.start_file("opkg-manifest.json", opts)?;
    zip.write_all(serde_json::to_string_pretty(&opkg_manifest)?.as_bytes())?;

    zip.start_file("studyset.json", opts)?;
    zip.write_all(serde_json::to_string_pretty(&bundle)?.as_bytes())?;

    if let Some(ref wb) = workbook {
        let xmind_bytes = write_xmind_bytes(wb)?;
        zip.start_file("mindmap.xmind", opts)?;
        zip.write_all(&xmind_bytes)?;
    }

    if !flashcards.is_empty() {
        let tmp = tempfile::NamedTempFile::new()?;
        let _ = export_apkg(
            &flashcards,
            tmp.path(),
            &ApkgExportOptions {
                deck_name: study.title.clone(),
                ..Default::default()
            },
        );
        let apkg_bytes = std::fs::read(tmp.path())?;
        zip.start_file("flashcards.apkg", opts)?;
        zip.write_all(&apkg_bytes)?;
    }

    zip.finish()?;
    Ok(())
}

/// Imports a `.opkg` or `.marginpkg` archive into the active library database.
pub fn import_study_package(db: &AexusDatabase, pkg_path: &Path) -> Result<StudySet> {
    let f = File::open(pkg_path).with_context(|| format!("open {}", pkg_path.display()))?;
    let mut archive = ZipArchive::new(f).context("open package zip")?;
    let mut json_s = String::new();
    archive
        .by_name("studyset.json")
        .context("package missing studyset.json")?
        .read_to_string(&mut json_s)?;
    let bundle: AexusPackageBundle = serde_json::from_str(&json_s)?;
    db.upsert_study_set(&bundle.study_set)?;
    for d in &bundle.documents {
        db.upsert_document(d)?;
    }
    for ex in &bundle.excerpts {
        db.upsert_excerpt(ex)?;
    }
    for c in &bundle.flashcards {
        db.upsert_flashcard(c)?;
    }
    if let Some(ref wb) = bundle.workbook {
        db.save_study_workbook(&bundle.study_set.id, wb, None)?;
    }
    Ok(bundle.study_set)
}

/// Imports a `.xmind` file directly as a new StudySet in the database.
pub fn import_xmind_as_study(db: &AexusDatabase, xmind_path: &Path) -> Result<StudySet> {
    let wb = aexus_mind::read_xmind_file(xmind_path)?;
    let title = wb
        .sheets
        .first()
        .map(|s| s.root.title.clone())
        .filter(|t| !t.is_empty())
        .unwrap_or_else(|| {
            xmind_path
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("导入脑图")
                .to_string()
        });
    let study = StudySet::new(title, Vec::new());
    db.upsert_study_set(&study)?;
    db.save_study_workbook(&study.id, &wb, None)?;
    Ok(study)
}

/// Imports a legacy `.marginnotes` SQLite export into a new StudySet.
pub fn import_legacy_marginnotes_sqlite(db: &AexusDatabase, sqlite_path: &Path) -> Result<StudySet> {
    let src = rusqlite::Connection::open_with_flags(
        sqlite_path,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    )?;
    let title = sqlite_path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("导入笔记库")
        .to_string();
    let study = StudySet::new(title.clone(), Vec::new());
    let mut root = Topic::new(title);
    if let Ok(mut stmt) = src.prepare("SELECT ZNOTETITLE, ZEXCERPTTEXT FROM ZBOOKNOTE LIMIT 500") {
        if let Ok(rows) = stmt.query_map([], |r| {
            Ok((
                r.get::<_, Option<String>>(0)?.unwrap_or_default(),
                r.get::<_, Option<String>>(1)?.unwrap_or_default(),
            ))
        }) {
            for row in rows.flatten() {
                let t_title = if !row.0.trim().is_empty() {
                    row.0
                } else {
                    row.1.chars().take(48).collect()
                };
                if !t_title.trim().is_empty() {
                    let mut topic = Topic::new(t_title);
                    topic.notes = row.1;
                    root.children.push(topic);
                }
            }
        }
    }
    let sheet = Sheet::new(&study.title, root);
    db.upsert_study_set(&study)?;
    db.save_study_workbook(&study.id, &Workbook::single_sheet(sheet), None)?;
    Ok(study)
}

fn esc(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}
