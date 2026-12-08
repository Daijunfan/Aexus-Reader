use crate::db::{self, AexusDatabase};
use crate::models::*;
use aexus_mind::{write_xmind_bytes, Workbook};
use aexus_review::{Flashcard, ReviewLog};
use anyhow::{anyhow, ensure, Context, Result};
use base64::Engine;
use chrono::{DateTime, SecondsFormat, Utc};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use uuid::Uuid;
use zip::{write::SimpleFileOptions, ZipArchive, ZipWriter};

const ROWS: &[(&str, &str)] = &[
    ("excerpts", "excerpts"),
    ("annotations", "page_annotations"),
    ("nodes", "mindmap_nodes"),
    ("frames", "mindmap_frames"),
    ("crossLinks", "cross_links"),
    ("flashcards", "flashcards"),
    ("reviewLogs", "review_logs"),
    ("pdfExtendedNotes", "pdf_extended_notes"),
];

fn string<'a>(v: &'a Value, key: &str) -> Result<&'a str> {
    v[key]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or_else(|| anyhow!("学习包字段无效 {key}"))
}
fn array<'a>(v: &'a Value, key: &str) -> Result<&'a [Value]> {
    match v.get(key) {
        Some(Value::Array(a)) => Ok(a),
        None | Some(Value::Null) => Ok(&[]),
        _ => Err(anyhow!("无效的学习包数组 {key}")),
    }
}
fn hash(b: &[u8]) -> String {
    hex::encode(Sha256::digest(b))
}
fn digest_file(p: &Path) -> Result<String> {
    let mut s = Sha256::new();
    io::copy(&mut File::open(p)?, &mut s)?;
    Ok(hex::encode(s.finalize()))
}
fn options() -> SimpleFileOptions {
    SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated)
}
fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.split('/').all(|part| {
            let base = part.split('.').next().unwrap_or("").to_ascii_uppercase();
            !part.is_empty()
                && part != "."
                && part != ".."
                && !part.ends_with([' ', '.'])
                && !part
                    .chars()
                    .any(|c| c.is_control() || "<>:\"\\|?*".contains(c))
                && !matches!(
                    base.as_str(),
                    "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$"
                )
                && !(base.len() == 4
                    && (base.starts_with("COM") || base.starts_with("LPT"))
                    && base.as_bytes()[3].is_ascii_digit())
        })
}

fn json_rows(conn: &Connection, sql: &str, id: &str) -> Result<Vec<Value>> {
    let mut q = conn.prepare(sql)?;
    let mut out = Vec::new();
    for v in q.query_map([id], |r| r.get::<_, String>(0))? {
        out.push(serde_json::from_str(&v?)?);
    }
    Ok(out)
}

fn ids_in(v: &Value, out: &mut BTreeSet<String>) {
    match v {
        Value::Array(a) => {
            for v in a {
                ids_in(v, out)
            }
        }
        Value::Object(map) => {
            for (k, v) in map {
                if matches!(
                    k.as_str(),
                    "documentID"
                        | "activeDocumentID"
                        | "sourceDocumentID"
                        | "destinationDocumentID"
                        | "notebookDocumentID"
                ) {
                    if let Some(s) = v.as_str().filter(|s| !s.is_empty()) {
                        out.insert(s.into());
                    }
                } else if k == "documentIDs" {
                    if let Some(a) = v.as_array() {
                        out.extend(a.iter().filter_map(Value::as_str).map(str::to_owned));
                    }
                }
                if v.is_object() || v.is_array() {
                    ids_in(v, out);
                }
            }
        }
        _ => (),
    }
}

fn capture(
    conn: &Connection,
    id: &str,
    include_documents: bool,
    include_history: bool,
) -> Result<Value> {
    let study = json_rows(conn, "SELECT payload_json FROM study_sets WHERE id=?", id)?
        .pop()
        .ok_or_else(|| anyhow!("学习集不存在"))?;
    let mut bundle = json!({"formatVersion":1,"appVersion":APP_VERSION,"studySet":study,"documents":[],"documentPages":[]});
    for (key, table) in ROWS {
        bundle[*key]=json!(json_rows(conn,&format!("SELECT payload_json FROM {table} WHERE study_set_id=? AND payload_json IS NOT NULL ORDER BY id"),id)?);
    }
    let pages=json_rows(conn,"SELECT json_object('sourceDocumentID',source_doc,'sourcePageIndex',source_page,'destinationDocumentID',destination_doc,'destinationPageIndex',destination_page,'occurrenceID',occurrence_id,'studySetID',study_set_id,'filters',json(filters_json)) FROM virtual_excerpt_pages WHERE study_set_id=? ORDER BY occurrence_id",id)?;
    let members=json_rows(conn,"SELECT json_object('excerptID',excerpt_id,'groupID',group_id,'studySetID',study_set_id,'documentID',document_id,'pageIndex',page_index,'isOrigin',json(CASE WHEN is_origin THEN 'true' ELSE 'false' END),'linkedNodeID',nullif(linked_node_id,'')) FROM virtual_excerpt_members WHERE study_set_id=? ORDER BY excerpt_id",id)?;
    bundle["virtualExcerptSync"] = json!({"pages":pages,"members":members});
    let raw: Option<String> = conn
        .query_row(
            "SELECT payload_json FROM study_mind_maps WHERE study_set_id=?",
            [id],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(raw) = raw {
        bundle["workbook"] = serde_json::from_str(&raw)?;
    }
    let mut ids = BTreeSet::new();
    ids_in(&bundle, &mut ids);
    if include_history {
        let mut historical=conn.prepare("SELECT DISTINCT o.bytes FROM notebook_versions v JOIN notebook_version_refs r ON r.version_id=v.id JOIN notebook_version_objects o ON o.hash=r.hash WHERE v.owner_id=? AND v.owner_kind='study' AND r.role='record' AND r.name LIKE 'document-ref/%'")?;
        for item in historical.query_map([id], |r| r.get::<_, Vec<u8>>(0))? {
            let reference: Value = serde_json::from_slice(&item?)?;
            ids.insert(string(&reference, "id")?.into());
        }
    }
    let mut pending: Vec<_> = ids.iter().cloned().collect();
    let mut docs = BTreeMap::new();
    let mut text = Vec::new();
    while let Some(d) = pending.pop() {
        let document = json_rows(conn, "SELECT payload_json FROM documents WHERE id=?", &d)?
            .pop()
            .ok_or_else(|| anyhow!("学习包需要缺失的文档 {d}"))?;
        let mut deps = BTreeSet::new();
        ids_in(&document, &mut deps);
        for dep in deps {
            if ids.insert(dep.clone()) {
                pending.push(dep);
            }
        }
        if include_documents {
            text.extend(json_rows(conn,"SELECT json_object('documentID',document_id,'pageIndex',page_index,'rawText',raw_text,'ocrText',ocr_text) FROM document_pages WHERE document_id=? ORDER BY page_index",&d)?);
        }
        docs.insert(d, document);
    }
    bundle["documents"] = json!(docs.into_values().collect::<Vec<_>>());
    bundle["documentPages"] = json!(text);
    let mut native = Vec::new();
    for (key, table) in [
        ("excerpts", "excerpts"),
        ("annotations", "page_annotations"),
        ("nodes", "mindmap_nodes"),
        ("flashcards", "flashcards"),
    ] {
        native.extend(json_rows(conn,&format!("SELECT json_object('collection','{key}','rowID',r.id) FROM {table} r JOIN native_geometry g ON g.row_id=r.id AND g.table_name='{table}' WHERE r.study_set_id=? ORDER BY r.id"),id)?);
    }
    if !native.is_empty() {
        bundle["nativeGeometryPending"] = json!(native);
    }
    Ok(bundle)
}

fn dates(v: &mut Value, export: bool) -> Result<()> {
    match v {
        Value::Array(a) => {
            for value in a {
                dates(value, export)?;
            }
        }
        Value::Object(obj) => {
            for (key, value) in obj {
                if matches!(
                    key.as_str(),
                    "createdAt"
                        | "updatedAt"
                        | "lastOpenedAt"
                        | "lastReviewedAt"
                        | "dueAt"
                        | "reviewedAt"
                        | "lastReviewAt"
                ) {
                    if export {
                        if let Some(ms) = value.as_f64() {
                            *value = Value::String(
                                DateTime::<Utc>::from_timestamp_millis(ms as i64)
                                    .ok_or_else(|| anyhow!("日期越界"))?
                                    .to_rfc3339_opts(SecondsFormat::Secs, true),
                            );
                        }
                    } else if let Some(s) = value.as_str() {
                        *value = json!(DateTime::parse_from_rfc3339(s)?.timestamp_millis());
                    }
                } else {
                    dates(value, export)?;
                }
            }
        }
        _ => (),
    }
    Ok(())
}

fn walk_paths(v: &mut Value, map: &mut impl FnMut(&str, &str) -> Result<String>) -> Result<()> {
    match v {
        Value::Object(obj) => {
            for (k, v) in obj {
                if matches!(
                    k.as_str(),
                    "filePath"
                        | "originalFilePath"
                        | "basePDFPath"
                        | "basePdfPath"
                        | "coverImagePath"
                        | "imagePath"
                        | "audioPath"
                        | "mediaPath"
                ) {
                    if let Some(old) = v.as_str().filter(|s| !s.is_empty()) {
                        *v = Value::String(map(k, old)?);
                    }
                } else {
                    walk_paths(v, map)?;
                }
            }
        }
        Value::Array(a) => {
            for v in a {
                walk_paths(v, map)?;
            }
        }
        _ => (),
    }
    Ok(())
}

struct Assets {
    members: BTreeMap<String, (PathBuf, String)>,
    directories: BTreeMap<String, Vec<String>>,
    protected: BTreeSet<PathBuf>,
}
impl Assets {
    fn add(&mut self, path: &Path, role: &str, document: bool) -> Result<String> {
        ensure!(
            !fs::symlink_metadata(path)?.file_type().is_symlink(),
            "学习包源文件不能是符号链接 {}",
            path.display()
        );
        let actual = fs::canonicalize(path)?;
        self.protected.insert(actual.clone());
        let basename = path
            .file_name()
            .and_then(|s| s.to_str())
            .ok_or_else(|| anyhow!("文件名无效"))?;
        let safe: String = basename
            .chars()
            .map(|c| {
                if c.is_control() || "<>:\"/\\|?*".contains(c) {
                    '_'
                } else {
                    c
                }
            })
            .collect();
        let prefix = if document { "Documents" } else { "Media" };
        let digest = if actual.is_dir() {
            hash(actual.to_string_lossy().as_bytes())
        } else {
            digest_file(&actual)?
        };
        let relative = format!("{prefix}/{}_{role}_{safe}", &digest[..24]);
        ensure!(valid_name(&relative), "不可跨平台携带的文件名 {relative}");
        if actual.is_dir() {
            let mut files = Vec::new();
            for item in walkdir::WalkDir::new(&actual).min_depth(1) {
                let item = item?;
                ensure!(!item.file_type().is_symlink(), "文档目录含有符号链接");
                if item.file_type().is_dir() {
                    continue;
                }
                ensure!(item.file_type().is_file(), "不支持的源文件类型");
                let tail = item
                    .path()
                    .strip_prefix(&actual)?
                    .to_str()
                    .ok_or_else(|| anyhow!("文件名不是 UTF-8"))?
                    .replace(std::path::MAIN_SEPARATOR, "/");
                let name = format!("{relative}/{tail}");
                ensure!(valid_name(&name), "无效的文档成员名");
                self.members.insert(
                    name.clone(),
                    (item.path().into(), digest_file(item.path())?),
                );
                files.push(name);
            }
            files.sort();
            self.directories.insert(relative.clone(), files);
        } else {
            self.members.insert(relative.clone(), (actual, digest));
        }
        Ok(relative)
    }
}

pub(super) fn export_package(
    db: &AexusDatabase,
    study_set_id: &str,
    out_path: &Path,
) -> Result<()> {
    export_notebook_package(db, Some(study_set_id), None, true, true, out_path)
}

mod standalone;
mod verify;
pub use verify::verify_export_package;
pub fn export_notebook_package(
    db: &AexusDatabase,
    study_id: Option<&str>,
    doc_id: Option<&str>,
    include_documents: bool,
    include_history: bool,
    out_path: &Path,
) -> Result<()> {
    let study_set_id = match (study_id, doc_id) {
        (Some(id), None) if !id.is_empty() => id,
        (None, Some(id)) if !id.is_empty() => {
            return standalone::export(db, id, include_documents, include_history, out_path)
        }
        _ => return Err(anyhow!("请指定唯一的学习集或文档")),
    };
    write_study_package(
        db,
        study_set_id,
        include_documents,
        include_history,
        out_path,
        None,
    )
    .map(|_| ())
}

pub fn export_study_opkg_with_options(
    db: &AexusDatabase,
    study_id: &str,
    out: &Path,
    include_documents: bool,
    anki: &super::anki::AnkiStudyExportOptions,
) -> Result<Value> {
    // The native protocol includes versions by default when it includes source documents.
    write_study_package(
        db,
        study_id,
        include_documents,
        include_documents,
        out,
        Some(anki),
    )
}

fn write_study_package(
    db: &AexusDatabase,
    study_set_id: &str,
    include_documents: bool,
    include_history: bool,
    out_path: &Path,
    anki_options: Option<&super::anki::AnkiStudyExportOptions>,
) -> Result<Value> {
    let (original, history) = db.with_transaction(|conn| {
        Ok((
            capture(conn, study_set_id, include_documents, include_history)?,
            if include_history {
                capture_history(conn, study_set_id, "study")?
            } else {
                BTreeMap::new()
            },
        ))
    })?;
    let origin_digest = hash(&serde_json::to_vec(&original)?);
    let cards: Vec<Flashcard> = serde_json::from_value(original["flashcards"].clone())?;
    let logs: Vec<ReviewLog> = serde_json::from_value(original["reviewLogs"].clone())?;
    let title = string(&original["studySet"], "title")?;
    let mut portable = original.clone();
    let mut assets = Assets {
        members: BTreeMap::new(),
        directories: BTreeMap::new(),
        protected: BTreeSet::new(),
    };
    let mut documents = BTreeMap::new();
    let mut fingerprints = BTreeMap::new();
    let mut reference_files = BTreeMap::new();
    let mut originals = BTreeMap::new();
    let mut bases = BTreeMap::new();
    let mut media = BTreeMap::new();
    for doc in portable["documents"]
        .as_array_mut()
        .ok_or_else(|| anyhow!("文档清单无效"))?
    {
        let id = string(doc, "id")?.to_owned();
        let doc_format = string(doc, "format")?.to_owned();
        for key in [
            "inkLayers",
            "pdfReadingFolds",
            "lastOpenedAt",
            "mediaPositionMilliseconds",
            "folderID",
        ] {
            doc.as_object_mut().unwrap().remove(key);
        }
        doc["bookmarks"] = json!([]);
        doc["currentPage"] = json!(0);
        doc["readingProgress"] = json!(0);
        walk_paths(doc, &mut |key, raw| {
            let kind = match key {
                "filePath" => Some(("reading", &mut documents)),
                "originalFilePath" => Some(("original", &mut originals)),
                "basePDFPath" | "basePdfPath" => Some(("base", &mut bases)),
                _ => None,
            };
            let path = Path::new(raw);
            if let Some((role, dict)) = kind {
                if !include_documents {
                    let signature = standalone::fingerprint(path)?;
                    if key == "filePath" {
                        fingerprints.insert(id.clone(), signature.clone());
                    }
                    let name = path
                        .file_name()
                        .and_then(|s| s.to_str())
                        .context("无效源文件名")?;
                    let reference = format!("SourceRefs/{}/{role}/{name}", hash(id.as_bytes()));
                    reference_files.insert(
                        reference.clone(),
                        json!({"kind":role,"format":doc_format,"fingerprint":signature}),
                    );
                    return Ok(reference);
                }
                let relative = assets
                    .add(path, role, true)
                    .with_context(|| format!("学习包缺少文档 {raw}"))?;
                dict.insert(id.clone(), relative.clone());
                Ok(relative)
            } else {
                let rel = assets.add(path, "image", false)?;
                media.insert(rel.clone(), rel.clone());
                Ok(rel)
            }
        })?;
    }
    for (key, _) in ROWS
        .iter()
        .copied()
        .chain(std::iter::once(("workbook", "")))
    {
        if let Some(items) = portable.get_mut(key) {
            walk_paths(items, &mut |_, p| {
                let rel = assets.add(Path::new(p), "media", false)?;
                media.insert(rel.clone(), rel.clone());
                Ok(rel)
            })?;
        }
    }
    let now = Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true);
    portable["exportedAt"] = json!(now);
    if let Some(book) = portable.get("workbook") {
        portable["xmindWorkbook"] =
            json!(base64::engine::general_purpose::STANDARD.encode(serde_json::to_vec(book)?));
    }
    // Preserve subsecond timestamps for cross-platform round trips alongside the ISO-8601 native representation.
    let cross_bytes = serde_json::to_vec(&portable)?;
    native_geometry(&mut portable, &original)?;
    if let Some(book) = portable.get("workbook") {
        portable["xmindWorkbook"] =
            json!(base64::engine::general_purpose::STANDARD.encode(serde_json::to_vec(book)?));
    }
    dates(&mut portable, true)?;
    let bytes = serde_json::to_vec(&portable)?;
    let template = json!({"schema":"com.aexus.reader.pkg.v1","formatVersion":1,"exportedAt":now,"studySetID":study_set_id,"studySetTitle":title,
        "includesSourceDocuments":include_documents,"includesVersionHistory":include_history,"readingFingerprints":fingerprints,"crossSourceReferences":reference_files,"documentCount":array(&portable,"documents")?.len(),"excerptCount":array(&portable,"excerpts")?.len(),"annotationCount":array(&portable,"annotations")?.len(),"nodeCount":array(&portable,"nodes")?.len(),"frameCount":array(&portable,"frames")?.len(),"crossLinkCount":array(&portable,"crossLinks")?.len(),
        "flashcardCount":cards.len(),"reviewLogCount":logs.len(),"mediaFiles":media,"bundledDocuments":documents,"bundledOriginalDocuments":originals,
        "bundledVirtualPDFBases":bases,"bundledDocumentPackages":assets.directories,"payloadSHA256":hash(&bytes),
        "crossPayloadSHA256":hash(&cross_bytes),"originDigest":origin_digest,"crossGeometry":"topLeft"});
    let hashes: BTreeMap<_, _> = assets.members.iter().map(|(k, (_, h))| (k, h)).collect();
    let mut manifest = template;
    manifest["assetSHA256ByRelativePath"] = json!(hashes);
    for (name, data) in &history {
        manifest["assetSHA256ByRelativePath"][name] = json!(hash(data));
    }
    if history.contains_key("History/index.json") {
        manifest["versionHistoryPath"] = json!("History/index.json");
    }
    let parent = out_path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    fs::create_dir_all(parent)?;
    let target =
        fs::canonicalize(parent)?.join(out_path.file_name().ok_or_else(|| anyhow!("文件名无效"))?);
    ensure!(
        !assets.protected.iter().any(|p| target.starts_with(p))
            && fs::canonicalize(&db.db_path).ok().as_ref() != Some(&target),
        "导出目标与资料库或源文档重叠"
    );
    let mut temp = tempfile::NamedTempFile::new_in(parent)?;
    let mut zip = ZipWriter::new(temp.as_file_mut());
    let opkg = anki_options.is_some()
        || !out_path
            .extension()
            .and_then(|s| s.to_str())
            .is_some_and(|e| e.eq_ignore_ascii_case("marginpkg"));
    let mut report = json!({"format":"openStudyPkg","studySetID":study_set_id,"studySetTitle":title,"outputPath":out_path,"itemCount":1});
    if opkg {
        let tempdir = tempfile::tempdir()?;
        let apkg = tempdir.path().join("flashcards.apkg");
        let (count, deck, anki_logs) = if let Some(options) = anki_options {
            let stats =
                super::anki::scoped_snapshot(&db.storage_root(), &original, &apkg, options, true)?;
            (stats.card_count, stats.deck_name, stats.revlog_count)
        } else {
            (
                super::anki::export_snapshot_apkg(
                    &db.storage_root(),
                    &original,
                    &cards,
                    &logs,
                    &apkg,
                )?,
                title.to_owned(),
                0,
            )
        };
        let native_items =
            (array(&portable, "nodes")?.len() + array(&portable, "excerpts")?.len() + cards.len())
                .max(1);
        report["itemCount"] = json!(native_items.max(count));
        report["deckName"] = json!(deck);
        report["ankiCardCount"] = json!(count);
        let mut anki = ZipArchive::new(File::open(&apkg)?)?;
        let mut media_count = 0;
        for i in 0..anki.len() {
            let mut f = anki.by_index(i)?;
            let name = f.name().to_owned();
            if name.bytes().all(|b| b.is_ascii_digit()) {
                media_count += 1;
            }
            zip.start_file(name, options())?;
            io::copy(&mut f, &mut zip)?;
        }
        zip.start_file("flashcards.apkg", options())?;
        io::copy(&mut File::open(apkg)?, &mut zip)?;
        let op = json!({"formatVersion":1,"packageFormat":"aexus-opkg","exportedAt":now,"studySetID":study_set_id,"studySetTitle":title,"deckName":deck,"title":title,
            "nodeCount":array(&portable,"nodes")?.len(),"excerptCount":array(&portable,"excerpts")?.len(),"flashcardCount":cards.len(),"ankiCardCount":count,
            "revlogCount":logs.len().max(anki_logs),"mediaFileCount":media_count.max(media.len()),"includesSourceDocuments":include_documents,"includesVersionHistory":include_history});
        zip.start_file("opkg-manifest.json", options())?;
        zip.write_all(&serde_json::to_vec(&op)?)?;
        if let Some(book) = original.get("workbook") {
            let w: Workbook = serde_json::from_value(book.clone())?;
            zip.start_file("mindmap.xmind", options())?;
            zip.write_all(&write_xmind_bytes(&w)?)?;
        }
    }
    for (name, (path, expected)) in &assets.members {
        zip.start_file(name.as_str(), options())?;
        let mut file = File::open(path)?;
        let mut sha = Sha256::new();
        let mut buf = vec![0u8; 128 * 1024];
        loop {
            let n = file.read(&mut buf)?;
            if n == 0 {
                break;
            }
            sha.update(&buf[..n]);
            zip.write_all(&buf[..n])?;
        }
        ensure!(
            hex::encode(sha.finalize()) == *expected,
            "导出期间源文件发生变化 {}",
            path.display()
        );
    }
    for (name, payload) in history {
        zip.start_file(name, options())?;
        zip.write_all(&payload)?;
    }
    for (name, payload) in [
        ("studyset.json", bytes),
        ("studyset-cross.json", cross_bytes),
        ("manifest.json", serde_json::to_vec(&manifest)?),
    ] {
        zip.start_file(name, options())?;
        zip.write_all(&payload)?;
    }
    zip.finish()?;
    temp.as_file().sync_all()?;
    report["byteSize"] = json!(temp.as_file().metadata()?.len());
    if anki_options.is_some() {
        verify_export_package(temp.path())?;
    }
    temp.persist(out_path)?;
    Ok(report)
}

fn read_zip_json(zip: &mut ZipArchive<File>, name: &str) -> Result<(Value, Vec<u8>)> {
    let f = zip.by_name(name)?;
    ensure!(f.size() <= 256 * 1024 * 1024, "学习包 JSON 成员过大 {name}");
    let mut bytes = Vec::new();
    f.take(256 * 1024 * 1024 + 1).read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() <= 256 * 1024 * 1024,
        "学习包 JSON 成员过大 {name}"
    );
    Ok((serde_json::from_slice(&bytes)?, bytes))
}

fn archive_names(zip: &mut ZipArchive<File>) -> Result<BTreeSet<String>> {
    let mut names = BTreeSet::new();
    let mut folded = BTreeSet::new();
    for i in 0..zip.len() {
        let f = zip.by_index(i)?;
        let name = f.name().trim_end_matches('/');
        ensure!(
            valid_name(name) && folded.insert(name.to_lowercase()),
            "学习包存在无效或重复的成员 {name}"
        );
        if let Some(mode) = f.unix_mode() {
            ensure!(
                matches!(mode & 0o170000, 0 | 0o100000 | 0o040000),
                "不支持学习包中的链接或设备"
            );
        }
        if !f.is_dir() {
            names.insert(name.to_owned());
        }
    }
    Ok(names)
}

fn import_assets(
    zip: &mut ZipArchive<File>,
    names: &BTreeSet<String>,
    manifest: &Value,
    stage: &Path,
) -> Result<BTreeSet<String>> {
    let hashes = manifest
        .get("assetSHA256ByRelativePath")
        .and_then(Value::as_object);
    if let Some(h) = hashes {
        for key in h.keys() {
            ensure!(names.contains(key), "清单声明的学习包成员缺失 {key}");
        }
    }
    let mut allowed = BTreeSet::new();
    for name in names {
        let asset = name.starts_with("Documents/")
            || name.starts_with("Media/")
            || name.starts_with("History/");
        let expected = hashes.and_then(|h| h.get(name)).and_then(Value::as_str);
        if !asset && expected.is_none() {
            continue;
        }
        ensure!(
            hashes.is_none() || expected.is_some(),
            "学习包存在未声明的资产 {name}"
        );
        let mut f = zip.by_name(name)?;
        let mut output = if asset {
            let dst = stage.join(name);
            fs::create_dir_all(dst.parent().ok_or_else(|| anyhow!("成员没有父目录"))?)?;
            Some(
                fs::OpenOptions::new()
                    .write(true)
                    .create_new(true)
                    .open(&dst)?,
            )
        } else {
            None
        };
        let mut sha = Sha256::new();
        let mut buf = vec![0u8; 128 * 1024];
        let mut total = 0u64;
        loop {
            let n = f.read(&mut buf)?;
            if n == 0 {
                break;
            }
            sha.update(&buf[..n]);
            total += n as u64;
            if let Some(dst) = output.as_mut() {
                dst.write_all(&buf[..n])?;
            }
        }
        ensure!(
            total == f.size() && expected.is_none_or(|h| h == hex::encode(sha.finalize())),
            "学习包损坏 {name}"
        );
        if let Some(dst) = output {
            dst.sync_all()?;
            allowed.insert(name.clone());
        }
    }
    if let Some(dirs) = manifest
        .get("bundledDocumentPackages")
        .and_then(Value::as_object)
    {
        for (name, members) in dirs {
            ensure!(
                valid_name(name) && name.starts_with("Documents/") && members.is_array(),
                "源文档目录无效"
            );
            let mut declared = BTreeSet::new();
            for m in members.as_array().into_iter().flatten() {
                let m = m.as_str().ok_or_else(|| anyhow!("目录成员无效"))?;
                ensure!(
                    m.starts_with(&format!("{name}/")) && allowed.contains(m) && declared.insert(m),
                    "文档目录成员无效 {m}"
                );
            }
            let actual = allowed
                .iter()
                .filter(|key| key.starts_with(&format!("{name}/")))
                .count();
            ensure!(actual == declared.len(), "源文档目录含未声明成员");
            fs::create_dir_all(stage.join(name))?;
            allowed.insert(name.clone());
        }
    }
    Ok(allowed)
}

fn rewrite_ids(v: &mut Value, mapping: &BTreeMap<String, String>, field: &str) {
    match v {
        Value::Object(m) => {
            for (k, x) in m {
                rewrite_ids(x, mapping, k);
            }
        }
        Value::Array(a) => {
            for x in a {
                rewrite_ids(x, mapping, field)
            }
        }
        Value::String(s)
            if field == "id"
                || field.ends_with("ID")
                || field.ends_with("IDs")
                || field.ends_with("Id")
                || field.ends_with("Ids")
                || matches!(field, "end1" | "end2" | "from" | "to" | "range" | "topics") =>
        {
            if let Some(new) = mapping.get(s) {
                *s = new.clone();
            }
        }
        _ => (),
    }
}

fn prepare_ids(conn: &Connection, v: &mut Value, immutable_history: bool) -> Result<()> {
    let id = string(&v["studySet"], "id")?;
    ensure!(!id.trim().is_empty(), "学习集缺少标识");
    let mut remap = BTreeMap::new();
    let occupied = |table: &str, key: &str| -> Result<bool> {
        Ok(conn.query_row(
            &format!("SELECT EXISTS(SELECT 1 FROM {table} WHERE id=?)"),
            [key],
            |r| r.get(0),
        )?)
    };
    if occupied("study_sets", id)? {
        remap.insert(id.to_owned(), Uuid::new_v4().to_string().to_uppercase());
    }
    for (key, table) in ROWS
        .iter()
        .copied()
        .chain(std::iter::once(("documents", "documents")))
    {
        let mut observed = BTreeSet::new();
        for row in array(v, key)? {
            let row_id = string(row, "id")?;
            ensure!(observed.insert(row_id), "学习包记录标识重复 {key}/{row_id}");
            if key != "documents" {
                ensure!(
                    string(row, "studySetID")? == id,
                    "学习包混入其他学习集的记录 {key}"
                );
            }
            if occupied(table, row_id)? {
                remap
                    .entry(row_id.into())
                    .or_insert_with(|| Uuid::new_v4().to_string().to_uppercase());
            }
        }
    }
    for key in ["pages", "members"] {
        for row in array(&v["virtualExcerptSync"], key)? {
            ensure!(string(row, "studySetID")? == id, "虚拟摘录关系归属错误");
        }
    }
    ensure!(
        !immutable_history || remap.is_empty(),
        "学习包版本引用的实体标识与本库冲突，请恢复到独立资料库以保全历史"
    );
    rewrite_ids(v, &remap, "");
    for doc in v["documents"].as_array_mut().into_iter().flatten() {
        doc["folderID"] = Value::Null;
    }
    v["studySet"]["folderID"] = Value::Null;
    Ok(())
}

fn restore_rows(conn: &Connection, v: &Value) -> Result<StudySet> {
    let study: StudySet = serde_json::from_value(v["studySet"].clone())?;
    let docs: BTreeSet<_> = array(v, "documents")?
        .iter()
        .map(|d| string(d, "id"))
        .collect::<Result<_>>()?;
    let mut referenced = BTreeSet::new();
    ids_in(v, &mut referenced);
    ensure!(
        referenced.iter().all(|id| docs.contains(id.as_str())),
        "学习包缺少被引用的文档"
    );
    for doc in array(v, "documents")? {
        let d: AexusDocument = serde_json::from_value(doc.clone())?;
        db::write_document(conn, &d)?;
        conn.execute(
            "UPDATE documents SET payload_json=? WHERE id=?",
            params![serde_json::to_string(doc)?, d.id],
        )?;
    }
    db::write_study(conn, &study)?;
    conn.execute(
        "UPDATE study_sets SET payload_json=? WHERE id=?",
        params![serde_json::to_string(&v["studySet"])?, study.id],
    )?;
    for p in array(v, "documentPages")? {
        let doc = string(p, "documentID")?;
        ensure!(docs.contains(doc), "页文本所属文档缺失");
        let page = p["pageIndex"]
            .as_i64()
            .and_then(|n| i32::try_from(n).ok())
            .filter(|i| *i >= 0)
            .ok_or_else(|| anyhow!("页号无效"))?;
        let title = conn.query_row("SELECT title FROM documents WHERE id=?", [doc], |r| {
            r.get::<_, String>(0)
        })?;
        db::write_page(
            conn,
            doc,
            page,
            &title,
            p["rawText"].as_str().unwrap_or(""),
            p["ocrText"].as_str().unwrap_or(""),
        )?;
    }
    if let Some(w) = v.get("workbook").filter(|x| !x.is_null()) {
        let book: Workbook = serde_json::from_value(w.clone())?;
        db::write_workbook(conn, &study.id, &book, Some(0))?;
        conn.execute(
            "UPDATE study_mind_maps SET payload_json=? WHERE study_set_id=?",
            params![serde_json::to_string(w)?, study.id],
        )?;
    }
    for (key, table) in ROWS {
        for r in array(v, key)? {
            let id = string(r, "id")?;
            match *key {
                "excerpts" => db::write_excerpt(conn, &serde_json::from_value(r.clone())?)?,
                "annotations" => db::write_annotation(conn, &serde_json::from_value(r.clone())?)?,
                "pdfExtendedNotes" => db::write_note(conn, &serde_json::from_value(r.clone())?)?,
                "flashcards" => db::write_card(conn, &serde_json::from_value(r.clone())?)?,
                "reviewLogs" => db::write_log(conn, &serde_json::from_value(r.clone())?)?,
                "nodes" => {
                    let n: MindMapNode = serde_json::from_value(r.clone())?;
                    conn.execute("INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json) VALUES(?,?,?,?,?,?,?,?,?,?)",
                        params![n.id,study.id,n.parent_id,n.sort_order,n.x,n.y,n.width,n.height,n.updated_at,serde_json::to_string(r)?])?;
                }
                "frames" => {
                    conn.execute(
                        "INSERT INTO mindmap_frames(id,study_set_id,payload_json) VALUES(?,?,?)",
                        params![id, study.id, serde_json::to_string(r)?],
                    )?;
                }
                "crossLinks" => {
                    conn.execute("INSERT INTO cross_links(id,study_set_id,source_node_id,target_node_id,payload_json) VALUES(?,?,?,?,?)",
                    params![id,study.id,string(r,"sourceNodeID")?,string(r,"targetNodeID")?,serde_json::to_string(r)?])?;
                }
                _ => unreachable!(),
            }
            conn.execute(
                &format!("UPDATE {table} SET payload_json=? WHERE id=?"),
                params![serde_json::to_string(r)?, id],
            )?;
        }
    }
    for p in array(&v["virtualExcerptSync"], "pages")? {
        conn.execute("INSERT INTO virtual_excerpt_pages(study_set_id,source_doc,source_page,destination_doc,destination_page,occurrence_id,filters_json) VALUES(?,?,?,?,?,?,?)",
            params![study.id,string(p,"sourceDocumentID")?,p["sourcePageIndex"].as_i64(),string(p,"destinationDocumentID")?,p["destinationPageIndex"].as_i64(),string(p,"occurrenceID")?,serde_json::to_string(&p["filters"])?])?;
    }
    for m in array(&v["virtualExcerptSync"], "members")? {
        conn.execute("INSERT INTO virtual_excerpt_members(excerpt_id,group_id,study_set_id,document_id,page_index,is_origin,linked_node_id) VALUES(?,?,?,?,?,?,?)",
            params![string(m,"excerptID")?,string(m,"groupID")?,study.id,string(m,"documentID")?,m["pageIndex"].as_i64(),m["isOrigin"].as_bool(),m["linkedNodeID"].as_str().unwrap_or("")])?;
    }
    Ok(study)
}

#[derive(Clone, Copy, Default)]
pub(super) struct Destination<'a> {
    pub(super) folder: Option<&'a str>,
    pub(super) title: Option<&'a str>,
}

impl<'a> Destination<'a> {
    pub(super) fn new(folder: Option<&'a str>, title: Option<&'a str>) -> Self {
        Self {
            folder: folder.map(str::trim).filter(|s| !s.is_empty()),
            title: title.map(str::trim).filter(|s| !s.is_empty()),
        }
    }
    pub(super) fn validate(self, conn: &Connection) -> Result<()> {
        if let Some(id) = self.folder {
            let exists: bool = conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM folders WHERE id=?)",
                [id],
                |r| r.get(0),
            )?;
            ensure!(exists, "destination folder no longer exists");
        }
        Ok(())
    }
    fn update(self, title: &mut String, folder: &mut Option<String>) -> bool {
        let changed = self.title.is_some_and(|t| t != title.as_str())
            || self.folder.is_some_and(|f| Some(f) != folder.as_deref());
        if let Some(t) = self.title {
            *title = t.to_owned();
        }
        if let Some(f) = self.folder {
            *folder = Some(f.to_owned());
        }
        changed
    }
    fn study(self, conn: &Connection, mut row: StudySet) -> Result<StudySet> {
        if self.update(&mut row.title, &mut row.folder_id) {
            row.updated_at = now_millis();
            db::write_study(conn, &row)?;
        }
        Ok(row)
    }
    fn document(self, conn: &Connection, mut row: AexusDocument) -> Result<AexusDocument> {
        if self.update(&mut row.title, &mut row.folder_id) {
            row.updated_at = now_millis();
            db::write_document(conn, &row)?;
        }
        Ok(row)
    }
}

pub(super) fn import_package(db: &AexusDatabase, path: &Path) -> Result<StudySet> {
    match import_as(db, path, Destination::default(), true)? {
        ImportedNotebookPackage::Study(study) => Ok(study),
        ImportedNotebookPackage::Document(_) => anyhow::bail!("expected a study package"),
    }
}

fn import_study_archive(
    db: &AexusDatabase,
    mut zip: ZipArchive<File>,
    destination: Destination<'_>,
) -> Result<StudySet> {
    let names = archive_names(&mut zip)?;
    let (mut bundle, bytes) = read_zip_json(&mut zip, "studyset.json")?;
    let manifest = if names.contains("manifest.json") {
        read_zip_json(&mut zip, "manifest.json")?.0
    } else {
        Value::Null
    };
    if !manifest.is_null() {
        ensure!(
            manifest["schema"] == "com.aexus.reader.pkg.v1" && manifest["formatVersion"] == 1,
            "不支持的学习包清单格式"
        );
        ensure!(
            string(&manifest, "payloadSHA256")? == hash(&bytes),
            "学习集校验失败"
        );
    }
    if names.contains("studyset-cross.json") {
        let (cross, raw) = read_zip_json(&mut zip, "studyset-cross.json")?;
        ensure!(
            string(&manifest, "crossPayloadSHA256")? == hash(&raw)
                && cross["studySet"]["id"] == bundle["studySet"]["id"],
            "跨端扩展校验失败"
        );
        bundle = cross;
    }
    ensure!(bundle["formatVersion"] == 1, "无法读取该学习包版本");
    dates(&mut bundle, false)?;
    if bundle.get("workbook").is_none_or(Value::is_null) {
        if let Some(b64) = bundle["xmindWorkbook"].as_str() {
            bundle["workbook"] =
                serde_json::from_slice(&base64::engine::general_purpose::STANDARD.decode(b64)?)?;
        }
    }
    let incoming = string(&bundle["studySet"], "id")?.to_owned();
    if !manifest.is_null() {
        ensure!(manifest["studySetID"] == incoming, "学习包标识不一致");
    }
    let root = db.managed_documents_dir();
    fs::create_dir_all(&root)?;
    let stage = tempfile::Builder::new()
        .prefix("Package-")
        .tempdir_in(fs::canonicalize(&root)?)?;
    let allowed = import_assets(&mut zip, &names, &manifest, stage.path())?;
    let receipt = format!(
        "import.package.v2/{}",
        hash(&serde_json::to_vec(&(&manifest, hash(&bytes)))?)
    );
    let history = read_history(stage.path(), &manifest, &incoming)?;
    let(study,keep)=db.with_transaction(|conn|{
        destination.validate(conn)?;
        let finish=|study:StudySet,keep:bool|->Result<(StudySet,bool)>{
            conn.execute("INSERT OR REPLACE INTO app_kv(key,value) VALUES(?,?)",params![receipt,study.id])?;
            Ok((destination.study(conn,study)?,keep))
        };
        let existing:Option<String>=conn.query_row("SELECT value FROM app_kv WHERE key=?",[&receipt],|r|r.get(0)).optional()?;
        if let Some(id)=existing{if let Some(study)=db::read_study(conn,&id)?{return finish(study,false);}}
        if let (Some(expected),Some(study))=(manifest["originDigest"].as_str(),db::read_study(conn,&incoming)?){
            let live=capture(conn,&incoming,manifest["includesSourceDocuments"].as_bool().unwrap_or(true),manifest["includesVersionHistory"].as_bool().unwrap_or(true))?;
            if hash(&serde_json::to_vec(&live)?)==expected{install_history(conn,stage.path(),&history,&incoming)?;return finish(study,false);}
        }
        let mut local=standalone::resolve_references(conn,&bundle,&manifest)?;
        // Old metadata-only v4 packages may resolve only an already registered source document.
        for doc in array(&bundle,"documents")?{
            let id=string(doc,"id")?;
            let known:Option<String>=conn.query_row("SELECT payload_json FROM documents WHERE id=?",[id],|r|r.get(0)).optional()?;
            if let Some(known)=known{
                let d:Value=serde_json::from_str(&known)?;
                if d["format"]==doc["format"] && d["title"]==doc["title"] {
                    for key in ["filePath","originalFilePath","coverImagePath"]{
                        if let (Some(input),Some(trusted))=(doc[key].as_str(),d[key].as_str()){
                            if input==trusted && Path::new(trusted).is_file(){local.insert(input.to_string(),trusted.to_string());}
                        }
                    }
                }
            }
        }
        for(key,table) in ROWS{
            for incoming_row in array(&bundle,key)? {
                let id=string(incoming_row,"id")?;
                let known:Option<String>=conn.query_row(&format!("SELECT payload_json FROM {table} WHERE id=? AND study_set_id=?"),
                    params![id,incoming],|r|r.get(0)).optional()?;
                if let Some(raw)=known{
                    let mut registered:Value=serde_json::from_str(&raw)?;
                    walk_paths(&mut registered,&mut |_,p|{
                        if Path::new(p).is_file(){local.insert(p.into(),p.into());}
                        Ok(p.into())
                    })?;
                }
            }
        }
        walk_paths(&mut bundle,&mut |_,raw|{
            if allowed.contains(raw){return Ok(stage.path().join(raw).to_string_lossy().into_owned());}
            local.get(raw).cloned().ok_or_else(||anyhow!("学习包缺少所需资产 {raw}"))
        })?;
        prepare_ids(conn,&mut bundle,!history.is_empty())?;
        if !history.is_empty(){ensure!(bundle["studySet"]["id"]==incoming,"该版本历史的学习集标识与现有笔记本冲突，请选择独立资料库以保留版本身份");}
        let study=restore_rows(conn,&bundle)?;
        install_history(conn,stage.path(),&history,&incoming)?;
        for item in array(&bundle,"nativeGeometryPending")?{
            let key=string(item,"collection")?;
            let table=match key{"excerpts"=>"excerpts","annotations"=>"page_annotations","nodes"=>"mindmap_nodes","flashcards"=>"flashcards",_=>return Err(anyhow!("无效的坐标归属"))};
            let id=string(item,"rowID")?;
            ensure!(array(&bundle,key)?.iter().any(|r|r["id"]==id),"坐标待办不属于导入记录");
            conn.execute("INSERT OR IGNORE INTO native_geometry(table_name,row_id) VALUES(?,?)",params![table,id])?;
        }
        if !manifest.is_null() && manifest.get("crossGeometry").is_none() {
            for (table,key) in [("excerpts","excerpts"),("mindmap_nodes","nodes"),("flashcards","flashcards"),("page_annotations","annotations")]{
                for r in array(&bundle,key)?{
                    conn.execute("INSERT OR IGNORE INTO native_geometry(table_name,row_id) SELECT ?,? FROM documents WHERE id=? AND format='pdf'",
                        params![table,string(r,"id")?,r["documentID"].as_str()])?;
                }
            }
        }
        finish(study,!allowed.is_empty())
    })?;
    if keep {
        let _ = stage.keep();
    }
    db.normalize_pending_geometry()?;
    Ok(study)
}

fn capture_history(
    conn: &Connection,
    owner: &str,
    owner_kind: &str,
) -> Result<BTreeMap<String, Vec<u8>>> {
    let mut output = BTreeMap::new();
    let mut native = Vec::new();
    let mut cross = Vec::new();
    let mut stmt=conn.prepare("SELECT id,created_at_us,info_json FROM notebook_versions WHERE owner_kind=?2 AND owner_id=?1 ORDER BY created_at_us,id")?;
    let mut rows = stmt.query(params![owner, owner_kind])?;
    while let Some(r) = rows.next()? {
        let id: String = r.get(0)?;
        let stamp: i64 = r.get(1)?;
        let raw: String = r.get(2)?;
        let info: Value = serde_json::from_str(&raw)?;
        let mut refs = Vec::new();
        let mut records = BTreeMap::new();
        let mut assets = BTreeMap::new();
        let mut objects=conn.prepare("SELECT r.role,r.name,r.hash,r.extension,o.bytes FROM notebook_version_refs r LEFT JOIN notebook_version_objects o ON o.hash=r.hash WHERE r.version_id=? ORDER BY r.role,r.name")?;
        let mut list = objects.query([&id])?;
        while let Some(x) = list.next()? {
            let role: String = x.get(0)?;
            let name: String = x.get(1)?;
            let h: String = x.get(2)?;
            let ext: String = x.get(3)?;
            let key = format!("History/Objects/{h}");
            if !output.contains_key(&key) {
                let b: Vec<u8> = x.get(4)?;
                ensure!(hash(&b) == h, "版本对象内容校验失败");
                output.insert(key, b);
            }
            refs.push(json!({"role":role,"name":name,"hash":h,"extension":ext}));
            if role == "record" {
                records.insert(name, h);
            } else if role == "asset" {
                assets.insert(name, json!({"hash":h,"fileExtension":ext}));
            }
        }
        if info.get("owner").is_some() {
            native.push(json!({"info":info,"records":records,"assets":assets}));
        } else {
            cross.push(json!({"info":info,"refs":refs,"createdAtUs":stamp}));
        }
    }
    for (path, versions) in [
        ("History/index.json", native),
        ("History/cross-index.json", cross),
    ] {
        if !versions.is_empty() {
            output.insert(path.into(),serde_json::to_vec(&json!({"formatVersion":1,"owner":{"id":owner,"kind":owner_kind},"versions":versions}))?);
        }
    }
    Ok(output)
}

struct HistoryEntry {
    id: String,
    stamp: i64,
    info: Value,
    refs: Vec<(String, String, String, String)>,
}

fn read_history(stage: &Path, manifest: &Value, owner: &str) -> Result<Vec<HistoryEntry>> {
    read_indices(
        stage,
        manifest,
        owner,
        "study",
        &[
            ("History/index.json", true),
            ("History/cross-index.json", false),
        ],
    )
}
fn read_indices(
    stage: &Path,
    manifest: &Value,
    owner: &str,
    kind: &str,
    indices: &[(&str, bool)],
) -> Result<Vec<HistoryEntry>> {
    if let Some(path) = manifest["versionHistoryPath"].as_str() {
        ensure!(
            path == "History/index.json" && stage.join(path).is_file(),
            "学习包原生版本清单无效"
        );
    }
    let mut entries = Vec::new();
    let mut ids = BTreeSet::new();
    for &(path, native) in indices {
        let file = stage.join(path);
        if !file.exists() {
            continue;
        }
        let index: Value = serde_json::from_slice(&fs::read(file)?)?;
        ensure!(
            index["formatVersion"] == 1
                && index["owner"]["kind"] == kind
                && index["owner"]["id"] == owner,
            "版本清单归属不一致"
        );
        for v in array(&index, "versions")? {
            let info = &v["info"];
            let id = string(info, "id")?.to_string();
            ensure!(ids.insert(id.clone()), "版本标识重复");
            let mut refs = Vec::new();
            let stamp = if native {
                ensure!(info["owner"] == index["owner"], "版本归属错误");
                for (name, h) in v["records"].as_object().context("缺少版本记录")? {
                    refs.push((
                        "record".into(),
                        name.clone(),
                        h.as_str().context("版本哈希错误")?.into(),
                        String::new(),
                    ));
                }
                for (name, a) in v["assets"].as_object().context("缺少版本资产清单")? {
                    refs.push((
                        "asset".into(),
                        name.clone(),
                        string(a, "hash")?.into(),
                        a["fileExtension"].as_str().unwrap_or("").into(),
                    ));
                }
                (info["createdAt"].as_f64().context("版本时间无效")? * 1000.).round() as i64
            } else {
                ensure!(
                    info["ownerKind"] == kind
                        && (info["ownerID"] == owner || info["ownerId"] == owner),
                    "跨端版本归属错误"
                );
                for r in array(v, "refs")? {
                    let role = string(r, "role")?;
                    ensure!(matches!(role, "snapshot" | "media"), "未知跨端版本角色");
                    refs.push((
                        role.into(),
                        string(r, "name")?.into(),
                        string(r, "hash")?.into(),
                        r["extension"].as_str().unwrap_or("").into(),
                    ));
                }
                v["createdAtUs"].as_i64().context("缺少版本时间戳")?
            };
            entries.push(HistoryEntry {
                id,
                stamp,
                info: info.clone(),
                refs,
            });
        }
    }
    Ok(entries)
}

fn install_history(
    conn: &Connection,
    stage: &Path,
    history: &[HistoryEntry],
    owner: &str,
) -> Result<()> {
    for entry in history {
        let kind = entry
            .info
            .pointer("/owner/kind")
            .or_else(|| entry.info.get("ownerKind"))
            .and_then(Value::as_str)
            .context("历史归属无效")?;
        let old: Option<String> = conn
            .query_row(
                "SELECT info_json FROM notebook_versions WHERE id=?",
                [&entry.id],
                |r| r.get(0),
            )
            .optional()?;
        if let Some(old) = old {
            ensure!(
                serde_json::from_str::<Value>(&old)? == entry.info,
                "历史版本 ID 冲突"
            );
            crate::versions::verify_stored_version(conn, &entry.id)?;
            continue;
        }
        conn.execute("INSERT INTO notebook_versions(id,owner_kind,owner_id,created_at_us,info_json) VALUES(?,?,?,?,?)",
            params![entry.id,kind,owner,entry.stamp,serde_json::to_string(&entry.info)?])?;
        for (role, name, h, ext) in &entry.refs {
            ensure!(
                h.len() == 64
                    && h.bytes()
                        .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c)),
                "非法历史对象标识"
            );
            let file = stage.join("History").join("Objects").join(h);
            let bytes = fs::read(file)?;
            ensure!(hash(&bytes) == *h, "历史对象 SHA 不符");
            conn.execute(
                "INSERT OR IGNORE INTO notebook_version_objects(hash,bytes) VALUES(?,?)",
                params![h, bytes],
            )?;
            conn.execute("INSERT INTO notebook_version_refs(version_id,role,name,hash,extension) VALUES(?,?,?,?,?)",params![entry.id,role,name,h,ext])?;
        }
        crate::versions::verify_stored_version(conn, &entry.id)?;
    }
    Ok(())
}

fn directory_archive(path: &Path) -> Result<tempfile::NamedTempFile> {
    ensure!(fs::symlink_metadata(path)?.is_dir(), "学习包目录无效");
    let mut temp = tempfile::NamedTempFile::new()?;
    let mut writer = ZipWriter::new(temp.as_file_mut());
    for entry in walkdir::WalkDir::new(path).min_depth(1) {
        let entry = entry?;
        ensure!(!entry.file_type().is_symlink(), "学习包目录包含符号链接");
        if entry.file_type().is_dir() {
            continue;
        }
        ensure!(entry.file_type().is_file(), "学习包包含非常规文件");
        if entry.file_name() == ".DS_Store" {
            continue;
        }
        let name = entry
            .path()
            .strip_prefix(path)?
            .to_str()
            .context("学习包文件名不是 UTF-8")?
            .replace(std::path::MAIN_SEPARATOR, "/");
        ensure!(valid_name(&name), "学习包目录成员不合法");
        writer.start_file(
            name,
            SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored),
        )?;
        io::copy(&mut File::open(entry.path())?, &mut writer)?;
    }
    writer.finish()?;
    Ok(temp)
}

type PageTransforms = BTreeMap<(String, i32), Vec<(String, CodableRect, bool)>>;

fn collect_geometry(
    row: &mut Value,
    prefix: &str,
    kind: &str,
    docs: &BTreeMap<String, String>,
    groups: &mut PageTransforms,
) -> Result<()> {
    let Some(doc) = row["documentID"].as_str() else {
        return Ok(());
    };
    let Some(path) = docs.get(doc) else {
        return Ok(());
    };
    let Some(page) = row["pageIndex"]
        .as_i64()
        .and_then(|n| i32::try_from(n).ok())
    else {
        return Ok(());
    };
    let mut fields = Vec::new();
    match kind {
        "excerpts" => {
            for (i, _) in array(row, "rects")?.iter().enumerate() {
                fields.push((format!("/rects/{i}"), false));
            }
        }
        "annotations" => {
            if row["rect"].is_object() {
                fields.push(("/rect".to_string(), false));
                for (i, _) in array(row, "points")?.iter().enumerate() {
                    fields.push((format!("/points/{i}"), true));
                }
            }
        }
        _ => {
            if row["highlightRect"].is_object() {
                fields.push(("/highlightRect".to_string(), false));
            }
        }
    }
    if fields.is_empty() {
        return Ok(());
    }
    let provenance = row
        .get_mut("aexusNativeGeometry")
        .map(Value::take)
        .unwrap_or_default();
    if let Some(m) = row.as_object_mut() {
        m.remove("aexusNativeGeometry");
    }
    if provenance["documentID"] == row["documentID"]
        && provenance["pageIndex"] == page
        && fields.iter().all(|(key, _)| {
            provenance["values"]
                .get(key)
                .is_some_and(|p| row.pointer(key) == p.get("raster") && p.get("source").is_some())
        })
    {
        for (key, _) in fields {
            if let Some(v) = row.pointer_mut(&key) {
                *v = provenance["values"][&key]["source"].clone();
            }
        }
        return Ok(());
    }
    let normalized_points = row["rect"]["isNormalized"].as_bool().unwrap_or(false);
    for (key, point) in fields {
        let v = row.pointer(&key).context("源定位缺失")?;
        let rect = if point {
            if !normalized_points {
                continue;
            }
            CodableRect {
                x: v["x"].as_f64().context("笔迹 X 坐标无效")?,
                y: v["y"].as_f64().context("笔迹 Y 坐标无效")?,
                width: 0.,
                height: 0.,
                is_normalized: true,
            }
        } else {
            let r: CodableRect = serde_json::from_value(v.clone())?;
            if !r.is_normalized {
                continue;
            }
            r
        };
        groups.entry((path.clone(), page)).or_default().push((
            format!("{prefix}{key}"),
            rect,
            point,
        ));
    }
    Ok(())
}

fn topic_geometry(
    v: &mut Value,
    prefix: &str,
    docs: &BTreeMap<String, String>,
    groups: &mut PageTransforms,
) -> Result<()> {
    if let Some(info) = v.pointer_mut("/extras/aexus.margin.nodeDetails") {
        collect_geometry(
            info,
            &format!("{prefix}/extras/aexus.margin.nodeDetails"),
            "nodes",
            docs,
            groups,
        )?;
    }
    if let Some(children) = v["children"].as_array_mut() {
        for (i, x) in children.iter_mut().enumerate() {
            topic_geometry(x, &format!("{prefix}/children/{i}"), docs, groups)?;
        }
    }
    Ok(())
}

fn native_geometry(bundle: &mut Value, original: &Value) -> Result<()> {
    let mut docs = BTreeMap::new();
    for d in array(original, "documents")? {
        if d["format"] == "pdf" {
            docs.insert(string(d, "id")?.into(), string(d, "filePath")?.into());
        }
    }
    crate::models::native_reader_fields(bundle);
    if let Some(notes) = bundle
        .get_mut("pdfExtendedNotes")
        .and_then(Value::as_array_mut)
    {
        for note in notes {
            let path = note["documentID"]
                .as_str()
                .and_then(|id| docs.get(id))
                .map(String::as_str);
            db::native_note_payload(note, path.map(Path::new))?;
        }
    }
    let pending: BTreeSet<(&str, &str)> = array(original, "nativeGeometryPending")?
        .iter()
        .filter_map(|v| Some((v["collection"].as_str()?, v["rowID"].as_str()?)))
        .collect();
    let mut groups = PageTransforms::new();
    for key in ["excerpts", "annotations", "nodes", "flashcards"] {
        if let Some(rows) = bundle[key].as_array_mut() {
            for (i, row) in rows.iter_mut().enumerate() {
                if !pending.contains(&(key, row["id"].as_str().unwrap_or(""))) {
                    collect_geometry(row, &format!("/{key}/{i}"), key, &docs, &mut groups)?;
                }
            }
        }
    }
    if let Some(sheets) = bundle
        .pointer_mut("/workbook/sheets")
        .and_then(Value::as_array_mut)
    {
        for (i, s) in sheets.iter_mut().enumerate() {
            if let Some(root) = s.get_mut("root") {
                topic_geometry(
                    root,
                    &format!("/workbook/sheets/{i}/root"),
                    &docs,
                    &mut groups,
                )?;
            }
            for key in ["floating", "floatingTopics"] {
                if let Some(topics) = s.get_mut(key).and_then(Value::as_array_mut) {
                    for (j, t) in topics.iter_mut().enumerate() {
                        topic_geometry(
                            t,
                            &format!("/workbook/sheets/{i}/{key}/{j}"),
                            &docs,
                            &mut groups,
                        )?;
                    }
                }
            }
        }
    }
    for ((path, page), entries) in groups {
        let rects: Vec<_> = entries.iter().map(|(_, r, _)| *r).collect();
        let converted =
            crate::pdf_engine::denormalize_native_pdf_rects(Path::new(&path), page, &rects)?;
        ensure!(entries.len() == converted.len(), "PDF 坐标逆转换数量错误");
        for ((ptr, _, point), r) in entries.into_iter().zip(converted) {
            let v = bundle.pointer_mut(&ptr).context("学习包坐标引用已改变")?;
            v["x"] = json!(r.x);
            v["y"] = json!(r.y);
            if !point {
                v["width"] = json!(r.width);
                v["height"] = json!(r.height);
                v["isNormalized"] = json!(r.is_normalized);
            }
        }
    }
    Ok(())
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(tag = "kind", content = "value", rename_all = "camelCase")]
pub enum ImportedNotebookPackage {
    Study(StudySet),
    Document(AexusDocument),
}

pub fn import_notebook_package(db: &AexusDatabase, path: &Path) -> Result<ImportedNotebookPackage> {
    import_notebook_package_with_options(db, path, None, None)
}

pub fn import_notebook_package_with_options(
    db: &AexusDatabase,
    path: &Path,
    folder_id: Option<&str>,
    title: Option<&str>,
) -> Result<ImportedNotebookPackage> {
    import_as(db, path, Destination::new(folder_id, title), false)
}

fn import_as(
    db: &AexusDatabase,
    path: &Path,
    destination: Destination<'_>,
    study_only: bool,
) -> Result<ImportedNotebookPackage> {
    let extension = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default();
    if extension.eq_ignore_ascii_case("marginnotes") || extension.eq_ignore_ascii_case("mn4") {
        return super::import_legacy_marginnotes_sqlite_with_options(
            db,
            path,
            destination.folder,
            destination.title,
        )
        .map(ImportedNotebookPackage::Study);
    }
    let temp = tempfile::tempdir()?;
    let archived = temp
        .path()
        .join(path.file_name().context("missing input file name")?);
    if fs::symlink_metadata(path)?.is_dir() {
        directory_archive(path)?.persist(&archived)?;
    } else if extension.eq_ignore_ascii_case("json") {
        standalone::json_zip(path)?.persist(&archived)?;
    } else {
        io::copy(&mut File::open(path)?, &mut File::create(&archived)?)?;
    }
    let mut zip = ZipArchive::new(File::open(&archived)?)?;
    let entries = archive_names(&mut zip)?;
    let is_study = entries.contains("studyset.json");
    let is_document = entries.contains("document.json");
    ensure!(
        !(is_study && is_document),
        "package has conflicting notebook owners"
    );
    if entries.contains("opkg-manifest.json") {
        verify_export_package(&archived)?;
    }
    if is_document {
        ensure!(!study_only, "expected a study package");
        return standalone::import(db, zip, destination).map(ImportedNotebookPackage::Document);
    }
    if is_study {
        return import_study_archive(db, zip, destination).map(ImportedNotebookPackage::Study);
    }
    ensure!(
        entries.contains("collection.anki21")
            || entries.contains("collection.anki2")
            || entries.contains("collection.anki21b"),
        "unrecognized notebook package"
    );
    drop(zip);
    let imported =
        crate::anki_import::import_apkg(db, &archived, destination.folder, destination.title)?;
    let study = db
        .get_study_set(&imported.study_set_id)?
        .context("imported Anki study is unavailable")?;
    Ok(ImportedNotebookPackage::Study(study))
}
