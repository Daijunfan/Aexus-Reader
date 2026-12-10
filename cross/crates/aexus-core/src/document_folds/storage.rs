use super::source::{canonical_json, file_stamp};
use super::{FoldConflict, FoldEditGuard, FoldSnapshot, GUARD_VERSION, MINIMUM_BAND_LENGTH};
use crate::models::{now_millis, AexusDocument, DocumentFormat, PdfReadingFold};
use crate::AexusDatabase;
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Map, Value};

struct StoredDocument {
    payload: Value,
    indexed_path: String,
    indexed_format: String,
    indexed_trashed: i64,
    indexed_updated_at: f64,
}

impl StoredDocument {
    fn read(conn: &Connection, document_id: &str) -> Result<Option<Self>> {
        let row = conn.query_row(
            "SELECT payload_json,file_path,format,is_trashed,updated_at FROM documents WHERE id=?1",
            [document_id],
            |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?,
                row.get::<_, String>(2)?, row.get::<_, i64>(3)?, row.get::<_, f64>(4)?)),
        ).optional()?;
        let Some((raw, indexed_path, indexed_format, indexed_trashed, indexed_updated_at)) = row else {
            return Ok(None);
        };
        let payload: Value = serde_json::from_str(&raw)?;
        Ok(Some(Self { payload, indexed_path, indexed_format,
            indexed_trashed, indexed_updated_at }))
    }

    fn read_current(conn: &Connection, document_id: &str) -> Result<Self> {
        // A previously readable payload becoming invalid is a stale draft, while
        // actual database errors retain their original error type and context.
        Self::read(conn, document_id).map_err(|error| {
            if error.is::<serde_json::Error>() { FoldConflict.into() } else { error }
        })?.ok_or_else(|| FoldConflict.into())
    }

    fn document(&self, document_id: &str) -> Result<AexusDocument> {
        let document: AexusDocument = serde_json::from_value(self.payload.clone())?;
        ensure!(
            document.id == document_id && self.indexed_trashed == 0
                && !document.is_trashed && document.format == DocumentFormat::Pdf
                && self.indexed_format == "pdf" && self.indexed_path == document.file_path
                && !document.file_path.trim().is_empty() && document.page_count > 0,
            "无法访问要折叠的 PDF"
        );
        Ok(document)
    }

    fn source(&self) -> Result<String> {
        let payload: Map<_, _> = ["id", "filePath", "format", "pageCount", "isTrashed", "virtualPDF"]
            .into_iter().filter_map(|key| self.payload.get(key)
                .map(|value| (key.to_owned(), value.clone()))).collect();
        canonical_json(&json!({
            "index": {"filePath": self.indexed_path, "format": self.indexed_format,
                "isTrashed": self.indexed_trashed},
            "payload": payload,
        }))
    }

    fn folds(&self) -> &[Value] {
        self.payload.get("pdfReadingFolds").and_then(Value::as_array)
            .map_or(&[], Vec::as_slice)
    }

    fn target(&self, fold_id: &str) -> Result<Option<usize>> {
        let mut matches = self.folds().iter().enumerate().filter(|(_, value)| {
            value.get("id").and_then(Value::as_str).is_some_and(|id| same_id(id, fold_id))
        });
        let found = matches.next().map(|(index, _)| index);
        ensure!(matches.next().is_none(), FoldConflict);
        Ok(found)
    }

    fn previous(&self, fold_id: &str) -> Result<Option<String>> {
        self.target(fold_id)?.map(|index| canonical_json(&self.folds()[index])).transpose()
    }

    fn check(&self, expected: &FoldEditGuard) -> Result<AexusDocument> {
        ensure!(self.source()? == expected.source, FoldConflict);
        ensure!(self.previous(&expected.fold_id)? == expected.previous_fold, FoldConflict);
        self.document(&expected.document_id)
    }
}

pub(super) fn same_id(left: &str, right: &str) -> bool {
    left == right || uuid::Uuid::parse_str(left).ok().zip(uuid::Uuid::parse_str(right).ok())
        .is_some_and(|(left, right)| left == right)
}

pub(super) fn capture(
    db: &AexusDatabase,
    document_id: &str,
    fold_id: &str,
) -> Result<FoldSnapshot> {
    let initial = db.with_conn(|conn| StoredDocument::read(conn, document_id))?
        .context("document not found")?;
    let document = initial.document(document_id)?;
    let source = initial.source()?;
    let previous_fold = initial.previous(fold_id)?;
    let (file_stamp, available) = file_stamp(&db.storage_root(), &document.file_path)?;
    ensure!(available, "无法访问要折叠的 PDF");
    let expected = FoldEditGuard {
        version: GUARD_VERSION,
        document_id: document_id.to_owned(),
        fold_id: fold_id.to_owned(),
        source,
        previous_fold,
        file_stamp,
    };
    // Recheck the same projection after metadata IO; unrelated document edits are allowed.
    let current = db.with_conn(|conn| StoredDocument::read_current(conn, document_id))?;
    let document = current.check(&expected)?;
    Ok(FoldSnapshot { document, expected })
}

pub(super) fn edit(
    db: &AexusDatabase,
    expected: &FoldEditGuard,
    fold: Option<PdfReadingFold>,
) -> Result<AexusDocument> {
    let initial = db.with_conn(|conn| StoredDocument::read_current(conn, &expected.document_id))?;
    let document = initial.check(expected)?;
    let (stamp, _) = file_stamp(&db.storage_root(), &document.file_path)?;
    ensure!(stamp == expected.file_stamp, FoldConflict);
    db.with_transaction(|conn| {
        let current = StoredDocument::read_current(conn, &expected.document_id)?;
        let document = current.check(expected)?;
        let mut folds = current.folds().to_vec();
        let target = current.target(&expected.fold_id)?;
        if let Some(fold) = fold {
            validate(&fold, document.page_count)?;
            if let Some(chapter) = &fold.chapter_id {
                ensure!(!folds.iter().enumerate().any(|(index, value)| {
                    Some(index) != target && value.get("chapterID").and_then(Value::as_str) == Some(chapter.as_str())
                }), FoldConflict);
            }
            if let Some(index) = target {
                let previous: PdfReadingFold = serde_json::from_value(folds[index].clone())?;
                ensure!(fold.chapter_id == previous.chapter_id, "an existing fold must retain chapterID");
                if fold.title == previous.title && fold.bands == previous.bands
                    && fold.collapsed == previous.collapsed {
                    return Ok(document);
                }
                let mut replacement = folds[index].as_object().context("invalid fold object")?.clone();
                let fields = serde_json::to_value(fold)?;
                for (key, value) in fields.as_object().context("invalid fold fields")? {
                    // Keep the original ID spelling and the exact chapter field/omission.
                    if key != "id" && key != "chapterID" {
                        replacement.insert(key.clone(), value.clone());
                    }
                }
                folds[index] = Value::Object(replacement);
            } else {
                folds.push(serde_json::to_value(fold)?);
            }
        } else {
            folds.remove(target.ok_or(FoldConflict)?);
        }
        if folds.as_slice() == current.folds() {
            return Ok(document);
        }
        publish(conn, &expected.document_id, &current, &document, folds)
    })
}

fn validate(fold: &PdfReadingFold, page_count: i32) -> Result<()> {
    ensure!(!fold.id.trim().is_empty(), "missing fold ID");
    ensure!(!fold.bands.is_empty() && fold.bands.iter().all(|band| {
        band.page_index >= 0 && band.page_index < page_count
            && band.from.is_finite() && band.to.is_finite()
            && band.from >= 0.0 && band.to <= 1.0
            && band.to - band.from >= MINIMUM_BAND_LENGTH
    }), "折叠范围不在文档内或过短");
    Ok(())
}

fn publish(
    conn: &Connection,
    document_id: &str,
    current: &StoredDocument,
    document: &AexusDocument,
    folds: Vec<Value>,
) -> Result<AexusDocument> {
    let previous_time = document.updated_at.max(current.indexed_updated_at);
    let updated_at = now_millis().max(previous_time + 1.0);
    ensure!(document.updated_at.is_finite() && current.indexed_updated_at.is_finite()
        && updated_at.is_finite() && updated_at > previous_time, "文档修改时间超出范围");
    let value = if folds.is_empty() { Value::Null } else { Value::Array(folds) };
    let changed = conn.execute(
        "UPDATE documents SET updated_at=?1,
         payload_json=json_set(payload_json,'$.pdfReadingFolds',json(?2),'$.updatedAt',json(?3))
         WHERE id=?4",
        params![updated_at, serde_json::to_string(&value)?, serde_json::to_string(&updated_at)?, document_id],
    )?;
    ensure!(changed == 1, FoldConflict);
    let saved = StoredDocument::read_current(conn, document_id)?;
    let document = saved.document(document_id)?;
    ensure!(saved.payload.get("pdfReadingFolds") == Some(&value)
        && document.updated_at == updated_at && saved.indexed_updated_at == updated_at,
        "折叠保存失败");
    Ok(document)
}
