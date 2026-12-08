use super::*;
use anyhow::ensure;
use rusqlite::{params_from_iter, types::Value as SqlValue};
use serde_json::{json, Value};
use std::collections::{BTreeSet, BTreeMap};

const TABLES: &[&str] = &["folders","documents","document_pages","study_sets","study_mind_maps","excerpts",
    "virtual_excerpt_pages","virtual_excerpt_members","page_annotations","pdf_extended_notes","mindmap_nodes",
    "mindmap_frames","cross_links","flashcards","card_link_origins","review_logs","review_undo"];

fn schema(conn: &Connection) -> Result<()> {
    conn.execute_batch("CREATE TABLE IF NOT EXISTS cli_history_entries(
            seq INTEGER PRIMARY KEY AUTOINCREMENT,entry_id TEXT UNIQUE NOT NULL,label TEXT NOT NULL,undone INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS cli_history_rows(
            entry_id TEXT NOT NULL REFERENCES cli_history_entries(entry_id) ON DELETE CASCADE,
            table_name TEXT NOT NULL,row_key TEXT NOT NULL,before_row TEXT,after_row TEXT,
            PRIMARY KEY(entry_id,table_name,row_key));")?;
    Ok(())
}

struct Columns { all: Vec<String>, keys: Vec<String> }

fn columns(conn: &Connection, table: &str) -> Result<Columns> {
    ensure!(TABLES.contains(&table),"无效的历史记录表");
    let mut q = conn.prepare("SELECT name,pk FROM pragma_table_info(?1) ORDER BY cid")?;
    let mut keys = BTreeMap::new();
    let mut all = Vec::new();
    for row in q.query_map([table], |r| Ok((r.get::<_,String>(0)?,r.get::<_,i64>(1)?)))? {
        let (name, order) = row?;
        ensure!(name.bytes().all(|c| c.is_ascii_alphanumeric() || c==b'_'), "不支持的历史记录列名");
        if order > 0 { keys.insert(order,name.clone()); }
        all.push(name);
    }
    ensure!(!keys.is_empty(),"历史记录表缺少主键 {table}");
    Ok(Columns { all, keys: keys.into_values().collect() })
}

fn object(cols: &[String], prefix: &str) -> String {
    let fields = cols.iter().map(|c| format!("'{c}',{prefix}\"{c}\"")).collect::<Vec<_>>().join(",");
    format!("json_object({fields})")
}

fn install(conn: &Connection, table: &str) -> Result<()> {
    let cols = columns(conn,table)?;
    let old = object(&cols.all,"OLD.");
    let new = object(&cols.all,"NEW.");
    let current = object(&cols.all,"");
    let lookup = cols.keys.iter().map(|c| format!("\"{c}\" IS NEW.\"{c}\"")).collect::<Vec<_>>().join(" AND ");
    // REPLACE silently removes the original row before AFTER INSERT. Capture it while it still exists.
    conn.execute_batch(&format!("CREATE TEMP TRIGGER IF NOT EXISTS cli_pre_{table} BEFORE INSERT ON main.{table}
        WHEN EXISTS (SELECT 1 FROM cli_history_context) BEGIN
        DELETE FROM cli_history_prior WHERE table_name='{table}';
        INSERT INTO cli_history_prior(table_name,payload) SELECT '{table}',{current} FROM {table} WHERE {lookup}; END;"))?;
    let prior = format!("(SELECT payload FROM cli_history_prior WHERE table_name='{table}')");
    for (action, prefix, before, after) in [
        ("INSERT","NEW.",prior.as_str(),new.as_str()), ("UPDATE","NEW.",old.as_str(),new.as_str()),
        ("DELETE","OLD.",old.as_str(),"NULL")
    ] {
        let key = object(&cols.keys,prefix);
        let entry = "(SELECT entry_id FROM cli_history_context)";
        let row = format!("entry_id={entry} AND table_name='{table}' AND row_key={key}");
        conn.execute_batch(&format!("CREATE TEMP TRIGGER IF NOT EXISTS cli_{action}_{table} AFTER {action} ON main.{table}
            WHEN EXISTS(SELECT 1 FROM cli_history_context) AND {before} IS NOT {after}
            BEGIN
            SELECT RAISE(ABORT,'offline history conflict') WHERE EXISTS(SELECT 1 FROM cli_history_rows WHERE {row} AND after_row IS NOT {before});
            DELETE FROM cli_history_entries WHERE undone=1;
            INSERT INTO cli_history_entries(entry_id,label) SELECT c.entry_id,c.label FROM cli_history_context c
                WHERE NOT EXISTS(SELECT 1 FROM cli_history_entries e WHERE e.entry_id=c.entry_id);
            INSERT INTO cli_history_rows(entry_id,table_name,row_key,before_row,after_row)
                SELECT {entry},'{table}',{key},{before},{after} WHERE NOT EXISTS(SELECT 1 FROM cli_history_rows WHERE {row});
            UPDATE cli_history_rows SET after_row={after} WHERE {row};
            DELETE FROM cli_history_entries WHERE seq IN (SELECT seq FROM cli_history_entries ORDER BY seq DESC LIMIT -1 OFFSET 40);
            END;"))?;
    }
    Ok(())
}

impl AexusDatabase {
    /// Opt one connection into recording an offline user command. Other handles are unaffected.
    pub fn enable_offline_history(&self, action_name: &str) -> Result<()> {
        ensure!(!action_name.trim().is_empty(),"撤销操作缺少标题");
        self.with_transaction(|conn| {
            schema(conn)?;
            conn.execute_batch("PRAGMA recursive_triggers=OFF;
                CREATE TEMP TABLE IF NOT EXISTS cli_history_prior(table_name TEXT PRIMARY KEY,payload TEXT);
                CREATE TEMP TABLE IF NOT EXISTS cli_history_context(entry_id TEXT PRIMARY KEY,label TEXT);
                DELETE FROM cli_history_context; DELETE FROM cli_history_prior;")?;
            for &table in TABLES { install(conn,table)?; }
            conn.execute("INSERT INTO cli_history_context VALUES(?1,?2)",params![uuid::Uuid::new_v4().to_string(),action_name])?;
            Ok(())
        })
    }

    pub fn offline_history_status(&self) -> Result<Value> {
        self.with_transaction(|conn| { schema(conn)?; status(conn,"undo-status",None) })
    }
    pub fn undo_offline(&self) -> Result<Value> { self.history_step(false) }
    pub fn redo_offline(&self) -> Result<Value> { self.history_step(true) }

    fn history_step(&self, redo: bool) -> Result<Value> {
        self.with_transaction(|conn| {
            schema(conn)?;
            conn.execute_batch("CREATE TEMP TABLE IF NOT EXISTS cli_history_context(entry_id TEXT PRIMARY KEY,label TEXT);
                DELETE FROM cli_history_context;")?;
            let action = if redo { "redo" } else { "undo" };
            let candidates = entries(conn,redo)?;
            let Some((id,label)) = candidates.first() else { return status(conn,action,None); };
            let mut query = conn.prepare("SELECT table_name,row_key,before_row,after_row FROM cli_history_rows
                WHERE entry_id=?1 AND before_row IS NOT after_row ORDER BY rowid")?;
            let mut changes = query.query_map([id],|r| Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,
                r.get::<_,Option<String>>(2)?,r.get::<_,Option<String>>(3)?)))?.collect::<rusqlite::Result<Vec<_>>>()?;
            drop(query);
            if !redo { changes.reverse(); }
            let mut studies = BTreeSet::new();
            for (table,key,prior,later) in &changes {
                let (expected,restore) = if redo { (prior,later) } else { (later,prior) };
                let cols = columns(conn,table)?;
                let filter = cols.keys.iter().map(|c|format!("\"{c}\" IS json_extract(?1,'$.{c}')")).collect::<Vec<_>>().join(" AND ");
                let existing: Option<String> = conn.query_row(&format!("SELECT {} FROM {table} WHERE {filter}",object(&cols.all,"")),[key],|r|r.get(0)).optional()?;
                ensure!(existing.as_ref()==expected.as_ref(),"撤销冲突：{table} 中的记录已由其他操作修改，操作历史保持不变");
                let mut restored: Option<Value> = restore.as_deref().map(serde_json::from_str).transpose()?;
                if let (Some(dest),Some(previous)) = (restored.as_mut(),existing.as_ref()) {
                    if table=="study_mind_maps" || table=="pdf_extended_notes" {
                        let prev: Value = serde_json::from_str(previous)?;
                        let next = prev["revision"].as_i64().unwrap_or(0).max(dest["revision"].as_i64().unwrap_or(0))+1;
                        dest["revision"]=json!(next);
                        if table=="pdf_extended_notes" {
                            if let Some(payload) = dest["payload_json"].as_str() {
                                let mut note: Value=serde_json::from_str(payload)?;
                                note["revision"]=json!(next);
                                dest["payload_json"]=json!(serde_json::to_string(&note)?);
                            }
                        }
                    }
                }
                if let Some(dest)=restored.as_ref() {
                    let names = &cols.all;
                    let params = names.iter().map(|c| sql_value(&dest[c])).collect::<Result<Vec<_>>>()?;
                    let fields = names.iter().map(|c| format!("\"{c}\"")).collect::<Vec<_>>().join(",");
                    let placeholders = vec!["?";names.len()].join(",");
                    conn.execute(&format!("INSERT OR REPLACE INTO {table} ({fields}) VALUES ({placeholders})"),params_from_iter(params))?;
                    if table=="study_mind_maps" || table=="pdf_extended_notes" {
                        let actual: String = conn.query_row(&format!("SELECT {} FROM {table} WHERE {filter}",object(&cols.all,"")),[key],|r|r.get(0))?;
                        // Rebase the adjacent stack endpoint so a preceding edit remains undoable after revisions advance.
                        for side in ["before_row","after_row"] {
                            conn.execute(&format!("UPDATE cli_history_rows SET {side}=?1 WHERE table_name=?2 AND row_key=?3 AND {side} IS ?4"),
                                params![actual,table,key,restore])?;
                        }
                    }
                } else {
                    conn.execute(&format!("DELETE FROM {table} WHERE {filter}"),[key])?;
                }
                update_index(conn,table,key,restored.as_ref(),expected.as_deref(),&mut studies)?;
            }
            for study in studies {
                conn.execute("DELETE FROM aexus_fts WHERE entity_kind='mindMapNode' AND study_set_id=?1",[&study])?;
                if let Some(s) = read_study(conn,&study)? {
                    for sheet in snapshot_study_workbook(conn,&s)?.sheets {
                        for topic in std::iter::once(&sheet.root).chain(&sheet.floating) { index_topic_fts(conn,&study,topic)?; }
                    }
                }
            }
            conn.execute("UPDATE cli_history_entries SET undone=?1 WHERE entry_id=?2",params![!redo,id])?;
            status(conn,action,Some(label))
        })
    }
}

fn entries(conn: &Connection, undone: bool) -> Result<Vec<(String,String)>> {
    let order = if undone { "ASC" } else { "DESC" };
    let mut q = conn.prepare(&format!("SELECT entry_id,label FROM cli_history_entries e WHERE undone=?1 AND EXISTS
        (SELECT 1 FROM cli_history_rows c WHERE c.entry_id=e.entry_id AND before_row IS NOT after_row) ORDER BY seq {order}"))?;
    let result = q.query_map([undone],|r| Ok((r.get(0)?,r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
    Ok(result)
}

fn status(conn: &Connection, action:&str, applied:Option<&String>) -> Result<Value> {
    let undo: Vec<_>=entries(conn,false)?.into_iter().map(|(_,s)|s).collect();
    let redo: Vec<_>=entries(conn,true)?.into_iter().map(|(_,s)|s).collect();
    Ok(json!({"ok":true,"mode":"offline","action":action,"applied":applied.is_some(),
        "message":applied.map(String::as_str).unwrap_or(""),"canUndo":!undo.is_empty(),"canRedo":!redo.is_empty(),
        "undoCount":undo.len(),"redoCount":redo.len(),"undoActionName":undo.first(),"redoActionName":redo.first(),
        "undoStackNames":undo,"redoStackNames":redo}))
}

fn sql_value(value:&Value)->Result<SqlValue> {
    Ok(match value {
        Value::Null => SqlValue::Null,
        Value::String(s) => SqlValue::Text(s.clone()),
        Value::Number(n) if n.is_i64() => SqlValue::Integer(n.as_i64().context("无效的整数")?),
        Value::Number(n) => SqlValue::Real(n.as_f64().context("无效的实数")?),
        _=>anyhow::bail!("无法恢复非标量 SQLite 字段"),
    })
}

fn update_index(conn:&Connection,table:&str,key:&str,row:Option<&Value>,expected:Option<&str>,studies:&mut BTreeSet<String>)->Result<()> {
    let key: Value=serde_json::from_str(key)?;
    let id=key["id"].as_str().unwrap_or("");
    let payload=row.and_then(|r|r["payload_json"].as_str());
    match table {
        "documents" => {
            if let Some(title) = row.and_then(|r| r["title"].as_str()) {
                let prior: Option<Value> = expected.map(serde_json::from_str).transpose()?;
                if prior.as_ref().and_then(|r| r["title"].as_str()) != Some(title) {
                    super::metadata::retitle_pages(conn, id, title)?;
                }
            }
        }
        "study_mind_maps" => { if let Some(id)=key["study_set_id"].as_str() { studies.insert(id.to_owned()); } }
        "mindmap_nodes" => {
            let prior:Option<Value>=expected.map(serde_json::from_str).transpose()?;
            for record in row.into_iter().chain(prior.as_ref()) {
                if let Some(id)=record["study_set_id"].as_str() {studies.insert(id.to_owned());}
            }
        }
        "excerpts" | "flashcards" => {
            let kind = if table=="excerpts" {"excerpt"} else {"flashcard"};
            conn.execute("DELETE FROM aexus_fts WHERE entity_kind=?1 AND entity_id=?2",params![kind,id])?;
            if let Some(raw)=payload {
                if table=="excerpts" { rows::index_excerpt(conn,&serde_json::from_str(raw)?)?; }
                else { rows::index_card(conn,&serde_json::from_str(raw)?)?; }
            }
        }
        "document_pages" => {
            let doc = key["document_id"].as_str().context("缺少文档ID")?;
            let page = key["page_index"].as_i64().context("缺少页码")? as i32;
            let title:Option<String>=conn.query_row("SELECT title FROM documents WHERE id=?1",[doc],|r|r.get(0)).optional()?;
            let raw=row.and_then(|r|r["raw_text"].as_str()).unwrap_or("");
            let ocr=row.and_then(|r|r["ocr_text"].as_str()).unwrap_or("");
            rows::index_page(conn,doc,page,title.as_deref().unwrap_or(""),raw,ocr)?;
        }
        _=>{}
    }
    Ok(())
}
