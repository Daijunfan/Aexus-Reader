use super::{native_socket, study_set, Output};
use aexus_core::{
    db::study_layout::restyle, now_millis, AexusDatabase, MindMapLayoutStyle, SplitOrientation,
    StudySet, StudyViewMode,
};
use anyhow::{bail, ensure, Context, Result};
use rusqlite::{params, TransactionBehavior};
use serde_json::{json, Value};
use std::time::Duration;

#[derive(clap::Args)]
pub(super) struct Args {
    /// Study ID/prefix or positional orientation, mode or style.
    target: Option<String>,
    /// Layout preset following an explicit study ID.
    preset: Option<String>,
    #[arg(long, visible_aliases = ["study-set","study-set-id"])]
    studyset: Option<String>,
    #[arg(long, visible_aliases = ["split","ori","dir"])]
    orientation: Option<String>,
    #[arg(long, visible_alias = "view-mode")]
    mode: Option<String>,
    #[arg(long, visible_aliases = ["mindmap-style","layout"])]
    style: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    ratio: Option<f64>,
}

fn is_preset(s: &str) -> bool {
    orientation(s).is_some() || mode(s).is_some() || style(s).is_some()
}

impl Args {
    pub(super) fn mutates_history(&self) -> bool {
        self.preset.is_some()
            || self.target.as_deref().is_some_and(is_preset)
            || self.orientation.is_some()
            || self.mode.is_some()
            || self.style.is_some()
            || self.ratio.is_some()
    }
    pub(super) fn needs_live_host(&self) -> bool {
        self.studyset.is_none() && self.target.as_deref().filter(|t| !is_preset(t)).is_none()
    }
}

fn orientation(raw: &str) -> Option<SplitOrientation> {
    match raw.trim().to_lowercase().as_str() {
        "leftmaprightdoc" | "mapleft" | "rightleft" | "rl" | "classic" | "左脑图右文档" => {
            Some(SplitOrientation::LeftMapRightDoc)
        }
        "leftdocrightmap" | "docleft" | "leftright" | "lr" | "horizontal" | "左文档右脑图" => {
            Some(SplitOrientation::LeftDocRightMap)
        }
        "topdocbottommap" | "doctop" | "topbottom" | "tb" | "vertical" | "上文档下脑图" => {
            Some(SplitOrientation::TopDocBottomMap)
        }
        "topmapbottomdoc" | "maptop" | "bottomtop" | "bt" | "上脑图下文档" => {
            Some(SplitOrientation::TopMapBottomDoc)
        }
        _ => None,
    }
}

pub(super) fn mode(raw: &str) -> Option<StudyViewMode> {
    match raw.trim().to_lowercase().as_str() {
        "split" | "splitdocandmindmap" | "both" | "mapdoc" | "docmap" | "脑图分屏" => {
            Some(StudyViewMode::SplitDocAndMindMap)
        }
        "doc" | "doconly" | "reader" | "readeronly" | "阅读" | "文档" => {
            Some(StudyViewMode::DocOnly)
        }
        "map" | "mindmap" | "mindmaponly" | "纯脑图" => Some(StudyViewMode::MindMapOnly),
        "docoutline" | "splitdocandoutline" | "文档大纲" => {
            Some(StudyViewMode::SplitDocAndOutline)
        }
        "outline" | "outlineonly" | "大纲" => Some(StudyViewMode::OutlineOnly),
        "review" | "reviewmode" | "flashcards" | "flashcardreview" | "srs" | "复习" => {
            Some(StudyViewMode::ReviewMode)
        }
        _ => None,
    }
}

fn style(raw: &str) -> Option<MindMapLayoutStyle> {
    match raw.trim().to_lowercase().as_str() {
        "treeright" | "tree-right" | "tree" | "right" | "classic" | "经典脑图" | "树状脑图" => {
            Some(MindMapLayoutStyle::TreeRight)
        }
        "framework" | "brace" | "frame" | "框架" | "框架模式" | "框架大纲" => {
            Some(MindMapLayoutStyle::Framework)
        }
        "treedown" | "tree-down" | "down" | "org" | "vertical" | "纵向架构" | "组织架构树" => {
            Some(MindMapLayoutStyle::TreeDown)
        }
        "radial" | "star" | "center" | "放射发散" | "发散导图" => {
            Some(MindMapLayoutStyle::Radial)
        }
        "freeform" | "free" | "canvas" | "manual" | "自由画布" | "自由排布" => {
            Some(MindMapLayoutStyle::Freeform)
        }
        _ => None,
    }
}

pub(super) fn is_orientation(raw: &str) -> bool {
    orientation(raw).is_some()
}

pub(super) fn is_review_mode(raw: &str) -> bool {
    mode(raw) == Some(StudyViewMode::ReviewMode)
}

pub(super) fn live_options(
    target: String,
    mode: Option<String>,
    orientation: Option<String>,
    ratio: Option<f64>,
) -> Args {
    Args {
        target: None,
        preset: None,
        studyset: Some(target),
        mode,
        orientation,
        ratio,
        style: None,
    }
}

pub(super) fn apply(db: &AexusDatabase, args: Args, allow_live: bool) -> Result<Value> {
    let id_pos = args.target.as_deref().filter(|s| !is_preset(s));
    ensure!(
        !(id_pos.is_some() && args.studyset.is_some()),
        "give only one study ID"
    );
    let preset = match (args.target.as_deref(), args.preset.as_deref()) {
        (Some(p), None) if is_preset(p) => Some(p),
        (Some(p), Some(t)) if !is_preset(p) => Some(t),
        (_, Some(_)) => bail!("unexpected extra layout preset"),
        _ => None,
    };
    let id = if let Some(id) = args.studyset.as_deref().or(id_pos) {
        id.to_owned()
    } else {
        ensure!(allow_live, "supply the study ID with --offline");
        let reply =
            native_socket::request_control(db, "app.ping", json!({}), Duration::from_secs(2))
                .context("supply a study ID for an offline layout")?;
        reply["activeStudySetID"]
            .as_str()
            .context("the selected host has no active study")?
            .to_owned()
    };
    let old = study_set(db, &id, false)?;
    let mut ori = None;
    let mut vm = None;
    let mut ms = None;
    if let Some(p) = preset {
        if let Some(v) = orientation(p) {
            ori = Some(v)
        } else if let Some(v) = mode(p) {
            vm = Some(v)
        } else {
            ms = Some(style(p).with_context(|| format!("unknown layout preset {p:?}"))?)
        }
    }
    if let Some(s) = &args.orientation {
        ori = Some(orientation(s).with_context(|| format!("invalid split orientation {s:?}"))?);
    }
    if let Some(s) = &args.mode {
        vm = Some(mode(s).with_context(|| format!("invalid study mode {s:?}"))?);
    }
    if let Some(s) = &args.style {
        ms = Some(style(s).with_context(|| format!("invalid map style {s:?}"))?);
    }
    ensure!(
        vm != Some(StudyViewMode::ReviewMode),
        "review uses a separate route; use ui open-review"
    );
    if let Some(r) = args.ratio {
        ensure!(r.is_finite(), "ratio must be finite");
    }
    let mutated = ori.is_some() || vm.is_some() || ms.is_some() || args.ratio.is_some();
    let ratio = args
        .ratio
        .map(|v| v.clamp(0.15, 0.85))
        .unwrap_or(old.split_ratio);
    let orientation = ori.unwrap_or(old.split_orientation);
    let mode = vm.unwrap_or(old.view_mode);
    let style = ms.unwrap_or(old.layout_style);
    let count = if mutated {
        db.with_conn(|conn| {
            let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let raw: String = tx.query_row(
                "SELECT payload_json FROM study_sets WHERE id=?1 AND is_trashed=0",
                [&old.id],
                |row| row.get(0),
            )?;
            ensure!(serde_json::from_str::<StudySet>(&raw)? == old, "study changed; retry");
            let now = now_millis();
            let count = match ms {
                Some(style) => restyle(&tx, &old, style, now, None)?.0,
                None => 0,
            };
            let patch = json!({
                "splitOrientation": orientation,
                "viewMode": mode,
                "layoutStyle": style,
                "splitRatio": ratio,
                "updatedAt": now,
            });
            tx.execute(
                "UPDATE study_sets SET updated_at=?1, payload_json=json_patch(payload_json,?2) WHERE id=?3",
                params![now, patch.to_string(), old.id],
            )?;
            tx.commit()?;
            Ok(count)
        })?
    } else {
        0
    };
    let ipc_synced = mutated
        && allow_live
        && native_socket::request_control(
            db,
            "study.reload-layout",
            json!({"studySetID":old.id}),
            Duration::from_secs(8),
        )
        .ok()
        .is_some_and(|v| {
            v["studySetID"] == old.id
                && v["splitOrientation"] == json!(orientation)
                && v["splitRatio"]
                    .as_f64()
                    .is_some_and(|r| (r - ratio).abs() < 1e-7)
                && v["viewMode"] == json!(mode)
                && v["mindMapStyle"] == json!(style)
        });
    let report = json!({"studySetID":old.id,"studySetTitle":old.title,"viewMode":mode,"splitOrientation":orientation,"splitRatio":ratio,"mindMapStyle":style,"mutated":mutated,"repositionedNodeCount":count,"ipcSynced":ipc_synced});
    Ok(report)
}

pub(super) fn run(db: &AexusDatabase, out: &Output, args: Args, allow_live: bool) -> Result<()> {
    let report = apply(db, args, allow_live)?;
    if out.quiet {
        println!("{}", report["studySetID"].as_str().unwrap_or_default());
        return Ok(());
    }
    out.emit(&report, || {
        format!(
            "{}  {} · {} · {:.0}% · {}",
            report["studySetTitle"].as_str().unwrap_or_default(),
            report["viewMode"].as_str().unwrap_or_default(),
            report["splitOrientation"].as_str().unwrap_or_default(),
            report["splitRatio"].as_f64().unwrap_or_default() * 100.0,
            report["mindMapStyle"].as_str().unwrap_or_default()
        )
    })
}
