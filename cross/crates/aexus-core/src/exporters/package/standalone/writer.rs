use super::super::archive::options;
use super::super::geometry::native_geometry;
use super::super::manifest::{array, digest_file, hash, string, valid_name};
use super::snapshot::snapshot;
use super::{fingerprint, map_dates, COCOA_UNIX_EPOCH_SECONDS, DOCUMENT_NOTEBOOK_SCHEMA};
use crate::AexusDatabase;
use anyhow::{ensure, Context, Result};
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use base64::Engine;
use chrono::Utc;
use serde::ser::SerializeMap;
use serde::{Serialize, Serializer};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use uuid::Uuid;
use zip::ZipWriter;

fn key(kind: &str, id: &str) -> String {
    format!("{kind}/{}", URL_SAFE_NO_PAD.encode(id))
}
fn canonical(mut v: Value) -> Result<Vec<u8>> {
    v.sort_all_objects();
    Ok(serde_json::to_vec(&v)?)
}

struct Objects {
    bytes: BTreeMap<String, Vec<u8>>,
    files: BTreeMap<String, PathBuf>,
    protected: BTreeSet<PathBuf>,
}
impl Objects {
    fn put(&mut self, bytes: Vec<u8>) -> String {
        let h = hash(&bytes);
        self.bytes
            .entry(format!("History/Objects/{h}"))
            .or_insert(bytes);
        h
    }
    fn file(&mut self, p: &Path) -> Result<(String, u64)> {
        ensure!(
            fs::symlink_metadata(p)?.is_file(),
            "文档资产不是普通文件 {}",
            p.display()
        );
        let real = p.canonicalize()?;
        self.protected.insert(real.clone());
        let len = real.metadata()?.len();
        let h = digest_file(&real)?;
        self.files
            .entry(format!("History/Objects/{h}"))
            .or_insert(real);
        Ok((h, len))
    }
    fn source(&mut self, p: &Path) -> Result<Value> {
        let name = p
            .file_name()
            .and_then(|s| s.to_str())
            .context("源文件无名称")?;
        ensure!(valid_name(name), "不能跨平台还原的源文件名 {name}");
        let m = fs::symlink_metadata(p)?;
        let mut mem = BTreeMap::new();
        if m.is_dir() {
            self.protected.insert(p.canonicalize()?);
            for x in walkdir::WalkDir::new(p).min_depth(1) {
                let e = x?;
                ensure!(!e.file_type().is_symlink(), "源目录含符号链接");
                if e.file_type().is_dir() {
                    continue;
                }
                let tail = e
                    .path()
                    .strip_prefix(p)?
                    .to_str()
                    .context("不能还原的路径名")?
                    .replace(std::path::MAIN_SEPARATOR, "/");
                ensure!(valid_name(&tail), "无效成员名");
                mem.insert(tail, self.file(e.path())?.0);
            }
        } else {
            mem.insert(String::new(), self.file(p)?.0);
        }
        Ok(json!({"name":name,"directory":m.is_dir(),"members":mem}))
    }
}

const COPY_BUFFER_BYTES: usize = 64 * 1024;

#[derive(Serialize)]
struct JsonEnvelope<'a> {
    files: EncodedObjects<'a>,
    schema: &'static str,
}

struct EncodedObjects<'a>(&'a Objects);

impl Serialize for EncodedObjects<'_> {
    fn serialize<S>(&self, serializer: S) -> std::result::Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        // Keep only member names here; encode and release one object per map entry.
        let names: BTreeSet<_> = self.0.files.keys().chain(self.0.bytes.keys()).collect();
        let mut map = serializer.serialize_map(Some(names.len()))?;
        for name in names {
            let encoded = encode_member(self.0, name)
                .map_err(<S::Error as serde::ser::Error>::custom)?;
            map.serialize_entry(name, &encoded)?;
        }
        map.end()
    }
}

fn encode_member(objects: &Objects, name: &str) -> Result<String> {
    if let Some(bytes) = objects.bytes.get(name) {
        // In-memory records replace matching file members, as in the original JSON map.
        // Still validate any shadowed source file before publishing the replacement.
        if let Some(path) = objects.files.get(name) {
            ensure!(
                name == format!("History/Objects/{}", digest_file(path)?),
                "源文件发生变化"
            );
        }
        return Ok(STANDARD.encode(bytes));
    }

    let path = objects.files.get(name).context("缺少文档包成员")?;
    let mut source = File::open(path)?;
    let mut sha = Sha256::new();
    let mut encoded = base64::write::EncoderWriter::new(Vec::new(), &STANDARD);
    let mut buffer = [0; COPY_BUFFER_BYTES];
    loop {
        let count = source.read(&mut buffer)?;
        if count == 0 {
            break;
        }
        sha.update(&buffer[..count]);
        encoded.write_all(&buffer[..count])?;
    }
    ensure!(
        name == format!("History/Objects/{}", hex::encode(sha.finalize())),
        "源文件发生变化"
    );
    String::from_utf8(encoded.finish()?).context("文档成员 Base64 编码无效")
}

fn record_docs(doc: &Value, root: &Path) -> Result<Value> {
    let locator = |path: &str| {
        let p = Path::new(path);
        for (folder, label) in [("ManagedDocuments", "managed:"), ("Media", "media:")] {
            if let Ok(rel) = p.strip_prefix(root.join(folder)) {
                return format!(
                    "{label}{}",
                    rel.to_string_lossy()
                        .replace(std::path::MAIN_SEPARATOR, "/")
                );
            }
        }
        format!("file:{path}")
    };
    let mut out = json!({"id":doc["id"],"title":doc["title"],"format":doc["format"],"pageCount":doc["pageCount"],"file":locator(string(doc,"filePath")?),"mediaInfo":doc["mediaInfo"]});
    for (pointer, name) in [
        ("/originalFilePath", "original"),
        ("/virtualPDF/basePDFPath", "base"),
    ] {
        if let Some(p) = doc.pointer(pointer).and_then(Value::as_str) {
            out[name] = json!(locator(p));
        }
    }
    if let Some(pages) = doc.pointer("/virtualPDF/pages").and_then(Value::as_array) {
        out["occurrences"]=json!(pages.iter().map(|p|json!({"id":p["id"],"documentID":p["documentID"],"pageIndex":p["pageIndex"],"selection":p["sourceSelection"],"sourceOccurrence":p["sourceOccurrenceID"],"recovered":p["recoveredSourceNotes"],"recoveredFolds":p["recoveredFoldIDs"]})).collect::<Vec<_>>());
    }
    Ok(out)
}

pub(in super::super) fn export(
    db: &AexusDatabase,
    id: &str,
    with_docs: bool,
    with_history: bool,
    out: &Path,
) -> Result<()> {
    let (original, mut hist) = db.with_conn(|c| {
        let tx = c.transaction()?;
        let captured = snapshot(&tx, id, with_history)?;
        tx.commit()?;
        Ok(captured)
    })?;
    let mut bundle = original.clone();
    native_geometry(&mut bundle, &original)?;
    let mut objects = Objects {
        bytes: hist.take_indices(),
        files: hist.take_object_files(),
        protected: BTreeSet::new(),
    };
    let mut records = BTreeMap::new();
    let mut assets = BTreeMap::new();
    let mut size = 0u64;
    let mut docs = Vec::new();
    let mut title = None;
    for doc in array(&bundle, "documents")? {
        let d = string(doc, "id")?;
        if d == id {
            title = Some(string(doc, "title")?.to_owned());
        }
        let data = canonical(record_docs(doc, &db.storage_root())?)?;
        size += data.len() as u64;
        records.insert(key("document-ref", d), objects.put(data));
        let mut clean = doc.clone();
        let m = clean.as_object_mut().context("文档数据无效")?;
        for name in [
            "inkLayers",
            "pdfReadingFolds",
            "lastOpenedAt",
            "coverImagePath",
            "mediaPositionMilliseconds",
            "folderID",
        ] {
            m.remove(name);
        }
        clean["currentPage"] = 0.into();
        clean["readingProgress"] = 0.into();
        clean["bookmarks"] = json!([]);
        let mut desc = json!({});
        for (pointer, role) in [
            ("/filePath", "reading"),
            ("/originalFilePath", "original"),
            ("/virtualPDF/basePDFPath", "base"),
        ] {
            if let Some(raw) = doc
                .pointer(pointer)
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
            {
                let path = Path::new(raw);
                if path.exists() {
                    objects.protected.insert(path.canonicalize()?);
                }
                if with_docs {
                    let f = objects.source(path)?;
                    *clean.pointer_mut(pointer).context("文档路径缺失")? = f["name"].clone();
                    desc[role] = f;
                } else if role == "reading" {
                    let fp = fingerprint(path)?;
                    desc["readingFingerprint"] = fp;
                    *clean.pointer_mut(pointer).context("文档路径缺失")? = json!(path
                        .file_name()
                        .and_then(|s| s.to_str())
                        .context("文件名无效")?);
                } else {
                    *clean.pointer_mut(pointer).context("文档路径缺失")? = Value::Null;
                }
            }
        }
        map_dates(&mut clean, |ms| ms / 1000.0 - COCOA_UNIX_EPOCH_SECONDS);
        desc["document"] = clean;
        docs.push(desc);
    }
    let title = title.context("缺少根文档")?;
    for (name, data) in [
        ("format", b"1".to_vec()),
        ("document", canonical(bundle["note"].clone())?),
    ] {
        size += data.len() as u64;
        records.insert(name.into(), objects.put(data));
    }
    let links = &bundle["virtual-links"];
    if !array(links, "pages")?.is_empty() || !array(links, "members")?.is_empty() {
        let data = canonical(links.clone())?;
        size += data.len() as u64;
        records.insert("virtual-links".into(), objects.put(data));
    }
    for (collection, kind) in [
        ("excerpts", "excerpt"),
        ("annotations", "annotation"),
        ("pdfExtendedNotes", "paper"),
    ] {
        for row in array(&bundle, collection)? {
            let mut row = row.clone();
            let label = key(kind, string(&row, "id")?);
            let mut media = |v: &mut Value, key: String| -> Result<()> {
                if let Some(path) = v["imagePath"].as_str().filter(|p| !p.is_empty()) {
                    let p = Path::new(path);
                    let (h, n) = objects.file(p)?;
                    size += n;
                    let ext = p
                        .extension()
                        .and_then(|s| s.to_str())
                        .unwrap_or("")
                        .to_ascii_lowercase();
                    let ext = if ext.len() <= 12 && ext.bytes().all(|b| b.is_ascii_alphanumeric()) {
                        ext
                    } else {
                        String::new()
                    };
                    assets.insert(key.clone(), json!({"hash":h,"fileExtension":ext}));
                    v["imagePath"] = json!(format!("aexus-version-asset:{key}"));
                }
                Ok(())
            };
            if kind == "excerpt" {
                media(&mut row, format!("{label}/image"))?;
            }
            if kind == "paper" {
                if let Some(blocks) = row["blocks"].as_array_mut() {
                    for b in blocks {
                        let k = key("block", string(b, "id")?);
                        media(b, format!("{label}/{k}"))?;
                    }
                }
            }
            let data = canonical(row)?;
            size += data.len() as u64;
            records.insert(label, objects.put(data));
        }
    }
    let owner = json!({"kind":"document","id":id});
    let digest = hash(&canonical(
        json!({"owner":owner,"title":title,"records":records,"assets":assets}),
    )?);
    let info = json!({"id":Uuid::new_v4().to_string().to_uppercase(),"owner":owner,"title":title,"createdAt":Utc::now().timestamp_millis(),"reason":"manual","digest":digest,"recordCount":records.len(),"assetCount":assets.len(),"logicalBytes":size});
    let current = canonical(
        json!({"formatVersion":1,"owner":owner,"versions":[{"info":info,"records":records,"assets":assets}]}),
    )?;
    let mut descriptor = json!({"owner":owner,"documents":docs,"currentIndexHash":hash(&current)});
    if let Some(h) = objects.bytes.get("History/index.json") {
        descriptor["historyIndexHash"] = json!(hash(h));
    }
    if let Some(h) = objects.bytes.get("History/cross-index.json") {
        descriptor["crossHistoryIndexHash"] = json!(hash(h));
    }
    let payload = canonical(descriptor)?;
    objects.bytes.insert("manifest.json".into(),canonical(json!({"schema":DOCUMENT_NOTEBOOK_SCHEMA,"payloadSHA256":hash(&payload)}))?);
    objects.bytes.insert("document.json".into(), payload);
    objects
        .bytes
        .insert("Notebook/current.json".into(), current);
    let parent = out
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    fs::create_dir_all(parent)?;
    let target = parent
        .canonicalize()?
        .join(out.file_name().context("缺少文件名")?);
    ensure!(
        db.db_path.canonicalize().ok().as_ref() != Some(&target)
            && !objects.protected.iter().any(|p| target.starts_with(p)),
        "目标路径与源数据重合"
    );
    let mut temp = tempfile::NamedTempFile::new_in(parent)?;
    if out
        .extension()
        .and_then(|s| s.to_str())
        .is_some_and(|s| s.eq_ignore_ascii_case("json"))
    {
        serde_json::to_writer(
            temp.as_file_mut(),
            &JsonEnvelope {
                files: EncodedObjects(&objects),
                schema: DOCUMENT_NOTEBOOK_SCHEMA,
            },
        )?;
    } else {
        let mut zip = ZipWriter::new(temp.as_file_mut());
        for (k, p) in objects.files {
            if objects.bytes.contains_key(&k) {
                continue;
            }
            zip.start_file(k.as_str(), options())?;
            let mut src = File::open(p)?;
            let mut sha = Sha256::new();
            let mut buf = [0; COPY_BUFFER_BYTES];
            loop {
                let n = src.read(&mut buf)?;
                if n == 0 {
                    break;
                }
                sha.update(&buf[..n]);
                zip.write_all(&buf[..n])?;
            }
            ensure!(
                k == format!("History/Objects/{}", hex::encode(sha.finalize())),
                "源文件在导出期间发生变化"
            );
        }
        for (k, b) in objects.bytes {
            zip.start_file(k, options())?;
            zip.write_all(&b)?;
        }
        zip.finish()?;
    }
    temp.as_file().sync_all()?;
    temp.persist(out)?;
    // HistorySnapshot owns the staged objects until the published file is complete.
    drop(hist);
    Ok(())
}
