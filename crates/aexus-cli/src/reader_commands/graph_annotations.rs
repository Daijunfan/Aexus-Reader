//! Native frame and relationship commands share one transactional workbook edit with the database rows.
use super::*;
use aexus_core::db::{frame_member_rect, GraphAnnotationEdit};
use aexus_mind::{Boundary, Relationship};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde_json::Value;

#[derive(clap::Args)]
#[group(skip)]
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
#[group(skip)]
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
#[derive(clap::Args)]
#[group(skip)]
pub(super) struct FrameUpdate {
    id: String,
    #[arg(long, short = 't')]
    title: Option<String>,
    #[arg(long, visible_alias = "node", value_delimiter = ',')]
    nodes: Option<Vec<String>>,
    #[arg(long, visible_alias = "bounds", allow_hyphen_values = true)]
    rect: Option<String>,
    #[arg(long, short = 'c')]
    color: Option<String>,
}
#[derive(clap::Args)]
#[group(skip)]
pub(super) struct LinkUpdate {
    id: String,
    #[arg(long, visible_alias = "title")]
    label: Option<String>,
    #[arg(long)]
    style: Option<String>,
    #[arg(long)]
    bidirectional: Option<bool>,
    #[arg(long, short = 'c')]
    color: Option<String>,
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
    FrameUpdate {
        #[command(flatten)]
        args: FrameUpdate,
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
    LinkUpdate {
        #[command(flatten)]
        args: LinkUpdate,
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
            Self::FrameUpdate { args, studyset } => {
                (studyset, GraphAction::Frame(FrameAction::Update(args)))
            }
            Self::FrameList { studyset } => (studyset, GraphAction::Frame(FrameAction::List)),
            Self::FrameDelete { id, studyset } => {
                (studyset, GraphAction::Frame(FrameAction::Delete { id }))
            }
            Self::LinkCreate { args, studyset } => {
                (studyset, GraphAction::Link(LinkAction::Create(args)))
            }
            Self::LinkUpdate { args, studyset } => {
                (studyset, GraphAction::Link(LinkAction::Update(args)))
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

fn find_topic_by_any_id<'a>(wb: &'a Workbook, node_id: &str) -> Option<&'a aexus_mind::Topic> {
    all_topics(wb)
        .map(|(_, t)| t)
        .find(|t| excerpt_merge::aliases(t).any(|alias| alias.eq_ignore_ascii_case(node_id)))
}

fn check_topic_id_allowed(
    wb: &Workbook,
    sheet: Option<&aexus_mind::Sheet>,
    node_id: &str,
    caps: Option<&excerpt_merge::Captures>,
) -> Result<()> {
    if !ai_guard::is_page_restricted() {
        return Ok(());
    }
    if let Some(topic) = sheet
        .and_then(|s| s.find(node_id))
        .or_else(|| find_topic_by_any_id(wb, node_id))
    {
        ai_guard::check_topic_allowed(topic, caps)?;
    } else if let Some(caps) = caps {
        for (ex, _) in caps.values() {
            if ex
                .linked_node_id
                .as_deref()
                .is_some_and(|nid| nid.eq_ignore_ascii_case(node_id))
            {
                ai_guard::check_page(&ex.document_id, ex.page_index)?;
            }
        }
    }
    Ok(())
}

fn check_native_row_allowed(
    wb: &Workbook,
    row: &Value,
    frames: bool,
    caps: Option<&excerpt_merge::Captures>,
) -> Result<()> {
    if !ai_guard::is_page_restricted() {
        return Ok(());
    }
    if frames {
        if let Some(nodes) = row.get("nodeIDs").and_then(Value::as_array) {
            for nid in nodes.iter().filter_map(Value::as_str) {
                check_topic_id_allowed(wb, None, nid, caps)?;
            }
        }
    } else {
        for key in ["sourceNodeID", "targetNodeID"] {
            if let Some(nid) = row.get(key).and_then(Value::as_str) {
                check_topic_id_allowed(wb, None, nid, caps)?;
            }
        }
    }
    Ok(())
}

fn boundary_allowed(
    wb: &Workbook,
    sheet: &aexus_mind::Sheet,
    b: &Boundary,
    native: Option<&Value>,
    caps: Option<&excerpt_merge::Captures>,
) -> bool {
    check_boundary_allowed(wb, sheet, b, native, caps).is_ok()
}

fn check_boundary_allowed(
    wb: &Workbook,
    sheet: &aexus_mind::Sheet,
    b: &Boundary,
    native: Option<&Value>,
    caps: Option<&excerpt_merge::Captures>,
) -> Result<()> {
    if !ai_guard::is_page_restricted() {
        return Ok(());
    }
    for tid in &b.topics {
        check_topic_id_allowed(wb, Some(sheet), tid, caps)?;
    }
    if let Some(row) = native {
        check_native_row_allowed(wb, row, true, caps)?;
    }
    Ok(())
}

fn relationship_allowed(
    wb: &Workbook,
    sheet: &aexus_mind::Sheet,
    rel: &Relationship,
    native: Option<&Value>,
    caps: Option<&excerpt_merge::Captures>,
) -> bool {
    check_relationship_allowed(wb, sheet, rel, native, caps).is_ok()
}

fn check_relationship_allowed(
    wb: &Workbook,
    sheet: &aexus_mind::Sheet,
    rel: &Relationship,
    native: Option<&Value>,
    caps: Option<&excerpt_merge::Captures>,
) -> Result<()> {
    if !ai_guard::is_page_restricted() {
        return Ok(());
    }
    check_topic_id_allowed(wb, Some(sheet), &rel.source, caps)?;
    check_topic_id_allowed(wb, Some(sheet), &rel.target, caps)?;
    if let Some(row) = native {
        check_native_row_allowed(wb, row, false, caps)?;
    }
    Ok(())
}

fn insert_frame(
    c: &Connection,
    study: &str,
    wb: &mut Workbook,
    a: FrameCreate,
    caps: Option<&excerpt_merge::Captures>,
) -> Result<(Value, CodableRect)> {
    let color = excerpt_merge::color(&a.color)?;
    let swatch = &aexus_core::tokens::highlight_palette()[color as usize];
    let mut ids = Vec::new();
    let mut sheet = None;
    for token in a.nodes {
        let (i, id) = resolve_topic(wb, &token)?;
        check_topic_id_allowed(wb, Some(&wb.sheets[i]), &id, caps)?;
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
        None => frame_member_rect(s, &ids, Some((c, study)))?,
    };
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
    let graph = serde_json::to_value(&b)?;
    s.boundaries.push(b);
    Ok((graph, rect))
}

fn insert_link(
    wb: &mut Workbook,
    a: LinkCreate,
    caps: Option<&excerpt_merge::Captures>,
) -> Result<Value> {
    let (i, from) = resolve_topic(wb, &a.from)?;
    let (j, to) = resolve_topic(wb, &a.to)?;
    check_topic_id_allowed(wb, Some(&wb.sheets[i]), &from, caps)?;
    check_topic_id_allowed(wb, Some(&wb.sheets[j]), &to, caps)?;
    anyhow::ensure!(
        i == j && from != to,
        "cross-link endpoints must be distinct topics on the same study sheet"
    );
    let s = &mut wb.sheets[i];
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
    rel.native_fields.insert("aexus.margin.legacyLinkID".into(), json!(rel.id));
    let result = serde_json::to_value(&rel)?;
    s.relationships.push(rel);
    Ok(result)
}

fn joined(mut graph: Value, native: Value) -> Value {
    if let (Some(dst), Value::Object(src)) = (graph.as_object_mut(), native) {
        dst.extend(src);
    }
    graph
}

fn records(
    c: &Connection,
    study: &str,
    wb: &Workbook,
    frames: bool,
    filter_restricted: bool,
    caps: Option<&excerpt_merge::Captures>,
) -> Result<Vec<Value>> {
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
        if frames {
            for b in &s.boundaries {
                let mut obj = serde_json::to_value(b)?;
                let id = obj["id"]
                    .as_str()
                    .context("missing annotation ID")?
                    .to_owned();
                let native_id = obj
                    .get("aexus.margin.legacyFrameID")
                    .and_then(Value::as_str)
                    .unwrap_or(&id)
                    .to_ascii_lowercase();
                let native = found.remove(&native_id);
                if filter_restricted && !boundary_allowed(wb, s, b, native.as_ref(), caps) {
                    continue;
                }
                if let Some(native) = native {
                    obj = joined(obj, native);
                }
                result.push(obj);
            }
        } else {
            for rel in &s.relationships {
                let mut obj = serde_json::to_value(rel)?;
                let id = obj["id"]
                    .as_str()
                    .context("missing annotation ID")?
                    .to_owned();
                let native_id = obj
                    .get("aexus.margin.legacyLinkID")
                    .and_then(Value::as_str)
                    .unwrap_or(&id)
                    .to_ascii_lowercase();
                let native = found.remove(&native_id);
                if filter_restricted && !relationship_allowed(wb, s, rel, native.as_ref(), caps) {
                    continue;
                }
                if let Some(native) = native {
                    obj = joined(obj, native);
                }
                result.push(obj);
            }
        }
    }
    for row in found.into_values() {
        if filter_restricted && check_native_row_allowed(wb, &row, frames, caps).is_err() {
            continue;
        }
        result.push(row);
    }
    Ok(result)
}

fn update_frame(
    c: &Connection,
    study: &str,
    wb: &mut Workbook,
    a: FrameUpdate,
    caps: Option<&excerpt_merge::Captures>,
) -> Result<Value> {
    anyhow::ensure!(
        a.title.is_some() || a.nodes.is_some() || a.rect.is_some() || a.color.is_some(),
        "supply at least one field to update (--title, --nodes, --rect, --color)"
    );
    let rows = records(c, study, wb, true, false, caps)?;
    let ix = select(
        &a.id,
        rows.iter()
            .map(|v| (v["id"].as_str().unwrap_or(""), v["title"].as_str().unwrap_or(""))),
        "frame",
    )?;
    let target_row = &rows[ix];
    let target_id = target_row["id"]
        .as_str()
        .context("missing frame ID")?
        .to_owned();
    let mut resolved_nodes: Option<(usize, Vec<String>)> = None;
    if let Some(tokens) = a.nodes {
        let mut ids = Vec::new();
        let mut sheet = None;
        for token in tokens {
            let (i, id) = resolve_topic(wb, &token)?;
            check_topic_id_allowed(wb, Some(&wb.sheets[i]), &id, caps)?;
            anyhow::ensure!(
                *sheet.get_or_insert(i) == i,
                "frame members must belong to the same sheet"
            );
            if !ids.contains(&id) {
                ids.push(id);
            }
        }
        resolved_nodes = Some((sheet.unwrap_or(0), ids));
    }
    let parsed_rect = a.rect.as_deref().map(manual_rect).transpose()?;
    let parsed_color = a.color.as_deref().map(excerpt_merge::color).transpose()?;
    let found_pos = wb.sheets.iter().enumerate().find_map(|(si, sheet)| {
        sheet
            .boundaries
            .iter()
            .position(|b| {
                b.id.eq_ignore_ascii_case(&target_id)
                    || b.native_fields
                        .get("aexus.margin.legacyFrameID")
                        .and_then(Value::as_str)
                        .is_some_and(|v| v.eq_ignore_ascii_case(&target_id))
            })
            .map(|bi| (si, bi))
    });
    if let Some((sheet_idx, boundary_idx)) = found_pos {
        check_boundary_allowed(
            wb,
            &wb.sheets[sheet_idx],
            &wb.sheets[sheet_idx].boundaries[boundary_idx],
            Some(target_row),
            caps,
        )?;
        let b = &mut wb.sheets[sheet_idx].boundaries[boundary_idx];
        if let Some(ref title) = a.title {
            b.title = nonempty(title, "frame title")?.to_owned();
        }
        if let Some((node_sheet, ids)) = resolved_nodes {
            anyhow::ensure!(
                node_sheet == sheet_idx,
                "frame members must belong to the same sheet as the frame"
            );
            b.topics = ids;
        }
        if let Some(rect) = parsed_rect {
            b.native_fields.insert(
                "aexus.margin.frameRect".into(),
                json!({"x":rect.x,"y":rect.y,"width":rect.width,"height":rect.height}),
            );
        }
        if let Some(color) = parsed_color {
            let swatch = &aexus_core::tokens::highlight_palette()[color as usize];
            b.border_color = Some(swatch.base.to_owned());
            b.fill_color = Some(swatch.card_tint_light.to_owned());
            b.native_fields
                .insert("aexus.margin.colorIndex".into(), json!(color));
        }
        return Ok(serde_json::to_value(b)?);
    }
    check_native_row_allowed(wb, target_row, true, caps)?;
    anyhow::bail!("frame not found in workbook: {target_id}")
}

fn update_link(
    c: &Connection,
    study: &str,
    wb: &mut Workbook,
    a: LinkUpdate,
    caps: Option<&excerpt_merge::Captures>,
) -> Result<Value> {
    anyhow::ensure!(
        a.label.is_some() || a.style.is_some() || a.bidirectional.is_some() || a.color.is_some(),
        "supply at least one field to update (--label, --style, --bidirectional, --color)"
    );
    let rows = records(c, study, wb, false, false, caps)?;
    let ix = select(
        &a.id,
        rows.iter()
            .map(|v| (v["id"].as_str().unwrap_or(""), v["label"].as_str().unwrap_or(""))),
        "link",
    )?;
    let target_row = &rows[ix];
    let target_id = target_row["id"]
        .as_str()
        .context("missing link ID")?
        .to_owned();
    let parsed_color = a.color.as_deref().map(excerpt_merge::color).transpose()?;
    let parsed_style = if a.bidirectional == Some(true) {
        Some(CrossLinkStyle::Bidirectional)
    } else if let Some(ref s) = a.style {
        Some(match s.to_ascii_lowercase().as_str() {
            "curvedarrow" | "curved" | "arrow" | "single" => CrossLinkStyle::CurvedArrow,
            "both" | "double" | "bidirectional" => CrossLinkStyle::Bidirectional,
            "dashed" | "dash" => CrossLinkStyle::Dashed,
            _ => anyhow::bail!("unknown relationship style {s}"),
        })
    } else if a.bidirectional == Some(false) {
        Some(CrossLinkStyle::CurvedArrow)
    } else {
        None
    };
    let found_pos = wb.sheets.iter().enumerate().find_map(|(si, sheet)| {
        sheet
            .relationships
            .iter()
            .position(|r| {
                r.id.eq_ignore_ascii_case(&target_id)
                    || r.native_fields
                        .get("aexus.margin.legacyLinkID")
                        .and_then(Value::as_str)
                        .is_some_and(|v| v.eq_ignore_ascii_case(&target_id))
            })
            .map(|ri| (si, ri))
    });
    if let Some((sheet_idx, rel_idx)) = found_pos {
        check_relationship_allowed(
            wb,
            &wb.sheets[sheet_idx],
            &wb.sheets[sheet_idx].relationships[rel_idx],
            Some(target_row),
            caps,
        )?;
        let rel = &mut wb.sheets[sheet_idx].relationships[rel_idx];
        if let Some(label) = a.label {
            rel.title = label;
        }
        if let Some(style) = parsed_style {
            rel.line_style = Some(
                if style == CrossLinkStyle::Dashed {
                    "dashed"
                } else {
                    "solid"
                }
                .into(),
            );
            rel.start_arrow = if style == CrossLinkStyle::Bidirectional {
                Some("arrow".into())
            } else {
                None
            };
        }
        if let Some(color) = parsed_color {
            rel.line_color = Some(
                aexus_core::tokens::highlight_palette()[color as usize]
                    .base
                    .to_owned(),
            );
            rel.native_fields
                .insert("aexus.margin.colorIndex".into(), json!(color));
        }
        return Ok(serde_json::to_value(rel)?);
    }
    check_native_row_allowed(wb, target_row, false, caps)?;
    anyhow::bail!("link not found in workbook: {target_id}")
}

fn delete(
    c: &Connection,
    wb: &mut Workbook,
    study: &str,
    frames: bool,
    token: &str,
    caps: Option<&excerpt_merge::Captures>,
) -> Result<Value> {
    let rows = records(c, study, wb, frames, false, caps)?;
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
    check_native_row_allowed(wb, row, frames, caps)?;
    for sheet in &wb.sheets {
        if frames {
            for b in sheet.boundaries.iter().filter(|b| same(&b.id, &b.native_fields)) {
                check_boundary_allowed(wb, sheet, b, Some(row), caps)?;
            }
        } else {
            for r in sheet
                .relationships
                .iter()
                .filter(|r| same(&r.id, &r.native_fields))
            {
                check_relationship_allowed(wb, sheet, r, Some(row), caps)?;
            }
        }
    }
    for sheet in &mut wb.sheets {
        if frames {
            sheet.boundaries.retain(|b| !same(&b.id, &b.native_fields));
        } else {
            sheet
                .relationships
                .retain(|r| !same(&r.id, &r.native_fields));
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
    let lookup_token = match &action {
        GraphAction::Frame(FrameAction::Delete { id })
        | GraphAction::Link(LinkAction::Delete { id }) => Some(id.clone()),
        GraphAction::Frame(FrameAction::Update(u)) => Some(u.id.clone()),
        GraphAction::Link(LinkAction::Update(u)) => Some(u.id.clone()),
        _ => None,
    };
    let global = lookup_token.is_some() && scope.is_none();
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
                let token = lookup_token.as_deref().context("missing annotation selector")?;
                let found = records(&tx, &study.id, &wb, frames, false, None)?.iter().any(|v| {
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
        let caps = if ai_guard::is_page_restricted() {
            Some(excerpt_merge::all_captures(&tx, &id)?)
        } else {
            None
        };
        if listing {
            return Ok(json!(records(&tx, &id, &wb, frames, true, caps.as_ref())?));
        }
        let revision: i64 = tx.query_row(
            "SELECT coalesce((SELECT revision FROM study_mind_maps WHERE study_set_id=?),0)",
            [&id],
            |r| r.get(0),
        )?;
        let initial = (revision == 0 && !frames).then(|| wb.clone());
        let (mut value, frame_rect) = match action {
            GraphAction::Frame(FrameAction::Create(a)) => {
                let (graph, rect) = insert_frame(&tx, &id, &mut wb, a, caps.as_ref())?;
                (graph, Some(rect))
            }
            GraphAction::Frame(FrameAction::Update(a)) => {
                (update_frame(&tx, &id, &mut wb, a, caps.as_ref())?, None)
            }
            GraphAction::Link(LinkAction::Create(a)) => {
                (insert_link(&mut wb, a, caps.as_ref())?, None)
            }
            GraphAction::Link(LinkAction::Update(a)) => {
                (update_link(&tx, &id, &mut wb, a, caps.as_ref())?, None)
            }
            GraphAction::Frame(FrameAction::Delete { id: t })
            | GraphAction::Link(LinkAction::Delete { id: t }) => {
                (delete(&tx, &mut wb, &id, frames, &t, caps.as_ref())?, None)
            }
            _ => unreachable!(),
        };
        let legacy_field = if frames {
            "aexus.margin.legacyFrameID"
        } else {
            "aexus.margin.legacyLinkID"
        };
        let key = value
            .get(legacy_field)
            .and_then(Value::as_str)
            .or_else(|| value["id"].as_str())
            .context("Missing graph annotation ID")?
            .to_owned();
        let edit = match (frame_rect, del.is_some(), frames) {
            (Some(rect), _, _) => Some(GraphAnnotationEdit::CreateFrame(&key, rect)),
            (_, true, true) => Some(GraphAnnotationEdit::DeleteFrame(&key)),
            (_, true, false) => Some(GraphAnnotationEdit::DeleteLink(&key)),
            _ => None,
        };
        let next = aexus_core::db::write_graph_workbook(
            &tx, &id, &wb, Some(revision), initial.as_ref(), edit,
        )?;
        if del.is_none() {
            let table = if frames { "mindmap_frames" } else { "cross_links" };
            let raw: Option<String> = tx
                .query_row(
                    &format!("SELECT payload_json FROM {table} WHERE study_set_id=? AND id=?"),
                    params![id, &key],
                    |r| r.get(0),
                )
                .optional()?;
            if let Some(raw) = raw {
                value = joined(value, serde_json::from_str(&raw)?);
            }
        }
        value["revision"] = json!(next);
        tx.commit()?;
        Ok(value)
    })?;
    out.emit(&value, || value.to_string())
}
