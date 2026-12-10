mod assets;
mod graph;
mod layout;
mod read;
#[cfg(test)]
mod tests;

use super::package::Destination;
use crate::{db, AexusDatabase, AexusDocument, DocumentFormat, MindMapNode, StudySet};
use anyhow::{ensure, Result};
use rusqlite::{params, Connection, OpenFlags};
use std::collections::BTreeSet;
use std::path::Path;

fn insert_node(conn: &Connection, node: &MindMapNode) -> Result<()> {
    conn.prepare_cached("INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)")?
        .execute(params![node.id,node.study_set_id,node.parent_id,node.sort_order,node.x,node.y,node.width,node.height,node.updated_at,serde_json::to_string(node)?])?;
    let mut body = node.body_text.clone();
    for comment in &node.comments {
        if !comment.content.is_empty() {
            body.push('\n');
            body.push_str(&comment.content);
        }
    }
    conn.prepare_cached("INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags) VALUES ('mindMapNode',?1,?2,?3,?4,?5,?6,'')")?
        .execute(params![node.id,node.study_set_id,node.document_id.as_deref().unwrap_or(""),node.page_index.unwrap_or(0),node.title,body])?;
    if node.highlight_rect.is_some() && node.document_id.is_some() && node.page_index.is_some() {
        conn.prepare_cached(
            "INSERT OR IGNORE INTO native_geometry(table_name,row_id) VALUES('mindmap_nodes',?1)",
        )?
        .execute([&node.id])?;
    }
    Ok(())
}

pub(super) fn import(
    db: &AexusDatabase,
    input: &Path,
    destination: Destination<'_>,
) -> Result<StudySet> {
    let path = read::source_file(input)?;
    let mut src = Connection::open_with_flags(&path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    let source = src.transaction()?;
    let integrity: String = source.query_row("PRAGMA quick_check(1)", [], |r| r.get(0))?;
    ensure!(
        integrity.eq_ignore_ascii_case("ok"),
        "damaged SQLite database in .marginnotes file: {integrity}"
    );
    let fallback = input
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("导入笔记库");
    let board = read::board(&source, fallback)?;
    let notes = read::notes(&source)?;
    let assets = assets::prepare(input, &path, &source, db)?;
    source.commit()?;

    let mut docs = assets.documents.clone();
    let mut missing = BTreeSet::new();
    for note in &notes {
        if !note.book.is_empty() && !docs.contains_key(&note.book) {
            let mut doc = AexusDocument::new(
                format!("关联文档 {}", note.book.chars().take(6).collect::<String>()),
                "",
                DocumentFormat::Pdf,
                1,
                0,
            );
            doc.id = note.book.clone();
            missing.insert(doc.id.clone());
            docs.insert(doc.id.clone(), doc);
        }
    }
    let mut seen = BTreeSet::new();
    let ordered = std::iter::once(&board.primary)
        .chain(board.books.iter())
        .chain(docs.keys())
        .filter_map(|key| docs.get(key))
        .map(|doc| doc.id.as_str())
        .filter(|id| seen.insert(*id))
        .map(str::to_owned)
        .collect();
    let mut study = StudySet::new(destination.title.unwrap_or(&board.title), ordered);
    study.folder_id = destination.folder.map(str::to_owned);
    let (mut nodes, excerpts) = graph::build(&notes, &board, &study, &docs, &assets.media)?;
    layout::arrange(&mut nodes, !board.roots.is_empty());
    db.with_transaction(|conn|{
        destination.validate(conn)?;
        assets.write_documents(conn)?;
        for id in &missing{
            let exists:bool=conn.query_row("SELECT EXISTS(SELECT 1 FROM documents WHERE id=?1)",[id],|r|r.get(0))?;
            if !exists{db::write_document(conn,&docs[id])?;}
        }
        db::write_study(conn,&study)?;
        for excerpt in &excerpts {
            db::write_excerpt_row(conn,excerpt)?;
            if !excerpt.rects.is_empty() {
                conn.prepare_cached("INSERT OR IGNORE INTO native_geometry(table_name,row_id) VALUES('excerpts',?1)")?.execute([&excerpt.id])?;
            }
        }
        for node in &nodes{insert_node(conn,node)?;}
        Ok(())
    })?;
    assets.commit();
    // Missing PDFs retain their original rects and durable reprojection work until they are relinked.
    if let Err(error) = db.normalize_pending_geometry() {
        eprintln!("geometry for imported .marginnotes excerpts will be retried when the library opens: {error:#}");
    }
    Ok(study)
}
