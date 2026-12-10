use crate::db::{self, AexusDatabase};
use crate::import::inspect_managed_document;
use crate::models::{now_millis, AexusDocument, CategoryFolder, CrossLink, Excerpt, MindMapFrame, MindMapNode, StudySet};
use aexus_review::{Flashcard, ReviewLog};
use anyhow::{anyhow, ensure, Context, Result};
use rusqlite::{params, Connection};
use serde::Deserialize;
use serde_json::Value;
use std::path::Path;
use tempfile::TempDir;

const RECORDS: &str = include_str!("showcase/workspace.json");

// Records, PDFs, EPUB, Markdown and cover PNGs originate in the isolated
// HeadlessUISnapshotEngine.seedRichDemoWorkspaceIfEmpty export. Paths in the
// embedded records are portable basenames. Record IDs are kept across tables.
macro_rules! source_files {
    ($($file:literal),+ $(,)?) => {
        fn source_bytes(name: &str) -> Result<&'static [u8]> {
            match name {
                $($file => Ok(include_bytes!(concat!("showcase/", $file))),)+
                _ => Err(anyhow!("Missing demonstration resource: {name}")),
            }
        }
    };
}

source_files!(
    "01_主动精读与认知重构指南.pdf",
    "02_FSRS间隔重复与知识网络.pdf",
    "03_知识树结构化拆解实战.pdf",
    "04_长期记忆与主动提取训练.pdf",
    "06_分布式一致性与Raft共识精读.pdf",
    "04_笔记_间隔效应与FSRS核心推演.md",
    "07_记忆巩固与检索练习指南.epub",
    "cover_ABC99D2C-278B-4B96-906E-7B04982237DF.png",
    "cover_1BE69A5B-D97C-4D94-9CF1-1CD7F20CBDC5.png",
    "cover_BE494F4B-567C-4B06-87F8-6CAEFF41E28A.png",
    "cover_464D7F5E-2D20-430E-854D-8F4595EF6418.png",
    "cover_67BD9D79-4B49-44E3-9376-63114179EF92.png",
);

#[derive(Deserialize)]
struct ExampleWorkspace {
    folders: Vec<CategoryFolder>,
    documents: Vec<AexusDocument>,
    study_sets: Vec<StudySet>,
    excerpts: Vec<Excerpt>,
    mindmap_nodes: Vec<MindMapNode>,
    mindmap_frames: Vec<MindMapFrame>,
    cross_links: Vec<CrossLink>,
    flashcards: Vec<Flashcard>,
    review_logs: Vec<ReviewLog>,
}

/// Only explicit demonstration mode calls this function. A populated library
/// stays intact, including folders and records kept in the recycle bin.
pub fn seed_demo_workspace_if_empty(db: &AexusDatabase) -> Result<bool> {
    let mut resources = Vec::new();
    let created = db.with_transaction(|conn| {
        let populated: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM documents UNION ALL SELECT 1 FROM study_sets
             UNION ALL SELECT 1 FROM folders UNION ALL SELECT 1 FROM flashcards
             UNION ALL SELECT 1 FROM excerpts UNION ALL SELECT 1 FROM notebook_versions)",
            [], |row| row.get(0),
        )?;
        if populated { return Ok(false); }
        let mut records: Value = serde_json::from_str(RECORDS)?;
        let source_now = records["flashcards"].as_array().context("Expected native review cards")?
            .iter().filter_map(|card| card["dueAt"].as_f64()).reduce(f64::max)
            .context("Missing example reference time")?;
        // Preserve the native week of history relative to the day of installation.
        shift_dates(&mut records, now_millis() - source_now - 1_000.0);
        let mut workspace: ExampleWorkspace = serde_json::from_value(records)?;
        for folder in &workspace.folders {
            conn.execute("INSERT INTO folders(id,parent_id,name,sort_order,payload_json) VALUES (?,?,?,?,?)",
                params![folder.id, folder.parent_id, folder.name, folder.sort_order, serde_json::to_string(folder)?])?;
        }
        for doc in &mut workspace.documents {
            install_document(conn, db, doc, &mut resources)?;
        }
        for study in &workspace.study_sets { db::write_study(conn, study)?; }
        for excerpt in &workspace.excerpts { db::write_excerpt(conn, excerpt)?; }
        write_native_map_records(conn, &workspace)?;
        for study in &workspace.study_sets { db::materialize_workbook(conn, study)?; }
        for card in &workspace.flashcards { db::write_card(conn, card)?; }
        for log in &workspace.review_logs { db::write_log(conn, log)?; }
        Ok(true)
    })?;
    // Any error before COMMIT drops the owned directories with their files.
    for dir in resources { let _ = dir.keep(); }
    Ok(created)
}

fn install_document(
    conn: &Connection,
    db: &AexusDatabase,
    doc: &mut AexusDocument,
    resources: &mut Vec<TempDir>,
) -> Result<()> {
    let managed = db.managed_documents_dir();
    std::fs::create_dir_all(&managed)?;
    let directory = tempfile::Builder::new().prefix(&format!("{}-", doc.id)).tempdir_in(managed)?;
    ensure!(doc.file_size == i64::try_from(source_bytes(&doc.file_path)?.len())?,
        "Native document length differs for {}", doc.title);
    doc.file_path = copy_file(&doc.file_path, directory.path())?;
    if let Some(name) = &doc.cover_image_path {
        doc.cover_image_path = Some(copy_file(name, directory.path())?);
    }
    resources.push(directory);
    let native_page_count = doc.page_count;
    if doc.format == crate::models::DocumentFormat::Epub { doc.title.clear(); }
    let pages = inspect_managed_document(db, doc)?;
    // Native Markdown pagination has one page per level-two section. Expose
    // those source sections using the same text and page-index storage as imports.
    let pages = if doc.format == crate::models::DocumentFormat::Markdown && native_page_count == 2
        && pages.len() == 1 {
        let (_, title, text) = &pages[0];
        if let Some(second) = text.find("\n## 二、") {
            doc.page_count = 2;
            vec![(0, title.clone(), text[..second].to_string()), (1, title.clone(), text[second..].trim_start().to_owned())]
        } else { pages }
    } else { pages };
    db::write_document(conn, doc)?;
    for (index, title, text) in pages { db::write_page(conn, &doc.id, index, &title, &text, "")?; }
    Ok(())
}

fn write_native_map_records(conn: &Connection, data: &ExampleWorkspace) -> Result<()> {
    for node in &data.mindmap_nodes {
        conn.execute("INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json)
                      VALUES (?,?,?,?,?,?,?,?,?,?)",
            params![node.id,node.study_set_id,node.parent_id,node.sort_order,node.x,node.y,
                node.width,node.height,node.updated_at,serde_json::to_string(node)?])?;
    }
    for frame in &data.mindmap_frames {
        conn.execute("INSERT INTO mindmap_frames(id,study_set_id,payload_json) VALUES (?,?,?)",
            params![frame.id,frame.study_set_id,serde_json::to_string(frame)?])?;
    }
    for link in &data.cross_links {
        conn.execute("INSERT INTO cross_links(id,study_set_id,source_node_id,target_node_id,payload_json) VALUES (?,?,?,?,?)",
            params![link.id,link.study_set_id,link.source_node_id,link.target_node_id,serde_json::to_string(link)?])?;
    }
    Ok(())
}

fn shift_dates(value: &mut Value, offset: f64) {
    match value {
        Value::Array(items) => items.iter_mut().for_each(|item| shift_dates(item, offset)),
        Value::Object(fields) => {
            for (key, field) in fields.iter_mut() {
                if matches!(key.as_str(), "createdAt" | "updatedAt" | "dueAt" | "reviewedAt" | "lastReviewedAt" | "lastOpenedAt") {
                    if let Some(time) = field.as_f64() { *field = Value::from(time + offset); }
                } else {
                    shift_dates(field, offset);
                }
            }
        }
        _ => {}
    }
}

fn copy_file(name: &str, dir: &Path) -> Result<String> {
    let path = dir.join(name);
    std::fs::write(&path, source_bytes(name)?).with_context(|| format!("Write example resource {name}"))?;
    Ok(path.to_string_lossy().into_owned())
}
