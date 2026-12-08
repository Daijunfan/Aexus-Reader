//! Native frame and relationship commands share one transactional workbook edit with the database rows.
use super::*;
use aexus_mind::{Boundary, Relationship, Sheet};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde_json::Value;

#[derive(clap::Args)]
pub(super) struct FrameCreate {
    #[arg(long, short = 't', default_value = "知识分组")]
    title: String,
    #[arg(long, visible_alias = "node", value_delimiter = ',')]
    nodes: Vec<String>,
    #[arg(long, visible_alias = "bounds", allow_hyphen_values = true)]
    rect: Option<String>,
    #[arg(long, short = 'c', default_value = "7")]
    color: String,
}
#[derive(clap::Args)]
pub(super) struct LinkCreate {
    #[arg(long, visible_alias = "source")]
    from: String,
    #[arg(long, visible_alias = "target")]
    to: String,
    #[arg(long, visible_alias = "title", default_value = "")]
    label: String,
    #[arg(long, default_value = "curvedArrow")]
    style: String,
    #[arg(long)]
    bidirectional: bool,
    #[arg(long, short = 'c', default_value = "8")]
    color: String,
}
#[derive(clap::Subcommand)]
pub(super) enum Flat {
    #[command(visible_alias = "frame-add")]
    FrameCreate {
        #[command(flatten)]
        args: FrameCreate,
        #[arg(long)]
        studyset: Option<String>,
    },
    FrameList {
        #[arg(long)]
        studyset: Option<String>,
    },
    FrameDelete {
        id: String,
        #[arg(long)]
        studyset: Option<String>,
    },
    #[command(visible_alias = "link-add")]
    LinkCreate {
        #[command(flatten)]
        args: LinkCreate,
        #[arg(long)]
        studyset: Option<String>,
    },
    LinkList {
        #[arg(long)]
        studyset: Option<String>,
    },
    LinkDelete {
        id: String,
        #[arg(long)]
        studyset: Option<String>,
    },
}
impl Flat {
    pub(super) fn mutates(&self) -> bool {
        !matches!(self, Self::FrameList { .. } | Self::LinkList { .. })
    }
    pub(super) fn run(self, db: &AexusDatabase, out: &Output) -> Result<()> {
        let (study, action) = match self {
            Self::FrameCreate { args, studyset } => {
                (studyset, GraphAction::Frame(FrameAction::Create(args)))
            }
            Self::FrameList { studyset } => (studyset, GraphAction::Frame(FrameAction::List)),
            Self::FrameDelete { id, studyset } => {
                (studyset, GraphAction::Frame(FrameAction::Delete { id }))
            }
            Self::LinkCreate { args, studyset } => {
                (studyset, GraphAction::Link(LinkAction::Create(args)))
            }
            Self::LinkList { studyset } => (studyset, GraphAction::Link(LinkAction::List)),
            Self::LinkDelete { id, studyset } => {
                (studyset, GraphAction::Link(LinkAction::Delete { id }))
            }
        };
        run(db, out, study.as_deref(), action)
    }
}

fn manual_rect(raw: &str) -> Result<CodableRect> {
    let v: Vec<f64> = raw
        .split(',')
        .map(|s| s.trim().parse::<f64>())
        .collect::<std::result::Result<_, _>>()?;
    anyhow::ensure!(
        v.len() == 4 && v.iter().all(|v| v.is_finite()) && v[2] > 0.0 && v[3] > 0.0,
        "frame rectangle requires x,y,positive width,positive height"
    );
    Ok(CodableRect {
        x: v[0],
        y: v[1],
        width: v[2],
        height: v[3],
        is_normalized: false,
    })
}

fn members_rect(c: &Connection, study: &str, sheet: &Sheet, ids: &[String]) -> Result<CodableRect> {
    if ids.is_empty() {
        return Ok(CodableRect {
            x: 100.0,
            y: 100.0,
            width: 420.0,
            height: 260.0,
            is_normalized: false,
        });
    }
    let mut expanded = sheet.clone();
    fn expand(t: &mut aexus_mind::Topic) {
        t.collapsed = false;
        for child in &mut t.children {
            expand(child)
        }
    }
    expand(&mut expanded.root);
    for t in &mut expanded.floating {
        expand(t);
    }
    let scene = aexus_mind::layout::compute_sheet_layout(&expanded, false);
    let mut bounds: Option<(f64, f64, f64, f64)> = None;
    for key in ids {
        let t = sheet.find(key).context("frame member disappeared")?;
        let native: Option<(f64, f64, f64, f64)> = c
            .query_row(
                "SELECT x,y,width,height FROM mindmap_nodes WHERE id=? AND study_set_id=?",
                params![excerpt_merge::row_key(t), study],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .optional()?;
        let (x, y, w, h) = match native {
            Some(r) => r,
            None => {
                let n = scene
                    .nodes
                    .iter()
                    .find(|n| n.id == *key)
                    .context("frame member has no geometry")?;
                (n.x, n.y, n.width, n.height)
            }
        };
        bounds = Some(match bounds {
            None => (x, y, x + w, y + h),
            Some((a, b, d, e)) => (a.min(x), b.min(y), d.max(x + w), e.max(y + h)),
        });
    }
    let (x, y, right, bottom) = bounds.context("empty frame bounds")?;
    Ok(CodableRect {
        x: x - 26.0,
        y: y - 32.0,
        width: right - x + 52.0,
        height: bottom - y + 64.0,
        is_normalized: false,
    })
}

fn insert_frame(c: &Connection, study: &str, wb: &mut Workbook, a: FrameCreate) -> Result<Value> {
    let color = excerpt_merge::color(&a.color)?;
    let swatch = &aexus_core::tokens::highlight_palette()[color as usize];
    let mut ids = Vec::new();
    let mut sheet = None;
    for token in a.nodes {
        let (i, id) = resolve_topic(wb, &token)?;
        anyhow::ensure!(
            *sheet.get_or_insert(i) == i,
            "frame members must belong to the same sheet"
        );
        if !ids.contains(&id) {
            ids.push(id);
        }
    }
    let s = wb
        .sheets
        .get_mut(sheet.unwrap_or(0))
        .context("no study sheet")?;
    let rect = match &a.rect {
        Some(v) => manual_rect(v)?,
        None => members_rect(c, study, s, &ids)?,
    };
    let members = ids
        .iter()
        .map(|key| {
            s.find(key)
                .map(|t| excerpt_merge::row_key(t).to_owned())
                .context("missing frame member")
        })
        .collect::<Result<Vec<_>>>()?;
    let pinned = a.rect.is_some() || ids.is_empty();
    let mut b = Boundary::new(ids, nonempty(&a.title, "frame title")?);
    b.border_color = Some(swatch.base.to_owned());
    b.fill_color = Some(swatch.card_tint_light.to_owned());
    b.native_fields
        .insert("aexus.margin.colorIndex".into(), json!(color));
    if pinned {
        b.native_fields.insert(
            "aexus.margin.frameRect".into(),
            json!({"x":rect.x,"y":rect.y,"width":rect.width,"height":rect.height}),
        );
    }
    let row = MindMapFrame {
        id: b.id.clone(),
        study_set_id: study.to_owned(),
        child_mind_map_owner_id: s
            .extras
            .get("aexus.margin.childMapID")
            .and_then(Value::as_str)
            .map(str::to_owned),
        title: b.title.clone(),
        node_ids: members,
        rect,
        color_index: color,
        created_at: now_millis(),
    };
    let mut native = serde_json::to_value(&row)?;
    if pinned && !row.node_ids.is_empty() {
        native["aexus.margin.frameRect"] = b.native_fields["aexus.margin.frameRect"].clone();
    }
    let merged = joined(serde_json::to_value(&b)?, native.clone());
    c.execute(
        "INSERT INTO mindmap_frames(id,study_set_id,payload_json) VALUES(?,?,?)",
        params![row.id, study, native.to_string()],
    )?;
    s.boundaries.push(b);
    Ok(merged)
}

fn update_details(topic: &mut Topic, to: &str, connected: bool) {
    if let Some(value) = topic
        .extras
        .get_mut("aexus.margin.nodeDetails")
        .filter(|v| v.is_object())
    {
        let mut ids = excerpt_merge::strings(value.get("linkedNodeIDs"));
        if connected {
            if !ids.iter().any(|id| id == to) {
                ids.push(to.to_owned());
            }
        } else {
            ids.retain(|id| id != to);
        }
        value["linkedNodeIDs"] = json!(ids);
        value["updatedAt"] = json!(now_millis());
    }
}
fn update_neighbor(
    c: &Connection,
    study: &str,
    from: &str,
    to: &str,
    connected: bool,
) -> Result<()> {
    let payload: Option<String> = c
        .query_row(
            "SELECT payload_json FROM mindmap_nodes WHERE id=? AND study_set_id=?",
            params![from, study],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(payload) = payload {
        let mut row: Value = serde_json::from_str(&payload)?;
        let mut ids = excerpt_merge::strings(row.get("linkedNodeIDs"));
        if connected {
            if !ids.iter().any(|x| x == to) {
                ids.push(to.to_owned());
            }
        } else {
            ids.retain(|x| x != to);
        }
        let now = now_millis();
        row["linkedNodeIDs"] = json!(ids);
        row["updatedAt"] = json!(now);
        c.execute(
            "UPDATE mindmap_nodes SET updated_at=?,payload_json=? WHERE id=? AND study_set_id=?",
            params![now, serde_json::to_string(&row)?, from, study],
        )?;
    }
    Ok(())
}
fn insert_link(c: &Connection, study: &str, wb: &mut Workbook, a: LinkCreate) -> Result<Value> {
    let (i, from) = resolve_topic(wb, &a.from)?;
    let (j, to) = resolve_topic(wb, &a.to)?;
    anyhow::ensure!(
        i == j && from != to,
        "cross-link endpoints must be distinct topics on the same study sheet"
    );
    let s = &mut wb.sheets[i];
    let src = excerpt_merge::row_key(s.find(&from).context("missing source")?).to_owned();
    let dst = excerpt_merge::row_key(s.find(&to).context("missing target")?).to_owned();
    let color = excerpt_merge::color(&a.color)?;
    let style = if a.bidirectional {
        CrossLinkStyle::Bidirectional
    } else {
        match a.style.to_ascii_lowercase().as_str() {
            "curvedarrow" | "curved" | "arrow" | "single" => CrossLinkStyle::CurvedArrow,
            "both" | "double" | "bidirectional" => CrossLinkStyle::Bidirectional,
            "dashed" | "dash" => CrossLinkStyle::Dashed,
            _ => anyhow::bail!("unknown relationship style {}", a.style),
        }
    };
    let mut rel = Relationship::new(&from, &to, &a.label);
    rel.line_style = Some(
        if style == CrossLinkStyle::Dashed {
            "dashed"
        } else {
            "solid"
        }
        .into(),
    );
    if style == CrossLinkStyle::Bidirectional {
        rel.start_arrow = Some("arrow".into());
    }
    rel.line_color = Some(
        aexus_core::tokens::highlight_palette()[color as usize]
            .base
            .to_owned(),
    );
    rel.native_fields
        .insert("aexus.margin.colorIndex".into(), json!(color));
    let row = CrossLink {
        id: rel.id.clone(),
        study_set_id: study.to_owned(),
        source_node_id: src.clone(),
        target_node_id: dst.clone(),
        label: a.label,
        color_index: color,
        style,
        control_offset: CodablePoint { x: 0.0, y: 0.0 },
        created_at: now_millis(),
    };
    c.execute("INSERT INTO cross_links(id,study_set_id,source_node_id,target_node_id,payload_json) VALUES(?,?,?,?,?)",params![row.id,study,src,dst,serde_json::to_string(&row)?])?;
    update_neighbor(c, study, &src, &dst, true)?;
    update_neighbor(c, study, &dst, &src, true)?;
    let merged = joined(serde_json::to_value(&rel)?, serde_json::to_value(&row)?);
    if let Some(t) = s.find_mut(&from) {
        update_details(t, &dst, true);
    }
    if let Some(t) = s.find_mut(&to) {
        update_details(t, &src, true);
    }
    s.relationships.push(rel);
    Ok(merged)
}

fn joined(mut graph: Value, native: Value) -> Value {
    if let (Some(dst), Value::Object(src)) = (graph.as_object_mut(), native) {
        dst.extend(src);
    }
    graph
}

fn records(c: &Connection, study: &str, wb: &Workbook, frames: bool) -> Result<Vec<Value>> {
    let table = if frames {
        "mindmap_frames"
    } else {
        "cross_links"
    };
    let mut q = c.prepare(&format!(
        "SELECT payload_json FROM {table} WHERE study_set_id=? ORDER BY rowid"
    ))?;
    let mut found = std::collections::BTreeMap::new();
    for raw in q.query_map([study], |r| r.get::<_, String>(0))? {
        let row: Value = serde_json::from_str(&raw?)?;
        found.insert(
            row["id"]
                .as_str()
                .context("native annotation has no ID")?
                .to_ascii_lowercase(),
            row,
        );
    }
    let mut result = Vec::new();
    for s in &wb.sheets {
        let items = if frames {
            s.boundaries
                .iter()
                .map(serde_json::to_value)
                .collect::<serde_json::Result<Vec<_>>>()?
        } else {
            s.relationships
                .iter()
                .map(serde_json::to_value)
                .collect::<serde_json::Result<Vec<_>>>()?
        };
        for mut obj in items {
            let id = obj["id"]
                .as_str()
                .context("missing annotation ID")?
                .to_owned();
            let native_id = obj
                .get(if frames {
                    "aexus.margin.legacyFrameID"
                } else {
                    "aexus.margin.legacyLinkID"
                })
                .and_then(Value::as_str)
                .unwrap_or(&id)
                .to_ascii_lowercase();
            if let Some(native) = found.remove(&native_id) {
                obj = joined(obj, native);
            }
            result.push(obj);
        }
    }
    result.extend(found.into_values());
    Ok(result)
}

fn delete(
    c: &Connection,
    wb: &mut Workbook,
    study: &str,
    frames: bool,
    token: &str,
) -> Result<Value> {
    let rows = records(c, study, wb, frames)?;
    let ix = select(
        token,
        rows.iter().map(|v| {
            (
                v["id"].as_str().unwrap_or(""),
                v["title"].as_str().or(v["label"].as_str()).unwrap_or(""),
            )
        }),
        if frames { "frame" } else { "link" },
    )?;
    let row = &rows[ix];
    let id = row["id"].as_str().context("missing annotation ID")?;
    let same = |value: &str, metadata: &std::collections::HashMap<String, Value>| {
        value.eq_ignore_ascii_case(id)
            || metadata
                .get(if frames {
                    "aexus.margin.legacyFrameID"
                } else {
                    "aexus.margin.legacyLinkID"
                })
                .and_then(Value::as_str)
                .is_some_and(|v| v.eq_ignore_ascii_case(id))
    };
    for sheet in &mut wb.sheets {
        if frames {
            sheet.boundaries.retain(|b| !same(&b.id, &b.native_fields));
        } else {
            sheet
                .relationships
                .retain(|r| !same(&r.id, &r.native_fields));
        }
    }
    if frames {
        c.execute(
            "DELETE FROM mindmap_frames WHERE study_set_id=? AND id=? COLLATE NOCASE",
            params![study, id],
        )?;
    } else {
        c.execute(
            "DELETE FROM cross_links WHERE study_set_id=? AND id=? COLLATE NOCASE",
            params![study, id],
        )?;
        if let (Some(src), Some(dst)) = (row["sourceNodeID"].as_str(), row["targetNodeID"].as_str())
        {
            let keep:bool=c.query_row("SELECT EXISTS(SELECT 1 FROM cross_links WHERE study_set_id=?1 AND ((source_node_id=?2 AND target_node_id=?3) OR (source_node_id=?3 AND target_node_id=?2)))",params![study,src,dst],|r|r.get(0))?;
            if !keep {
                update_neighbor(c, study, src, dst, false)?;
                update_neighbor(c, study, dst, src, false)?;
                for (key, other) in [(src, dst), (dst, src)] {
                    if let Ok((i, topic)) = resolve_topic(wb, key) {
                        if let Some(t) = wb.sheets[i].find_mut(&topic) {
                            update_details(t, other, false);
                        }
                    }
                }
            }
        }
    }
    Ok(json!({"id":id,"deleted":true}))
}

pub(super) fn run(
    db: &AexusDatabase,
    out: &Output,
    scope: Option<&str>,
    action: GraphAction,
) -> Result<()> {
    let frames = matches!(&action, GraphAction::Frame(_));
    let del = match &action {
        GraphAction::Frame(FrameAction::Delete { id })
        | GraphAction::Link(LinkAction::Delete { id }) => Some(id.clone()),
        _ => None,
    };
    let global = del.is_some() && scope.is_none();
    let studies = if global {
        db.list_study_sets(false)?
    } else {
        vec![selected_study(db, scope)?]
    };
    let listing = matches!(
        &action,
        GraphAction::Frame(FrameAction::List) | GraphAction::Link(LinkAction::List)
    );
    let value = db.with_conn(|c| {
        let tx = c.transaction_with_behavior(if listing {
            TransactionBehavior::Deferred
        } else {
            TransactionBehavior::Immediate
        })?;
        let mut hits = Vec::new();
        for candidate in &studies {
            let latest: String = tx.query_row(
                "SELECT payload_json FROM study_sets WHERE id=? AND coalesce(is_trashed,0)=0",
                [&candidate.id],
                |r| r.get(0),
            )?;
            let study: StudySet = serde_json::from_str(&latest)?;
            let wb = aexus_core::db::snapshot_study_workbook(&tx, &study)?;
            if global {
                let token = del.as_deref().context("missing annotation selector")?;
                let found = records(&tx, &study.id, &wb, frames)?.iter().any(|v| {
                    v["id"].as_str().is_some_and(|s| {
                        s.to_ascii_lowercase()
                            .starts_with(&token.to_ascii_lowercase())
                    }) || v["title"].as_str().or(v["label"].as_str()) == Some(token)
                });
                if !found {
                    continue;
                }
            }
            hits.push((study.id, wb));
        }
        anyhow::ensure!(
            hits.len() == 1,
            "annotation scope is missing or ambiguous; use --studyset"
        );
        let (id, mut wb) = hits.pop().context("missing study")?;
        if listing {
            return Ok(json!(records(&tx, &id, &wb, frames)?));
        }
        let mut value = match action {
            GraphAction::Frame(FrameAction::Create(a)) => insert_frame(&tx, &id, &mut wb, a)?,
            GraphAction::Link(LinkAction::Create(a)) => insert_link(&tx, &id, &mut wb, a)?,
            GraphAction::Frame(FrameAction::Delete { id: t })
            | GraphAction::Link(LinkAction::Delete { id: t }) => {
                delete(&tx, &mut wb, &id, frames, &t)?
            }
            _ => unreachable!(),
        };
        let revision: i64 = tx.query_row(
            "SELECT coalesce((SELECT revision FROM study_mind_maps WHERE study_set_id=?),0)",
            [&id],
            |r| r.get(0),
        )?;
        value["revision"] = json!(aexus_core::db::write_workbook(
            &tx,
            &id,
            &wb,
            Some(revision)
        )?);
        tx.commit()?;
        Ok(value)
    })?;
    out.emit(&value, || value.to_string())
}
