//! Construct study archives from a consistent snapshot and staged history.

use super::archive::{options, write_verified_file};
use super::assets::Assets;
use super::geometry::native_geometry;
use super::history::{capture_history, HistorySnapshot};
use super::manifest::{array, dates, hash, string};
use super::snapshot::{capture, ROWS};
use super::{standalone, verify_export_package};
use crate::db::AexusDatabase;
use crate::exporters::anki;
use crate::media_paths::walk_paths;
use aexus_mind::{write_xmind_bytes, Workbook};
use aexus_review::{Flashcard, ReviewLog};
use anyhow::{anyhow, ensure, Context, Result};
use base64::Engine as _;
use chrono::{SecondsFormat, Utc};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::Path;
use zip::{ZipArchive, ZipWriter};

pub(super) fn write_study_package(
    db: &AexusDatabase,
    study_set_id: &str,
    include_documents: bool,
    include_history: bool,
    out_path: &Path,
    anki_options: Option<&anki::AnkiStudyExportOptions>,
) -> Result<Value> {
    let (original, history) = db.with_transaction(|conn| {
        Ok((
            capture(conn, study_set_id, include_documents, include_history)?,
            if include_history {
                capture_history(conn, study_set_id, "study")?
            } else {
                HistorySnapshot::default()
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
            doc.as_object_mut().context("文档数据无效")?.remove(key);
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
    if let Some(book) = portable.get_mut("workbook") {
        super::super::native_json::restore_workbook_tasks(book)?;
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
    for (name, digest) in history.digests() {
        manifest["assetSHA256ByRelativePath"][&name] = json!(digest);
    }
    if history.contains_index("History/index.json") {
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
                anki::scoped_snapshot(&db.storage_root(), &original, &apkg, options, true)?;
            (stats.card_count, stats.deck_name, stats.revlog_count)
        } else {
            (
                anki::export_snapshot_apkg(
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
        write_verified_file(&mut zip, name, path, expected)?;
    }
    history.write_to(&mut zip)?;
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

#[cfg(test)]
mod task_tests;
