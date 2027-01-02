use super::*;
use anyhow::Context;
use rusqlite::{params, TransactionBehavior};
use serde_json::Value;
use std::time::Duration;

#[derive(Subcommand)]
pub(super) enum Action {
    #[command(visible_aliases=["activate","select"])]
    Open {
        study: String,
        #[arg(long, alias = "document")]
        doc: Option<String>,
    },
    #[command(visible_aliases=["set-theme","appearance"])]
    Theme {
        #[arg(conflicts_with = "explicit")]
        preset: Option<String>,
        #[arg(long = "theme", alias = "preset")]
        explicit: Option<String>,
    },
    #[command(visible_aliases=["status","workspace"])]
    State {
        #[arg(conflicts_with = "studyset")]
        id: Option<String>,
        #[arg(long)]
        studyset: Option<String>,
    },
}
impl Action {
    pub(super) fn mutates(&self) -> bool {
        matches!(
            self,
            Self::Open { .. }
                | Self::Theme {
                    preset: Some(_),
                    ..
                }
                | Self::Theme {
                    explicit: Some(_),
                    ..
                }
        )
    }
}

pub(super) fn optional_live(
    db: &AexusDatabase,
    offline: bool,
    command: &str,
    args: Value,
) -> Result<Option<Value>> {
    if offline {
        return Ok(None);
    }
    match native_socket::request_control(db, command, args, Duration::from_secs(7)) {
        Ok(reply) => Ok(Some(reply)),
        Err(e)
            if !native_socket::is_explicit()
                && matches!(
                    e.to_string().as_str(),
                    "no_live_host: this library has no active desktop window"
                        | "no_live_host: desktop endpoint is unavailable"
                ) =>
        {
            Ok(None)
        }
        Err(e) => Err(e),
    }
}

pub(super) struct MindSelection {
    pub sheet_index: usize,
    pub topic_id: Option<String>,
}

/// An empty current selection takes precedence over a previously saved focus.
pub(super) fn mind_selection(db: &AexusDatabase, study_id: &str) -> Option<MindSelection> {
    let status = native_socket::request_control(db, "mind.status", json!({}), Duration::from_secs(2)).ok()?;
    if status["studySetID"] != study_id {
        return None;
    }
    Some(MindSelection {
        sheet_index: usize::try_from(status["sheetIndex"].as_u64()?).ok()?,
        topic_id: status["selectedNodeIDs"][0].as_str()
            .or_else(|| status["focusedNodeID"].as_str()).map(str::to_owned),
    })
}

fn theme_titles(theme: ThemePreset) -> (&'static str, &'static str) {
    match theme {
        ThemePreset::LightWhite => ("浅色白", "白色"),
        ThemePreset::DarkBlack => ("深色黑", "暗黑"),
        ThemePreset::SoftGray => ("柔和灰", "灰色"),
        ThemePreset::WarmParchment => ("暖黄羊皮纸", "棕褐色"),
        ThemePreset::EyeCareGreen => ("护眼绿", "绿色"),
    }
}
fn parse_theme(raw: &str) -> Result<ThemePreset> {
    ThemePreset::from_str_loose(raw)
        .or_else(|| match raw.trim().to_lowercase().as_str() {
            "paper" | "default" | "浅色" | "浅色白" => Some(ThemePreset::LightWhite),
            "night" | "深色" | "深色黑" => Some(ThemePreset::DarkBlack),
            "柔和灰" => Some(ThemePreset::SoftGray),
            "warm" | "羊皮纸" | "暖黄羊皮纸" => Some(ThemePreset::WarmParchment),
            _ => None,
        })
        .context("unknown theme preset")
}
fn saved_theme(db: &AexusDatabase) -> Result<ThemePreset> {
    parse_theme(
        PreferenceCatalog::get(db, "theme")?
            .as_deref()
            .unwrap_or("lightWhite"),
    )
}

pub(super) fn run(db: &AexusDatabase, out: &Output, action: Action, offline: bool) -> Result<()> {
    match action {
        Action::State { id, studyset } => state(db, out, id.or(studyset), offline),
        Action::Open { study, doc } => open(db, out, &study, doc.as_deref(), offline),
        Action::Theme { preset, explicit } => {
            let value = preset.or(explicit);
            let theme = if let Some(input) = &value {
                parse_theme(input)?
            } else {
                saved_theme(db)?
            };
            let synced = if value.is_some() {
                PreferenceCatalog::set(db, "theme", theme.as_str())?;
                optional_live(
                    db,
                    offline,
                    "app.set-theme",
                    json!({"theme":theme.as_str()}),
                )?
                .is_some()
            } else {
                false
            };
            let palette = aexus_core::tokens::theme_palette(theme);
            let (name, short) = theme_titles(theme);
            let rec = json!({"preset":theme,"displayTitle":name,"readerShortTitle":short,"isDark":palette.is_dark,"paperBackgroundHex":palette.reader_paper_background,"mindMapBackgroundHex":palette.mind_map_background,"sidebarBackgroundHex":palette.sidebar_background,"toolbarBackgroundHex":palette.toolbar_background,"mutated":value.is_some(),"ipcSynced":synced});
            if out.quiet {
                return out.emit(&theme.as_str(), || short.to_owned());
            }
            out.emit(&rec, || format!("{name} ({})", theme.as_str()))
        }
    }
}

fn open(
    db: &AexusDatabase,
    out: &Output,
    token: &str,
    mount: Option<&str>,
    offline: bool,
) -> Result<()> {
    let id = study_set(db, token, false)?.id;
    let mount = mount
        .map(|s| document(db, s, false).map(|d| d.id))
        .transpose()?;
    let study=db.with_conn(|conn|{
        let tx=conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let raw:String=tx.query_row("SELECT payload_json FROM study_sets WHERE id=?1 AND is_trashed=0",[&id],|r|r.get(0))?;
        let mut value:Value=serde_json::from_str(&raw)?;
        if let Some(doc)=mount{
            let exists:bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM documents WHERE id=?1 AND is_trashed=0)",[&doc],|r|r.get(0))?;
            anyhow::ensure!(exists,"source document was removed");
            if value["documentIDs"].is_null(){value["documentIDs"]=json!([]);}
            let ids=value["documentIDs"].as_array_mut().context("invalid mounted document list")?;
            if !ids.iter().any(|v|v.as_str()==Some(&doc)){ids.push(json!(doc));}
            value["activeDocumentID"]=json!(doc);let now=now_millis();value["updatedAt"]=json!(now);
            tx.execute("UPDATE study_sets SET updated_at=?2,payload_json=?3 WHERE id=?1",params![id,now,value.to_string()])?;
        }
        for (key,val) in [("active_studyset_id",id.as_str()),("workspace_mode","studySets")]{
            tx.execute("INSERT INTO app_kv(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",params![key,val])?;
        }
        let study:StudySet=serde_json::from_value(value)?;tx.commit()?;Ok(study)
    })?;
    let reply = optional_live(db, offline, "app.open", json!({"studySetID":id}))?;
    let theme = saved_theme(db)?;
    let payload = json!({"studySet":study,"activeDocumentID":study.active_document_id.as_ref().or_else(||study.document_ids.first()),"viewMode":study.view_mode,"splitOrientation":study.split_orientation,"splitRatio":study.split_ratio,"theme":reply.as_ref().and_then(|v|v["activeTheme"].as_str()).unwrap_or(theme.as_str()),"ipcSynced":reply.is_some()});
    out.emit(&payload, || format!("{}  {}", study.id, study.title))
}

fn state(db: &AexusDatabase, out: &Output, requested: Option<String>, offline: bool) -> Result<()> {
    let live = optional_live(db, offline, "app.status", json!({}))?;
    let l = live.as_ref().unwrap_or(&Value::Null);
    let live_study = l["activeStudySetID"].as_str();
    let study = if let Some(token) = requested.as_deref() {
        Some(study_set(db, token, false)?)
    } else if l.pointer("/activeRoute/kind").and_then(Value::as_str) == Some("study") {
        live_study
            .map(|id| db.get_study_set(id))
            .transpose()?
            .flatten()
            .filter(|s| !s.is_trashed)
    } else {
        None
    };
    let sid = study.as_ref().map(|s| s.id.as_str());
    let matching = requested.is_none() || sid == live_study;
    let ids = study
        .as_ref()
        .map(|s| s.document_ids.clone())
        .unwrap_or_else(|| {
            if matching {
                l["openReaderDocumentIDs"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_str)
                    .map(str::to_owned)
                    .collect()
            } else {
                vec![]
            }
        });
    let mut docs = Vec::new();
    for id in ids {
        if let Some(mut doc) = db.get_document(&id)?.filter(|d| !d.is_trashed) {
            ai_guard::sanitize_document(&mut doc);
            docs.push(doc);
        }
    }
    let live_doc = matching.then(|| l["activeDocumentID"].as_str()).flatten();
    let active = live_doc
        .or_else(|| study.as_ref()?.active_document_id.as_deref())
        .or_else(|| docs.first().map(|d| d.id.as_str()));
    let doc = active.map(|id| db.get_document(id)).transpose()?.flatten();
    let page = live_doc
        .and_then(|_| l["activePageIndex"].as_i64())
        .unwrap_or_else(|| doc.as_ref().map_or(0, |d| i64::from(d.current_page)));
    let standalone = (requested.is_none()
        && l.pointer("/activeRoute/kind").and_then(Value::as_str) == Some("document"))
    .then_some(live_doc)
    .flatten();
    let deck = (requested.is_none())
        .then(|| l["activeReviewDeckID"].as_str())
        .flatten();
    let count=db.with_conn(|conn|{
        let mut result=json!({});
        for (table,name) in [("excerpts","excerptCount"),("page_annotations","annotationCount")]{
            let n:i64=conn.query_row(&format!("SELECT count(*) FROM {table} WHERE (?1 IS NOT NULL AND study_set_id=?1) OR (?1 IS NULL AND ?2 IS NOT NULL AND study_set_id='' AND document_id=?2)"),params![sid,standalone],|r|r.get(0))?;
            result[name]=json!(n);
        }
        for (name,sql) in [("flashcardCount","SELECT count(*) FROM flashcards WHERE study_set_id=?1"),("dueFlashcardCount","SELECT count(*) FROM flashcards WHERE study_set_id=?1 AND due_at<=?2")]{
            let n:i64=if name=="dueFlashcardCount"{conn.query_row(sql,params![sid.or(deck),now_millis()],|r|r.get(0))?}else{conn.query_row(sql,[sid.or(deck)],|r|r.get(0))?};
            result[name]=json!(n);
        }
        Ok(result)
    })?;
    let mut counts = count;
    let book = sid
        .map(|id| db.get_study_workbook(id))
        .transpose()?
        .flatten();
    let (mut nodes, mut frames, mut links) = (0, 0, 0);
    if let Some((_, wb)) = book {
        nodes = all_topics(&wb).count();
        for sh in &wb.sheets {
            frames += sh.boundaries.len();
            links += sh.relationships.len();
        }
    }
    counts["nodeCount"] = json!(nodes);
    counts["frameCount"] = json!(frames);
    counts["crossLinkCount"] = json!(links);
    counts["mountedDocumentCount"] = json!(docs.len());
    let setting = |stem: &str| -> Result<Option<String>> {
        if let Some(id) = sid {
            db.get_kv(&format!("{stem}_{id}"))
        } else {
            Ok(None)
        }
    };
    let preset = l["activeTheme"]
        .as_str()
        .map(parse_theme)
        .transpose()?
        .unwrap_or(saved_theme(db)?);
    let map = sid.filter(|_| matching && live.is_some()).and_then(|id| mind_selection(db, id));
    let focused = match map {
        Some(selection) => selection.topic_id,
        None => matching.then(|| l["focusedNodeID"].as_str()).flatten()
            .map(str::to_owned).or(setting("focused_node")?),
    };
    let info = json!({"activeRoute":l["activeRoute"],"activeReviewDeckID":deck,"isMindMapVisible":l["isMindMapVisible"],"openReaderDocumentIDs":l["openReaderDocumentIDs"],
    "activeStudySet":study,"workspaceMode":l["activeWorkspaceMode"].as_str().unwrap_or("unknown"),"theme":preset,"themeDisplayTitle":theme_titles(preset).0,
    "viewMode":study.as_ref().map(|s|s.view_mode),"splitOrientation":study.as_ref().map(|s|s.split_orientation),"splitRatio":study.as_ref().map(|s|s.split_ratio),
    "mindMapLayoutStyle":study.as_ref().map(|s|s.layout_style),"mountedDocuments":docs,"activeDocumentID":active,"activePageIndex":page,
    "focusedNodeID":focused,"focusedBranchNodeID":setting("focused_branch")?,"activeChildMindMapOwnerID":setting("active_child_map")?,
    "counts":counts,"guiOnline":live.is_some(),"guiPID":l["pid"]});
    if out.quiet {
        return out.emit(&sid.unwrap_or(""), String::new);
    }
    out.emit(&info, || {
        format!(
            "{} — {} documents, {nodes} nodes",
            study.as_ref().map_or("Workspace", |s| s.title.as_str()),
            docs.len()
        )
    })
}
