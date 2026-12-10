use super::*;
use anyhow::ensure;

fn bookmark(conn: &Connection, id: &str, page: i32) -> Result<AexusDocument> {
    let doc: AexusDocument = single_payload(conn, "SELECT payload_json FROM documents WHERE id=?1", id)?
        .context("Document is no longer available")?;
    ensure!(!doc.is_trashed && page >= 0 && page < doc.page_count && doc.bookmarks.contains(&page),
        "The bookmark is no longer available");
    Ok(doc)
}

impl AexusDatabase {
    pub fn bookmark_note(&self, document_id: &str, page: i32) -> Result<Option<String>> {
        self.with_conn(|conn| {
            bookmark(conn, document_id, page)?;
            read_setting(conn, &format!("bookmark_note.{document_id}.{page}"))
        })
    }

    pub fn set_bookmark_note(&self, document_id: &str, page: i32, value: &str) -> Result<String> {
        self.with_transaction(|conn| {
            bookmark(conn, document_id, page)?;
            conn.execute("INSERT OR REPLACE INTO app_kv (key, value) VALUES (?1, ?2)",
                params![format!("bookmark_note.{document_id}.{page}"), value])?;
            Ok(value.to_owned())
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unicode_note_uses_native_key_without_rewriting_document() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let mut doc = AexusDocument::new("Source", "source.pdf", DocumentFormat::Pdf, 3, 1);
        doc.bookmarks = vec![0, 2];
        db.upsert_document(&doc)?;
        let before = serde_json::to_value(db.get_document(&doc.id)?)?;
        assert_eq!(db.set_bookmark_note(&doc.id, 2, "结构化精读𠮷\n第二行")?, "结构化精读𠮷\n第二行");
        assert_eq!(db.bookmark_note(&doc.id, 2)?.as_deref(), Some("结构化精读𠮷\n第二行"));
        assert_eq!(db.get_kv(&format!("bookmark_note.{}.2", doc.id))?.as_deref(), Some("结构化精读𠮷\n第二行"));
        assert_eq!(serde_json::to_value(db.get_document(&doc.id)?)?, before);
        assert_eq!(db.set_bookmark_note(&doc.id, 2, "")?, "");
        Ok(())
    }

    #[test]
    fn removed_trashed_or_invalid_bookmark_cannot_overwrite_a_note() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let mut doc = AexusDocument::new("Source", "source.pdf", DocumentFormat::Pdf, 3, 1);
        doc.bookmarks = vec![0];
        db.upsert_document(&doc)?;
        db.set_bookmark_note(&doc.id, 0, "Keep")?;
        for page in [-1, 1, 3] { assert!(db.set_bookmark_note(&doc.id, page, "Invalid").is_err()); }
        doc.bookmarks.clear();db.upsert_document(&doc)?;
        assert!(db.set_bookmark_note(&doc.id, 0, "Removed").is_err());
        doc.bookmarks.push(0);doc.is_trashed = true;db.upsert_document(&doc)?;
        assert!(db.set_bookmark_note(&doc.id, 0, "Trashed").is_err());
        assert_eq!(db.get_kv(&format!("bookmark_note.{}.0", doc.id))?.as_deref(), Some("Keep"));
        assert!(db.set_bookmark_note("missing", 0, "Missing").is_err());
        Ok(())
    }
}
