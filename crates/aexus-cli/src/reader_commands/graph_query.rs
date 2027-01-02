use super::*;
use std::collections::BTreeMap;
struct Row<'a> {
    topic: &'a Topic,
    parent: Option<&'a str>,
    depth: usize,
    visible: bool,
    path: String,
}
fn rows<'a>(g: &'a Graph, caps: &ex::Captures) -> Vec<Row<'a>> {
    let mut rows = Vec::new();
    for s in &g.book.sheets {
        let owner = s.extras.get(OWNER).and_then(Value::as_str);
        let mut stack = Vec::new();
        stack.extend(
            s.floating
                .iter()
                .rev()
                .map(|t| (t, owner, 0usize, true, String::new())),
        );
        stack.push((&s.root, owner, 0, true, String::new()));
        while let Some((t, p, depth, vis, before)) = stack.pop() {
            let label = if crate::ai_guard::topic_allowed(t, Some(caps)) {
                t.title.as_str()
            } else {
                "[redacted]"
            };
            let path = if before.is_empty() {
                label.to_owned()
            } else {
                format!("{before} › {label}")
            };
            for child in t.children.iter().rev() {
                stack.push((
                    child,
                    Some(t.id.as_str()),
                    depth + 1,
                    vis && !t.collapsed,
                    path.clone(),
                ));
            }
            rows.push(Row {
                topic: t,
                parent: p,
                depth,
                visible: vis,
                path,
            });
        }
    }
    rows
}
fn is_cloze(t: &Topic, captures: &ex::Captures) -> bool {
    [&t.title, &t.notes]
        .into_iter()
        .any(|s| s.to_lowercase().contains("{{c"))
        || ex::source_ids(t)
            .iter()
            .filter_map(|id| captures.get(id))
            .any(|(e, _)| !e.cloze_spans.is_empty() || e.text.to_lowercase().contains("{{c"))
}
fn record(g: &Graph, r: &Row<'_>) -> Value {
    let t = r.topic;
    let mut v = g
        .original
        .get(ex::row_key(t))
        .cloned()
        .unwrap_or_else(|| json!({}));
    v["id"] = json!(t.id);
    v["parentID"] = json!(r.parent);
    v["depth"] = json!(r.depth);
    v["breadcrumb"] = json!(r.path);
    v["visible"] = json!(r.visible);
    v
}
fn tree(
    g: &Graph,
    t: &Topic,
    caps: &ex::Captures,
    depth: usize,
    max_depth: Option<usize>,
    outline: bool,
) -> Result<Option<Value>> {
    ensure!(depth < 512, "outline exceeds 512 levels");
    if !crate::ai_guard::topic_allowed(t, Some(caps)) {
        return Ok(None);
    }
    let mut v = g
        .original
        .get(ex::row_key(t))
        .cloned()
        .unwrap_or_else(|| json!({}));
    v["id"] = json!(t.id);
    v["depth"] = json!(depth);
    let children = if max_depth.is_some_and(|max| depth >= max) || outline && t.collapsed {
        Vec::new()
    } else {
        let mut out = Vec::new();
        for c in &t.children {
            if let Some(child_val) = tree(g, c, caps, depth + 1, max_depth, outline)? {
                out.push(child_val);
            }
        }
        out
    };
    v["children"] = json!(children);
    Ok(Some(v))
}
fn stats(
    c: &Connection,
    g: &Graph,
    rows: &[Row<'_>],
    caps: &ex::Captures,
    outline: bool,
) -> Result<Value> {
    let mut depths = BTreeMap::new();
    let mut tags = BTreeMap::new();
    let mut colors = BTreeMap::new();
    let mut collapsed = 0;
    let mut roots = 0;
    let mut visible = 0;
    let mut leaf = 0;
    let mut cloze = 0;
    let mut comments = 0;
    let mut connected = 0;
    let mut merged = 0;
    for r in rows {
        let t = r.topic;
        *depths.entry(r.depth).or_insert(0usize) += 1;
        *colors.entry(t.color_index().unwrap_or(0)).or_insert(0usize) += 1;
        for tag in &t.labels {
            *tags.entry(tag).or_insert(0usize) += 1;
        }
        collapsed += usize::from(t.collapsed);
        roots += usize::from(r.parent.is_none());
        visible += usize::from(r.visible);
        leaf += usize::from(t.children.is_empty());
        cloze += usize::from(is_cloze(t, caps));
        comments += ex::objects(details(t).get("comments")).len();
        let n = ex::source_ids(t).len();
        connected += usize::from(n > 0);
        merged += n.saturating_sub(1);
    }
    let mut v = json!({"studySetID":g.study.id,"studySetTitle":g.study.title,"totalNodes":rows.len(),"rootCount":roots,"maxDepth":depths.keys().next_back().copied().unwrap_or(0)});
    if outline {
        let focused: Option<String> = c
            .query_row(
                "SELECT value FROM app_kv WHERE key=?",
                [format!("focused_branch_{}", g.study.id)],
                |r| r.get(0),
            )
            .optional()?;
        v["visibleOutlineRows"] = json!(visible);
        v["hiddenByCollapseCount"] = json!(rows.len() - visible);
        v["collapsedBranchCount"] = json!(collapsed);
        v["depthDistribution"] = json!(depths);
        v["focusedBranchNodeID"] = json!(focused.filter(|s| !s.is_empty()));
        return Ok(v);
    }
    let mut bbox: Option<[f64; 4]> = None;
    for s in &g.book.sheets {
        let layout =
            aexus_mind::layout::compute_sheet_layout_with_resources(s, false, &g.book.resources);
        for n in layout.nodes {
            let b = bbox.get_or_insert([n.x, n.y, n.x + n.width, n.y + n.height]);
            b[0] = b[0].min(n.x);
            b[1] = b[1].min(n.y);
            b[2] = b[2].max(n.x + n.width);
            b[3] = b[3].max(n.y + n.height);
        }
    }
    let buckets: Vec<_> = colors
        .iter()
        .filter_map(|(&i, count)| {
            aexus_core::tokens::highlight_palette()
                .iter()
                .find(|s| s.index == i)
                .map(|s| json!({"colorIndex":i,"count":count,"name":s.name,"hex":s.base}))
        })
        .collect();
    let more = json!({"layoutStyle":g.study.layout_style,"leafCount":leaf,"collapsedCount":collapsed,"childMindMapCount":g.book.sheets.iter().filter(|s|s.extras.contains_key(OWNER)).count(),"excerptLinkedCount":connected,"mergedExcerptTotal":merged,"clozeNodeCount":cloze,"commentBlockTotal":comments,"frameCount":g.book.sheets.iter().map(|s|s.boundaries.len()).sum::<usize>(),"crossLinkCount":g.book.sheets.iter().map(|s|s.relationships.len()).sum::<usize>(),"colorDistribution":buckets,"tagDistribution":tags,"worldBounds":bbox.map(|b|json!({"x":b[0],"y":b[1],"width":b[2]-b[0],"height":b[3]-b[1]}))});
    v.as_object_mut()
        .unwrap()
        .extend(more.as_object().unwrap().clone());
    Ok(v)
}
pub(super) fn run(c: &Connection, g: &Graph, a: &GraphExtras, outline: bool) -> Result<Value> {
    let caps = ex::all_captures(c, &g.study.id)?;
    let rows: Vec<Row<'_>> = rows(g, &caps)
        .into_iter()
        .filter(|r| crate::ai_guard::topic_allowed(r.topic, Some(&caps)))
        .collect();
    match a {
        GraphExtras::Tree {
            root, max_depth, ..
        } => {
            if let Some(root) = root {
                let target = g.get(&g.resolve(root)?)?;
                if !crate::ai_guard::topic_allowed(target, Some(&caps)) {
                    return Err(crate::ai_guard::PolicyDenied(format!(
                        "mindmap node '{}' references a page outside the allowed AI page scope",
                        target.id
                    ))
                    .into());
                }
                let built = tree(g, target, &caps, 0, *max_depth, outline)?;
                return Ok(json!(built.into_iter().collect::<Vec<_>>()));
            }
            let roots: Vec<&Topic> = g
                .book
                .sheets
                .iter()
                .flat_map(|s| std::iter::once(&s.root).chain(s.floating.iter()))
                .collect();
            let mut out = Vec::new();
            for r in roots {
                if let Some(val) = tree(g, r, &caps, 0, *max_depth, outline)? {
                    out.push(val);
                }
            }
            Ok(json!(out))
        }
        GraphExtras::Stats(_) => stats(c, g, &rows, &caps, outline),
        GraphExtras::Filter(f) | GraphExtras::List(f) => {
            let q = f.query.as_deref().unwrap_or("").to_lowercase();
            let colors = f
                .color
                .as_deref()
                .unwrap_or("")
                .split(',')
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ex::color)
                .collect::<Result<Vec<_>>>()?;
            let mut documents = HashSet::new();
            for doc in f
                .doc
                .as_deref()
                .unwrap_or("")
                .split(',')
                .filter(|d| !d.trim().is_empty())
            {
                let mut stmt=c.prepare("SELECT id FROM documents WHERE is_trashed=0 AND (substr(id,1,length(?1))=?1 COLLATE NOCASE OR title=?1) ORDER BY (id=?1 COLLATE NOCASE) DESC LIMIT 2")?;
                let ids = stmt
                    .query_map([doc.trim()], |r| r.get::<_, String>(0))?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                let id = ids.first().context("document not found")?;
                ensure!(
                    ids.len() == 1 || id.eq_ignore_ascii_case(doc),
                    "ambiguous document"
                );
                documents.insert(id.clone());
            }
            let parent = f
                .parent
                .as_deref()
                .filter(|s| !matches!(*s, "root" | "none"))
                .map(|s| g.resolve(s))
                .transpose()?;
            let mut records = Vec::new();
            for r in &rows {
                let t = r.topic;
                let sources = ex::source_ids(t);
                let excerpts = sources
                    .iter()
                    .filter_map(|id| caps.get(id).map(|(e, _)| e))
                    .collect::<Vec<_>>();
                let comments = ex::objects(details(t).get("comments"));
                if f.parent.is_some() && r.parent != parent.as_ref().map(|p| p.1.as_str()) {
                    continue;
                }
                if !colors.is_empty() && !colors.contains(&t.color_index().unwrap_or(0)) {
                    continue;
                }
                if !f.tag.is_empty()
                    && !f.tag.iter().any(|name| {
                        t.labels
                            .iter()
                            .chain(excerpts.iter().flat_map(|e| e.tags.iter()))
                            .any(|s| s.eq_ignore_ascii_case(name.trim_start_matches('#')))
                    })
                {
                    continue;
                }
                if !documents.is_empty()
                    && !t.document_id().is_some_and(|id| documents.contains(id))
                    && !excerpts.iter().any(|e| documents.contains(&e.document_id))
                {
                    continue;
                }
                if f.only_cloze && !is_cloze(t, &caps) || f.only_comments && comments.is_empty() {
                    continue;
                }
                if !q.is_empty()
                    && !std::iter::once(t.title.as_str())
                        .chain(std::iter::once(t.notes.as_str()))
                        .chain(t.labels.iter().map(String::as_str))
                        .chain(comments.iter().filter_map(|v| v["content"].as_str()))
                        .chain(excerpts.iter().map(|e| e.text.as_str()))
                        .any(|s| s.to_lowercase().contains(&q))
                {
                    continue;
                }
                records.push(record(g, r));
            }
            Ok(json!(records))
        }
        _ => bail!("not a graph query"),
    }
}
