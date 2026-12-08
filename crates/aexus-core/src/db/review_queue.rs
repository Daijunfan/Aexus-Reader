use super::{read_setting, AexusDatabase};
use crate::models::now_millis;
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Connection};
use serde_json::{json, Map, Value};
use std::collections::HashSet;

const COMMAND: &str = "review.ui.command";
const APPLIED: &str = "review.ui.applied";

fn snapshot_fields(values: &Map<String, Value>) -> Result<()> {
    for (name, value) in values {
        let valid = match name.as_str() {
            "requestID" => value
                .as_str()
                .is_some_and(|id| uuid::Uuid::parse_str(id).is_ok()),
            "studySetID" | "cardID" => value
                .as_str()
                .is_some_and(|s| !s.trim().is_empty() && s.len() <= 256),
            "expiresAt" => value.as_f64().is_some_and(f64::is_finite),
            "tab" => matches!(
                value.as_str(),
                Some(
                    "deckHome"
                        | "dueStage"
                        | "cramAllStage"
                        | "incorrect"
                        | "cardBrowser"
                        | "statsHeatmap"
                )
            ),
            "rightDrawer" => matches!(
                value.as_str(),
                Some("closed" | "sourceCard" | "originalBookPDF" | "mindMapPosition" | "dualSplit")
            ),
            "sort" => matches!(
                value.as_str(),
                Some(
                    "dueDateAscending"
                        | "titleAlphabetical"
                        | "addedDateDescending"
                        | "sourcePageOrder"
                        | "difficultyDescending"
                        | "randomShuffle"
                )
            ),
            "isBackRevealed" | "leftSidebar" | "dueOnly" | "starredOnly" | "compact"
            | "multiSelect" => value.is_boolean(),
            "rating" => value.as_i64().is_some_and(|v| (0..=4).contains(&v)),
            "colorIndex" => value.as_i64().is_some_and(|v| (-1..=15).contains(&v)),
            "search" | "tag" | "documentID" | "deckName" => {
                value.as_str().is_some_and(|s| s.len() <= 4096)
            }
            "selectedCardIDs" => value.as_array().is_some_and(|ids| {
                ids.len() <= 1024
                    && ids.iter().all(|id| {
                        id.as_str()
                            .is_some_and(|s| !s.trim().is_empty() && s.len() <= 256)
                    })
            }),
            _ => false,
        };
        ensure!(valid, "invalid snapshot review field: {name}");
    }
    ensure!(values.len() > 3, "review command has no presentation state");
    Ok(())
}

fn check_selection(conn: &Connection, study: &str, value: &Value) -> Result<()> {
    let found: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM study_sets WHERE id=? AND is_trashed=0)",
        [study],
        |r| r.get(0),
    )?;
    ensure!(found, "snapshot study is unavailable");
    let mut card =
        conn.prepare("SELECT EXISTS(SELECT 1 FROM flashcards WHERE study_set_id=? AND id=?)")?;
    if let Some(id) = value["cardID"].as_str() {
        ensure!(
            card.query_row(params![study, id], |r| r.get::<_, bool>(0))?,
            "snapshot card belongs to another scope"
        );
    }
    if let Some(ids) = value["selectedCardIDs"].as_array() {
        ensure!(
            ids.is_empty() || value["multiSelect"] != false,
            "selection requires multi-select mode"
        );
        let mut seen = HashSet::new();
        for id in ids {
            let id = id.as_str().context("invalid selected card")?;
            ensure!(
                seen.insert(id) && card.query_row(params![study, id], |r| r.get::<_, bool>(0))?,
                "invalid or duplicate selected card"
            );
        }
    }
    if let Some(doc) = value["documentID"].as_str().filter(|s| !s.is_empty()) {
        let valid:bool=conn.query_row("SELECT EXISTS(SELECT 1 FROM flashcards WHERE study_set_id=? AND json_extract(payload_json,'$.documentID')=?)",
            params![study,doc],|r|r.get(0))?;
        ensure!(
            valid,
            "snapshot document is not a card source in this study"
        );
    }
    Ok(())
}

impl AexusDatabase {
    pub fn review_ui_state(&self) -> Result<Value> {
        self.with_conn(|conn|Ok(conn.query_row("SELECT
            (SELECT value FROM app_kv WHERE key=?1),(SELECT value FROM app_kv WHERE key=?2)",[COMMAND,APPLIED],|row|
                Ok(json!({"command":row.get::<_,Option<String>>(0)?,"applied":row.get::<_,Option<String>>(1)?})))?))
    }

    pub fn queue_snapshot_review_state(
        &self,
        expected: Option<&str>,
        command: &str,
        snapshot_deadline: i64,
    ) -> Result<bool> {
        ensure!(
            command.len() <= 64 * 1024,
            "review snapshot command too large"
        );
        let value: Value = serde_json::from_str(command)?;
        snapshot_fields(
            value
                .as_object()
                .context("review state must be an object")?,
        )?;
        let study = value["studySetID"]
            .as_str()
            .context("missing snapshot study")?;
        let id = value["requestID"]
            .as_str()
            .context("missing review request ID")?;
        let expires = value["expiresAt"]
            .as_f64()
            .context("review snapshot requires expiry")?;
        self.with_transaction(|conn|{
            let now=now_millis();
            ensure!(now<(snapshot_deadline as f64) && expires>now && expires<=now+30_000.0,"review snapshot expired or outside its lifetime");
            let current=read_setting(conn,COMMAND)?;
            if current.as_deref()!=expected {return Ok(false);}
            check_selection(conn,study,&value)?;
            if let Some(raw)=current.as_deref(){
                if raw==command {return Ok(true);}
                let previous=serde_json::from_str::<Value>(raw).ok();
                let expired=previous.as_ref().and_then(|s|s["expiresAt"].as_f64()).is_some_and(|expiry|expiry<=now);
                if !expired{return Ok(false);}
            }
            if read_setting(conn,APPLIED)?.and_then(|raw|serde_json::from_str::<Value>(&raw).ok())
                .is_some_and(|prior|prior["requestID"].as_str()==Some(id) && prior["applied"]==true){return Ok(false);}
            conn.execute("INSERT INTO app_kv(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",params![COMMAND,command])?;
            Ok(true)
        })
    }
}
