use super::super::manifest::{array, digest_file, hash, string, valid_name};
use anyhow::{anyhow, ensure, Context, Result};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

pub(in super::super) fn fingerprint(path: &Path) -> Result<Value> {
    let meta = fs::symlink_metadata(path)?;
    ensure!(!meta.file_type().is_symlink(), "源文件为符号链接");
    if meta.is_file() {
        return Ok(json!({"size":meta.len(),"sha256":digest_file(path)?}));
    }
    ensure!(meta.is_dir(), "源文件类型无效");
    let mut members = BTreeMap::new();
    let mut size = 0u64;
    for entry in walkdir::WalkDir::new(path).min_depth(1) {
        let e = entry?;
        ensure!(!e.file_type().is_symlink(), "文档包含外部链接");
        if e.file_type().is_dir() {
            continue;
        }
        ensure!(e.file_type().is_file(), "未知文档包成员");
        let key = e
            .path()
            .strip_prefix(path)?
            .to_str()
            .context("无法交换非 UTF-8 路径")?
            .replace(std::path::MAIN_SEPARATOR, "/");
        ensure!(valid_name(&key), "无效的文档成员路径");
        size = size
            .checked_add(e.metadata()?.len())
            .context("源文档过大")?;
        members.insert(key, digest_file(e.path())?);
    }
    Ok(json!({"size":size,"sha256":hash(&serde_json::to_vec(&members)?),"directory":true}))
}

pub(in super::super) fn resolve_references(
    conn: &Connection,
    bundle: &Value,
    manifest: &Value,
) -> Result<BTreeMap<String, String>> {
    let mut wanted = BTreeMap::<String, (String, String, Value)>::new();
    if let Some(refs) = manifest["crossSourceReferences"].as_object() {
        for (name, desc) in refs {
            ensure!(
                valid_name(name) && name.starts_with("SourceRefs/"),
                "无效的原文引用"
            );
            wanted.insert(
                name.clone(),
                (
                    string(desc, "kind")?.into(),
                    string(desc, "format")?.into(),
                    desc["fingerprint"].clone(),
                ),
            );
        }
    }
    for doc in array(bundle, "documents")? {
        let id = string(doc, "id")?;
        if let Some(sig) = manifest["readingFingerprints"].get(id) {
            let name = string(doc, "filePath")?;
            wanted.entry(name.into()).or_insert_with(|| {
                (
                    "reading".into(),
                    doc["format"].as_str().unwrap_or("").into(),
                    sig.clone(),
                )
            });
        }
    }
    let mut found = BTreeMap::new();
    if wanted.is_empty() {
        return Ok(found);
    }
    let candidates: Vec<Value> = crate::db::query_payloads(conn,
        "SELECT payload_json FROM documents ORDER BY is_trashed,id", [])?;
    let mut cache = BTreeMap::<PathBuf, Value>::new();
    for (name, (role, format, signature)) in wanted {
        let hash = string(&signature, "sha256")?;
        ensure!(
            hash.len() == 64 && hash.bytes().all(|b| b.is_ascii_hexdigit()),
            "源文件指纹无效"
        );
        let len = signature["size"].as_u64().context("源文件指纹大小无效")?;
        for doc in &candidates {
            if doc["format"] != format {
                continue;
            }
            let keys = match role.as_str() {
                "reading" => ["/filePath", "/originalFilePath"],
                "original" => ["/originalFilePath", "/filePath"],
                "base" => ["/virtualPDF/basePDFPath", "/filePath"],
                _ => return Err(anyhow!("未知源文件角色")),
            };
            for key in keys {
                let Some(raw) = doc.pointer(key).and_then(Value::as_str) else {
                    continue;
                };
                let path = Path::new(raw);
                if !cache.contains_key(path) {
                    let Ok(m) = fs::symlink_metadata(path) else {
                        continue;
                    };
                    if m.is_file() && m.len() != len {
                        continue;
                    }
                    if let Ok(fp) = fingerprint(path) {
                        cache.insert(path.to_owned(), fp);
                    }
                }
                if cache.get(path) == Some(&signature) {
                    found.insert(name.clone(), raw.into());
                    break;
                }
            }
            if found.contains_key(&name) {
                break;
            }
        }
        ensure!(
            found.contains_key(&name),
            "资料库找不到匹配指纹的源文件，请先导入原文或选择含源文件的包"
        );
    }
    Ok(found)
}
