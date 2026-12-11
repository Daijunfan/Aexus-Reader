use super::*;
use crate::models::{AexusDocument, DocumentFormat, MindMapNode, SearchHitKind, StudySet};
use aexus_mind::{Sheet, Topic, Workbook};
use anyhow::Context;
use rusqlite::{params, Connection};
use serde_json::json;
use std::collections::HashSet;

mod modes;
mod projection;
mod scoped;
mod presentations;

fn document(db: &AexusDatabase, id: &str, tags: &[&str]) -> Result<AexusDocument> {
    let mut document = AexusDocument::new("Guide", "guide.pdf", DocumentFormat::Pdf, 9, 0);
    document.id = id.to_owned();
    document.tags = tags.iter().map(|tag| (*tag).to_owned()).collect();
    db.upsert_document(&document)?;
    Ok(document)
}

fn study(db: &AexusDatabase, id: &str, documents: &[&str]) -> Result<StudySet> {
    let mut study = StudySet::new("Study", documents.iter().map(|id| (*id).to_owned()).collect());
    study.id = id.to_owned();
    db.upsert_study_set(&study)?;
    Ok(study)
}

fn topic(id: &str, title: &str, body: &str, tags: &[&str]) -> Topic {
    let mut topic = Topic::new(title);
    topic.id = id.to_owned();
    topic.notes = body.to_owned();
    topic.labels = tags.iter().map(|tag| (*tag).to_owned()).collect();
    topic
}

fn store_book(db: &AexusDatabase, study: &StudySet, book: &Workbook) -> Result<String> {
    let raw = serde_json::to_string(book)?;
    db.with_conn(|conn| {
        conn.execute(
            "INSERT INTO study_mind_maps(study_set_id,revision,payload_json) VALUES(?1,7,?2)",
            params![study.id, raw],
        )?;
        Ok(())
    })?;
    Ok(raw)
}

fn add_hit(conn: &Connection, kind: &str, id: &str, study: &str, document: &str, body: &str) -> Result<()> {
    conn.execute(
        "INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags)
         VALUES(?1,?2,?3,?4,0,'Indexed',?5,'')",
        params![kind, id, study, document, body],
    )?;
    Ok(())
}

fn request(query: &str, study: Option<&str>) -> OmniSearchRequest {
    OmniSearchRequest {
        query: query.to_owned(),
        scope: OmniSearchScope { study_set_id: study.map(str::to_owned), document_id: None },
        ..OmniSearchRequest::default()
    }
}

fn assert_display(result: &OmniSearchResult) {
    let counts = [
        (OmniDisplaySource::Primary, result.primary_hits.len()),
        (OmniDisplaySource::Outline, result.outlines.len()),
        (OmniDisplaySource::NodeTag, result.node_tags.len()),
        (OmniDisplaySource::DocumentTag, result.document_tags.len()),
        (OmniDisplaySource::QuickCommand, result.quick_command_ids.len()),
    ];
    let mut seen = HashSet::new();
    for entry in &result.display_order {
        let length = counts.iter().find(|(source, _)| *source == entry.source).map_or(0, |(_, n)| *n);
        assert!(entry.index < length, "invalid display reference {entry:?}");
        assert!(seen.insert(*entry), "duplicate display reference {entry:?}");
    }
    assert_eq!(seen.len(), counts.iter().map(|(_, count)| count).sum::<usize>());
    assert!(result.primary_presentations.keys().all(|id| result.primary_hits.iter().any(|hit| &hit.id == id)));
}

fn store_native(conn: &Connection, node: &MindMapNode) -> Result<()> {
    conn.execute(
        "INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,updated_at,payload_json)
         VALUES(?1,?2,?3,?4,?5,?6)",
        params![node.id, node.study_set_id, node.parent_id, node.sort_order, node.updated_at,
            serde_json::to_string(node)?],
    )?;
    Ok(())
}

fn native(study: &StudySet, id: &str, title: &str, order: i32) -> Result<MindMapNode> {
    Ok(serde_json::from_value(json!({
        "id": id, "studySetID": study.id, "title": title, "sortOrder": order,
        "createdAt": 1.0, "updatedAt": 1.0
    }))?)
}
