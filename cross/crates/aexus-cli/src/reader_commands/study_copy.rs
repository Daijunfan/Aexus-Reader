//! Atomic study clone/merge orchestration; source and reference work stays within one transaction.
#[path = "study_copy/normalize.rs"]
mod normalize;
#[path = "study_copy/records.rs"]
mod records;
#[path = "study_copy/remap.rs"]
mod remap;
#[path = "study_copy/virtual_excerpts.rs"]
mod virtual_excerpts;

use normalize::{destination, resolve, vertical_extent, Source};
use records::{copy_records, copy_review_undo};
use remap::{add_workbook, source_maps, Rewrite};
use virtual_excerpts::copy_virtual;
use aexus_core::{models::now_millis, AexusDatabase};
use aexus_mind::Workbook;
use anyhow::{ensure, Context, Result};
use rusqlite::{params, TransactionBehavior};
use serde_json::{json, Value};
use std::collections::HashMap;

const MERGED_CANVAS_GAP: f64 = 96.0;

const TABLES: [&str; 8] = [
    "excerpts",
    "mindmap_nodes",
    "page_annotations",
    "pdf_extended_notes",
    "mindmap_frames",
    "cross_links",
    "flashcards",
    "review_logs",
];
type IdMap = HashMap<String, String>;

fn fresh() -> String {
    uuid::Uuid::new_v4().to_string().to_uppercase()
}
fn array(value: &Value) -> &[Value] {
    value.as_array().map_or(&[], Vec::as_slice)
}
fn id(value: &Value) -> Result<&str> {
    value["id"]
        .as_str()
        .filter(|s| !s.is_empty())
        .context("record lacks an ID")
}

#[derive(Default)]
struct Report {
    omissions: Vec<Value>,
    counts: HashMap<&'static str, usize>,
}
impl Report {
    fn omit(&mut self, source: &str, field: &str, key: &str) {
        self.omissions
            .push(json!({"sourceStudySetID":source,"field":field,"targetID":key}));
    }
}

pub(super) fn copy_studies(
    db: &AexusDatabase,
    source_tokens: &[String],
    title: Option<&str>,
    cloning: bool,
) -> Result<Value> {
    ensure!(
        if cloning {
            source_tokens.len() == 1
        } else {
            source_tokens.len() >= 2
        },
        "clone requires one study; merge requires at least two distinct studies"
    );
    db.with_conn(|connection| {
        let tx = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut source_ids = Vec::new();
        for token in source_tokens {
            let id = resolve(&tx, token)?;
            if !source_ids.contains(&id) {
                source_ids.push(id);
            }
        }
        ensure!(
            cloning || source_ids.len() >= 2,
            "merge requires at least two distinct studies"
        );
        let mut sources = source_ids
            .iter()
            .map(|id| Source::read(&tx, id.clone()))
            .collect::<Result<Vec<_>>>()?;
        let target = fresh();
        let now = now_millis();
        let study = destination(&tx, &mut sources, title, &target, now)?;
        tx.execute(
            "INSERT INTO study_sets(id,folder_id,title,is_trashed,updated_at,payload_json) VALUES(?,?,?,0,?,?)",
            params![target, study["folderID"].as_str(), study["title"].as_str(), now, study.to_string()],
        )?;
        if cloning {
            tx.execute(
                "INSERT INTO app_kv(key,value) SELECT 'reader.studySet.coverPaletteIndex.'||?2,value FROM app_kv WHERE key='reader.studySet.coverPaletteIndex.'||?1",
                params![source_ids[0], target],
            )?;
        }
        let maps = source_maps(&mut sources)?;
        let mut report = Report::default();
        let mut root_order = 0;
        let mut top: Option<f64> = None;
        let mut workbook = sources[0].workbook.clone();
        workbook["sheets"] = json!([]);
        workbook["resources"] = json!({});
        workbook["manifest"] = json!({});
        for source in &sources {
            let offset = vertical_extent(source).map_or(0., |(min, max)| {
                let delta = top.map_or(0., |end| end - min);
                top = Some(max + delta + MERGED_CANVAS_GAP);
                delta
            });
            let mut rewrite = Rewrite {
                source, maps: &maps, target: &target, report: &mut report,
            };
            copy_records(&tx, &mut rewrite, offset, &mut root_order, now)?;
            add_workbook(&mut workbook, &mut rewrite)?;
            copy_review_undo(&tx, &mut rewrite)?;
        }
        let workbook: Workbook = serde_json::from_value(workbook)?;
        aexus_core::db::write_workbook(&tx, &target, &workbook, Some(0))?;
        for source in &sources {
            copy_virtual(&tx, &mut Rewrite {
                source, maps: &maps, target: &target, report: &mut report,
            })?;
        }
        let count = |table: &str| report.counts.get(table).copied().unwrap_or(0);
        let result = json!({
            "studySet": study,
            "sourceStudySetIDs": source_ids,
            "nodeCount": count("mindmap_nodes"),
            "excerptCount": count("excerpts"),
            "annotationCount": count("page_annotations"),
            "frameCount": count("mindmap_frames"),
            "crossLinkCount": count("cross_links"),
            "flashcardCount": count("flashcards"),
            "reviewLogCount": count("review_logs"),
            "omittedInvalidReferenceCount": report.omissions.len(),
            "omittedReferences": report.omissions,
        });
        tx.commit()?;
        Ok(result)
    })
}

#[cfg(test)]
#[path = "study_copy/tests.rs"]
mod tests;
