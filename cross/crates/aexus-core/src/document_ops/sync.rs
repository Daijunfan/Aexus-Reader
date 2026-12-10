use super::*;
use crate::models::Excerpt;
type Site = (String, i32);
#[derive(Clone)]
struct Member {
    id: String,
    origin: bool,
    link: String,
}
fn edges(c: &Connection, site: &Site, scope: &str) -> Result<Vec<(Site, Site, Value)>> {
    let mut q=c.prepare("SELECT source_doc,source_page,destination_doc,destination_page,filters_json FROM virtual_excerpt_pages WHERE study_set_id=?1 AND ((source_doc=?2 AND source_page=?3) OR (destination_doc=?2 AND destination_page=?3))")?;
    let rows = q
        .query_map(params![scope, site.0, site.1], |r| {
            Ok((
                (r.get(0)?, r.get(1)?),
                (r.get(2)?, r.get(3)?),
                r.get::<_, String>(4)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    rows.into_iter()
        .map(|(a, b, f)| Ok((a, b, serde_json::from_str(&f)?)))
        .collect()
}
fn accepts(
    c: &Connection,
    src: &Site,
    filters: &Value,
    group: &str,
    input: &Excerpt,
) -> Result<bool> {
    for f in filters
        .as_array()
        .context("invalid virtual excerpt filters")?
    {
        if f["excerptIDs"]
            .as_array()
            .into_iter()
            .flatten()
            .any(|id| id == group || id == input.id.as_str())
        {
            continue;
        }
        let windows = selection::rects(&f["rects"])?;
        if windows.is_empty() || input.rects.is_empty() {
            return Ok(false);
        }
        let path: String = c.query_row(
            "SELECT file_path FROM documents WHERE id=?1",
            [&src.0],
            |r| r.get(0),
        )?;
        let mapped =
            crate::pdf_engine::normalize_native_pdf_rects(Path::new(&path), src.1, &windows)?;
        if !mapped.iter().any(|r| {
            input.rects.iter().any(|q| {
                r.x < q.x + q.width
                    && q.x < r.x + r.width
                    && r.y < q.y + q.height
                    && q.y < r.y + r.height
            })
        }) {
            return Ok(false);
        }
    }
    Ok(true)
}
/// Propagate native virtual-PDF excerpt subscriptions on the same database transaction as the source row.
pub(crate) fn sync_virtual_excerpt_in(c: &Connection, input: &Excerpt) -> Result<()> {
    let site = (input.document_id.clone(), input.page_index);
    let owner = &input.study_set_id;
    let record:Option<(String,String,i32,String)>=c.query_row("SELECT group_id,document_id,page_index,study_set_id FROM virtual_excerpt_members WHERE excerpt_id=?1",[&input.id],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).optional()?;
    let first = edges(c, &site, owner)?;
    if record.is_none() && first.is_empty() {
        return Ok(());
    }
    if let Some((_, doc, p, scope)) = &record {
        ensure!(
            doc == &site.0 && p == &site.1 && scope == owner,
            "virtual excerpt location changed without remapping"
        );
    }
    let group = record.as_ref().map(|r| r.0.as_str()).unwrap_or(&input.id);
    let mut members = HashMap::new();
    if record.is_some() {
        let mut q=c.prepare("SELECT document_id,page_index,excerpt_id,is_origin,linked_node_id FROM virtual_excerpt_members WHERE group_id=?1 AND study_set_id=?2")?;
        for r in q.query_map(params![group, owner], |r| {
            Ok((
                (r.get(0)?, r.get(1)?),
                Member {
                    id: r.get(2)?,
                    origin: r.get(3)?,
                    link: r.get(4)?,
                },
            ))
        })? {
            let (k, m) = r?;
            members.insert(k, m);
        }
    } else {
        members.insert(
            site.clone(),
            Member {
                id: input.id.clone(),
                origin: true,
                link: input.linked_node_id.clone().unwrap_or_default(),
            },
        );
    }
    let mut sites: Vec<_> = members.keys().cloned().collect();
    let mut known: HashSet<_> = sites.iter().cloned().collect();
    let mut i = 0;
    while i < sites.len() {
        let k = sites[i].clone();
        i += 1;
        let conns = if k == site {
            first.clone()
        } else {
            edges(c, &k, owner)?
        };
        for (src, dst, filters) in conns {
            let next = if k == src { dst } else { src.clone() };
            if !known.contains(&next) && accepts(c, &src, &filters, group, input)? {
                known.insert(next.clone());
                sites.push(next);
            }
        }
    }
    if record.is_none() && sites.len() == 1 {
        return Ok(());
    }
    let incoming: String = c.query_row(
        "SELECT payload_json FROM excerpts WHERE id=?1",
        [&input.id],
        |r| r.get(0),
    )?;
    let raw: Value = serde_json::from_str(&incoming)?;
    for (doc, p) in sites {
        let mut m = members.remove(&(doc.clone(), p)).unwrap_or_else(|| Member {
            id: new_id(),
            origin: false,
            link: String::new(),
        });
        if m.origin && (m.id == input.id || input.linked_node_id.is_some()) {
            m.link = input.linked_node_id.clone().unwrap_or_default();
        }
        c.execute("INSERT INTO virtual_excerpt_members(excerpt_id,group_id,study_set_id,document_id,page_index,is_origin,linked_node_id) VALUES(?,?,?,?,?,?,?) ON CONFLICT(excerpt_id) DO UPDATE SET linked_node_id=excluded.linked_node_id WHERE linked_node_id<>excluded.linked_node_id",params![m.id,group,owner,doc,p,m.origin,m.link])?;
        let link = if m.origin && !m.link.is_empty() {
            Some(m.link.as_str())
        } else {
            None
        };
        let mut payload = raw.clone();
        payload["id"] = json!(m.id);
        payload["documentID"] = json!(doc);
        payload["pageIndex"] = json!(p);
        if payload["textGeometryAnchor"]["schemaVersion"]==1 {
            payload["textGeometryAnchor"]["sectionIndex"]=json!(p);
        }
        payload["linkedNodeID"] = json!(link);
        let previous: Option<String> = c
            .query_row(
                "SELECT payload_json FROM excerpts WHERE id=?1",
                [&m.id],
                |r| r.get(0),
            )
            .optional()?;
        let current: Option<Value> = previous.as_deref().map(serde_json::from_str).transpose()?;
        if m.id != input.id {
            payload["attachedNotebookAnchor"] = current
                .as_ref()
                .map(|v| v["attachedNotebookAnchor"].clone())
                .unwrap_or(Value::Null);
        }
        if current.as_ref() != Some(&payload) {
            crate::db::write_excerpt_row(c, &serde_json::from_value(payload.clone())?)?;
            c.execute(
                "UPDATE excerpts SET payload_json=? WHERE id=?",
                params![payload.to_string(), m.id],
            )?;
        }
    }
    Ok(())
}
