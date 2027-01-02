use super::*;
use rusqlite::{params, TransactionBehavior};

#[derive(Subcommand)]
pub(super) enum AnnotationAction {
    List {
        document: String,
        #[arg(long)]
        page: Option<i32>,
        #[arg(long)]
        kind: Option<String>,
        #[arg(long)]
        layer: Option<String>,
    },
    Get {
        document: String,
        id: String,
    },
    Add {
        document: String,
        #[command(flatten)]
        changes: MarkChanges,
    },
    Update {
        document: String,
        id: String,
        #[command(flatten)]
        changes: MarkChanges,
    },
    Remove {
        document: String,
        id: String,
    },
}

#[derive(clap::Args)]
pub(super) struct MarkChanges {
    #[arg(long)]
    page: Option<i32>,
    #[arg(long)]
    kind: Option<String>,
    /// x,y,width,height in top-left normalized page coordinates.
    #[arg(long)]
    rect: Option<String>,
    /// Space-separated x,y pairs in top-left normalized page coordinates.
    #[arg(long)]
    points: Option<String>,
    #[arg(long)]
    color: Option<i32>,
    #[arg(long)]
    width: Option<f64>,
    #[arg(long)]
    opacity: Option<f64>,
    #[arg(long)]
    layer: Option<String>,
    #[arg(long)]
    text: Option<String>,
}

pub(super) fn context(
    db: &AexusDatabase,
    doc: &str,
    study: Option<&str>,
) -> Result<(AexusDocument, Option<StudySet>)> {
    let doc = document(db, doc, false)?;
    anyhow::ensure!(doc.format == DocumentFormat::Pdf, "select a PDF document");
    let study = study.map(|s| study_set(db, s, false)).transpose()?;
    if let Some(s) = &study {
        anyhow::ensure!(
            s.document_ids.contains(&doc.id),
            "document is outside the study set"
        );
    }
    Ok((doc, study))
}

fn layer_id(value: &str, layers: &ReaderInkLayerState) -> Result<Option<String>> {
    match value {
        "shared" => Ok(None),
        "default" => Ok(Some("default".to_owned())),
        "active" => Ok(Some(layers.active_id.clone())),
        _ => {
            let i = select(
                value,
                layers
                    .custom_layers
                    .iter()
                    .map(|l| (l.id.as_str(), l.name.as_str())),
                "ink layer",
            )?;
            Ok(Some(layers.custom_layers[i].id.clone()))
        }
    }
}

fn kind(raw: &str) -> Result<AnnotationKind> {
    match raw.to_ascii_lowercase().as_str() {
        "inkpen" | "pen" => Ok(AnnotationKind::InkPen),
        "highlighterstroke" | "highlighter" => Ok(AnnotationKind::HighlighterStroke),
        "rect" => Ok(AnnotationKind::Rect),
        "ellipse" => Ok(AnnotationKind::Ellipse),
        "arrow" => Ok(AnnotationKind::Arrow),
        "line" => Ok(AnnotationKind::Line),
        "textbox" => Ok(AnnotationKind::Textbox),
        _ => anyhow::bail!("unknown annotation kind: {raw}"),
    }
}

pub(super) fn rect(text: &str) -> Result<CodableRect> {
    let parts = text
        .split(',')
        .map(|p| p.trim().parse::<f64>())
        .collect::<std::result::Result<Vec<_>, _>>()?;
    let [x, y, width, height] = parts.as_slice() else {
        anyhow::bail!("--rect requires x,y,width,height")
    };
    anyhow::ensure!(
        parts.iter().all(|v| v.is_finite())
            && *x >= 0.0
            && *y >= 0.0
            && *width > 0.0
            && *height > 0.0
            && x + width <= 1.000000001
            && y + height <= 1.000000001,
        "rectangle is outside normalized page bounds"
    );
    Ok(CodableRect {
        x: *x,
        y: *y,
        width: *width,
        height: *height,
        is_normalized: true,
    })
}

pub(super) fn points(text: &str) -> Result<Vec<CodablePoint>> {
    let mut points = Vec::new();
    for raw in text
        .split(|c: char| c.is_whitespace() || c == ';')
        .filter(|s| !s.is_empty())
    {
        let (x, y) = raw
            .split_once(',')
            .ok_or_else(|| anyhow!("invalid coordinate pair {raw}"))?;
        let (x, y): (f64, f64) = (x.parse()?, y.parse()?);
        anyhow::ensure!(x.is_finite() && y.is_finite(), "coordinates must be finite");
        points.push(CodablePoint { x, y });
    }
    anyhow::ensure!(!points.is_empty(), "provide at least one coordinate");
    Ok(points)
}

fn geometry(mark: &mut PageAnnotation, changes: &MarkChanges, new_geometry: bool) -> Result<()> {
    let bounds = changes.rect.as_deref().map(rect).transpose()?;
    let rectangular = matches!(
        mark.kind,
        AnnotationKind::Rect | AnnotationKind::Ellipse | AnnotationKind::Textbox
    );
    if rectangular {
        anyhow::ensure!(changes.points.is_none(), "rectangular marks use --rect");
        if let Some(r) = bounds {
            mark.rect = r;
        } else {
            anyhow::ensure!(!new_geometry, "supply --rect for this annotation");
        }
        mark.points.clear();
        return Ok(());
    }
    let segment = matches!(mark.kind, AnnotationKind::Arrow | AnnotationKind::Line);
    if let Some(text) = &changes.points {
        mark.points = points(text)?;
    } else if segment && bounds.is_some() {
        let r = bounds
            .as_ref()
            .ok_or_else(|| anyhow!("missing rectangle"))?;
        mark.points = vec![
            CodablePoint { x: r.x, y: r.y },
            CodablePoint {
                x: r.x + r.width,
                y: r.y + r.height,
            },
        ];
    } else if bounds.is_none() && !new_geometry {
        return Ok(());
    } else {
        anyhow::bail!("provide --points for this stroke");
    }
    anyhow::ensure!(
        !segment || mark.points.len() == 2,
        "a line or arrow requires two endpoints"
    );
    anyhow::ensure!(
        mark.points
            .iter()
            .all(|p| (0.0..=1.0).contains(&p.x) && (0.0..=1.0).contains(&p.y)),
        "point is outside page bounds"
    );
    let extrema = mark
        .points
        .iter()
        .fold((1.0_f64, 1.0_f64, 0.0_f64, 0.0_f64), |(x, y, r, b), p| {
            (x.min(p.x), y.min(p.y), r.max(p.x), b.max(p.y))
        });
    let (x, y, right, bottom) = extrema;
    let w = (right - x).max(0.002);
    let h = (bottom - y).max(0.002);
    mark.rect = bounds.unwrap_or(CodableRect {
        x: x.min(1.0 - w),
        y: y.min(1.0 - h),
        width: w,
        height: h,
        is_normalized: true,
    });
    let r = mark.rect;
    anyhow::ensure!(
        x >= r.x - 1e-9
            && y >= r.y - 1e-9
            && right <= r.x + r.width + 1e-9
            && bottom <= r.y + r.height + 1e-9,
        "rectangle must contain all supplied points"
    );
    Ok(())
}

fn edit(
    doc: &AexusDocument,
    owner: &str,
    layers: &ReaderInkLayerState,
    old: Option<&PageAnnotation>,
    changes: MarkChanges,
) -> Result<PageAnnotation> {
    let annotation_kind = changes
        .kind
        .as_deref()
        .map(kind)
        .transpose()?
        .or_else(|| old.map(|a| a.kind))
        .ok_or_else(|| anyhow!("supply --kind"))?;
    let page = changes
        .page
        .or_else(|| old.map(|a| a.page_index))
        .ok_or_else(|| anyhow!("supply --page"))?;
    check_page(doc, page)?;
    ai_guard::check_page(&doc.id, page)?;
    let mut mark = old.cloned().unwrap_or_else(|| PageAnnotation {
        id: uuid::Uuid::new_v4().to_string().to_uppercase(),
        study_set_id: owner.into(),
        document_id: doc.id.clone(),
        page_index: page,
        kind: annotation_kind,
        points: vec![],
        rect: CodableRect {
            x: 0.,
            y: 0.,
            width: 0.,
            height: 0.,
            is_normalized: true,
        },
        color_index: 0,
        line_width: if annotation_kind == AnnotationKind::HighlighterStroke {
            14.0
        } else {
            2.6
        },
        opacity: if annotation_kind == AnnotationKind::HighlighterStroke {
            0.36
        } else {
            1.0
        },
        linked_node_id: None,
        created_at: now_millis(),
        text_content: None,
        ink_layer_id: None,
        text_geometry_anchor: None,
    });
    let new_geometry = old.is_none_or(|m| m.kind != annotation_kind);
    mark.kind = annotation_kind;
    mark.page_index = page;
    geometry(&mut mark, &changes, new_geometry)?;
    if old.is_some_and(|previous| {
        previous.page_index != mark.page_index
            || previous.rect != mark.rect
            || previous.points != mark.points
    }) {
        mark.text_geometry_anchor = None;
    }
    if let Some(v) = changes.color {
        anyhow::ensure!((0..=15).contains(&v), "color must be 0..=15");
        mark.color_index = v;
    }
    if let Some(v) = changes.width {
        anyhow::ensure!(v.is_finite() && v > 0.0, "stroke width must be positive");
        mark.line_width = v;
    }
    if let Some(v) = changes.opacity {
        anyhow::ensure!((0.0..=1.0).contains(&v), "opacity must be 0..=1");
        mark.opacity = v;
    }
    if annotation_kind == AnnotationKind::Textbox {
        if changes.text.is_some() {
            mark.text_content = changes.text;
        }
    } else {
        anyhow::ensure!(changes.text.is_none(), "only textboxes accept --text");
        mark.text_content = None;
    }
    if let Some(raw) = changes.layer.as_deref() {
        mark.ink_layer_id = layer_id(raw, layers)?;
        anyhow::ensure!(
            annotation_kind == AnnotationKind::Textbox || mark.ink_layer_id.is_some(),
            "only textboxes can use the shared layer"
        );
    } else if old.is_none()
        && (annotation_kind != AnnotationKind::Textbox || layers.binds_textboxes)
    {
        mark.ink_layer_id = Some(layers.active_id.clone());
    }
    Ok(mark)
}

pub(super) fn run(
    db: &AexusDatabase,
    output: &Output,
    study: Option<&str>,
    action: AnnotationAction,
) -> Result<()> {
    let token = match &action {
        AnnotationAction::List { document, .. }
        | AnnotationAction::Get { document, .. }
        | AnnotationAction::Add { document, .. }
        | AnnotationAction::Update { document, .. }
        | AnnotationAction::Remove { document, .. } => document,
    };
    let (doc, study) = context(db, token, study)?;
    let owner = study.as_ref().map(|s| s.id.as_str()).unwrap_or("");
    let layers = match &study {
        Some(s) => s
            .ink_layers_by_document
            .as_ref()
            .and_then(|m| m.get(&doc.id))
            .cloned(),
        None => doc.ink_layers.clone(),
    }
    .unwrap_or_default();
    let mut rows = db.list_annotations(owner, &doc.id, None)?;
    let i = match &action {
        AnnotationAction::Remove { id, .. }
        | AnnotationAction::Get { id, .. }
        | AnnotationAction::Update { id, .. } => Some(select(
            id,
            rows.iter().map(|a| (a.id.as_str(), "")),
            "annotation",
        )?),
        _ => None,
    };
    let old = i.map(|i| rows.swap_remove(i));
    let mark = match action {
        AnnotationAction::List {
            page,
            kind: filter,
            layer,
            ..
        } => {
            if let Some(page) = page {
                check_page(&doc, page)?;
                ai_guard::check_page(&doc.id, page)?;
            }
            let k = filter.as_deref().map(kind).transpose()?;
            let layer = layer
                .as_deref()
                .map(|raw| layer_id(raw, &layers))
                .transpose()?;
            rows.retain(|a| {
                ai_guard::allows_page(Some(&doc.id), a.page_index)
                    && page.is_none_or(|p| p == a.page_index)
                    && k.is_none_or(|k| k == a.kind)
                    && layer.as_ref().is_none_or(|l| {
                        let effective =
                            a.ink_layer_id
                                .as_deref()
                                .or(if a.kind == AnnotationKind::Textbox {
                                    None
                                } else {
                                    Some("default")
                                });
                        l.as_deref() == effective
                    })
            });
            return output.emit_rows(&rows, |a| {
                format!("{}  P.{}  {:?}", a.id, a.page_index + 1, a.kind)
            });
        }
        AnnotationAction::Get { .. } => {
            let a = old.ok_or_else(|| anyhow!("annotation missing"))?;
            ai_guard::check_page(&doc.id, a.page_index)?;
            return output.emit(&a, || format!("{}  {:?}", a.id, a.kind));
        }
        AnnotationAction::Add { changes, .. } | AnnotationAction::Update { changes, .. } => {
            if let Some(prev) = old.as_ref() {
                ai_guard::check_page(&doc.id, prev.page_index)?;
            }
            Some(edit(&doc, owner, &layers, old.as_ref(), changes)?)
        }
        AnnotationAction::Remove { .. } => {
            if let Some(prev) = old.as_ref() {
                ai_guard::check_page(&doc.id, prev.page_index)?;
            }
            None
        }
    };
    if let Some(before) = &old {
        db.with_conn(|conn| {
            let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let raw: String = tx.query_row(
                "SELECT payload_json FROM page_annotations WHERE id=?1",
                [&before.id],
                |r| r.get(0),
            )?;
            anyhow::ensure!(
                serde_json::from_str::<PageAnnotation>(&raw)? == *before,
                "annotation changed; retry"
            );
            if let Some(after) = &mark {
                let updated = super::merge_known_fields(&raw, before, after)?;
                tx.execute(
                    "UPDATE page_annotations SET page_index=?2,payload_json=?3 WHERE id=?1",
                    params![before.id, after.page_index, updated],
                )?;
            } else {
                tx.execute("DELETE FROM page_annotations WHERE id=?1", [&before.id])?;
            }
            tx.commit()?;
            Ok(())
        })?;
    } else if let Some(mark) = &mark {
        db.upsert_annotation(mark)?;
    }
    match mark {
        Some(mark) => output.emit(&mark, || format!("{}  {:?}", mark.id, mark.kind)),
        None => {
            let a = old.ok_or_else(|| anyhow!("annotation disappeared"))?;
            let mut receipt = json!({"id": a.id, "documentID": a.document_id, "deleted": true});
            if !a.study_set_id.is_empty() {
                receipt["studySetID"] = json!(a.study_set_id);
            }
            output.emit(&receipt, || format!("Removed {}", a.id))
        }
    }
}
