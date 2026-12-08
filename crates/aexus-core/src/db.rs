use crate::models::*;
use crate::search::parse_structured_query;
use aexus_mind::Workbook;
use aexus_review::{FSRSv5Scheduler, Flashcard, FlashcardState, ReviewAlgorithm, ReviewLog, ReviewRating};
use anyhow::{anyhow, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

/// Cross-platform SQLite WAL + FTS5 storage engine, 100% schema-compatible with Aexus Reader v3 `reader.sqlite`.
pub struct AexusDatabase {
    pub db_path: PathBuf,
    conn: Mutex<Connection>,
}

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
        base.join("AexusReader").join("reader.sqlite")
    }

    pub fn open(path: impl AsRef<Path>) -> Result<Self> {
        let db_path = path.as_ref().to_path_buf();
        if let Some(parent) = db_path.parent() {
            std::fs::create_dir_all(parent)
                .with_context(|| format!("create database directory {}", parent.display()))?;
            std::fs::create_dir_all(parent.join("ManagedDocuments"))?;
            std::fs::create_dir_all(parent.join("Media"))?;
        }
        let conn = Connection::open(&db_path)
            .with_context(|| format!("open sqlite database {}", db_path.display()))?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        let db = Self {
            db_path,
            conn: Mutex::new(conn),
        };
        db.init_schema()?;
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

    pub fn storage_root(&self) -> PathBuf {
        self.db_path
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_else(|| PathBuf::from("."))
    }

    pub fn managed_documents_dir(&self) -> PathBuf {
        self.storage_root().join("ManagedDocuments")
    }

    pub fn media_dir(&self) -> PathBuf {
        self.storage_root().join("Media")
    }

    pub fn with_conn<T>(&self, f: impl FnOnce(&mut Connection) -> Result<T>) -> Result<T> {
        let mut guard = self.conn.lock().map_err(|_| anyhow!("database mutex poisoned"))?;
        f(&mut guard)
    }

    fn init_schema(&self) -> Result<()> {
        self.with_conn(|conn| {
            conn.execute_batch(
                "
                PRAGMA journal_mode = WAL;
                PRAGMA synchronous = NORMAL;
                PRAGMA temp_store = MEMORY;
                PRAGMA mmap_size = 67108864;
                PRAGMA cache_size = -16384;
                PRAGMA foreign_keys = ON;

                CREATE TABLE IF NOT EXISTS folders (
                    id TEXT PRIMARY KEY,
                    parent_id TEXT,
                    name TEXT NOT NULL,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    payload_json TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS documents (
                    id TEXT PRIMARY KEY,
                    folder_id TEXT,
                    title TEXT NOT NULL,
                    file_path TEXT NOT NULL,
                    format TEXT NOT NULL,
                    is_trashed INTEGER NOT NULL DEFAULT 0,
                    updated_at REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_documents_trashed_updated ON documents(is_trashed, updated_at DESC);

                CREATE TABLE IF NOT EXISTS document_pages (
                    document_id TEXT NOT NULL,
                    page_index INTEGER NOT NULL,
                    raw_text TEXT NOT NULL DEFAULT '',
                    ocr_text TEXT NOT NULL DEFAULT '',
                    PRIMARY KEY (document_id, page_index)
                );

                CREATE TABLE IF NOT EXISTS study_sets (
                    id TEXT PRIMARY KEY,
                    folder_id TEXT,
                    title TEXT NOT NULL,
                    is_trashed INTEGER NOT NULL DEFAULT 0,
                    updated_at REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_studysets_trashed_updated ON study_sets(is_trashed, updated_at DESC);

                CREATE TABLE IF NOT EXISTS study_mind_maps (
                    study_set_id TEXT PRIMARY KEY,
                    revision INTEGER NOT NULL,
                    payload_json TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS excerpts (
                    id TEXT PRIMARY KEY,
                    study_set_id TEXT NOT NULL,
                    document_id TEXT NOT NULL,
                    page_index INTEGER NOT NULL,
                    color_index INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_excerpts_studyset ON excerpts(study_set_id);
                CREATE INDEX IF NOT EXISTS idx_excerpts_doc_page ON excerpts(document_id, page_index);
                CREATE INDEX IF NOT EXISTS idx_excerpts_document_owned
                    ON excerpts(document_id, page_index, created_at, id) WHERE study_set_id = '';

                CREATE TABLE IF NOT EXISTS virtual_excerpt_pages (
                    study_set_id TEXT NOT NULL,
                    source_doc TEXT NOT NULL,
                    source_page INTEGER NOT NULL,
                    destination_doc TEXT NOT NULL,
                    destination_page INTEGER NOT NULL,
                    occurrence_id TEXT NOT NULL,
                    filters_json TEXT NOT NULL,
                    PRIMARY KEY(study_set_id, destination_doc, occurrence_id)
                );

                CREATE TABLE IF NOT EXISTS virtual_excerpt_members (
                    excerpt_id TEXT PRIMARY KEY,
                    group_id TEXT NOT NULL,
                    study_set_id TEXT NOT NULL,
                    document_id TEXT NOT NULL,
                    page_index INTEGER NOT NULL,
                    is_origin INTEGER NOT NULL,
                    linked_node_id TEXT NOT NULL DEFAULT ''
                );

                CREATE TABLE IF NOT EXISTS page_annotations (
                    id TEXT PRIMARY KEY,
                    study_set_id TEXT NOT NULL,
                    document_id TEXT NOT NULL,
                    page_index INTEGER NOT NULL,
                    created_at REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_annotations_doc_page ON page_annotations(study_set_id, document_id, page_index);

                CREATE TABLE IF NOT EXISTS pdf_extended_notes (
                    id TEXT PRIMARY KEY,
                    document_id TEXT NOT NULL,
                    study_set_id TEXT NOT NULL,
                    page_index INTEGER NOT NULL,
                    revision INTEGER NOT NULL,
                    payload_json TEXT
                );
                CREATE INDEX IF NOT EXISTS pdf_extended_notes_owner ON pdf_extended_notes(study_set_id, document_id, page_index);

                CREATE TABLE IF NOT EXISTS mindmap_nodes (
                    id TEXT PRIMARY KEY,
                    study_set_id TEXT NOT NULL,
                    parent_id TEXT,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    x REAL NOT NULL DEFAULT 0,
                    y REAL NOT NULL DEFAULT 0,
                    width REAL NOT NULL DEFAULT 236,
                    height REAL NOT NULL DEFAULT 92,
                    updated_at REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_nodes_studyset ON mindmap_nodes(study_set_id, sort_order);

                CREATE TABLE IF NOT EXISTS mindmap_frames (
                    id TEXT PRIMARY KEY,
                    study_set_id TEXT NOT NULL,
                    payload_json TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS cross_links (
                    id TEXT PRIMARY KEY,
                    study_set_id TEXT NOT NULL,
                    source_node_id TEXT NOT NULL,
                    target_node_id TEXT NOT NULL,
                    payload_json TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS flashcards (
                    id TEXT PRIMARY KEY,
                    study_set_id TEXT NOT NULL,
                    deck_name TEXT NOT NULL,
                    due_at REAL NOT NULL,
                    state INTEGER NOT NULL DEFAULT 0,
                    payload_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_flashcards_due ON flashcards(study_set_id, due_at);

                CREATE TABLE IF NOT EXISTS review_logs (
                    id TEXT PRIMARY KEY,
                    card_id TEXT NOT NULL,
                    study_set_id TEXT NOT NULL,
                    reviewed_at REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_review_logs_date ON review_logs(reviewed_at);

                CREATE TABLE IF NOT EXISTS app_kv (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS notebook_versions (
                    id TEXT PRIMARY KEY,
                    owner_kind TEXT NOT NULL,
                    owner_id TEXT NOT NULL,
                    created_at_us INTEGER NOT NULL,
                    info_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_notebook_versions_owner
                    ON notebook_versions(owner_kind, owner_id, created_at_us DESC);

                CREATE TABLE IF NOT EXISTS notebook_version_objects (
                    hash TEXT PRIMARY KEY,
                    bytes BLOB NOT NULL
                );

                CREATE TABLE IF NOT EXISTS notebook_version_refs (
                    version_id TEXT NOT NULL REFERENCES notebook_versions(id) ON DELETE CASCADE,
                    role TEXT NOT NULL,
                    name TEXT NOT NULL,
                    hash TEXT NOT NULL REFERENCES notebook_version_objects(hash),
                    extension TEXT NOT NULL DEFAULT '',
                    PRIMARY KEY(version_id, role, name)
                );

                CREATE TABLE IF NOT EXISTS notebook_version_file_cache (
                    path TEXT PRIMARY KEY,
                    stamp TEXT NOT NULL,
                    hash TEXT NOT NULL REFERENCES notebook_version_objects(hash) ON DELETE CASCADE
                );

                CREATE VIRTUAL TABLE IF NOT EXISTS aexus_fts USING fts5(
                    entity_kind,
                    entity_id,
                    study_set_id,
                    document_id,
                    page_index UNINDEXED,
                    title,
                    body,
                    tags,
                    tokenize='unicode61'
                );
                ",
            )?;
            Ok(())
        })
    }

    // ---- App KV / Settings ----

    pub fn get_kv(&self, key: &str) -> Result<Option<String>> {
        self.with_conn(|conn| {
            Ok(conn
                .query_row(
                    "SELECT value FROM app_kv WHERE key = ?1",
                    params![key],
                    |row| row.get(0),
                )
                .optional()?)
        })
    }

    pub fn set_kv(&self, key: &str, value: &str) -> Result<()> {
        self.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO app_kv (key, value) VALUES (?1, ?2)",
                params![key, value],
            )?;
            Ok(())
        })
    }

    pub fn delete_kv(&self, key: &str) -> Result<()> {
        self.with_conn(|conn| {
            conn.execute("DELETE FROM app_kv WHERE key = ?1", params![key])?;
            Ok(())
        })
    }

    pub fn list_all_kv(&self) -> Result<HashMap<String, String>> {
        self.with_conn(|conn| {
            let mut stmt = conn.prepare("SELECT key, value FROM app_kv ORDER BY key")?;
            let rows = stmt.query_map([], |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)))?;
            let mut map = HashMap::new();
            for r in rows {
                let (k, v) = r?;
                map.insert(k, v);
            }
            Ok(map)
        })
    }

    // ---- Folders ----

    pub fn upsert_folder(&self, folder: &CategoryFolder) -> Result<()> {
        let json = serde_json::to_string(folder)?;
        self.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO folders (id, parent_id, name, sort_order, payload_json) VALUES (?1, ?2, ?3, ?4, ?5)",
                params![folder.id, folder.parent_id, folder.name, folder.sort_order, json],
            )?;
            Ok(())
        })
    }

    pub fn list_folders(&self) -> Result<Vec<CategoryFolder>> {
        self.with_conn(|conn| {
            let mut stmt =
                conn.prepare("SELECT payload_json FROM folders ORDER BY sort_order ASC, name ASC")?;
            let rows = stmt.query_map([], |row| row.get::<_, String>(0))?;
            let mut out = Vec::new();
            for r in rows {
                if let Ok(f) = serde_json::from_str::<CategoryFolder>(&r?) {
                    out.push(f);
                }
            }
            Ok(out)
        })
    }

    pub fn delete_folder(&self, folder_id: &str) -> Result<()> {
        self.with_conn(|conn| {
            conn.execute("DELETE FROM folders WHERE id = ?1", params![folder_id])?;
            conn.execute(
                "UPDATE documents SET folder_id = NULL WHERE folder_id = ?1",
                params![folder_id],
            )?;
            conn.execute(
                "UPDATE study_sets SET folder_id = NULL WHERE folder_id = ?1",
                params![folder_id],
            )?;
            Ok(())
        })
    }

    // ---- Documents ----

    pub fn upsert_document(&self, doc: &AexusDocument) -> Result<()> {
        let json = serde_json::to_string(doc)?;
        self.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO documents (id, folder_id, title, file_path, format, is_trashed, updated_at, payload_json)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
                params![
                    doc.id,
                    doc.folder_id,
                    doc.title,
                    doc.file_path,
                    doc.format.as_str(),
                    if doc.is_trashed { 1 } else { 0 },
                    doc.updated_at,
                    json
                ],
            )?;
            Ok(())
        })
    }

    pub fn get_document(&self, id: &str) -> Result<Option<AexusDocument>> {
        self.with_conn(|conn| {
            let raw: Option<String> = conn
                .query_row(
                    "SELECT payload_json FROM documents WHERE id = ?1",
                    params![id],
                    |row| row.get(0),
                )
                .optional()?;
            match raw {
                Some(s) => Ok(Some(serde_json::from_str(&s)?)),
                None => Ok(None),
            }
        })
    }

    pub fn list_documents(&self, include_trashed: bool) -> Result<Vec<AexusDocument>> {
        self.with_conn(|conn| {
            let sql = if include_trashed {
                "SELECT payload_json FROM documents ORDER BY updated_at DESC"
            } else {
                "SELECT payload_json FROM documents WHERE is_trashed = 0 ORDER BY updated_at DESC"
            };
            let mut stmt = conn.prepare(sql)?;
            let rows = stmt.query_map([], |row| row.get::<_, String>(0))?;
            let mut out = Vec::new();
            for r in rows {
                if let Ok(d) = serde_json::from_str::<AexusDocument>(&r?) {
                    out.push(d);
                }
            }
            Ok(out)
        })
    }

    pub fn delete_document_permanently(&self, id: &str) -> Result<()> {
        // Only remove managed copies inside ManagedDocuments — never touch original user files.
        if let Some(doc) = self.get_document(id)? {
            let managed_root = self.managed_documents_dir();
            let file_p = PathBuf::from(&doc.file_path);
            if file_p.starts_with(&managed_root) {
                let _ = std::fs::remove_file(&file_p);
                if let Some(parent) = file_p.parent() {
                    if parent != managed_root && parent.starts_with(&managed_root) {
                        let _ = std::fs::remove_dir_all(parent);
                    }
                }
            }
        }
        self.with_conn(|conn| {
            conn.execute("DELETE FROM documents WHERE id = ?1", params![id])?;
            conn.execute("DELETE FROM document_pages WHERE document_id = ?1", params![id])?;
            conn.execute("DELETE FROM excerpts WHERE document_id = ?1", params![id])?;
            conn.execute("DELETE FROM page_annotations WHERE document_id = ?1", params![id])?;
            conn.execute("DELETE FROM pdf_extended_notes WHERE document_id = ?1", params![id])?;
            conn.execute("DELETE FROM aexus_fts WHERE document_id = ?1", params![id])?;
            Ok(())
        })
    }

    // ---- Document Pages & FTS5 ----

    pub fn upsert_document_page(
        &self,
        document_id: &str,
        page_index: i32,
        title: &str,
        raw_text: &str,
        ocr_text: &str,
    ) -> Result<()> {
        self.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO document_pages (document_id, page_index, raw_text, ocr_text)
                 VALUES (?1, ?2, ?3, ?4)",
                params![document_id, page_index, raw_text, ocr_text],
            )?;
            let entity_id = format!("{document_id}:p{page_index}");
            conn.execute(
                "DELETE FROM aexus_fts WHERE entity_kind = 'documentPage' AND entity_id = ?1",
                params![entity_id],
            )?;
            let combined = format!("{raw_text}\n{ocr_text}");
            if !combined.trim().is_empty() {
                conn.execute(
                    "INSERT INTO aexus_fts (entity_kind, entity_id, study_set_id, document_id, page_index, title, body, tags)
                     VALUES ('documentPage', ?1, '', ?2, ?3, ?4, ?5, '')",
                    params![entity_id, document_id, page_index, title, combined],
                )?;
            }
            Ok(())
        })
    }

    pub fn get_document_page_text(&self, document_id: &str, page_index: i32) -> Result<(String, String)> {
        self.with_conn(|conn| {
            Ok(conn
                .query_row(
                    "SELECT raw_text, ocr_text FROM document_pages WHERE document_id = ?1 AND page_index = ?2",
                    params![document_id, page_index],
                    |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)),
                )
                .optional()?
                .unwrap_or_default())
        })
    }

    // ---- Study Sets & Native Mind Map Workbooks ----

    pub fn upsert_study_set(&self, study: &StudySet) -> Result<()> {
        let json = serde_json::to_string(study)?;
        self.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO study_sets (id, folder_id, title, is_trashed, updated_at, payload_json)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                params![
                    study.id,
                    study.folder_id,
                    study.title,
                    if study.is_trashed { 1 } else { 0 },
                    study.updated_at,
                    json
                ],
            )?;
            Ok(())
        })
    }

    pub fn get_study_set(&self, id: &str) -> Result<Option<StudySet>> {
        self.with_conn(|conn| {
            let raw: Option<String> = conn
                .query_row(
                    "SELECT payload_json FROM study_sets WHERE id = ?1",
                    params![id],
                    |row| row.get(0),
                )
                .optional()?;
            match raw {
                Some(s) => Ok(Some(serde_json::from_str(&s)?)),
                None => Ok(None),
            }
        })
    }

    pub fn list_study_sets(&self, include_trashed: bool) -> Result<Vec<StudySet>> {
        self.with_conn(|conn| {
            let sql = if include_trashed {
                "SELECT payload_json FROM study_sets ORDER BY updated_at DESC"
            } else {
                "SELECT payload_json FROM study_sets WHERE is_trashed = 0 ORDER BY updated_at DESC"
            };
            let mut stmt = conn.prepare(sql)?;
            let rows = stmt.query_map([], |row| row.get::<_, String>(0))?;
            let mut out = Vec::new();
            for r in rows {
                if let Ok(s) = serde_json::from_str::<StudySet>(&r?) {
                    out.push(s);
                }
            }
            Ok(out)
        })
    }

    pub fn delete_study_set_permanently(&self, id: &str) -> Result<()> {
        self.with_conn(|conn| {
            conn.execute("DELETE FROM study_sets WHERE id = ?1", params![id])?;
            conn.execute("DELETE FROM study_mind_maps WHERE study_set_id = ?1", params![id])?;
            conn.execute("DELETE FROM excerpts WHERE study_set_id = ?1", params![id])?;
            conn.execute("DELETE FROM page_annotations WHERE study_set_id = ?1", params![id])?;
            conn.execute("DELETE FROM pdf_extended_notes WHERE study_set_id = ?1", params![id])?;
            conn.execute("DELETE FROM mindmap_nodes WHERE study_set_id = ?1", params![id])?;
            conn.execute("DELETE FROM mindmap_frames WHERE study_set_id = ?1", params![id])?;
            conn.execute("DELETE FROM cross_links WHERE study_set_id = ?1", params![id])?;
            conn.execute("DELETE FROM flashcards WHERE study_set_id = ?1", params![id])?;
            conn.execute("DELETE FROM review_logs WHERE study_set_id = ?1", params![id])?;
            conn.execute("DELETE FROM aexus_fts WHERE study_set_id = ?1", params![id])?;
            Ok(())
        })
    }

    pub fn get_study_workbook(&self, study_set_id: &str) -> Result<Option<(i64, Workbook)>> {
        self.with_conn(|conn| {
            let row: Option<(i64, String)> = conn
                .query_row(
                    "SELECT revision, payload_json FROM study_mind_maps WHERE study_set_id = ?1",
                    params![study_set_id],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()?;
            match row {
                Some((rev, s)) => Ok(Some((rev, serde_json::from_str(&s)?))),
                None => Ok(None),
            }
        })
    }

    pub fn save_study_workbook(
        &self,
        study_set_id: &str,
        workbook: &Workbook,
        expected_revision: Option<i64>,
    ) -> Result<i64> {
        let json = serde_json::to_string(workbook)?;
        self.with_conn(|conn| {
            let current: Option<i64> = conn
                .query_row(
                    "SELECT revision FROM study_mind_maps WHERE study_set_id = ?1",
                    params![study_set_id],
                    |r| r.get(0),
                )
                .optional()?;
            if let Some(exp) = expected_revision {
                let cur = current.unwrap_or(0);
                if cur != exp {
                    return Err(anyhow!(
                        "revision conflict: expected {exp}, actual {cur}"
                    ));
                }
            }
            let next_rev = current.unwrap_or(0) + 1;
            conn.execute(
                "INSERT OR REPLACE INTO study_mind_maps (study_set_id, revision, payload_json) VALUES (?1, ?2, ?3)",
                params![study_set_id, next_rev, json],
            )?;
            // Re-index mind map topics into FTS5
            conn.execute(
                "DELETE FROM aexus_fts WHERE entity_kind = 'mindMapNode' AND study_set_id = ?1",
                params![study_set_id],
            )?;
            for sheet in &workbook.sheets {
                index_topic_fts(conn, study_set_id, &sheet.root)?;
                for f in &sheet.floating {
                    index_topic_fts(conn, study_set_id, f)?;
                }
            }
            Ok(next_rev)
        })
    }

    // ---- Excerpts ----

    pub fn upsert_excerpt(&self, excerpt: &Excerpt) -> Result<()> {
        let json = serde_json::to_string(excerpt)?;
        self.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO excerpts (id, study_set_id, document_id, page_index, color_index, created_at, payload_json)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                params![
                    excerpt.id,
                    excerpt.study_set_id,
                    excerpt.document_id,
                    excerpt.page_index,
                    excerpt.color_index,
                    excerpt.created_at,
                    json
                ],
            )?;
            conn.execute(
                "DELETE FROM aexus_fts WHERE entity_kind = 'excerpt' AND entity_id = ?1",
                params![excerpt.id],
            )?;
            let body = format!(
                "{} {} {}",
                excerpt.text,
                excerpt.ocr_text.as_deref().unwrap_or(""),
                excerpt.comment_text.as_deref().unwrap_or("")
            );
            conn.execute(
                "INSERT INTO aexus_fts (entity_kind, entity_id, study_set_id, document_id, page_index, title, body, tags)
                 VALUES ('excerpt', ?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                params![
                    excerpt.id,
                    excerpt.study_set_id,
                    excerpt.document_id,
                    excerpt.page_index,
                    excerpt.text.chars().take(60).collect::<String>(),
                    body,
                    excerpt.tags.join(" ")
                ],
            )?;
            Ok(())
        })
    }

    pub fn list_excerpts(
        &self,
        study_set_id: Option<&str>,
        document_id: Option<&str>,
    ) -> Result<Vec<Excerpt>> {
        self.with_conn(|conn| {
            let mut sql = "SELECT payload_json FROM excerpts WHERE 1=1".to_string();
            let mut args: Vec<String> = Vec::new();
            if let Some(sid) = study_set_id {
                args.push(sid.to_string());
                sql.push_str(&format!(" AND study_set_id = ?{}", args.len()));
            }
            if let Some(did) = document_id {
                args.push(did.to_string());
                sql.push_str(&format!(" AND document_id = ?{}", args.len()));
            }
            sql.push_str(" ORDER BY page_index ASC, created_at ASC");
            let mut stmt = conn.prepare(&sql)?;
            let params_refs: Vec<&dyn rusqlite::ToSql> =
                args.iter().map(|s| s as &dyn rusqlite::ToSql).collect();
            let rows = stmt.query_map(params_refs.as_slice(), |row| row.get::<_, String>(0))?;
            let mut out = Vec::new();
            for r in rows {
                if let Ok(ex) = serde_json::from_str::<Excerpt>(&r?) {
                    out.push(ex);
                }
            }
            Ok(out)
        })
    }

    pub fn get_excerpt(&self, id: &str) -> Result<Option<Excerpt>> {
        self.with_conn(|conn| {
            let raw: Option<String> = conn
                .query_row(
                    "SELECT payload_json FROM excerpts WHERE id = ?1",
                    params![id],
                    |row| row.get(0),
                )
                .optional()?;
            match raw {
                Some(s) => Ok(Some(serde_json::from_str(&s)?)),
                None => Ok(None),
            }
        })
    }

    pub fn delete_excerpt(&self, id: &str) -> Result<()> {
        self.with_conn(|conn| {
            conn.execute("DELETE FROM excerpts WHERE id = ?1", params![id])?;
            conn.execute(
                "DELETE FROM aexus_fts WHERE entity_kind = 'excerpt' AND entity_id = ?1",
                params![id],
            )?;
            Ok(())
        })
    }

    // ---- Page Annotations (Ink / Shapes / Textboxes) ----

    pub fn upsert_annotation(&self, ann: &PageAnnotation) -> Result<()> {
        let json = serde_json::to_string(ann)?;
        self.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO page_annotations (id, study_set_id, document_id, page_index, created_at, payload_json)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                params![
                    ann.id,
                    ann.study_set_id,
                    ann.document_id,
                    ann.page_index,
                    ann.created_at,
                    json
                ],
            )?;
            Ok(())
        })
    }

    pub fn list_annotations(
        &self,
        study_set_id: &str,
        document_id: &str,
        page_index: Option<i32>,
    ) -> Result<Vec<PageAnnotation>> {
        self.with_conn(|conn| {
            let rows_raw: Vec<String> = if let Some(p) = page_index {
                let mut stmt = conn.prepare(
                    "SELECT payload_json FROM page_annotations WHERE study_set_id = ?1 AND document_id = ?2 AND page_index = ?3 ORDER BY created_at ASC",
                )?;
                let mapped = stmt.query_map(params![study_set_id, document_id, p], |r| r.get(0))?;
                mapped.collect::<rusqlite::Result<Vec<_>>>()?
            } else {
                let mut stmt = conn.prepare(
                    "SELECT payload_json FROM page_annotations WHERE study_set_id = ?1 AND document_id = ?2 ORDER BY page_index ASC, created_at ASC",
                )?;
                let mapped = stmt.query_map(params![study_set_id, document_id], |r| r.get(0))?;
                mapped.collect::<rusqlite::Result<Vec<_>>>()?
            };
            Ok(rows_raw
                .into_iter()
                .filter_map(|s| serde_json::from_str(&s).ok())
                .collect())
        })
    }

    pub fn delete_annotation(&self, id: &str) -> Result<()> {
        self.with_conn(|conn| {
            conn.execute("DELETE FROM page_annotations WHERE id = ?1", params![id])?;
            Ok(())
        })
    }

    // ---- PDF Extended Notes ----

    pub fn upsert_extended_note(&self, note: &PdfExtendedNote) -> Result<()> {
        let json = serde_json::to_string(note)?;
        self.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO pdf_extended_notes (id, document_id, study_set_id, page_index, revision, payload_json)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                params![
                    note.id,
                    note.document_id,
                    note.study_set_id,
                    note.page_index,
                    note.revision,
                    json
                ],
            )?;
            Ok(())
        })
    }

    pub fn list_extended_notes(
        &self,
        study_set_id: &str,
        document_id: &str,
    ) -> Result<Vec<PdfExtendedNote>> {
        self.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT payload_json FROM pdf_extended_notes WHERE study_set_id = ?1 AND document_id = ?2 AND payload_json IS NOT NULL ORDER BY page_index ASC",
            )?;
            let rows = stmt.query_map(params![study_set_id, document_id], |r| r.get::<_, String>(0))?;
            let mut out = Vec::new();
            for r in rows {
                if let Ok(n) = serde_json::from_str::<PdfExtendedNote>(&r?) {
                    out.push(n);
                }
            }
            Ok(out)
        })
    }

    pub fn delete_extended_note(&self, id: &str) -> Result<()> {
        self.with_conn(|conn| {
            conn.execute("DELETE FROM pdf_extended_notes WHERE id = ?1", params![id])?;
            Ok(())
        })
    }

    // ---- Flashcards & Review Logs ----

    pub fn upsert_flashcard(&self, card: &Flashcard) -> Result<()> {
        let json = serde_json::to_string(card)?;
        self.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO flashcards (id, study_set_id, deck_name, due_at, state, payload_json)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                params![
                    card.id,
                    card.study_set_id,
                    card.deck_name,
                    card.due_at,
                    card.state.raw_value(),
                    json
                ],
            )?;
            conn.execute(
                "DELETE FROM aexus_fts WHERE entity_kind = 'flashcard' AND entity_id = ?1",
                params![card.id],
            )?;
            let body = format!("{} {} {}", card.front_prompt, card.back_content, card.cloze_markup);
            conn.execute(
                "INSERT INTO aexus_fts (entity_kind, entity_id, study_set_id, document_id, page_index, title, body, tags)
                 VALUES ('flashcard', ?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                params![
                    card.id,
                    card.study_set_id,
                    card.document_id.as_deref().unwrap_or(""),
                    card.page_index.unwrap_or(0),
                    card.front_title,
                    body,
                    card.tags.join(" ")
                ],
            )?;
            Ok(())
        })
    }

    pub fn get_flashcard(&self, id: &str) -> Result<Option<Flashcard>> {
        self.with_conn(|conn| {
            let raw: Option<String> = conn
                .query_row(
                    "SELECT payload_json FROM flashcards WHERE id = ?1",
                    params![id],
                    |r| r.get(0),
                )
                .optional()?;
            match raw {
                Some(s) => Ok(Some(serde_json::from_str(&s)?)),
                None => Ok(None),
            }
        })
    }

    pub fn list_flashcards(
        &self,
        study_set_id: Option<&str>,
        due_only_at: Option<f64>,
    ) -> Result<Vec<Flashcard>> {
        self.with_conn(|conn| {
            let mut sql = "SELECT f.payload_json FROM flashcards f LEFT JOIN study_sets s ON f.study_set_id = s.id WHERE COALESCE(s.is_trashed, 0) = 0".to_string();
            let mut rows_raw: Vec<String> = Vec::new();
            match (study_set_id, due_only_at) {
                (Some(sid), Some(due)) => {
                    sql.push_str(" AND f.study_set_id = ?1 AND (f.due_at <= ?2 OR f.state = 0) ORDER BY f.due_at ASC");
                    let mut stmt = conn.prepare(&sql)?;
                    for r in stmt.query_map(params![sid, due], |row| row.get(0))? {
                        rows_raw.push(r?);
                    }
                }
                (Some(sid), None) => {
                    sql.push_str(" AND f.study_set_id = ?1 ORDER BY f.due_at ASC");
                    let mut stmt = conn.prepare(&sql)?;
                    for r in stmt.query_map(params![sid], |row| row.get(0))? {
                        rows_raw.push(r?);
                    }
                }
                (None, Some(due)) => {
                    sql.push_str(" AND (f.due_at <= ?1 OR f.state = 0) ORDER BY f.due_at ASC");
                    let mut stmt = conn.prepare(&sql)?;
                    for r in stmt.query_map(params![due], |row| row.get(0))? {
                        rows_raw.push(r?);
                    }
                }
                (None, None) => {
                    sql.push_str(" ORDER BY f.due_at ASC");
                    let mut stmt = conn.prepare(&sql)?;
                    for r in stmt.query_map([], |row| row.get(0))? {
                        rows_raw.push(r?);
                    }
                }
            }
            let mut cards: Vec<Flashcard> = rows_raw
                .into_iter()
                .filter_map(|s| serde_json::from_str(&s).ok())
                .collect();
            cards.sort_by(|a, b| {
                a.state
                    .queue_priority()
                    .cmp(&b.state.queue_priority())
                    .then_with(|| a.due_at.partial_cmp(&b.due_at).unwrap_or(std::cmp::Ordering::Equal))
            });
            Ok(cards)
        })
    }

    pub fn delete_flashcard(&self, id: &str) -> Result<()> {
        self.with_conn(|conn| {
            conn.execute("DELETE FROM flashcards WHERE id = ?1", params![id])?;
            conn.execute(
                "DELETE FROM aexus_fts WHERE entity_kind = 'flashcard' AND entity_id = ?1",
                params![id],
            )?;
            Ok(())
        })
    }

    pub fn insert_review_log(&self, log: &ReviewLog) -> Result<()> {
        let json = serde_json::to_string(log)?;
        self.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO review_logs (id, card_id, study_set_id, reviewed_at, payload_json)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![log.id, log.card_id, log.study_set_id, log.reviewed_at, json],
            )?;
            Ok(())
        })
    }

    pub fn list_review_logs(&self, study_set_id: Option<&str>) -> Result<Vec<ReviewLog>> {
        self.with_conn(|conn| {
            let rows_raw: Vec<String> = if let Some(sid) = study_set_id {
                let mut stmt = conn.prepare(
                    "SELECT payload_json FROM review_logs WHERE study_set_id = ?1 ORDER BY reviewed_at DESC",
                )?;
                let mapped = stmt.query_map(params![sid], |r| r.get(0))?;
                mapped.collect::<rusqlite::Result<Vec<_>>>()?
            } else {
                let mut stmt = conn.prepare(
                    "SELECT payload_json FROM review_logs ORDER BY reviewed_at DESC",
                )?;
                let mapped = stmt.query_map([], |r| r.get(0))?;
                mapped.collect::<rusqlite::Result<Vec<_>>>()?
            };
            Ok(rows_raw
                .into_iter()
                .filter_map(|s| serde_json::from_str(&s).ok())
                .collect())
        })
    }

    pub fn rate_flashcard(
        &self,
        card_id: &str,
        rating: ReviewRating,
        duration_ms: i32,
    ) -> Result<aexus_review::ReviewSchedulePreview> {
        let card = self
            .get_flashcard(card_id)?
            .ok_or_else(|| anyhow!("flashcard not found: {card_id}"))?;
        let algo = self
            .get_kv("review.algorithm")?
            .and_then(|s| ReviewAlgorithm::from_str_opt(&s))
            .unwrap_or(ReviewAlgorithm::Fsrs);
        let retention = self
            .get_kv("review.desired-retention")?
            .and_then(|s| s.parse::<f64>().ok())
            .unwrap_or(0.90);
        let scheduler = FSRSv5Scheduler::new(algo, retention);
        let preview = scheduler.schedule(&card, rating, None, duration_ms, now_millis());
        self.upsert_flashcard(&preview.updated_card)?;
        self.insert_review_log(&preview.review_log)?;
        Ok(preview)
    }

    /// Generates or syncs flashcards from a study set's mind map topics & excerpts.
    pub fn sync_flashcards_from_study(&self, study_set_id: &str) -> Result<usize> {
        let study = self
            .get_study_set(study_set_id)?
            .ok_or_else(|| anyhow!("study set not found: {study_set_id}"))?;
        let existing = self.list_flashcards(Some(study_set_id), None)?;
        let mut by_node: HashMap<String, Flashcard> = HashMap::new();
        for c in existing {
            if let Some(ref nid) = c.source_node_id {
                by_node.insert(nid.clone(), c);
            }
        }
        let excerpts = self.list_excerpts(Some(study_set_id), None)?;
        let excerpt_map: HashMap<String, Excerpt> =
            excerpts.into_iter().map(|e| (e.id.clone(), e)).collect();

        let mut synced = 0usize;
        if let Some((_, wb)) = self.get_study_workbook(study_set_id)? {
            for sheet in &wb.sheets {
                let mut stack = vec![&sheet.root];
                while let Some(topic) = stack.pop() {
                    let is_root = topic.id == sheet.root.id;
                    if !is_root && (!topic.notes.trim().is_empty() || topic.excerpt_id().is_some()) {
                        let ex = topic.excerpt_id().and_then(|eid| excerpt_map.get(eid));
                        let raw_body = if !topic.notes.trim().is_empty() {
                            topic.notes.clone()
                        } else {
                            ex.map(|e| e.text.clone()).unwrap_or_default()
                        };
                        let has_cloze = aexus_review::cloze::has_cloze_markup(&raw_body)
                            || aexus_review::cloze::has_cloze_markup(&topic.title);

                        let mut card = by_node.remove(&topic.id).unwrap_or_else(|| {
                            Flashcard::new(
                                study_set_id,
                                &study.title,
                                &topic.title,
                                &raw_body,
                                &raw_body,
                            )
                        });
                        card.deck_name = study.title.clone();
                        card.source_node_id = Some(topic.id.clone());
                        card.source_excerpt_id = topic.excerpt_id().map(|s| s.to_string());
                        card.document_id = topic
                            .document_id()
                            .map(|s| s.to_string())
                            .or_else(|| ex.map(|e| e.document_id.clone()));
                        card.page_index = topic.page_index().or_else(|| ex.map(|e| e.page_index));
                        card.tags = topic.labels.clone();
                        card.color_index = topic
                            .color_index()
                            .or_else(|| ex.map(|e| e.color_index))
                            .unwrap_or(2);
                        if !card.is_question_manually_edited.unwrap_or(false) {
                            card.front_title = topic.title.clone();
                            card.front_prompt = raw_body.clone();
                            card.back_content = raw_body.clone();
                            if has_cloze {
                                card.question_mode = aexus_review::FlashcardQuestionMode::Cloze;
                                card.cloze_markup = raw_body.clone();
                            }
                        }
                        self.upsert_flashcard(&card)?;
                        synced += 1;
                    }
                    for c in &topic.children {
                        stack.push(c);
                    }
                }
            }
        }
        Ok(synced)
    }

    // ---- Search & Library Stats ----

    pub fn search_full_text(&self, raw_query: &str, limit: usize) -> Result<Vec<SearchHit>> {
        let parsed = parse_structured_query(raw_query)?;
        let docs = self.list_documents(false)?;
        let doc_titles: HashMap<String, String> = docs
            .iter()
            .map(|d| (d.id.clone(), d.title.to_ascii_lowercase()))
            .collect();

        let mut hits = Vec::new();
        if !parsed.fts_expression.is_empty() {
            self.with_conn(|conn| {
                let mut stmt = conn.prepare(
                    "SELECT entity_kind, entity_id, study_set_id, document_id, page_index, title,
                            snippet(aexus_fts, 6, '【', '】', '…', 24), tags, bm25(aexus_fts)
                     FROM aexus_fts
                     WHERE aexus_fts MATCH ?1
                     ORDER BY bm25(aexus_fts) ASC
                     LIMIT ?2",
                )?;
                let rows = stmt.query_map(params![parsed.fts_expression, (limit * 2) as i64], |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, String>(2)?,
                        r.get::<_, String>(3)?,
                        r.get::<_, i32>(4)?,
                        r.get::<_, String>(5)?,
                        r.get::<_, String>(6)?,
                        r.get::<_, String>(7)?,
                        r.get::<_, f64>(8)?,
                    ))
                })?;
                for row in rows {
                    let (kind_s, eid, sid, did, page, title, snippet, tags_s, score) = row?;
                    if !parsed.file_filters.is_empty() {
                        let dtitle = doc_titles.get(&did).map(String::as_str).unwrap_or("");
                        if !parsed.file_filters.iter().all(|f| dtitle.contains(f)) {
                            continue;
                        }
                    }
                    let kind = match kind_s.as_str() {
                        "documentPage" => SearchHitKind::DocumentPage,
                        "ocrText" => SearchHitKind::OcrText,
                        "excerpt" => SearchHitKind::Excerpt,
                        "mindMapNode" => SearchHitKind::MindMapNode,
                        "flashcard" => SearchHitKind::Flashcard,
                        _ => SearchHitKind::Comment,
                    };
                    hits.push(SearchHit {
                        id: format!("{kind_s}:{eid}"),
                        kind,
                        entity_id: eid,
                        study_set_id: if sid.is_empty() { None } else { Some(sid) },
                        document_id: if did.is_empty() { None } else { Some(did) },
                        page_index: Some(page),
                        title,
                        snippet,
                        tags: tags_s.split_whitespace().map(|s| s.to_string()).collect(),
                        score: -score,
                    });
                    if hits.len() >= limit {
                        break;
                    }
                }
                Ok(())
            })?;
        }

        // Also match document & study set titles directly for instant fuzzy feel
        let low = raw_query.trim().to_ascii_lowercase();
        for d in &docs {
            if d.title.to_ascii_lowercase().contains(&low)
                || d.tags.iter().any(|t| t.to_ascii_lowercase().contains(&low))
            {
                let id = format!("doc:{}", d.id);
                if !hits.iter().any(|h| h.id == id) {
                    hits.push(SearchHit {
                        id,
                        kind: SearchHitKind::DocumentPage,
                        entity_id: d.id.clone(),
                        study_set_id: None,
                        document_id: Some(d.id.clone()),
                        page_index: Some(d.current_page),
                        title: d.title.clone(),
                        snippet: format!("{} · {} 页", d.format.as_str().to_uppercase(), d.page_count),
                        tags: d.tags.clone(),
                        score: 10.0,
                    });
                }
            }
        }
        Ok(hits)
    }

    pub fn library_stats(&self) -> Result<LibraryStats> {
        let all_docs = self.list_documents(true)?;
        let active_docs: Vec<&AexusDocument> = all_docs.iter().filter(|d| !d.is_trashed).collect();
        let trashed_docs = all_docs.len() - active_docs.len();
        let study_sets = self.list_study_sets(false)?;
        let folders = self.list_folders()?;
        let excerpts = self.list_excerpts(None, None)?;
        let flashcards = self.list_flashcards(None, None)?;
        let now = now_millis();
        let due_flashcard_count = flashcards
            .iter()
            .filter(|c| c.due_at <= now || c.state == FlashcardState::New)
            .count();

        let (annotation_count, extended_note_count, version_count) = self.with_conn(|conn| {
            let a: i64 = conn.query_row("SELECT COUNT(*) FROM page_annotations", [], |r| r.get(0))?;
            let n: i64 = conn.query_row(
                "SELECT COUNT(*) FROM pdf_extended_notes WHERE payload_json IS NOT NULL",
                [],
                |r| r.get(0),
            )?;
            let v: i64 = conn.query_row("SELECT COUNT(*) FROM notebook_versions", [], |r| r.get(0))?;
            Ok((a as usize, n as usize, v as usize))
        })?;

        let mut tag_counts: HashMap<String, usize> = HashMap::new();
        for d in &active_docs {
            for t in &d.tags {
                *tag_counts.entry(t.clone()).or_insert(0) += 1;
            }
        }
        for s in &study_sets {
            for t in &s.tags {
                *tag_counts.entry(t.clone()).or_insert(0) += 1;
            }
        }
        for e in &excerpts {
            for t in &e.tags {
                *tag_counts.entry(t.clone()).or_insert(0) += 1;
            }
        }

        Ok(LibraryStats {
            document_count: active_docs.len(),
            trashed_document_count: trashed_docs,
            study_set_count: study_sets.len(),
            folder_count: folders.len(),
            excerpt_count: excerpts.len(),
            annotation_count,
            extended_note_count,
            flashcard_count: flashcards.len(),
            due_flashcard_count,
            version_count,
            tag_counts,
        })
    }
}

fn index_topic_fts(
    conn: &Connection,
    study_set_id: &str,
    topic: &aexus_mind::Topic,
) -> Result<()> {
    let body = format!(
        "{} {} {}",
        topic.title,
        topic.notes,
        topic.equation.as_deref().unwrap_or("")
    );
    conn.execute(
        "INSERT INTO aexus_fts (entity_kind, entity_id, study_set_id, document_id, page_index, title, body, tags)
         VALUES ('mindMapNode', ?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        params![
            topic.id,
            study_set_id,
            topic.document_id().unwrap_or(""),
            topic.page_index().unwrap_or(0),
            topic.title,
            body,
            topic.labels.join(" ")
        ],
    )?;
    for c in &topic.children {
        index_topic_fts(conn, study_set_id, c)?;
    }
    Ok(())
}
