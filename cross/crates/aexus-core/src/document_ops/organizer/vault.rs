//! Capabilities are scoped to the SQLite connection, including rollback and close.
use super::fingerprint::{self, Fingerprint, Source};
use super::regions::PreparedRegion;
use super::{OrganizerError, OrganizerErrorCode, OrganizerResult, OrganizerSourceGuard};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};

// Bound abandoned drafts; eviction is deterministic and never affects the library.
pub(super) const CAPACITY: usize = 128;

#[derive(Serialize, Deserialize)]
struct Record {
    owner: String,
    document_id: String,
    fingerprint: Fingerprint,
    pending: Vec<PreparedRegion>,
}

pub(super) struct Verified {
    pub source: Source,
    pub pending: Vec<PreparedRegion>,
}

pub(super) fn open(conn: &Connection) -> OrganizerResult<()> {
    conn.execute(
        "CREATE TEMP TABLE IF NOT EXISTS organizer_sources(
            token TEXT PRIMARY KEY NOT NULL, snapshot BLOB NOT NULL
        )", [],
    )?;
    Ok(())
}

pub(super) fn issue(
    conn: &Connection, owner: &str, source: Source, pending: Vec<PreparedRegion>,
) -> OrganizerResult<super::OrganizerSourceSnapshot> {
    let document = source.document;
    let record = Record {
        owner: owner.to_owned(), document_id: document.id.clone(),
        fingerprint: source.fingerprint, pending,
    };
    let guard = OrganizerSourceGuard(super::super::new_id());
    conn.execute(
        "INSERT INTO temp.organizer_sources(token,snapshot) VALUES(?1,?2)",
        params![guard.0, serde_json::to_vec(&record)?],
    )?;
    conn.execute(
        "DELETE FROM temp.organizer_sources WHERE rowid IN
         (SELECT rowid FROM temp.organizer_sources ORDER BY rowid DESC LIMIT -1 OFFSET ?1)",
        [CAPACITY],
    )?;
    Ok(super::OrganizerSourceSnapshot { document, guard })
}

pub(super) fn verify(
    conn: &Connection, guard: &OrganizerSourceGuard, owner: &str,
) -> OrganizerResult<Verified> {
    let bytes: Vec<u8> = conn.prepare_cached(
        "SELECT snapshot FROM temp.organizer_sources WHERE token=?1",
    )?.query_row([&guard.0], |row| row.get(0)).optional()?.ok_or_else(OrganizerError::expired)?;
    let record: Record = serde_json::from_slice(&bytes)?;
    if record.owner != owner {
        return Err(OrganizerError::conflict("整理来源所属的学习集已改变"));
    }
    let source = fingerprint::capture(conn, &record.document_id, owner).map_err(|error| {
        if error.code == OrganizerErrorCode::Storage { error }
        else { OrganizerError::conflict("整理来源已失效，请重新选择") }
    })?;
    if source.fingerprint != record.fingerprint {
        return Err(OrganizerError::conflict("文件或虚拟页顺序已改变，请重新选择"));
    }
    Ok(Verified { source, pending: record.pending })
}

pub(super) fn close(conn: &Connection, guard: &OrganizerSourceGuard) -> OrganizerResult<()> {
    conn.prepare_cached("DELETE FROM temp.organizer_sources WHERE token=?1")?.execute([&guard.0])?;
    Ok(())
}
