use crate::db::AexusDatabase;
use anyhow::{anyhow, Context, Result};
use chrono::Utc;
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use uuid::Uuid;
use walkdir::WalkDir;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum LibraryBackupMode {
    Full,
    StudyDocuments,
    NotesOnly,
    NotesAndHistory,
}

impl LibraryBackupMode {
    pub fn from_str_opt(s: &str) -> Option<Self> {
        match s.trim().to_ascii_lowercase().replace(['-', '_'], "").as_str() {
            "full" => Some(Self::Full),
            "studydocuments" | "studydocs" => Some(Self::StudyDocuments),
            "notesonly" => Some(Self::NotesOnly),
            "notesandhistory" => Some(Self::NotesAndHistory),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BackupEntry {
    pub path: String,
    pub kind: String,
    pub size: u64,
    pub sha256: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BackupManifest {
    pub schema: String,
    pub format_version: u32,
    pub snapshot_id: String,
    pub mode: LibraryBackupMode,
    pub created_at: String,
    pub created_at_microseconds: i64,
    pub counts: HashMap<String, usize>,
    pub entries: Vec<BackupEntry>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BackupScheduleConfig {
    pub folder: String,
    pub frequency: String, // "manual" | "hourly" | "6h" | "12h" | "daily" | "weekly"
    pub mode: LibraryBackupMode,
    pub last_backup_at: Option<String>,
    pub last_backup_path: Option<String>,
}

/// Exports a standards-compliant `.aexusbackup` bundle directory (100% compatible with v3 macOS/Windows).
pub fn export_library_backup(
    db: &AexusDatabase,
    mode: LibraryBackupMode,
    out_bundle_path: &Path,
) -> Result<BackupManifest> {
    let final_path = if out_bundle_path
        .extension()
        .and_then(|s| s.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case("aexusbackup"))
    {
        out_bundle_path.to_path_buf()
    } else {
        out_bundle_path.with_extension("aexusbackup")
    };

    if final_path.exists() {
        std::fs::remove_dir_all(&final_path).ok();
    }
    let lib_dir = final_path.join("Library");
    std::fs::create_dir_all(&lib_dir)?;

    // Online SQLite backup snapshot
    let dst_sqlite = lib_dir.join("library.sqlite");
    db.with_conn(|src_conn| {
        let mut dst_conn = Connection::open(&dst_sqlite)?;
        {
            let backup = rusqlite::backup::Backup::new(src_conn, &mut dst_conn)?;
            backup.run_to_completion(256, std::time::Duration::from_millis(2), None)?;
        }
        dst_conn.execute_batch("PRAGMA journal_mode = DELETE; VACUUM;")?;
        Ok(())
    })?;

    // Copy Media and ManagedDocuments according to mode
    let src_root = db.storage_root();
    let media_src = src_root.join("Media");
    if media_src.is_dir() {
        copy_tree(&media_src, &lib_dir.join("Media"))?;
    }
    if matches!(mode, LibraryBackupMode::Full | LibraryBackupMode::StudyDocuments) {
        let docs_src = src_root.join("ManagedDocuments");
        if docs_src.is_dir() {
            copy_tree(&docs_src, &lib_dir.join("ManagedDocuments"))?;
        }
    }

    // Rewrite absolute paths inside snapshot sqlite to portable `aexus-library:/` locators
    rewrite_snapshot_paths(&dst_sqlite, &src_root, true)?;

    // Build entry checksums
    let mut entries = Vec::new();
    for entry in WalkDir::new(&lib_dir).sort_by_file_name() {
        let entry = entry?;
        if entry.file_type().is_file() {
            let rel = entry
                .path()
                .strip_prefix(&final_path)?
                .to_string_lossy()
                .replace('\\', "/");
            let bytes = std::fs::read(entry.path())?;
            entries.push(BackupEntry {
                path: rel,
                kind: "file".to_string(),
                size: bytes.len() as u64,
                sha256: hex::encode(Sha256::digest(&bytes)),
            });
        }
    }

    let stats = db.library_stats()?;
    let mut counts = HashMap::new();
    counts.insert("documents".to_string(), stats.document_count);
    counts.insert("studySets".to_string(), stats.study_set_count);
    counts.insert("excerpts".to_string(), stats.excerpt_count);
    counts.insert("flashcards".to_string(), stats.flashcard_count);
    counts.insert("versions".to_string(), stats.version_count);

    let now = Utc::now();
    let manifest = BackupManifest {
        schema: "com.aexus.reader.library-backup".to_string(),
        format_version: 1,
        snapshot_id: Uuid::new_v4().to_string().to_uppercase(),
        mode,
        created_at: now.to_rfc3339(),
        created_at_microseconds: now.timestamp_micros(),
        counts,
        entries,
    };

    let manifest_bytes = serde_json::to_vec_pretty(&manifest)?;
    let manifest_sha = format!("{}\n", hex::encode(Sha256::digest(&manifest_bytes)));
    std::fs::write(final_path.join("manifest.json"), &manifest_bytes)?;
    std::fs::write(final_path.join("manifest.sha256"), &manifest_sha)?;

    Ok(manifest)
}

/// Validates every file's SHA-256 checksum inside a `.aexusbackup` bundle.
pub fn inspect_library_backup(bundle_path: &Path) -> Result<BackupManifest> {
    let manifest_path = bundle_path.join("manifest.json");
    let sha_path = bundle_path.join("manifest.sha256");
    let manifest_bytes = std::fs::read(&manifest_path)
        .with_context(|| format!("read {}", manifest_path.display()))?;
    if sha_path.is_file() {
        let expected = std::fs::read_to_string(&sha_path)?.trim().to_string();
        let actual = hex::encode(Sha256::digest(&manifest_bytes));
        if expected != actual {
            return Err(anyhow!(
                "manifest.sha256 mismatch (expected {expected}, got {actual})"
            ));
        }
    }
    let manifest: BackupManifest = serde_json::from_slice(&manifest_bytes)?;
    for e in &manifest.entries {
        let p = bundle_path.join(&e.path);
        if !p.is_file() {
            return Err(anyhow!("backup entry missing: {}", e.path));
        }
        let bytes = std::fs::read(&p)?;
        let actual = hex::encode(Sha256::digest(&bytes));
        if actual != e.sha256 {
            return Err(anyhow!("checksum mismatch for {}", e.path));
        }
    }
    Ok(manifest)
}

/// Restores a verified `.aexusbackup` into a brand-new standalone library directory.
pub fn restore_backup_to_directory(bundle_path: &Path, target_dir: &Path) -> Result<PathBuf> {
    let _manifest = inspect_library_backup(bundle_path)?;
    std::fs::create_dir_all(target_dir)?;
    let lib_src = bundle_path.join("Library");
    let dst_db = target_dir.join("reader.sqlite");
    std::fs::copy(lib_src.join("library.sqlite"), &dst_db)?;
    if lib_src.join("Media").is_dir() {
        copy_tree(&lib_src.join("Media"), &target_dir.join("Media"))?;
    }
    if lib_src.join("ManagedDocuments").is_dir() {
        copy_tree(
            &lib_src.join("ManagedDocuments"),
            &target_dir.join("ManagedDocuments"),
        )?;
    }
    rewrite_snapshot_paths(&dst_db, target_dir, false)?;
    Ok(dst_db)
}

/// Lists `.aexusbackup` packages in a backup folder sorted newest-first.
pub fn list_backup_history(folder: &Path) -> Result<Vec<(PathBuf, BackupManifest)>> {
    if !folder.is_dir() {
        return Ok(Vec::new());
    }
    let mut items = Vec::new();
    for entry in std::fs::read_dir(folder)? {
        let entry = entry?;
        let p = entry.path();
        if p.is_dir()
            && p.extension()
                .and_then(|s| s.to_str())
                .is_some_and(|e| e.eq_ignore_ascii_case("aexusbackup"))
        {
            if let Ok(m) = inspect_library_backup(&p) {
                items.push((p, m));
            }
        }
    }
    items.sort_by(|a, b| b.1.created_at_microseconds.cmp(&a.1.created_at_microseconds));
    Ok(items)
}

pub fn load_backup_schedule(db: &AexusDatabase) -> Result<BackupScheduleConfig> {
    let default_dir = db.storage_root().join("Backups");
    if let Some(raw) = db.get_kv("backup.schedule.v1")? {
        if let Ok(cfg) = serde_json::from_str::<BackupScheduleConfig>(&raw) {
            return Ok(cfg);
        }
    }
    Ok(BackupScheduleConfig {
        folder: default_dir.to_string_lossy().to_string(),
        frequency: "daily".to_string(),
        mode: LibraryBackupMode::Full,
        last_backup_at: None,
        last_backup_path: None,
    })
}

pub fn save_backup_schedule(db: &AexusDatabase, cfg: &BackupScheduleConfig) -> Result<()> {
    db.set_kv("backup.schedule.v1", &serde_json::to_string(cfg)?)
}

fn copy_tree(src: &Path, dst: &Path) -> Result<()> {
    std::fs::create_dir_all(dst)?;
    for entry in WalkDir::new(src) {
        let entry = entry?;
        let rel = entry.path().strip_prefix(src)?;
        let target = dst.join(rel);
        if entry.file_type().is_dir() {
            std::fs::create_dir_all(&target)?;
        } else if entry.file_type().is_file() {
            if let Some(parent) = target.parent() {
                std::fs::create_dir_all(parent)?;
            }
            std::fs::copy(entry.path(), &target)?;
        }
    }
    Ok(())
}

fn rewrite_snapshot_paths(sqlite_path: &Path, root: &Path, to_portable: bool) -> Result<()> {
    let conn = Connection::open(sqlite_path)?;
    let root_str = root.to_string_lossy().replace('\\', "/");
    let root_prefix = if root_str.ends_with('/') {
        root_str
    } else {
        format!("{root_str}/")
    };
    let (from_prefix, to_prefix) = if to_portable {
        (root_prefix.as_str(), "aexus-library:/")
    } else {
        ("aexus-library:/", root_prefix.as_str())
    };

    let mut stmt = conn.prepare("SELECT id, file_path, payload_json FROM documents")?;
    let rows: Vec<(String, String, String)> = stmt
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
        .collect::<rusqlite::Result<_>>()?;
    drop(stmt);

    for (id, fp, payload) in rows {
        let norm_fp = fp.replace('\\', "/");
        let new_fp = norm_fp.replace(from_prefix, to_prefix);
        let new_payload = payload.replace(from_prefix, to_prefix);
        conn.execute(
            "UPDATE documents SET file_path = ?1, payload_json = ?2 WHERE id = ?3",
            rusqlite::params![new_fp, new_payload, id],
        )?;
    }
    Ok(())
}
