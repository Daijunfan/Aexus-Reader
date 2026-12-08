use super::*;
use rusqlite::{params, Connection, TransactionBehavior};
use serde_json::Value;
use std::collections::BTreeSet;
use std::path::Path;

#[derive(clap::Args)]
pub(super) struct Owner {
    #[arg(long, visible_alias = "studyset-id", conflicts_with = "doc")]
    studyset: Option<String>,
    #[arg(long, visible_alias = "document")]
    doc: Option<String>,
}
impl Owner {
    fn resolve(&self, db: &AexusDatabase) -> Result<Option<(String, String)>> {
        let (kind, raw) = match (&self.studyset, &self.doc) {
            (Some(s), None) => ("study", s),
            (None, Some(d)) => ("document", d),
            (None, None) => return Ok(None),
            _ => anyhow::bail!("select a single notebook"),
        };
        let mut pool: Vec<(String, String)> = if kind == "study" {
            db.list_study_sets(true)?
                .into_iter()
                .map(|v| (v.id, v.title))
                .collect()
        } else {
            db.list_documents(true)?
                .into_iter()
                .map(|v| (v.id, v.title))
                .collect()
        };
        let mut known: HashSet<String> = pool.iter().map(|v| v.0.clone()).collect();
        for info in list_versions(db, None)? {
            if info.owner_kind == kind && known.insert(info.owner_id.clone()) {
                pool.push((info.owner_id, info.owner_title));
            }
        }
        let i = select(
            raw,
            pool.iter().map(|(id, title)| (id.as_str(), title.as_str())),
            "notebook",
        )?;
        Ok(Some((kind.to_owned(), pool[i].0.clone())))
    }
}
fn binding(owner: &Option<(String, String)>) -> (Option<&str>, Option<&str>) {
    owner
        .as_ref()
        .map_or((None, None), |(k, id)| (Some(k), Some(id)))
}
pub(super) fn save(db: &AexusDatabase, out: &Output, owner: Owner, note: &str) -> Result<()> {
    let (kind, id) = owner
        .resolve(db)?
        .context("save requires --doc or --studyset")?;
    let v = if kind == "document" {
        aexus_core::versions::save_document_version(db, &id, "manual", note)?
    } else {
        save_study_version(db, &id, "manual", note)?
    };
    out.emit(&v, || format!("Saved {} ({} bytes)", v.id, v.size_bytes))
}
pub(super) fn remove(
    db: &AexusDatabase,
    out: &Output,
    owner: Owner,
    keys: &[String],
    all: bool,
) -> Result<()> {
    anyhow::ensure!(all == keys.is_empty(), "supply version IDs or --all");
    let scope = owner.resolve(db)?;
    let (k, id) = binding(&scope);
    let removed=db.with_conn(|c|{
        let tx=c.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let ids={let mut q=tx.prepare("SELECT id FROM notebook_versions WHERE (?1 IS NULL OR (owner_kind=?1 AND owner_id=?2)) ORDER BY id")?;
            let rows=q.query_map(params![k,id],|r|r.get::<_,String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?; rows};
        let mut chosen=BTreeSet::new();
        if all{chosen.extend(ids);}else{for key in keys{let i=select(key,ids.iter().map(|s|(s.as_str(),"")),"version")?;chosen.insert(ids[i].clone());}}
        for v in &chosen{tx.execute("DELETE FROM notebook_version_refs WHERE version_id=?",[v])?;
            anyhow::ensure!(tx.execute("DELETE FROM notebook_versions WHERE id=?",[v])?==1,"version changed during deletion");}
        tx.execute("DELETE FROM notebook_version_objects WHERE NOT EXISTS(SELECT 1 FROM notebook_version_refs r WHERE r.hash=notebook_version_objects.hash)",[])?;
        tx.commit()?;Ok(chosen)
    })?;
    if out.quiet {
        return out.emit(&removed.len().to_string(), String::new);
    }
    out.emit(
        &json!({"ok":true,"deletedIDs":removed,"count":removed.len()}),
        || format!("Deleted {} versions", removed.len()),
    )
}

fn doc_paths(value: &Value, paths: &mut Vec<PathBuf>) {
    for n in [
        value.get("filePath"),
        value.get("originalFilePath"),
        value.pointer("/virtualPDF/basePDFPath"),
        value.pointer("/virtualPdf/basePDFPath"),
    ]
    .into_iter()
    .flatten()
    {
        if let Some(raw) = n.as_str().filter(|s| !s.is_empty()) {
            paths.push(raw.into());
        }
    }
}
fn source_paths(c: &Connection, kind: Option<&str>, id: Option<&str>) -> Result<Vec<PathBuf>> {
    let mut paths = Vec::new();
    let mut q=c.prepare("SELECT payload_json FROM documents WHERE ?1 IS NULL OR (?1='document' AND id=?2) OR (?1='study' AND id IN(SELECT j.value FROM study_sets s,json_each(s.payload_json,'$.documentIDs') j WHERE s.id=?2))")?;
    for raw in q.query_map(params![kind, id], |r| r.get::<_, String>(0))? {
        doc_paths(&serde_json::from_str(&raw?)?, &mut paths);
    }
    let mut q=c.prepare("SELECT DISTINCT o.bytes FROM notebook_version_refs r JOIN notebook_versions v ON v.id=r.version_id JOIN notebook_version_objects o ON o.hash=r.hash WHERE r.role='record' AND r.name LIKE 'document-ref/%' AND (?1 IS NULL OR (v.owner_kind=?1 AND v.owner_id=?2))")?;
    for bytes in q.query_map(params![kind, id], |r| r.get::<_, Vec<u8>>(0))? {
        let val: Value = serde_json::from_slice(&bytes?)?;
        doc_paths(&val, &mut paths);
        for entry in ["document", "payload", "record"] {
            if let Some(v) = val.get(entry) {
                doc_paths(v, &mut paths);
            }
        }
    }
    Ok(paths)
}
fn disk_size(paths: Vec<PathBuf>) -> u64 {
    let mut seen = HashSet::new();
    let mut pending = paths;
    let mut total = 0;
    while let Some(path) = pending.pop() {
        let Ok(meta) = std::fs::symlink_metadata(&path) else {
            continue;
        };
        #[cfg(unix)]
        let (key, bytes) = {
            use std::os::unix::fs::MetadataExt;
            ((meta.dev(), meta.ino()), meta.blocks().saturating_mul(512))
        };
        #[cfg(not(unix))]
        let (key, bytes) = (
            path.canonicalize().unwrap_or_else(|_| path.clone()),
            meta.len(),
        );
        if !seen.insert(key) {
            continue;
        }
        if meta.is_file() {
            total += bytes;
        } else if meta.is_dir() {
            if let Ok(entries) = std::fs::read_dir(path) {
                pending.extend(entries.flatten().map(|e| e.path()));
            }
        }
    }
    total
}
pub(super) fn storage(db: &AexusDatabase, out: &Output, owner: Owner) -> Result<()> {
    let scope = owner.resolve(db)?;
    let (k, id) = binding(&scope);
    let mut report=db.with_conn(|c|{
        let tx=c.transaction()?;
        let (versions,logical):(i64,i64)=tx.query_row("SELECT count(*),coalesce(sum(coalesce(json_extract(info_json,'$.logicalBytes'),json_extract(info_json,'$.sizeBytes'),0)),0) FROM notebook_versions WHERE (?1 IS NULL OR (owner_kind=?1 AND owner_id=?2))",params![k,id],|r|Ok((r.get(0)?,r.get(1)?)))?;
        let (objects,physical,reclaim):(i64,i64,i64)=tx.query_row("WITH reachable AS (SELECT DISTINCT r.hash FROM notebook_version_refs r JOIN notebook_versions v ON v.id=r.version_id WHERE (?1 IS NULL OR (v.owner_kind=?1 AND v.owner_id=?2))) SELECT count(*),coalesce(sum(length(o.bytes)),0),coalesce(sum(CASE WHEN ?1 IS NOT NULL AND EXISTS(SELECT 1 FROM notebook_version_refs r JOIN notebook_versions x ON x.id=r.version_id WHERE r.hash=o.hash AND (x.owner_kind!=?1 OR x.owner_id!=?2)) THEN 0 ELSE length(o.bytes) END),0) FROM reachable JOIN notebook_version_objects o ON o.hash=reachable.hash",params![k,id],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?)))?;
        let source=disk_size(source_paths(&tx,k,id)?);
        tx.commit()?;
        Ok(json!({"versionCount":versions,"uniqueObjectCount":objects,"objectCount":objects,"dedupedBytes":physical,"logicalBytes":logical,"physicalBytes":physical,"reclaimableBytes":reclaim,"sourceDocumentBytes":source}))
    })?;
    let mut files = vec![db.db_path.clone()];
    for ext in ["-wal", "-shm"] {
        let mut s = db.db_path.as_os_str().to_owned();
        s.push(ext);
        files.push(Path::new(&s).to_owned());
    }
    report["databaseBytes"] = json!(disk_size(files));
    if out.quiet {
        return out.emit(&report["physicalBytes"].to_string(), String::new);
    }
    out.emit(&report, || {
        format!(
            "{} versions · {} objects · {} bytes",
            report["versionCount"], report["objectCount"], report["physicalBytes"]
        )
    })
}
