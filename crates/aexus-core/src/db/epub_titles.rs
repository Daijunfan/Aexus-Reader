use super::*;
use crate::epub_engine::{package_title, parse_epub, ParsedEpub};

const SHOWCASE_ID: &str = "B6CC187D-5CBF-416B-9E5C-9D5F5EBF36A0";
const SHOWCASE_FILE: &str = "07_记忆巩固与检索练习指南.epub";

impl AexusDatabase {
    /// Open the document selected from the library. An old empty title can use this
    /// normal reader parse without reopening the archive or touching other books.
    pub fn read_epub_book(&self, id: &str) -> Result<ParsedEpub> {
        let doc = self.get_document(id)?.context("document not found")?;
        let book = parse_epub(Path::new(&doc.file_path))?;
        if doc.format == DocumentFormat::Epub && doc.title.is_empty() && !book.title.is_empty() {
            self.cache_epub_title(id, &doc.file_path, "", &book.title)?;
        }
        Ok(book)
    }

    fn cache_epub_title(&self, id: &str, path: &str, old: &str, title: &str) -> Result<()> {
        self.with_transaction(|conn| {
            let changed = conn.execute(
                "UPDATE documents SET title=?1,payload_json=json_set(payload_json,'$.title',?1)
                 WHERE id=?2 AND file_path=?3 AND format='epub' AND title=?4
                   AND json_extract(payload_json,'$.filePath')=?3
                   AND coalesce(json_extract(payload_json,'$.title'),'')=?4",
                params![title,id,path,old],
            )?;
            if changed == 0 { return Ok(()); }
            // Preserve chapter and OCR labels, reading progress, and shelf sort timestamps.
            for table in ["aexus_fts", "margin_fts"] {
                if table == "margin_fts" && !conn.query_row(
                    "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='margin_fts')",
                    [], |r| r.get::<_,bool>(0),
                )? { continue; }
                conn.execute(&format!("UPDATE {table} SET title=?1 || substr(title,length(?3)+1)
                    WHERE document_id=?2 AND coalesce(study_set_id,'')='' AND
                    ((entity_kind='documentPage' AND entity_id IN (document_id||'#p'||page_index,document_id||':p'||page_index))
                    OR (entity_kind='ocrText' AND entity_id=document_id||'#ocr'||page_index))
                    AND (title=?3 OR substr(title,1,length(?3)+3)=?3||' · ')"), params![title,id,old])?;
            }
            Ok(())
        })
    }

    /// The historical native demo record has a stable ID and a known old filename title.
    /// Other nonempty titles have no provenance marker and can be deliberate user labels.
    pub(super) fn repair_showcase_epub_title(&self) -> Result<()> {
        let old = SHOWCASE_FILE.trim_end_matches(".epub");
        let path = self.with_conn(|conn| Ok(conn.query_row(
            "SELECT file_path FROM documents WHERE id=?1 AND format='epub' AND title=?2
             AND json_extract(payload_json,'$.title')=?2 AND is_trashed=0",
            params![SHOWCASE_ID,old], |row| row.get::<_,String>(0),
        ).optional()?))?;
        let Some(path) = path else { return Ok(()); };
        let source = Path::new(&path);
        if source.file_name().and_then(|v| v.to_str()) != Some(SHOWCASE_FILE) { return Ok(()); }
        let Ok(actual) = source.canonicalize() else { return Ok(()); };
        let owned = [self.managed_documents_dir(), self.media_dir()].iter()
            .any(|root| root.canonicalize().is_ok_and(|root| actual.starts_with(root)));
        if !owned { return Ok(()); }
        if let Ok(title) = package_title(&actual) {
            if !title.is_empty() && title != old { self.cache_epub_title(SHOWCASE_ID, &path, old, &title)?; }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests;
