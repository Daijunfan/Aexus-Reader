use aexus_mind::{Topic, Workbook};
use anyhow::Result;
use rusqlite::{params, types::ValueRef, Connection};
use std::collections::HashMap;

fn subtree(root: &Topic) -> impl Iterator<Item = &Topic> {
    let mut pending = vec![root];
    std::iter::from_fn(move || {
        let topic = pending.pop()?;
        pending.extend(topic.children.iter().rev());
        Some(topic)
    })
}

struct SearchRow<'a> {
    topic: &'a Topic,
    title: String,
    body: String,
    tags: String,
}

impl<'a> SearchRow<'a> {
    fn new(topic: &'a Topic) -> Self {
        let body_raw = [topic.notes.as_str(), topic.equation.as_deref().unwrap_or("")].into_iter()
            .filter(|text| !text.is_empty()).collect::<Vec<_>>().join(" ");
        let tags_raw = topic.labels.join(" ");
        Self {
            topic,
            title: crate::search::space_cjk_latin_boundaries(&topic.title).into_owned(),
            body: crate::search::space_cjk_latin_boundaries(&body_raw).into_owned(),
            tags: crate::search::space_cjk_latin_boundaries(&tags_raw).into_owned(),
        }
    }

    fn matches(&self, row: &rusqlite::Row<'_>) -> rusqlite::Result<bool> {
        let t = self.topic;
        Ok(row.get_ref(2)? == ValueRef::Text(t.document_id().unwrap_or("").as_bytes())
            && row.get_ref(3)? == ValueRef::Integer(i64::from(t.page_index().unwrap_or(0)))
            && row.get_ref(4)? == ValueRef::Text(self.title.as_bytes())
            && row.get_ref(5)? == ValueRef::Text(self.body.as_bytes())
            && row.get_ref(6)? == ValueRef::Text(self.tags.as_bytes()))
    }

    fn insert(&self, conn: &Connection, study: &str) -> Result<()> {
        let t = self.topic;
        conn.prepare_cached("INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags)
            VALUES('mindMapNode',?1,?2,?3,?4,?5,?6,?7)")?.execute(params![
            t.id, study, t.document_id().unwrap_or(""), t.page_index().unwrap_or(0), self.title, self.body, self.tags
        ])?;
        Ok(())
    }
}

// Both normal writes and history replay use the complete sheet to decide root identity.
pub(super) fn sync(conn: &Connection, study: &str, book: &Workbook) -> Result<()> {
    let mut expected = Vec::new();
    for sheet in &book.sheets {
        let skip = super::projected_root::hidden(conn, study, sheet)?;
        let rooted = subtree(&sheet.root).skip(usize::from(skip));
        expected.extend(rooted.chain(sheet.floating.iter().flat_map(subtree)).map(SearchRow::new));
    }
    let by_id: HashMap<_, _> = expected.iter().enumerate()
        .map(|(i, row)| (row.topic.id.as_str(), i)).collect();
    let mut retained = vec![false; expected.len()];
    if by_id.len() == expected.len() {
        // Restore may have cleared FTS while keeping the previous workbook. Compare actual rows.
        // A quoted column phrase narrows the FTS scan to this study. The equality check
        // disambiguates IDs with identical tokens; punctuation-only IDs use the kind index.
        let mut scope = "entity_kind:mindMapNode".to_owned();
        if study.bytes().any(|b| b.is_ascii_alphanumeric()) && !study.contains('\0') {
            scope.push_str(" AND study_set_id:\"");
            scope.push_str(&study.replace('"', "\"\""));
            scope.push('"');
        }
        let mut query = conn.prepare_cached("SELECT rowid,entity_id,document_id,page_index,title,body,tags
            FROM aexus_fts WHERE aexus_fts MATCH ?2 AND entity_kind='mindMapNode' AND study_set_id=?1")?;
        let mut rows = query.query([study, scope.as_str()])?;
        let mut obsolete = Vec::new();
        while let Some(row) = rows.next()? {
            let index = row.get_ref(1)?.as_str().ok().and_then(|id| by_id.get(id).copied());
            if let Some(i) = index {
                if !retained[i] && expected[i].matches(row)? {
                    retained[i] = true;
                    continue;
                }
            }
            obsolete.push(row.get::<_, i64>(0)?);
        }
        drop(rows);
        drop(query);
        let mut delete = conn.prepare_cached("DELETE FROM aexus_fts WHERE rowid=?1")?;
        for rowid in obsolete {
            delete.execute([rowid])?;
        }
    } else {
        // Some imported workbooks reuse IDs. Preserve every occurrence and its original order.
        conn.prepare_cached("DELETE FROM aexus_fts WHERE entity_kind='mindMapNode' AND study_set_id=?1")?
            .execute([study])?;
    }
    for (row, exists) in expected.iter().zip(retained) {
        if !exists {
            row.insert(conn, study)?;
        }
    }
    Ok(())
}

pub(super) fn prepare(db: &super::AexusDatabase) -> Result<()> {
    db.with_transaction(|conn| {
        const KEY: &str = "migration.search-projection-v3";
        const BODY: &str = "migration.topic-search-body-v2";
        if super::read_setting(conn, KEY)?.is_some() { return Ok(()); }
        if super::read_setting(conn, BODY)?.is_none() {
            let mut statement = conn.prepare("SELECT study_set_id,payload_json FROM study_mind_maps")?;
            let mut rows = statement.query([])?;
            while let Some(row) = rows.next()? {
                let study: String = row.get(0)?;
                let raw: String = row.get(1)?;
                // Leave an unreadable legacy workbook and its search rows intact.
                if let Ok(book) = serde_json::from_str::<Workbook>(&raw) { sync(conn, &study, &book)?; }
            }
            conn.execute("INSERT INTO app_kv(key,value) VALUES(?1,'1')", [BODY])?;
        } else {
            super::projected_root::repair(conn, None, 0)?;
        }
        super::page_titles::repair(conn, 0)?;
        conn.execute("INSERT INTO app_kv(key,value) VALUES(?1,'1')", [KEY])?;
        Ok(())
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::AexusDatabase;
    use aexus_mind::Sheet;

    #[test]
    fn reindex_removes_duplicated_titles_without_changing_workbooks() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let mut topic = Topic::new("unique title");
        topic.notes = "body keyword".into();
        let book = Workbook::single_sheet(Sheet::new("sheet", topic));
        let raw = serde_json::to_string(&book)?;
        db.with_transaction(|conn| {
            conn.execute("INSERT INTO study_mind_maps(study_set_id,revision,payload_json) VALUES('study',9,?1)", [&raw])?;
            sync(conn, "study", &book)?;
            conn.execute("UPDATE aexus_fts SET body=title || ' ' || body WHERE entity_kind='mindMapNode'", [])?;
            Ok(())
        })?;
        prepare(&db)?;
        prepare(&db)?;
        db.with_transaction(|conn| {
            let indexed: String = conn.query_row("SELECT body FROM aexus_fts WHERE entity_kind='mindMapNode'", [], |r| r.get(0))?;
            assert_eq!(indexed, "body keyword");
            let stored: (i64, String) = conn.query_row("SELECT revision,payload_json FROM study_mind_maps", [], |r| Ok((r.get(0)?,r.get(1)?)))?;
            assert_eq!(stored, (9, raw));
            let matches: i64 = conn.query_row("SELECT count(*) FROM aexus_fts WHERE aexus_fts MATCH 'keyword'", [], |r| r.get(0))?;
            assert_eq!(matches, 1);
            Ok(())
        })
    }

    #[test]
    fn upgrade_and_restore_keep_authored_rows_even_when_the_title_matches() -> Result<()> {
        use crate::db::projected_root;
        let db = AexusDatabase::open_in_memory()?;
        let mut sheet = Sheet::new("atlas", Topic::new("atlas"));
        let plain = Sheet::new("atlas", Topic::new("atlas"));
        projected_root::mark("study", &mut sheet);
        let raw = serde_json::to_string(&Workbook::new(vec![sheet.clone(), plain.clone()]))?;
        let ids = |conn: &Connection| -> Result<Vec<String>> {
            let mut query = conn.prepare("SELECT entity_id FROM aexus_fts ORDER BY rowid")?;
            let rows = query.query_map([], |row| row.get(0))?;
            Ok(rows.collect::<rusqlite::Result<_>>()?)
        };
        db.with_transaction(|conn| {
            conn.execute("INSERT INTO app_kv VALUES('migration.topic-search-body-v2','1')", [])?;
            conn.execute("INSERT INTO study_mind_maps(study_set_id,revision,payload_json) VALUES('study',9,?1)", [&raw])?;
            for root in [&sheet.root, &plain.root, &sheet.root] {
                SearchRow::new(root).insert(conn, "study")?;
            }
            projected_root::repair(conn, Some("other"), 0)?;
            assert_eq!(ids(conn)?.len(), 3);
            projected_root::repair(conn, None, 1)?;
            assert_eq!(ids(conn)?, [sheet.root.id.as_str(), plain.root.id.as_str()]);
            Ok(())
        })?;
        prepare(&db)?;
        prepare(&db)?;
        db.with_conn(|conn| {
            assert_eq!(ids(conn)?, [plain.root.id.as_str()]);
            let stored: (i64, String) = conn.query_row("SELECT revision,payload_json FROM study_mind_maps", [], |r| Ok((r.get(0)?,r.get(1)?)))?;
            assert_eq!(stored, (9, raw));
            Ok(())
        })
    }

    #[test]
    fn layout_edits_preserve_rows_and_restore_repairs_missing_rows() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let mut a = Topic::new("alpha");
        a.children.push(Topic::new(""));
        let mut book = Workbook::single_sheet(Sheet::new("sheet", a));
        let changes = |conn: &Connection| conn.query_row("SELECT total_changes()", [], |r| r.get::<_, i64>(0));
        db.with_transaction(|conn| {
            sync(conn, "study", &book)?;
            let stable = changes(conn)?;
            book.sheets[0].root.collapsed = true;
            let child = book.sheets[0].root.children.pop().unwrap();
            let id = child.id.clone();
            book.sheets.push(Sheet::new("moved", child));
            sync(conn, "study", &book)?;
            assert_eq!(changes(conn)?, stable);
            book.sheets[1].root.title = "new title".into();
            sync(conn, "study", &book)?;
            let title: String = conn.query_row("SELECT title FROM aexus_fts WHERE entity_id=?", [&id], |r| r.get(0))?;
            assert_eq!(title, "new title");
            conn.execute("DELETE FROM aexus_fts", [])?;
            sync(conn, "study", &book)?;
            book.sheets.pop();
            sync(conn, "study", &book)?;
            let remaining: Vec<String> = conn.prepare("SELECT title FROM aexus_fts")?
                .query_map([], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
            assert_eq!(remaining, ["alpha"]);
            Ok(())
        })
    }
}
