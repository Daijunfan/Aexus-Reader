use super::*;
use anyhow::Context;
use rusqlite::OptionalExtension;
use serde_json::Value;
use std::path::Path;

#[derive(clap::Args)]
pub(super) struct Args {
    #[arg(conflicts_with = "explicit", required_unless_present = "explicit")]
    id: Option<String>,
    #[arg(long="excerpt",aliases=["id","node"])]
    explicit: Option<String>,
    #[arg(long, alias = "studyset-id")]
    studyset: Option<String>,
}
struct Anchor {
    excerpt: Option<String>,
    study: String,
    doc: String,
    page: i32,
    node: Option<String>,
    rects: Vec<CodableRect>,
    text: Value,
}
fn from_excerpt(db: &AexusDatabase, e: Excerpt) -> Result<Anchor> {
    let raw: Option<String> = db.with_conn(|c| {
        Ok(c.query_row(
            "SELECT payload_json FROM excerpts WHERE id=?1",
            [&e.id],
            |r| r.get(0),
        )
        .optional()?)
    })?;
    let geometry = raw
        .as_deref()
        .map(serde_json::from_str::<Value>)
        .transpose()?
        .and_then(|v| v.get("textGeometryAnchor").cloned())
        .unwrap_or(Value::Null);
    Ok(Anchor {
        excerpt: Some(e.id),
        study: e.study_set_id,
        doc: e.document_id,
        page: e.page_index,
        node: e.linked_node_id,
        rects: e.rects,
        text: geometry,
    })
}
fn resolve(db: &AexusDatabase, token: &str, study: Option<&str>) -> Result<Anchor> {
    let mut excerpts = db.list_excerpts(study, None)?;
    match select(
        token,
        excerpts.iter().map(|e| (e.id.as_str(), e.text.as_str())),
        "excerpt",
    ) {
        Ok(i) => return from_excerpt(db, excerpts.swap_remove(i)),
        Err(err) if err.to_string().starts_with("excerpt not found:") => {}
        Err(err) => return Err(err),
    }
    let studies = if let Some(id) = study {
        vec![study_set(db, id, false)?]
    } else {
        db.list_study_sets(false)?
    };
    let mut nodes = Vec::new();
    for study in studies {
        let wb = db.with_conn(|c| aexus_core::db::snapshot_study_workbook(c, &study))?;
        for (_, topic) in all_topics(&wb) {
            let id = topic
                .foreign_id
                .as_deref()
                .filter(|s| s.eq_ignore_ascii_case(token))
                .unwrap_or(&topic.id);
            if id.eq_ignore_ascii_case(token)
                || id
                    .to_ascii_lowercase()
                    .starts_with(&token.to_ascii_lowercase())
                || topic.title.eq_ignore_ascii_case(token)
            {
                nodes.push((study.id.clone(), id.to_owned(), topic.clone()));
            }
        }
    }
    let i = select(
        token,
        nodes
            .iter()
            .map(|(_, id, t)| (id.as_str(), t.title.as_str())),
        "source node",
    )?;
    let (sid, _, node) = nodes.swap_remove(i);
    if let Some(id) = node.excerpt_id() {
        if let Some(e) = db.get_excerpt(id)?.filter(|e| e.study_set_id == sid) {
            return from_excerpt(db, e);
        }
    }
    let details = node.extras.get("aexus.margin.nodeDetails");
    let rects = details
        .and_then(|d| d.get("highlightRect"))
        .filter(|r| !r.is_null())
        .map(|v| serde_json::from_value::<CodableRect>(v.clone()))
        .transpose()?
        .into_iter()
        .collect();
    Ok(Anchor {
        excerpt: None,
        study: sid,
        doc: node
            .document_id()
            .context("node has no document source")?
            .to_owned(),
        page: node.page_index().unwrap_or(0),
        node: Some(node.id.clone()),
        rects,
        text: Value::Null,
    })
}
fn union(items: &[CodableRect]) -> Option<CodableRect> {
    let first = *items.first()?;
    Some(items.iter().skip(1).fold(first, |a, b| {
        let x = a.x.min(b.x);
        let y = a.y.min(b.y);
        CodableRect {
            x,
            y,
            width: (a.x + a.width).max(b.x + b.width) - x,
            height: (a.y + a.height).max(b.y + b.height) - y,
            is_normalized: a.is_normalized,
        }
    }))
}
pub(super) fn run(db: &AexusDatabase, out: &Output, args: Args, offline: bool) -> Result<()> {
    let token = args
        .id
        .or(args.explicit)
        .context("supply an excerpt or node")?;
    let study = args
        .studyset
        .map(|s| study_set(db, &s, false))
        .transpose()?;
    let anchor = resolve(db, &token, study.as_ref().map(|s| s.id.as_str()))?;
    let doc = document(db, &anchor.doc, false)?;
    let page = anchor
        .page
        .clamp(0, doc.page_count.saturating_sub(1).max(0));
    let path = Path::new(&doc.file_path);
    let path = if path.is_absolute() {
        path.to_owned()
    } else {
        db.storage_root().join(path)
    };
    let (width, height) = if doc.format == DocumentFormat::Pdf {
        let pages = aexus_core::pdf_engine::inspect_pdf(&path)?.1;
        let p = pages
            .get(page as usize)
            .context("source page no longer exists")?;
        (p.width, p.height)
    } else if doc.format == DocumentFormat::Image {
        let (w, h) = image::image_dimensions(&path)?;
        (f64::from(w), f64::from(h))
    } else {
        (595.28, 841.89)
    };
    let rects = anchor
        .rects
        .iter()
        .map(|r| -> Result<CodableRect> {
            if r.is_normalized {
                return Ok(*r);
            }
            if doc.format == DocumentFormat::Pdf {
                return aexus_core::pdf_engine::normalize_native_pdf_rect(&path, page, *r);
            }
            Ok(CodableRect {
                x: r.x / width,
                y: r.y / height,
                width: r.width / width,
                height: r.height / height,
                is_normalized: true,
            })
        })
        .collect::<Result<Vec<_>>>()?;
    let region = union(&rects);
    let sid = (!anchor.study.is_empty()).then_some(anchor.study.as_str());
    let triggered = if offline {
        false
    } else {
        match route_cli::jump_resolved(
            db,
            &doc.id,
            sid,
            page as u32,
            anchor.excerpt.as_deref(),
            anchor.node.as_deref(),
            region.as_ref(),
            true,
        ) {
            Ok(_) => true,
            Err(e)
                if !native_socket::is_explicit()
                    && matches!(
                        e.to_string().as_str(),
                        "no_live_host: this library has no active desktop window"
                            | "no_live_host: desktop endpoint is unavailable"
                    ) =>
            {
                false
            }
            Err(e) => return Err(e),
        }
    };
    if !triggered {
        patch_document(
            db,
            &doc,
            json!({"currentPage":page,"readingProgress":f64::from(page+1)/f64::from(doc.page_count.max(1)),"lastOpenedAt":now_millis()}),
        )?;
    }
    let output = json!({"excerptID":anchor.excerpt,"studySetID":sid,"documentID":doc.id,"documentTitle":doc.title,"filePath":path,"format":doc.format,"pageIndex":page,"pageNumber":page+1,"pageBounds":{"x":0,"y":0,"width":width,"height":height,"isNormalized":false},"rects":anchor.rects,"unionRect":if anchor.rects.iter().all(|r|r.is_normalized){region}else{union(&anchor.rects)},"normalizedRect":region,"textGeometryAnchor":anchor.text,"linkedNodeID":anchor.node,"ipcTriggered":triggered});
    let destination = format!("{}#page={}", path.display(), page + 1);
    if out.quiet {
        return out.emit(&destination, || destination.clone());
    }
    out.emit(&output, || destination)
}
