use super::graph::GraphNode;
use anyhow::Result;
use rusqlite::{Connection, OptionalExtension};
use std::collections::HashMap;

// Metadata must agree with its live row before it can identify a navigation target.
pub(super) const LIVE_DOCUMENT: &str = "d.is_trashed=0 AND CASE WHEN json_valid(d.payload_json)
    THEN json_type(d.payload_json,'$.id')='text' AND json_extract(d.payload_json,'$.id')=d.id
    AND (json_type(d.payload_json,'$.isTrashed') IS NULL
         OR json_type(d.payload_json,'$.isTrashed')='false') ELSE 0 END";

pub(super) fn is_live_document(conn: &Connection, id: &str) -> Result<bool> {
    Ok(conn.query_row(
        &format!("SELECT EXISTS(SELECT 1 FROM documents d WHERE d.id=?1 AND {LIVE_DOCUMENT})"),
        [id], |row| row.get(0),
    )?)
}

#[derive(Debug, Clone)]
pub(super) struct Document {
    pub id: String,
    pub title: String,
    pub page_count: i32,
    pub tags: Vec<String>,
    pub is_epub: bool,
}

type DocumentRow = (String, String, i32, String, String);

pub(super) fn document_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<DocumentRow> {
    Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?, row.get(4)?))
}

pub(super) fn decode_document(row: DocumentRow) -> Result<Document> {
    Ok(Document {
        id: row.0, title: row.1, page_count: row.2.max(1),
        tags: serde_json::from_str(&row.3)?, is_epub: row.4 == "epub",
    })
}

#[derive(Default)]
pub(super) struct Sources {
    // Only emitted candidates resolve documents, so this cache follows output budgets.
    documents: HashMap<String, Option<Document>>,
}

impl Sources {
    pub(super) fn title(&self, id: Option<&str>) -> Option<&str> {
        self.documents.get(id?).and_then(Option::as_ref).map(|document| document.title.as_str())
    }

    pub(super) fn for_node(
        &mut self, conn: &Connection, node: &GraphNode,
    ) -> Result<(Option<String>, Option<i32>)> {
        let Some(id) = node.document_id.as_deref() else { return Ok((None, None)); };
        if !self.documents.contains_key(id) {
            let row = conn.query_row(
                &format!("SELECT d.id,d.title,COALESCE(json_extract(d.payload_json,'$.pageCount'),1),
                 COALESCE(json_extract(d.payload_json,'$.tags'),'[]'),d.format
                 FROM documents d WHERE d.id=?1 AND {LIVE_DOCUMENT}"),
                [id], document_row,
            ).optional()?;
            let document = row.map(decode_document).transpose()?;
            self.documents.insert(id.to_owned(), document);
        }
        let Some(document) = self.documents.get(id).and_then(Option::as_ref) else {
            return Ok((None, None));
        };
        let page = node.page_index.filter(|page| *page < document.page_count);
        Ok((Some(document.id.clone()), page))
    }
}
