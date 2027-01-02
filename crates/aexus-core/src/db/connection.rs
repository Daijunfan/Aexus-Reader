use super::{geometry, relocate, topic_index, AexusDatabase};
use anyhow::{anyhow, Context, Result};
use rusqlite::Connection;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Duration;

const DATABASE_DIRECTORY: &str = "AexusReader";
const DATABASE_FILE_NAME: &str = "reader.sqlite";
const MANAGED_DOCUMENTS_DIRECTORY: &str = "ManagedDocuments";
const MEDIA_DIRECTORY: &str = "Media";
// Bound waits for another process's SQLite writer reservation.
const BUSY_TIMEOUT: Duration = Duration::from_secs(5);

impl AexusDatabase {
    pub fn default_db_path() -> PathBuf {
        if let Ok(env_path) = std::env::var("AEXUS_READER_DB") {
            if !env_path.trim().is_empty() {
                return PathBuf::from(env_path);
            }
        }
        let base = dirs::data_dir()
            .or_else(dirs::home_dir)
            .unwrap_or_else(|| PathBuf::from("."));
        base.join(DATABASE_DIRECTORY).join(DATABASE_FILE_NAME)
    }

    pub fn open(path: impl AsRef<Path>) -> Result<Self> {
        let db_path = std::path::absolute(path.as_ref())?;
        if let Some(parent) = db_path.parent() {
            std::fs::create_dir_all(parent)
                .with_context(|| format!("create database directory {}", parent.display()))?;
            std::fs::create_dir_all(parent.join(MANAGED_DOCUMENTS_DIRECTORY))?;
            std::fs::create_dir_all(parent.join(MEDIA_DIRECTORY))?;
        }
        let conn = Connection::open(&db_path)
            .with_context(|| format!("open sqlite database {}", db_path.display()))?;
        conn.busy_timeout(BUSY_TIMEOUT)?;
        let db = Self {
            db_path,
            conn: Mutex::new(conn),
        };
        db.init_schema()?;
        db.prepare_native_library()?;
        db.with_transaction(|conn| super::attached_notebooks::repair(conn, None))?;
        topic_index::prepare(&db)?;
        db.with_transaction(super::search_index::migrate_cjk_latin_boundaries)?;
        relocate::prepare(&db)?;
        db.repair_showcase_epub_title()?;
        geometry::prepare_native_geometry(&db)?;
        Ok(db)
    }

    pub fn open_in_memory() -> Result<Self> {
        let conn = Connection::open_in_memory()?;
        let db = Self {
            db_path: PathBuf::from(":memory:"),
            conn: Mutex::new(conn),
        };
        db.init_schema()?;
        Ok(db)
    }

    pub(crate) fn normalize_pending_geometry(&self) -> Result<()> {
        geometry::prepare_native_geometry(self)
    }

    pub fn storage_root(&self) -> PathBuf {
        self.db_path
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| PathBuf::from("."))
    }

    pub fn managed_documents_dir(&self) -> PathBuf {
        self.storage_root().join(MANAGED_DOCUMENTS_DIRECTORY)
    }

    pub fn media_dir(&self) -> PathBuf {
        self.storage_root().join(MEDIA_DIRECTORY)
    }

    pub fn with_conn<T>(&self, f: impl FnOnce(&mut Connection) -> Result<T>) -> Result<T> {
        let mut guard = self.conn.lock().map_err(|_| anyhow!("database mutex poisoned"))?;
        f(&mut guard)
    }

    /// Execute one atomic library operation with an IMMEDIATE writer reservation. Use the supplied connection throughout.
    pub fn with_transaction<T>(&self, f: impl FnOnce(&Connection) -> Result<T>) -> Result<T> {
        self.with_conn(|conn| {
            let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            let value = f(&tx)?;
            tx.commit()?;
            Ok(value)
        })
    }
}
