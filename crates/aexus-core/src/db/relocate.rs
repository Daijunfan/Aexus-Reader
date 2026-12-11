use super::*;
use serde_json::Value;

/// Native backups and copied libraries can originate on either OS. Interpret both
/// separators in stored archive paths, then build the new path with the host API.
fn managed_file(root: &Path, previous: &str) -> Option<PathBuf> {
    let parts: Vec<_> = previous.split(['/', '\\']).collect();
    let (index, component) = parts.iter().enumerate().rev().find(|(_,part)|
        part.eq_ignore_ascii_case("ManagedDocuments") || part.eq_ignore_ascii_case("Media"))?;
    let owner = if component.eq_ignore_ascii_case("Media") { "Media" } else { "ManagedDocuments" };
    let tail = &parts[index + 1..];
    if tail.is_empty() || tail.iter().any(|v| v.is_empty() || *v == "." || *v == ".." || v.contains(':')) { return None; }
    let library = root.join(owner).canonicalize().ok()?;
    let mut path = root.join(owner);
    for part in tail { path.push(part); }
    let real = path.canonicalize().ok()?;
    (real.starts_with(library) && real.is_file()).then_some(path)
}

fn patch(root: &Path, value: &mut Value) -> bool {
    let mut changed = false;
    match value {
        Value::Object(object) => {
            for (key, v) in object {
                if matches!(key.as_str(),"filePath"|"coverImagePath"|"imagePath"|"audioPath"|"basePDFPath") {
                    if let Some(old) = v.as_str() {
                        if let Some(new) = managed_file(root, old) {
                            let new = new.to_string_lossy();
                            if old != new.as_ref() { *v = Value::String(new.into_owned()); changed = true; }
                        }
                    }
                } else { changed |= patch(root,v); }
            }
        }
        Value::Array(items) => { for item in items { changed |= patch(root,item); } }
        _ => {}
    }
    changed
}

pub(super) fn prepare(db: &AexusDatabase) -> Result<()> {
    let root = db.storage_root().canonicalize()?;
    let key = "migration.cross-platform-asset-root";
    let anchor = root.to_string_lossy();
    if db.get_kv(key)?.as_deref() == Some(anchor.as_ref()) { return Ok(()); }
    db.with_transaction(|conn| {
        for table in ["documents","excerpts","mindmap_nodes","flashcards","pdf_extended_notes","study_sets"] {
            let mut query = conn.prepare(&format!("SELECT id,payload_json FROM {table} WHERE payload_json IS NOT NULL"))?;
            let mut cursor = query.query([])?;
            let mut changes = Vec::new();
            while let Some(row) = cursor.next()? {
                let original: String = row.get(1)?;
                let mut json: Value = serde_json::from_str(&original)?;
                if patch(&root,&mut json) { changes.push((row.get::<_,String>(0)?,json)); }
            }
            drop(cursor);
            drop(query);
            for (id, json) in changes {
                if table == "documents" {
                    conn.execute("UPDATE documents SET file_path=?1,payload_json=?2 WHERE id=?3",
                        params![json["filePath"].as_str().context("文档缺少路径")?,json.to_string(),id])?;
                } else {
                    conn.execute(&format!("UPDATE {table} SET payload_json=?1 WHERE id=?2"),params![json.to_string(),id])?;
                }
            }
        }
        conn.execute("INSERT OR REPLACE INTO app_kv(key,value) VALUES(?1,?2)",params![key,anchor.as_ref()])?;
        Ok(())
    })
}
