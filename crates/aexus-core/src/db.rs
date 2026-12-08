mod history;
mod excerpt_ops;
mod excerpt_comments;
mod review_queue;
mod quickstart;
mod document_import;
mod metadata;
pub mod categories;
mod search_index;
mod review_sync;
pub mod review_deck;
pub mod study_layout;
mod review_mutations;
mod rich_cards;
mod manual_review;
mod extended_notes;
pub(crate) use extended_notes::native_note_payload;
mod native;
mod relocate;
pub(crate) use native::materialize_workbook;
pub use native::snapshot_study_workbook;
pub use rows::write_workbook;
mod geometry;
mod trash;
mod rows;
pub(crate) use rows::*;

use crate::models::*;
use aexus_mind::Workbook;
use aexus_review::{FSRSv5Scheduler, Flashcard, ReviewAlgorithm, ReviewLog, ReviewRating};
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
        let db_path = std::path::absolute(path.as_ref())?;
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
        db.prepare_native_library()?;
        relocate::prepare(&db)?;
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
        self.storage_root().join("ManagedDocuments")
    }

    pub fn media_dir(&self) -> PathBuf {
        self.storage_root().join("Media")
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

    fn prepare_native_library(&self) -> Result<()> {
        self.with_transaction(|conn| {
            let native: bool = conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='margin_fts')", [], |r| r.get(0)
            )?;
            if !native || read_setting(conn, "migration.swift-v3-index-v1")?.is_some() { return Ok(()); }
            // Native SQL sort keys are seconds. Both versions' JSON timestamps use milliseconds.
            conn.execute_batch("
                UPDATE documents SET updated_at = json_extract(payload_json,'$.updatedAt') WHERE json_type(payload_json,'$.updatedAt') IN ('integer','real');
                UPDATE study_sets SET updated_at = json_extract(payload_json,'$.updatedAt') WHERE json_type(payload_json,'$.updatedAt') IN ('integer','real');
                UPDATE flashcards SET due_at = json_extract(payload_json,'$.dueAt') WHERE json_type(payload_json,'$.dueAt') IN ('integer','real');
                UPDATE review_logs SET reviewed_at = json_extract(payload_json,'$.reviewedAt') WHERE json_type(payload_json,'$.reviewedAt') IN ('integer','real');
                UPDATE excerpts SET created_at = json_extract(payload_json,'$.createdAt') WHERE json_type(payload_json,'$.createdAt') IN ('integer','real');
                INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags)
                  SELECT entity_kind,entity_id,coalesce(study_set_id,''),coalesce(document_id,''),page_index,coalesce(title,''),coalesce(body,''),coalesce(tags,'')
                  FROM margin_fts m WHERE NOT EXISTS (SELECT 1 FROM aexus_fts a WHERE a.entity_kind=m.entity_kind AND a.entity_id=m.entity_id);
                INSERT OR IGNORE INTO native_geometry SELECT 'excerpts', e.id FROM excerpts e JOIN documents d ON d.id=e.document_id WHERE d.format='pdf' AND json_array_length(e.payload_json,'$.rects')>0;
                INSERT OR IGNORE INTO native_geometry SELECT 'page_annotations', a.id FROM page_annotations a JOIN documents d ON d.id=a.document_id WHERE d.format='pdf' AND json_type(a.payload_json,'$.rect')='object';
                INSERT OR IGNORE INTO native_geometry SELECT 'mindmap_nodes', n.id FROM mindmap_nodes n JOIN documents d ON d.id=json_extract(n.payload_json,'$.documentID') WHERE d.format='pdf' AND json_type(n.payload_json,'$.highlightRect')='object';
                INSERT OR IGNORE INTO native_geometry SELECT 'flashcards', f.id FROM flashcards f JOIN documents d ON d.id=json_extract(f.payload_json,'$.documentID') WHERE d.format='pdf' AND json_type(f.payload_json,'$.highlightRect')='object';
            ")?;
            conn.execute("INSERT INTO app_kv(key,value) VALUES('migration.swift-v3-index-v1','1')", [])?;
            Ok(())
        })
    }

    pub fn patch_document_progress(
        &self, id: &str, current_page: i32, progress: f64, media_position: Option<i64>,
    ) -> Result<AexusDocument> {
        anyhow::ensure!(progress.is_finite() && (0.0..=1.0).contains(&progress), "阅读进度超出范围");
        anyhow::ensure!(media_position.map_or(true, |p| p >= 0), "媒体位置不能为负");
        self.with_transaction(|conn| {
            let raw: String = conn.query_row("SELECT payload_json FROM documents WHERE id=?1 AND is_trashed=0", [id], |r| r.get(0))?;
            let mut payload: serde_json::Value = serde_json::from_str(&raw)?;
            let count = payload["pageCount"].as_i64().unwrap_or(1).max(1);
            anyhow::ensure!(current_page >= 0 && i64::from(current_page) < count, "页码超出范围");
            let now = now_millis();
            payload["currentPage"] = current_page.into();
            payload["readingProgress"] = progress.into();
            payload["lastOpenedAt"] = now.into();
            payload["updatedAt"] = now.into();
            if let Some(ms) = media_position { payload["mediaPositionMilliseconds"] = ms.into(); }
            conn.execute("UPDATE documents SET payload_json=?1,updated_at=?2 WHERE id=?3", params![payload.to_string(), now, id])?;
            Ok(serde_json::from_value(payload)?)
        })
    }

    pub fn import_document_with_pages(
        &self,
        doc: &AexusDocument,
        pages: &[(i32, String, String)],
    ) -> Result<()> {
        self.with_transaction(|conn| {
            write_document(conn, doc)?;
            for (page, title, text) in pages {
                write_page(conn, &doc.id, *page, title, text, "")?;
            }
            Ok(())
        })
    }

    pub fn create_study_with_workbook(&self, study: &StudySet, workbook: &Workbook) -> Result<()> {
        self.with_transaction(|conn| {
            write_study(conn, study)?;
            write_workbook(conn, &study.id, workbook, Some(0))?;
            Ok(())
        })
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

                CREATE TABLE IF NOT EXISTS native_geometry (
                    table_name TEXT NOT NULL, row_id TEXT NOT NULL, PRIMARY KEY(table_name,row_id)
                );

                CREATE TABLE IF NOT EXISTS card_link_origins (
                    card_id TEXT PRIMARY KEY, study_set_id TEXT NOT NULL, original_node_id TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS review_undo (
                    log_id TEXT PRIMARY KEY,
                    card_id TEXT NOT NULL,
                    before_json TEXT NOT NULL,
                    after_json TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_review_undo_card ON review_undo(card_id);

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
        self.with_conn(|conn| read_setting(conn, key))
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
                out.push(serde_json::from_str::<CategoryFolder>(&r?)?);
            }
            Ok(out)
        })
    }

    pub fn move_folder(&self, id: &str, parent_id: Option<&str>) -> Result<CategoryFolder> {
        self.with_transaction(|conn| {
            let raw: String = conn.query_row("SELECT payload_json FROM folders WHERE id=?1", [id], |r| r.get(0))?;
            let mut folder: CategoryFolder = serde_json::from_str(&raw)?;
            if let Some(parent) = parent_id {
                let exists: bool = conn.query_row("SELECT EXISTS(SELECT 1 FROM folders WHERE id=?1)", [parent], |r| r.get(0))?;
                anyhow::ensure!(exists, "找不到目标文件夹");
                let cycle: bool = conn.query_row(
                    "WITH RECURSIVE descendants(id) AS (
                       SELECT ?1 UNION SELECT f.id FROM folders f JOIN descendants d ON f.parent_id=d.id
                     ) SELECT EXISTS(SELECT 1 FROM descendants WHERE id=?2)", params![id, parent], |r| r.get(0)
                )?;
                anyhow::ensure!(!cycle, "无法移入自身或下级文件夹");
            }
            if folder.parent_id.as_deref() != parent_id {
                folder.parent_id = parent_id.map(str::to_owned);
                folder.sort_order = conn.query_row("SELECT coalesce(max(sort_order),-1)+1 FROM folders WHERE parent_id IS ?1", [parent_id], |r| r.get(0))?;
                conn.execute("UPDATE folders SET parent_id=?1, sort_order=?2, payload_json=json_set(payload_json,'$.parentID',?1,'$.sortOrder',?2) WHERE id=?3",
                    params![parent_id,folder.sort_order,id])?;
            }
            Ok(folder)
        })
    }

    pub fn delete_folder(&self, folder_id: &str) -> Result<()> {
        self.with_transaction(|conn| {
            conn.execute("UPDATE folders SET parent_id = NULL, payload_json = json_set(payload_json, '$.parentID', NULL) WHERE parent_id = ?1", [folder_id])?;
            conn.execute("UPDATE documents SET folder_id = NULL, payload_json = json_set(payload_json, '$.folderID', NULL) WHERE folder_id = ?1", [folder_id])?;
            conn.execute("UPDATE study_sets SET folder_id = NULL, payload_json = json_set(payload_json, '$.folderID', NULL) WHERE folder_id = ?1", [folder_id])?;
            conn.execute("DELETE FROM folders WHERE id = ?1", [folder_id])?;
            Ok(())
        })
    }

    // ---- Documents ----

    pub fn upsert_document(&self, doc: &AexusDocument) -> Result<()> {
        self.with_transaction(|conn| rows::write_typed_document(conn, doc))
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
                out.push(serde_json::from_str::<AexusDocument>(&r?)?);
            }
            Ok(out)
        })
    }

    pub fn delete_document_permanently(&self, id: &str) -> Result<()> {
        let files = self.with_transaction(|conn| trash::delete_document(conn,id,&Default::default()))?;
        trash::cleanup(self, files)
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
        self.with_transaction(|conn| write_page(conn, document_id, page_index, title, raw_text, ocr_text))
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
        self.with_transaction(|conn| write_study(conn, study))
    }

    pub fn get_study_set(&self, id: &str) -> Result<Option<StudySet>> {
        self.with_conn(|conn| read_study(conn, id))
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
                out.push(serde_json::from_str::<StudySet>(&r?)?);
            }
            Ok(out)
        })
    }

    pub fn delete_study_set_permanently(&self, id: &str) -> Result<()> {
        self.with_transaction(|conn| trash::delete_study(conn, id))
    }

    pub fn load_or_create_workbook(&self, study_id: &str) -> Result<(i64, Workbook)> {
        self.with_transaction(|conn| {
            if let Some(existing) = read_workbook(conn, study_id)? { return Ok(existing); }
            let study = read_study(conn, study_id)?.context("找不到学习集")?;
            native::materialize_workbook(conn, &study)
        })
    }

    /// Snapshot the source and attach its topic while holding one SQLite write reservation.
    pub fn capture_excerpt(
        &self, mut excerpt: Excerpt, add_to_map: Option<bool>, sheet_index: usize, parent: Option<&str>,
    ) -> Result<Excerpt> {
        self.with_transaction(|conn| {
            let doc: String = conn.query_row(
                "SELECT payload_json FROM documents WHERE id = ?1 AND is_trashed = 0", [&excerpt.document_id], |r| r.get(0),
            ).optional()?.context("来源文档已移除")?;
            let doc: AexusDocument = serde_json::from_str(&doc)?;
            anyhow::ensure!((0..doc.page_count).contains(&excerpt.page_index), "来源页码超出范围");
            if !excerpt.study_set_id.is_empty() {
                let study = read_study(conn, &excerpt.study_set_id)?.context("学习集已移除")?;
                anyhow::ensure!(!study.is_trashed && study.document_ids.contains(&doc.id), "文档不属于当前学习集");
                if add_to_map.unwrap_or(study.auto_add_to_mind_map) {
                    let (revision, mut wb) = native::materialize_workbook(conn, &study)?;
                    let sheet = wb.sheets.get_mut(sheet_index).context("脑图工作表已移除")?;
                    let text: String = excerpt.text.split_whitespace().collect::<Vec<_>>().join(" ");
                    let title = if text.is_empty() { format!("{} · P.{}", doc.title, excerpt.page_index + 1) }
                        else { text.chars().take(240).collect() };
                    let mut topic = aexus_mind::Topic::new(title);
                    let palette = crate::tokens::highlight_palette();
                    let color = &palette[excerpt.color_index.clamp(0, 15) as usize];
                    topic.notes = excerpt.text.clone();
                    topic.labels = excerpt.tags.clone();
                    topic.style.fill = Some(color.card_header.to_owned());
                    topic.style.border = Some(color.branch_wire.to_owned());
                    topic.style.text_color = Some("#101820".to_owned());
                    topic.set_source_metadata(Some(&excerpt.id), Some(&doc.id), Some(excerpt.page_index), Some(excerpt.color_index));
                    let topic_id = topic.id.clone();
                    let parent_id = parent.map(str::to_owned).unwrap_or_else(|| sheet.root.id.clone());
                    anyhow::ensure!(sheet.add_child(&parent_id, topic), "选中的父主题已移除");
                    write_workbook(conn, &study.id, &wb, Some(revision))?;
                    excerpt.linked_node_id = Some(topic_id);
                }
            }
            write_excerpt(conn, &excerpt)?;
            Ok(excerpt)
        })
    }

    pub fn get_study_workbook(&self, study_set_id: &str) -> Result<Option<(i64, Workbook)>> {
        self.with_transaction(|conn| {
            if let Some(existing) = read_workbook(conn, study_set_id)? { return Ok(Some(existing)); }
            let Some(study) = read_study(conn, study_set_id)? else { return Ok(None); };
            let has_graph: bool = conn.query_row("SELECT EXISTS(SELECT 1 FROM mindmap_nodes WHERE study_set_id=?1) OR EXISTS(SELECT 1 FROM mindmap_frames WHERE study_set_id=?1)", [study_set_id], |r| r.get(0))?;
            if has_graph { Ok(Some(native::materialize_workbook(conn, &study)?)) } else { Ok(None) }
        })
    }

    pub fn save_study_workbook(
        &self,
        study_set_id: &str,
        workbook: &Workbook,
        expected_revision: Option<i64>,
    ) -> Result<i64> {
        self.with_transaction(|conn| write_workbook(conn, study_set_id, workbook, expected_revision))
    }

    // ---- Excerpts ----

    pub fn upsert_excerpt(&self, excerpt: &Excerpt) -> Result<()> {
        self.with_transaction(|conn| write_excerpt(conn, excerpt))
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
                out.push(serde_json::from_str::<Excerpt>(&r?)?);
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
        self.with_transaction(|conn| excerpt_ops::delete(conn, id))
    }

    pub fn edit_excerpt(&self, excerpt: &Excerpt) -> Result<()> {
        self.with_transaction(|conn| excerpt_ops::edit(conn, excerpt, None, None).map(|_| ()))
    }

    pub fn edit_excerpt_if_current(&self, old:&Excerpt, next:&Excerpt) -> Result<()> {
        self.with_transaction(|conn| excerpt_ops::edit(conn,next,Some(old),None).map(|_| ()))
    }

    pub fn save_excerpt_changes(&self, next:&Excerpt, expected:Option<&Excerpt>) -> Result<Excerpt> {
        self.with_transaction(|conn| excerpt_ops::edit(conn,next,expected,Some(next.updated_at)))
    }

    // ---- Page Annotations (Ink / Shapes / Textboxes) ----

    pub fn upsert_annotation(&self, ann: &PageAnnotation) -> Result<()> {
        self.with_transaction(|conn| write_annotation(conn, ann))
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
                .map(|s| serde_json::from_str(&s))
                .collect::<serde_json::Result<Vec<_>>>()?)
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
        self.with_transaction(|conn| write_note(conn, note))
    }

    pub fn list_extended_notes(
        &self,
        study_set_id: &str,
        document_id: &str,
    ) -> Result<Vec<PdfExtendedNote>> {
        extended_notes::list(self, study_set_id, document_id)
    }

    pub fn save_extended_note_checked(&self, mut note: PdfExtendedNote) -> Result<PdfExtendedNote> {
        self.with_transaction(|conn| {
            let row: Option<(i32,bool,String,String)> = conn.query_row(
                "SELECT revision,payload_json IS NOT NULL,study_set_id,document_id FROM pdf_extended_notes WHERE id=?1",
                [&note.id], |r| Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))
            ).optional()?;
            match row {
                None if note.revision == 0 => {},
                Some((rev,true,sid,did)) if rev == note.revision && sid == note.study_set_id && did == note.document_id => {},
                _ => return Err(anyhow!("revision conflict: 扩展笔记已更新或删除，请保留草稿")),
            }
            if let Some(id) = &note.source_excerpt_id {
                let occupied: bool = conn.query_row("SELECT EXISTS(SELECT 1 FROM pdf_extended_notes WHERE id<>?1 AND json_extract(payload_json,'$.sourceExcerptID')=?2)",
                    params![note.id,id], |r| r.get(0))?;
                anyhow::ensure!(!occupied,"该摘录已关联其他扩展笔记");
            }
            note.revision = note.revision.checked_add(1).context("笔记版本超出范围")?;
            note.updated_at = now_millis();
            write_note(conn, &note)?;
            let saved:String=conn.query_row("SELECT payload_json FROM pdf_extended_notes WHERE id=?1",[&note.id],|row|row.get(0))?;
            Ok(serde_json::from_str(&saved)?)
        })
    }

    pub fn delete_extended_note_if_revision(&self, id: &str, expected: Option<i32>) -> Result<()> {
        self.with_transaction(|conn| {
            let count = conn.execute("UPDATE pdf_extended_notes SET revision=revision+1,payload_json=NULL
                WHERE id=?1 AND payload_json IS NOT NULL AND (?2 IS NULL OR revision=?2)", params![id, expected])?;
            anyhow::ensure!(expected.is_none() || count == 1,"revision conflict: 扩展笔记已更新或删除");
            Ok(())
        })
    }

    pub fn delete_extended_note(&self, id: &str) -> Result<()> {
        self.delete_extended_note_if_revision(id, None)
    }

    // ---- Flashcards & Review Logs ----

    pub fn upsert_flashcard(&self, card: &Flashcard) -> Result<()> {
        self.with_transaction(|conn| write_card(conn, card))
    }

    pub fn get_flashcard(&self, id: &str) -> Result<Option<Flashcard>> {
        self.with_conn(|conn| read_card(conn, id))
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
                    sql.push_str(" AND f.study_set_id = ?1 AND f.due_at <= ?2 ORDER BY f.due_at ASC");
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
                    sql.push_str(" AND f.due_at <= ?1 ORDER BY f.due_at ASC");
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
                .map(|s| serde_json::from_str(&s))
                .collect::<serde_json::Result<Vec<_>>>()?;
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
        self.with_transaction(|conn| {
            conn.execute("DELETE FROM review_undo WHERE card_id = ?1", [id])?;
            conn.execute("DELETE FROM flashcards WHERE id = ?1", params![id])?;
            conn.execute(
                "DELETE FROM aexus_fts WHERE entity_kind = 'flashcard' AND entity_id = ?1",
                params![id],
            )?;
            Ok(())
        })
    }

    pub fn insert_review_log(&self, log: &ReviewLog) -> Result<()> {
        self.with_transaction(|conn| write_log(conn, log))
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
                .map(|s| serde_json::from_str(&s))
                .collect::<serde_json::Result<Vec<_>>>()?)
        })
    }

    pub fn rate_flashcard(
        &self,
        card_id: &str,
        rating: ReviewRating,
        duration_ms: i32,
    ) -> Result<aexus_review::ReviewSchedulePreview> {
        self.rate_flashcard_with_options(card_id, rating, duration_ms, None, None)
    }

    pub fn rate_flashcard_with_options(
        &self, card_id: &str, rating: ReviewRating, duration_ms: i32,
        algorithm: Option<ReviewAlgorithm>, retention: Option<f64>,
    ) -> Result<aexus_review::ReviewSchedulePreview> {
        if let Some(value) = retention { anyhow::ensure!((0.70..=0.97).contains(&value), "retention must be in 0.70..=0.97"); }
        self.with_transaction(|conn| {
            let card = read_card(conn, card_id)?.context("复习卡已不存在")?;
            let algo = match algorithm {
                Some(algo) => algo,
                None => crate::PreferenceCatalog::get_in(conn, "review.algorithm")?
                    .and_then(|s| ReviewAlgorithm::from_str_opt(&s)).unwrap_or(ReviewAlgorithm::Fsrs),
            };
            let retention = match retention {
                Some(value) => value,
                None => crate::PreferenceCatalog::get_in(conn, "review.desired-retention")?
                    .and_then(|s| s.parse::<f64>().ok()).unwrap_or(0.90),
            };
            let preview = FSRSv5Scheduler::new(algo, retention)
                .schedule(&card, rating, None, duration_ms.max(0), now_millis());
            write_card(conn, &preview.updated_card)?;
            write_log(conn, &preview.review_log)?;
            conn.execute(
                "INSERT INTO review_undo (log_id, card_id, before_json, after_json) VALUES (?1, ?2, ?3, ?4)",
                params![preview.review_log.id, card.id, serde_json::to_string(&card)?, serde_json::to_string(&preview.updated_card)?],
            )?;
            Ok(preview)
        })
    }

    /// Consume a rendered review UI request without acknowledging a later command.
    pub fn acknowledge_review_ui(&self, expected: &str, applied: &serde_json::Value) -> Result<bool> {
        anyhow::ensure!(expected.len() <= 1_048_576 && serde_json::to_vec(applied)?.len() <= 1_048_576, "review receipt too large");
        let request: serde_json::Value = serde_json::from_str(expected)?;
        let Some(id) = request["requestID"].as_str().filter(|id| !id.trim().is_empty()) else { return Ok(false); };
        if applied["requestID"].as_str() != Some(id) || applied["applied"].as_bool() != Some(true)
            || request["studySetID"].as_str().filter(|id| !id.is_empty()).is_some_and(|id| applied["studySetID"].as_str() != Some(id)) { return Ok(false); }
        self.with_transaction(|conn| {
            let current = read_setting(conn, "review.ui.command")?;
            match current.as_deref() {
                Some(raw) if raw != expected => return Ok(false),
                None => {
                    let prior = read_setting(conn, "review.ui.applied")?.and_then(|s| serde_json::from_str::<serde_json::Value>(&s).ok());
                    return Ok(prior.is_some_and(|p| p["applied"].as_bool()==Some(true) && p["requestID"].as_str()==Some(id)
                        && p["studySetID"]==applied["studySetID"]));
                }
                _ => {}
            }
            if request["expiresAt"].as_f64().is_some_and(|expiry| expiry <= now_millis()) { return Ok(false); }
            let removed = conn.execute("DELETE FROM app_kv WHERE key='review.ui.command' AND value=?", [expected])?;
            if removed != 1 { return Ok(false); }
            conn.execute("INSERT INTO app_kv(key,value) VALUES('review.ui.applied',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                [serde_json::to_string(applied)?])?;
            Ok(true)
        })
    }

    pub fn patch_flashcard_text(
        &self, card_id: &str, expected: &serde_json::Map<String,serde_json::Value>,
        changes: &serde_json::Map<String,serde_json::Value>,
    ) -> Result<Flashcard> {
        self.with_transaction(|conn| {
            let raw: String = conn.query_row("SELECT payload_json FROM flashcards WHERE id=?1", [card_id], |r| r.get(0))?;
            let mut payload: serde_json::Value = serde_json::from_str(&raw)?;
            for (key, value) in changes {
                let question = matches!(key.as_str(), "frontTitle" | "frontPrompt" | "backContent" | "clozeMarkup");
                anyhow::ensure!(question || key == "tags" || key == "isStarred", "不可编辑的卡片字段 {key}");
                // Missing defaults from native Swift Codable compare as empty/false.
                let actual = payload.get(key).cloned().unwrap_or_else(|| match key.as_str() {
                    "tags" => serde_json::json!([]), "isStarred" => false.into(), _ => "".into(),
                });
                anyhow::ensure!(expected.get(key) == Some(&actual), "卡片字段 {key} 已发生变化");
                payload[key] = value.clone();
                if question { payload["isQuestionManuallyEdited"] = true.into(); }
            }
            if changes.contains_key("clozeMarkup") {
                let markup = payload["clozeMarkup"].as_str().unwrap_or("");
                if aexus_review::cloze::has_cloze_markup(markup) {
                    payload["questionMode"] = "cloze".into();
                } else if payload["questionMode"].as_str() == Some("cloze") {
                    payload["questionMode"] = "titleToContent".into();
                }
            }
            let card: Flashcard = serde_json::from_value(payload.clone())?;
            write_card(conn, &card)?;
            conn.execute("UPDATE flashcards SET payload_json=?1 WHERE id=?2", params![payload.to_string(),card_id])?;
            Ok(card)
        })
    }

    pub fn undo_flashcard_rating(&self, log_id: &str) -> Result<Flashcard> {
        self.with_transaction(|conn| {
            let (card_id, before, after): (String, String, String) = conn.query_row(
                "SELECT u.card_id, u.before_json, u.after_json FROM review_undo u
                 JOIN review_logs l ON l.id = u.log_id AND l.card_id = u.card_id
                 WHERE u.log_id = ?1 AND NOT EXISTS (
                   SELECT 1 FROM review_logs later WHERE later.card_id = l.card_id AND later.rowid > l.rowid
                 )",
                [log_id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            ).optional()?.context("只能撤销这张卡片的最近一次评分")?;
            let current: String = conn.query_row("SELECT payload_json FROM flashcards WHERE id = ?1", [&card_id], |r| r.get(0))?;
            let mut current: serde_json::Value = serde_json::from_str(&current)?;
            let before: serde_json::Value = serde_json::from_str(&before)?;
            let after: serde_json::Value = serde_json::from_str(&after)?;
            for key in ["state","stability","difficulty","elapsedDays","scheduledDays","reps","lapses",
                        "sm2EaseFactor","sm2Interval","dueAt","lastReviewedAt"] {
                anyhow::ensure!(current[key] == after[key], "评分后排程已修改，无法撤销");
                current[key] = before[key].clone();
            }
            let card: Flashcard = serde_json::from_value(current)?;
            write_card(conn, &card)?;
            conn.execute("DELETE FROM review_logs WHERE id = ?1", [log_id])?;
            conn.execute("DELETE FROM review_undo WHERE log_id = ?1", [log_id])?;
            Ok(card)
        })
    }

    /// Generates or syncs flashcards from a study set's mind map topics & excerpts.
    pub fn sync_flashcards_from_study(&self, study_set_id: &str) -> Result<usize> {
        self.with_transaction(|conn| review_sync::sync(conn, study_set_id))
    }

    // ---- Search & Library Stats ----

    pub fn search_full_text(&self, raw_query: &str, limit: usize) -> Result<Vec<SearchHit>> {
        self.with_conn(|conn| search_index::search(conn, raw_query, limit))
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
            .filter(|c| c.due_at <= now)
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

        let tag_counts = self.with_conn(|conn| sidebar_tag_counts(conn))?;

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

/// The category catalog and tagged owners are read by a single SQLite statement. Trashed
/// owners can reveal category names, while only live owners contribute to their weights.
fn sidebar_tag_counts(conn: &Connection) -> Result<HashMap<String,usize>> {
    use std::collections::HashSet;
    const SQL: &str = "
        WITH owners(item, active, payload) AS (
            SELECT 'document:' || id, is_trashed=0, payload_json FROM documents
            UNION ALL SELECT 'study:' || id, is_trashed=0, payload_json FROM study_sets
            UNION ALL SELECT 'card:' || f.id, COALESCE(s.is_trashed,1)=0, f.payload_json
                      FROM flashcards f LEFT JOIN study_sets s ON s.id=f.study_set_id
        )
        SELECT NULL, 0, value FROM app_kv WHERE key='library.category-catalog.v1'
        UNION ALL
        SELECT item, active, tag.value FROM owners, json_each(owners.payload,'$.tags') tag
        WHERE tag.type='text'";
    let mut statement=conn.prepare(SQL)?;
    let mut rows=statement.query([])?;
    let mut assigned:HashMap<String,HashSet<String>>=HashMap::new();
    let mut counts=HashMap::new();
    let mut catalog=None;
    while let Some(row)=rows.next()? {
        let item:Option<String>=row.get(0)?;
        let raw:String=row.get(2)?;
        let Some(item)=item else { catalog=Some(raw); continue; };
        let tag=normalize_sidebar_tag(&raw);
        if tag.is_empty() { continue; }
        counts.entry(tag.clone()).or_insert(0usize);
        if row.get::<_,bool>(1)? { assigned.entry(item).or_default().insert(tag); }
    }
    let parents=match catalog {
        None => HashMap::new(),
        Some(raw) => match sidebar_category_parents(&raw) {
            Some(valid) => valid,
            // Native libraryCategories suppresses an unreadable catalog and preserves its original bytes.
            None => return Ok(HashMap::new()),
        }
    };
    for name in parents.keys() { counts.entry(name.clone()).or_insert(0); }
    for tags in assigned.values() {
        let mut covered:HashSet<&str>=HashSet::new();
        for tag in tags {
            let mut name=Some(tag.as_str());
            while let Some(current)=name {
                if !covered.insert(current) { break; }
                name=parents.get(current).and_then(|parent|parent.as_deref());
            }
        }
        for name in covered {
            if let Some(count)=counts.get_mut(name) { *count+=1; }
        }
    }
    Ok(counts)
}

fn normalize_sidebar_tag(raw:&str)->String {
    raw.trim().trim_matches('#').replace(' ', "_")
}

fn sidebar_category_parents(raw:&str)->Option<HashMap<String,Option<String>>> {
    use std::collections::HashSet;
    #[derive(serde::Deserialize)]
    struct Catalog {version:i64,categories:Vec<Category>}
    #[derive(serde::Deserialize)]
    #[serde(rename_all="camelCase")]
    struct Category {name:String,parent_name:Option<String>}
    let catalog:Catalog=serde_json::from_str(raw).ok()?;
    if catalog.version!=1 { return None; }
    let mut parents=HashMap::new();
    for category in catalog.categories {
        if category.name.is_empty() || category.name.chars().any(char::is_control)
            || normalize_sidebar_tag(&category.name)!=category.name
            || parents.insert(category.name,category.parent_name).is_some() { return None; }
    }
    // Validate references/cycles once before discovering legacy names. A tag found
    // on an item cannot repair a broken parent reference in the persisted catalog.
    let mut checked:HashSet<&str>=HashSet::new();
    for name in parents.keys() {
        let mut path=HashSet::new();
        let mut cursor=Some(name.as_str());
        while let Some(entry)=cursor {
            if checked.contains(entry) { break; }
            if !path.insert(entry) { return None; }
            cursor=parents.get(entry)?.as_deref();
        }
        checked.extend(path);
    }
    drop(checked);
    Some(parents)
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
