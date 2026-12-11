use crate::pdf_engine::PdfExportWork;
use anyhow::Result;
use rusqlite::{params, params_from_iter, types::Value, Connection};
use serde_json::Value as Json;

struct Table {
    name: &'static str,
    columns: &'static str,
    rows: Vec<Vec<Value>>,
}

pub(super) struct Records {
    tables: Vec<Table>,
    pub notes: Vec<Json>,
}

impl Records {
    pub(super) fn capture(
        conn: &Connection, document: &str, study: Option<&str>, work: &PdfExportWork,
    ) -> Result<Self> {
        let mut tables = Vec::new();
        for (name, columns) in [
            ("excerpts", "id,study_set_id,document_id,page_index,color_index,created_at,payload_json"),
            ("page_annotations", "id,study_set_id,document_id,page_index,created_at,payload_json"),
        ] {
            work.check()?;
            let sql = format!("SELECT {columns} FROM {name} WHERE coalesce(study_set_id,'')=?1 AND document_id=?2 ORDER BY rowid");
            let mut query = conn.prepare(&sql)?;
            let count = query.column_count();
            let mut rows = Vec::new();
            for row in query.query_map(params![study.unwrap_or(""), document], |row| {
                (0..count).map(|column| row.get(column)).collect::<rusqlite::Result<Vec<Value>>>()
            })? {
                work.check()?;
                rows.push(row?);
            }
            tables.push(Table { name, columns, rows });
        }
        if let Some(study) = study {
            let columns = "id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json";
            let mut query = conn.prepare(&format!("SELECT {columns} FROM mindmap_nodes WHERE study_set_id=?1 ORDER BY rowid"))?;
            let count = query.column_count();
            let mut rows = Vec::new();
            for row in query.query_map([study], |row| {
                (0..count).map(|column| row.get(column)).collect::<rusqlite::Result<Vec<Value>>>()
            })? {
                work.check()?;
                rows.push(row?);
            }
            tables.push(Table { name: "mindmap_nodes", columns, rows });
        }
        let mut query = conn.prepare("SELECT payload_json FROM pdf_extended_notes WHERE coalesce(study_set_id,'')=?1 AND document_id=?2 AND payload_json IS NOT NULL ORDER BY page_index,rowid")?;
        let mut notes = Vec::new();
        for raw in query.query_map(params![study.unwrap_or(""), document], |row| row.get::<_, String>(0))? {
            work.check()?;
            notes.push(serde_json::from_str(&raw?)?);
        }
        Ok(Self { tables, notes })
    }

    pub(super) fn install(&self, conn: &Connection, work: &PdfExportWork) -> Result<()> {
        for table in &self.tables {
            let placeholders = std::iter::repeat_n("?", table.columns.split(',').count()).collect::<Vec<_>>().join(",");
            let mut insert = conn.prepare(&format!("INSERT INTO {} ({}) VALUES ({placeholders})", table.name, table.columns))?;
            for row in &table.rows {
                work.check()?;
                insert.execute(params_from_iter(row))?;
            }
        }
        Ok(())
    }
}
