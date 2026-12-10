use super::outline::PreparedEdit;
use super::{TocConflict, TocEditResult};
use crate::models::{now_millis, AexusDocument};
use crate::AexusDatabase;
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};

#[derive(Debug, PartialEq, Eq)]
pub(super) struct StoredToc {
    pub(super) document_json: String,
    pub(super) virtual_json: Option<String>,
    pub(super) custom_json: Option<String>,
    pub(super) indexed_is_trashed: i64,
}

impl StoredToc {
    pub(super) fn read(conn: &Connection, document_id: &str) -> Result<Option<Self>> {
        Ok(conn
            .query_row(
                "SELECT payload_json,
                 (SELECT value FROM app_kv WHERE key=?2),
                 (SELECT value FROM app_kv WHERE key=?3),
                 is_trashed
                 FROM documents WHERE id=?1",
                params![
                    document_id,
                    format!("virtual_toc.v1.{document_id}"),
                    format!("custom_toc.{document_id}"),
                ],
                |row| {
                    Ok(Self {
                        document_json: row.get(0)?,
                        virtual_json: row.get(1)?,
                        custom_json: row.get(2)?,
                        indexed_is_trashed: row.get(3)?,
                    })
                },
            )
            .optional()?)
    }
}

#[derive(Debug)]
pub(super) struct Snapshot {
    document_id: String,
    pub(super) document: AexusDocument,
    pub(super) stored: StoredToc,
}

impl Snapshot {
    pub(super) fn read(db: &AexusDatabase, document_id: &str) -> Result<Self> {
        Self::capture_inner(db, document_id, None)
    }

    pub(super) fn capture(
        db: &AexusDatabase,
        document_id: &str,
        expected_updated_at: f64,
    ) -> Result<Self> {
        Self::capture_inner(db, document_id, Some(expected_updated_at))
    }

    fn capture_inner(
        db: &AexusDatabase,
        document_id: &str,
        expected_updated_at: Option<f64>,
    ) -> Result<Self> {
        db.with_conn(|conn| {
            let transaction = conn.transaction()?;
            let stored = StoredToc::read(&transaction, document_id)?.context("document not found")?;
            ensure!(stored.indexed_is_trashed == 0, "document not found");
            let document: AexusDocument = serde_json::from_str(&stored.document_json)?;
            ensure!(!document.is_trashed, "document not found");
            if let Some(expected) = expected_updated_at {
                ensure!(document.updated_at == expected, TocConflict);
            }
            transaction.commit()?;
            Ok(Self { document_id: document_id.to_owned(), document, stored })
        })
    }

    pub(super) fn check_in(&self, conn: &Connection) -> Result<()> {
        ensure!(!conn.is_autocommit(), "目录快照校验必须在事务中执行");
        let current = StoredToc::read(conn, &self.document_id)?.ok_or(TocConflict)?;
        ensure!(current == self.stored, TocConflict);
        Ok(())
    }
}

pub(super) fn publish(
    db: &AexusDatabase,
    snapshot: &Snapshot,
    mut prepared: PreparedEdit,
) -> Result<TocEditResult> {
    db.with_transaction(|conn| {
        snapshot.check_in(conn)?;
        let document_id = &snapshot.document_id;
        let updated_at = now_millis().max(prepared.document.updated_at + 1.0);
        ensure!(
            updated_at.is_finite() && updated_at > prepared.document.updated_at,
            "文档修改时间超出范围"
        );
        prepared.document.updated_at = updated_at;
        // Patch only the two owned fields; retain every other persisted field.
        // Pass the timestamp as JSON to preserve its exact serde representation.
        let changed = conn.execute(
            "UPDATE documents SET updated_at=?1,
             payload_json=json_set(payload_json,'$.customToc',json(?2),'$.updatedAt',json(?3))
             WHERE id=?4",
            params![
                updated_at,
                serde_json::to_string(&prepared.payload_items)?,
                serde_json::to_string(&updated_at)?,
                document_id,
            ],
        )?;
        ensure!(changed == 1, TocConflict);

        if let Some(json) = prepared.virtual_json.as_deref() {
            conn.execute(
                "INSERT INTO app_kv(key,value) VALUES(?1,?2)
                 ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                params![format!("virtual_toc.v1.{document_id}"), json],
            )?;
        }
        Ok(TocEditResult {
            document: prepared.document,
            items: prepared.items,
        })
    })
}
