use super::{Cell, DatabaseImage};
use anyhow::{anyhow, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};

#[derive(Debug, Serialize, Deserialize, PartialEq, Clone)]
pub(super) struct MediaObject {
    pub(super) hash: String,
    pub(super) extension: String,
}

#[derive(Debug, Clone)]
pub(super) struct CachedMediaEntry {
    pub(super) stamp: String,
    pub(super) hash: String,
    pub(super) extension: String,
    pub(super) bytes: Option<Vec<u8>>,
}

const MEDIA_FIELDS: &[&str] = &["imagePath", "audioPath", "mediaPath"];

fn resolve_media_path(raw: &str, root: &Path) -> PathBuf {
    let path = Path::new(raw);
    if path.is_absolute() {
        path.to_path_buf()
    } else {
        root.join(path)
    }
}

fn clean_extension(path: &Path) -> String {
    path.extension()
        .and_then(|e| e.to_str())
        .filter(|e| e.len() <= 12 && e.chars().all(|c| c.is_ascii_alphanumeric()))
        .unwrap_or("")
        .to_ascii_lowercase()
}

fn file_stamp(path: &Path) -> Result<String> {
    let meta = std::fs::metadata(path)
        .map_err(|err| anyhow!("无法读取版本媒体 {}: {err}", path.display()))?;
    let modified = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| (d.as_secs(), d.subsec_nanos()))
        .unwrap_or((0, 0));
    Ok(format!("{}:{}:{}", meta.len(), modified.0, modified.1))
}

fn map_image_media(
    image: &mut DatabaseImage,
    mut transform: impl FnMut(&str) -> Result<String>,
) -> Result<()> {
    for table in image.tables.values_mut() {
        let Some(i) = table.columns.iter().position(|k| k == "payload_json") else {
            continue;
        };
        for row in &mut table.rows {
            let Some(Cell::Text(raw)) = row.get_mut(i) else {
                continue;
            };
            if !MEDIA_FIELDS
                .iter()
                .any(|key| raw.contains(key))
            {
                continue;
            }
            let mut value: serde_json::Value = serde_json::from_str(raw)?;
            let changed = crate::media_paths::map_paths(
                &mut value, MEDIA_FIELDS, &mut |_, path| transform(path),
            )?;
            if changed {
                *raw = serde_json::to_string(&value)?;
            }
        }
    }
    Ok(())
}

fn media_key(raw: &str) -> String {
    hex::encode(Sha256::digest(raw.as_bytes()))
}

pub(super) fn collect_media_paths(image: &DatabaseImage) -> Result<Vec<String>> {
    let mut seen = BTreeMap::new();
    let mut out = Vec::new();
    for table in image.tables.values() {
        let Some(i) = table.columns.iter().position(|k| k == "payload_json") else {
            continue;
        };
        for row in &table.rows {
            let Some(Cell::Text(raw)) = row.get(i) else {
                continue;
            };
            if !MEDIA_FIELDS.iter().any(|key| raw.contains(key)) {
                continue;
            }
            let mut value: serde_json::Value = serde_json::from_str(raw)?;
            let _ = crate::media_paths::map_paths(&mut value, MEDIA_FIELDS, &mut |_, path| {
                if !path.contains("://") && !path.starts_with("data:") {
                    let key = media_key(path);
                    if let std::collections::btree_map::Entry::Vacant(slot) = seen.entry(key) {
                        slot.insert(());
                        out.push(path.to_owned());
                    }
                }
                Ok(path.to_owned())
            })?;
        }
    }
    Ok(out)
}

pub(super) fn load_file_cache(
    conn: &Connection,
    raw_paths: &[String],
    root: &Path,
) -> Result<HashMap<String, (String, String)>> {
    let mut cache = HashMap::new();
    if raw_paths.is_empty() {
        return Ok(cache);
    }
    let mut stmt = conn.prepare_cached(
        "SELECT c.stamp, c.hash FROM notebook_version_file_cache c
         JOIN notebook_version_objects o ON o.hash = c.hash
         WHERE c.path = ?1",
    )?;
    for raw in raw_paths {
        let path_key = resolve_media_path(raw, root).to_string_lossy().into_owned();
        if cache.contains_key(&path_key) {
            continue;
        }
        if let Some(pair) = stmt
            .query_row([&path_key], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))
            .optional()?
        {
            cache.insert(path_key, pair);
        }
    }
    Ok(cache)
}

/// Hash uncached media files on disk completely outside the SQLite connection lock.
pub(super) fn hash_media_off_lock(
    raw_paths: &[String],
    cached: &HashMap<String, (String, String)>,
    keep_bytes: bool,
    root: &Path,
) -> Result<HashMap<String, CachedMediaEntry>> {
    let mut resolved = HashMap::new();
    for raw in raw_paths {
        let path = resolve_media_path(raw, root);
        let path_key = path.to_string_lossy().into_owned();
        if resolved.contains_key(&path_key) {
            continue;
        }
        let stamp = file_stamp(&path)?;
        let extension = clean_extension(&path);
        if let Some((cached_stamp, cached_hash)) = cached.get(&path_key) {
            if cached_stamp == &stamp {
                resolved.insert(
                    path_key,
                    CachedMediaEntry {
                        stamp,
                        hash: cached_hash.clone(),
                        extension,
                        bytes: None,
                    },
                );
                continue;
            }
        }
        let bytes = std::fs::read(&path)
            .map_err(|err| anyhow!("无法读取版本媒体 {}: {err}", path.display()))?;
        let hash = hex::encode(Sha256::digest(&bytes));
        resolved.insert(
            path_key,
            CachedMediaEntry {
                stamp,
                hash,
                extension,
                bytes: keep_bytes.then_some(bytes),
            },
        );
    }
    Ok(resolved)
}

pub(super) fn apply_hashed_media(
    image: &mut DatabaseImage,
    hashed: &HashMap<String, CachedMediaEntry>,
    root: &Path,
) -> Result<()> {
    let mut assets = BTreeMap::new();
    map_image_media(image, |raw| {
        let key = media_key(raw);
        if assets.contains_key(&key) || raw.contains("://") || raw.starts_with("data:") {
            return Ok(raw.into());
        }
        let path_key = resolve_media_path(raw, root).to_string_lossy().into_owned();
        let entry = hashed
            .get(&path_key)
            .ok_or_else(|| anyhow!("缺少版本媒体校验结果: {path_key}"))?;
        assets.insert(
            key,
            MediaObject {
                hash: entry.hash.clone(),
                extension: entry.extension.clone(),
            },
        );
        Ok(raw.into())
    })?;
    image.media = assets;
    Ok(())
}

pub(super) fn capture_media(
    conn: &Connection,
    image: &mut DatabaseImage,
    save: bool,
    root: &Path,
) -> Result<()> {
    capture_media_with_prehashed(conn, image, save, root, None)
}

pub(super) fn capture_media_with_prehashed(
    conn: &Connection,
    image: &mut DatabaseImage,
    save: bool,
    root: &Path,
    prehashed: Option<&HashMap<String, CachedMediaEntry>>,
) -> Result<()> {
    let mut assets = BTreeMap::new();
    map_image_media(image, |raw| {
        let key = media_key(raw);
        if assets.contains_key(&key) || raw.contains("://") || raw.starts_with("data:") {
            return Ok(raw.into());
        }
        let path = resolve_media_path(raw, root);
        let path_key = path.to_string_lossy().into_owned();
        let stamp = file_stamp(&path)?;
        let extension = clean_extension(&path);

        if let Some(entry) = prehashed.and_then(|map| map.get(&path_key)).filter(|e| e.stamp == stamp) {
            if save {
                if let Some(bytes) = &entry.bytes {
                    conn.execute(
                        "INSERT OR IGNORE INTO notebook_version_objects(hash,bytes) VALUES(?,?)",
                        params![entry.hash, bytes],
                    )?;
                } else {
                    let exists: bool = conn.query_row(
                        "SELECT EXISTS(SELECT 1 FROM notebook_version_objects WHERE hash=?1)",
                        [&entry.hash],
                        |r| r.get(0),
                    )?;
                    if !exists {
                        let bytes = std::fs::read(&path)
                            .map_err(|err| anyhow!("无法读取版本媒体 {}: {err}", path.display()))?;
                        conn.execute(
                            "INSERT OR IGNORE INTO notebook_version_objects(hash,bytes) VALUES(?,?)",
                            params![entry.hash, bytes],
                        )?;
                    }
                }
                conn.execute(
                    "INSERT OR REPLACE INTO notebook_version_file_cache(path,stamp,hash) VALUES(?,?,?)",
                    params![path_key, stamp, entry.hash],
                )?;
            }
            assets.insert(
                key,
                MediaObject {
                    hash: entry.hash.clone(),
                    extension: entry.extension.clone(),
                },
            );
            return Ok(raw.into());
        }

        let cached_hash: Option<String> = conn
            .query_row(
                "SELECT c.hash FROM notebook_version_file_cache c
                 JOIN notebook_version_objects o ON o.hash = c.hash
                 WHERE c.path = ?1 AND c.stamp = ?2",
                params![path_key, stamp],
                |r| r.get(0),
            )
            .optional()?;
        if let Some(hash) = cached_hash {
            assets.insert(key, MediaObject { hash, extension });
            return Ok(raw.into());
        }

        let bytes = std::fs::read(&path)
            .map_err(|err| anyhow!("无法读取版本媒体 {}: {err}", path.display()))?;
        let hash = hex::encode(Sha256::digest(&bytes));
        if save {
            conn.execute(
                "INSERT OR IGNORE INTO notebook_version_objects(hash,bytes) VALUES(?,?)",
                params![hash, bytes],
            )?;
            conn.execute(
                "INSERT OR REPLACE INTO notebook_version_file_cache(path,stamp,hash) VALUES(?,?,?)",
                params![path_key, stamp, hash],
            )?;
        }
        assets.insert(key, MediaObject { hash, extension });
        Ok(raw.into())
    })?;
    image.media = assets;
    Ok(())
}

pub(super) fn restore_media(
    conn: &Connection,
    image: &mut DatabaseImage,
    version_id: &str,
    root: &std::path::Path,
) -> Result<()> {
    use std::io::Write;
    let assets = image.media.clone();
    let mut resolved: BTreeMap<String, String> = BTreeMap::new();
    map_image_media(image, |raw| {
        let key = media_key(raw);
        let Some(asset) = assets.get(&key) else {
            return Ok(raw.to_owned());
        };
        if let Some(path) = resolved.get(&key) {
            return Ok(path.clone());
        }
        let bytes:Vec<u8>=conn.query_row("SELECT o.bytes FROM notebook_version_objects o JOIN notebook_version_refs r ON r.hash=o.hash
            WHERE r.version_id=? AND r.role='media' AND r.name=? AND r.hash=?",params![version_id,key,asset.hash],|r|r.get(0))?;
        anyhow::ensure!(
            hex::encode(Sha256::digest(&bytes)) == asset.hash
                && asset.extension.chars().all(|c| c.is_ascii_alphanumeric()),
            "版本媒体校验失败"
        );
        let original = std::path::Path::new(raw);
        if original.is_absolute() && std::fs::read(original).is_ok_and(|data| data == bytes) {
            return Ok(raw.to_owned());
        }
        let folder = root.join("Media").join("VersionAssets");
        std::fs::create_dir_all(&folder)?;
        let physical = crate::portable_path::canonicalize_portable(&folder)?;
        anyhow::ensure!(
            physical.starts_with(crate::portable_path::canonicalize_portable(root)?),
            "版本媒体位置必须位于资料库内"
        );
        let mut target = folder.join(&asset.hash);
        if !asset.extension.is_empty() {
            target.set_extension(&asset.extension);
        }
        if !target.exists() {
            let mut temp = tempfile::NamedTempFile::new_in(&folder)?;
            temp.write_all(&bytes)?;
            temp.as_file().sync_all()?;
            if let Err(err) = crate::portable_path::persist_noclobber_portable(temp, &target) {
                if err.kind() != std::io::ErrorKind::AlreadyExists {
                    return Err(err.into());
                }
            }
        }
        anyhow::ensure!(
            std::fs::symlink_metadata(&target)?.is_file() && std::fs::read(&target)? == bytes,
            "版本媒体路径碰撞"
        );
        let result = target.to_string_lossy().into_owned();
        resolved.insert(key, result.clone());
        Ok(result)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::{AexusDocument, DocumentFormat, Excerpt, StudySet};
    use crate::versions::{current_version_digest, save_study_version};
    use crate::AexusDatabase;

    #[test]
    fn version_file_cache_populates_and_reuses_hashed_media() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let db = AexusDatabase::open(dir.path().join("library.sqlite"))?;
        let media_path = db.media_dir().join("clip.png");
        std::fs::create_dir_all(db.media_dir())?;
        std::fs::write(&media_path, b"fake-png-bytes-v1")?;

        let doc = AexusDocument::new("doc", "doc.pdf", DocumentFormat::Pdf, 1, 0);
        db.upsert_document(&doc)?;
        let study = StudySet::new("study", vec![doc.id.clone()]);
        db.upsert_study_set(&study)?;
        let mut excerpt = Excerpt::new(&study.id, &doc.id, 0, "Media excerpt", 0);
        excerpt.image_path = Some(media_path.to_string_lossy().into_owned());
        db.upsert_excerpt(&excerpt)?;

        let saved = save_study_version(&db, &study.id, "manual", "v1")?;
        let cached_count: i64 = db.with_conn(|conn| {
            Ok(conn.query_row(
                "SELECT COUNT(*) FROM notebook_version_file_cache",
                [],
                |r| r.get(0),
            )?)
        })?;
        assert_eq!(cached_count, 1);

        let d1 = current_version_digest(&db, "study", &study.id)?;
        assert_eq!(d1, saved.digest);

        // Mutating the file changes its stamp (length) and invalidates the cached hash.
        std::fs::write(&media_path, b"fake-png-bytes-v2-longer")?;
        let d2 = current_version_digest(&db, "study", &study.id)?;
        assert_ne!(d1, d2);
        Ok(())
    }
}

