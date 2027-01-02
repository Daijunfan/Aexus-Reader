use super::{document, excerpt_merge, study_set, Output};
use aexus_core::{
    models::{now_millis, StudySet, TocItem},
    toc::{capture_toc_snapshot, TocSnapshot},
    AexusDatabase,
};
use aexus_mind::Topic;
use anyhow::{Context, Result};
use rusqlite::{params, Connection};
use serde_json::json;

struct Builder<'a> {
    connection: &'a Connection,
    study: &'a str,
    doc: &'a str,
    count: usize,
    now: f64,
}
impl Builder<'_> {
    fn branch(&mut self, items: &[TocItem], parent: &str, depth: usize) -> Result<Vec<Topic>> {
        anyhow::ensure!(depth <= 256, "document outline is nested too deeply");
        let mut nodes = Vec::new();
        for (index, entry) in items.iter().enumerate() {
            let mut topic = Topic::new(&entry.title);
            let color = ((depth * 2 + index) % 16) as i32;
            topic.notes = format!("目录章节 · P.{}", entry.page_index + 1);
            topic.set_source_metadata(None, Some(self.doc), Some(entry.page_index), Some(color));
            let x = (120 + depth * 290) as f64;
            let y = (100 + self.count * 104) as f64;
            topic.position = Some(aexus_mind::Point2D::new(x, y));
            let row = json!({"id":topic.id,"studySetID":self.study,"parentID":parent,"title":entry.title,"bodyText":topic.notes,"documentID":self.doc,"pageIndex":entry.page_index,"colorIndex":color,"x":x,"y":y,"width":242.0,"height":78.0,"sortOrder":index,"createdAt":self.now,"updatedAt":self.now});
            self.connection.execute("INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json) VALUES(?,?,?,?,?,?,242,78,?,?)",params![topic.id,self.study,parent,index,x,y,self.now,row.to_string()])?;
            topic.extras.insert("aexus.margin.nodeDetails".into(), row);
            self.count += 1;
            topic.children = self.branch(&entry.children, &topic.id, depth + 1)?;
            nodes.push(topic);
        }
        Ok(nodes)
    }
}

fn import_outline(db: &AexusDatabase, snapshot: &TocSnapshot, target: &str) -> Result<()> {
    let doc = snapshot.document();
    let items = snapshot.items();
    let study = study_set(db, target, false)?;
    db.with_conn(|connection| {
        let tx = connection.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        snapshot.check_in(&tx).map_err(|error| {
            if error.downcast_ref::<aexus_core::toc::TocConflict>().is_some() {
                anyhow::anyhow!("document outline changed during import")
            } else {
                error
            }
        })?;
        let _: i32 = tx.query_row(
            "SELECT 1 FROM documents WHERE id=? AND is_trashed=0",
            [&doc.id],
            |row| row.get(0),
        )?;
        anyhow::ensure!(!doc.is_trashed, "document outline changed during import");
        let raw: String = tx.query_row(
            "SELECT payload_json FROM study_sets WHERE id=? AND is_trashed=0",
            [&study.id],
            |row| row.get(0),
        )?;
        let live: StudySet = serde_json::from_str(&raw)?;
        let mut workbook = aexus_core::db::snapshot_study_workbook(&tx, &live)?;
        let revision: i64 = tx.query_row(
            "SELECT coalesce((SELECT revision FROM study_mind_maps WHERE study_set_id=?),0)",
            [&study.id],
            |row| row.get(0),
        )?;
        let root = &mut workbook.sheets.first_mut().context("empty workbook")?.root;
        let parent = excerpt_merge::row_key(root).to_owned();
        let now = now_millis();
        let mut builder = Builder {
            connection: &tx,
            study: &study.id,
            doc: &doc.id,
            count: 0,
            now,
        };
        root.children.extend(builder.branch(items, &parent, 1)?);
        if !live.document_ids.contains(&doc.id) {
            let mut ids = live.document_ids;
            ids.push(doc.id.clone());
            tx.execute(
                "UPDATE study_sets SET updated_at=?2,payload_json=json_set(payload_json,'$.documentIDs',json(?3),'$.updatedAt',?2) WHERE id=?1",
                params![study.id, now, json!(ids).to_string()],
            )?;
        }
        if !items.is_empty() {
            aexus_core::db::write_workbook(&tx, &study.id, &workbook, Some(revision))?;
        }
        tx.commit()?;
        Ok(())
    })
}

pub(super) fn run(db: &AexusDatabase, out: &Output, id: &str, target: Option<&str>) -> Result<()> {
    let doc = document(db, id, false)?;
    let snapshot = capture_toc_snapshot(db, &doc.id)?;
    anyhow::ensure!(
        !snapshot.document().is_trashed,
        "document not found: {}",
        id.trim()
    );
    let items = super::ai_guard::filter_toc_items(&doc.id, snapshot.items().to_vec());
    if let Some(target) = target {
        if super::ai_guard::is_page_restricted() {
            for item in snapshot.items() {
                super::ai_guard::check_page(&doc.id, item.page_index)?;
            }
        }
        import_outline(db, &snapshot, target)?;
    }
    fn flatten<'a>(items: &'a [TocItem], flat: &mut Vec<&'a TocItem>) {
        for row in items {
            flat.push(row);
            flatten(&row.children, flat);
        }
    }
    let mut rows = Vec::new();
    flatten(&items, &mut rows);
    if out.quiet {
        return out.emit(
            &rows.iter().map(|r| r.id.as_str()).collect::<Vec<_>>(),
            String::new,
        );
    }
    out.emit(&items, || {
        rows.iter()
            .map(|r| format!("{}  p.{}  {}", r.id, r.page_index + 1, r.title))
            .collect::<Vec<_>>()
            .join("\n")
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use aexus_core::models::{AexusDocument, DocumentFormat};
    use aexus_mind::{Sheet, Workbook};

    fn fixture() -> Result<(AexusDatabase, AexusDocument, StudySet)> {
        let db = AexusDatabase::open_in_memory()?;
        let mut doc = AexusDocument::new("Outline", "not-opened.pdf", DocumentFormat::Pdf, 3, 0);
        doc.custom_toc = Some(vec![TocItem {
            id: "chapter".into(),
            title: "Chapter".into(),
            page_index: 1,
            level: 0,
            anchor: None,
            children: Vec::new(),
        }]);
        db.upsert_document(&doc)?;
        let study = StudySet::new("Target", Vec::new());
        db.create_study_with_workbook(
            &study,
            &Workbook::single_sheet(Sheet::new("Map", Topic::new("Root"))),
        )?;
        Ok((db, doc, study))
    }

    fn import_state(db: &AexusDatabase, study: &str) -> Result<serde_json::Value> {
        db.with_conn(|connection| {
            let payload: String = connection.query_row(
                "SELECT payload_json FROM study_sets WHERE id=?",
                [study],
                |row| row.get(0),
            )?;
            let workbook: (i64, String) = connection.query_row(
                "SELECT revision,payload_json FROM study_mind_maps WHERE study_set_id=?",
                [study],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )?;
            let mut statement = connection.prepare(
                "SELECT payload_json FROM mindmap_nodes WHERE study_set_id=? ORDER BY id",
            )?;
            let nodes = statement
                .query_map([study], |row| row.get::<_, String>(0))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(json!({"study":payload,"workbook":workbook,"nodes":nodes}))
        })
    }

    #[test]
    fn import_rejects_setting_changes_after_capture() -> Result<()> {
        for (prefix, initial, changed) in [
            ("virtual_toc.v1.", None, Some(r#"{"version":1,"items":[]}"#)),
            ("custom_toc.", None, Some("[]")),
            ("virtual_toc.v1.", Some(r#"{"version":1,"items":[]}"#), None),
            ("custom_toc.", Some("invalid JSON"), Some("also invalid JSON")),
        ] {
            let (db, doc, study) = fixture()?;
            let key = format!("{prefix}{}", doc.id);
            if let Some(value) = initial {
                db.set_kv(&key, value)?;
            }
            let snapshot = capture_toc_snapshot(&db, &doc.id)?;
            let before = import_state(&db, &study.id)?;
            if let Some(value) = changed {
                db.set_kv(&key, value)?;
            } else {
                db.with_conn(|connection| {
                    connection.execute("DELETE FROM app_kv WHERE key=?", [&key])?;
                    Ok(())
                })?;
            }
            let error = import_outline(&db, &snapshot, &study.id)
                .expect_err("a KV-only change must invalidate the prepared import");
            assert_eq!(error.to_string(), "document outline changed during import");
            assert_eq!(import_state(&db, &study.id)?, before);
            assert_eq!(db.get_kv(&key)?.as_deref(), changed);
        }
        Ok(())
    }

    #[test]
    fn import_rejects_a_trashed_index_even_when_payload_is_unchanged() -> Result<()> {
        let (db, doc, study) = fixture()?;
        let snapshot = capture_toc_snapshot(&db, &doc.id)?;
        let before = import_state(&db, &study.id)?;
        db.with_conn(|connection| {
            connection.execute("UPDATE documents SET is_trashed=1 WHERE id=?", [&doc.id])?;
            Ok(())
        })?;
        let error = import_outline(&db, &snapshot, &study.id)
            .expect_err("the active-document index must still be checked in the import transaction");
        // Core now captures the active index in the same typed snapshot guard.
        assert_eq!(error.to_string(), "document outline changed during import");
        assert_eq!(import_state(&db, &study.id)?, before);
        Ok(())
    }

    #[test]
    fn failed_import_rolls_back_nodes_study_link_and_workbook() -> Result<()> {
        let (db, doc, study) = fixture()?;
        let snapshot = capture_toc_snapshot(&db, &doc.id)?;
        let before = import_state(&db, &study.id)?;
        db.with_conn(|connection| {
            connection.execute_batch(
                "CREATE TRIGGER reject_outline_workbook BEFORE INSERT ON study_mind_maps
                 BEGIN SELECT RAISE(ABORT,'cannot persist outline'); END",
            )?;
            Ok(())
        })?;
        let error = import_outline(&db, &snapshot, &study.id)
            .expect_err("the workbook trigger must abort the import");
        assert!(error.to_string().contains("cannot persist outline"));
        assert!(error.downcast_ref::<rusqlite::Error>().is_some());
        assert_eq!(import_state(&db, &study.id)?, before);
        Ok(())
    }
}
