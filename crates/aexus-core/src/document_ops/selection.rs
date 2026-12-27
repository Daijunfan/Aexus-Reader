use super::*;

pub(super) fn tokens(v: &Value, csv: bool) -> Result<Vec<String>> {
    if v.is_null() {
        return Ok(vec![]);
    }
    let items = v
        .as_array()
        .map(|a| a.iter().collect::<Vec<_>>())
        .unwrap_or_else(|| vec![v]);
    let mut out = Vec::new();
    for x in items {
        let value = match x {
            Value::String(s) => s.clone(),
            Value::Number(n) => n.to_string(),
            _ => bail!("expected a string or page number"),
        };
        for part in if csv {
            value.split(',').collect()
        } else {
            vec![value.as_str()]
        } {
            ensure!(!part.trim().is_empty(), "empty selection token");
            out.push(part.trim().to_owned());
        }
    }
    Ok(out)
}
pub(super) fn indices(o: &Value, count: usize) -> Result<Vec<usize>> {
    ensure!(
        o["page"].is_null() || o["pages"].is_null(),
        "choose page or pages"
    );
    if !o["page"].is_null() {
        let i: usize = tokens(&o["page"], false)?
            .first()
            .context("empty page")?
            .parse()?;
        ensure!(i < count, "page outside document");
        return Ok(vec![i]);
    }
    let mut out = Vec::new();
    for t in tokens(&o["pages"], true)? {
        let (a, b) = t.split_once('-').unwrap_or((&t, &t));
        let a = a.parse::<usize>()?;
        let b = b.parse::<usize>()?;
        ensure!(a > 0 && b >= a && b <= count, "invalid page range {t}");
        out.extend(a - 1..b);
    }
    ensure!(!out.is_empty(), "provide pages");
    Ok(out)
}
pub(super) fn occurrence(entries: &[Value], token: &str) -> Result<usize> {
    if let Some(i) = entries.iter().position(|p| {
        p["id"]
            .as_str()
            .is_some_and(|s| s.eq_ignore_ascii_case(token))
    }) {
        return Ok(i);
    }
    token
        .parse::<usize>()
        .ok()
        .and_then(|i| i.checked_sub(1))
        .filter(|&i| i < entries.len())
        .context("unknown occurrence or display page")
}
pub(super) fn selected(o: &Value, entries: &[Value]) -> Result<Vec<usize>> {
    if o["occurrences"].is_null() {
        return indices(o, entries.len());
    }
    ensure!(
        o["page"].is_null() && o["pages"].is_null(),
        "choose occurrences or pages"
    );
    let tokens = tokens(&o["occurrences"], true)?;
    ensure!(!tokens.is_empty(), "empty occurrence list");
    tokens
        .iter()
        .map(|t| {
            uuid::Uuid::parse_str(t)?;
            occurrence(entries, t)
        })
        .collect()
}
pub(super) fn rects(value: &Value) -> Result<Vec<CodableRect>> {
    let mut result = Vec::new();
    if !value.is_null() {
        for v in value
            .as_array()
            .map(|v| v.iter().collect())
            .unwrap_or_else(|| vec![value])
        {
            let r: CodableRect = serde_json::from_value(v.clone())?;
            ensure!(
                r.is_normalized
                    && r.width > 0.
                    && r.height > 0.
                    && [r.x, r.y, r.width, r.height].iter().all(|n| n.is_finite()),
                "provide a positive normalized rectangle"
            );
            let x = r.x.max(0.);
            let y = r.y.max(0.);
            let w = (r.x + r.width).min(1.) - x;
            let h = (r.y + r.height).min(1.) - y;
            ensure!(w > 0. && h > 0., "selection rectangle outside page");
            result.push(CodableRect {
                x,
                y,
                width: w,
                height: h,
                is_normalized: true,
            });
        }
    }
    Ok(result)
}
fn chapters(c: &Connection, src: &Value, names: &[String], count: usize) -> Result<Vec<usize>> {
    let document: AexusDocument = serde_json::from_value(src.clone())?;
    let storage_root = c.path().filter(|path| !path.is_empty())
        .and_then(|path| Path::new(path).parent()).unwrap_or_else(|| Path::new("."));
    let items = crate::toc::effective_toc_in(c, storage_root, &document)?;
    fn flat<'a>(items: &'a [TocItem], depth: usize, v: &mut Vec<(&'a TocItem, usize)>) {
        for x in items {
            v.push((x, depth.max(x.level.max(0) as usize)));
            flat(&x.children, depth + 1, v);
        }
    }
    let mut all = vec![];
    flat(&items, 0, &mut all);
    let mut result = vec![];
    for n in names {
        let mut exact = all
            .iter()
            .enumerate()
            .filter(|(_, (x, _))| x.id.eq_ignore_ascii_case(n) || x.title == *n)
            .map(|(i, _)| i)
            .collect::<Vec<_>>();
        if exact.is_empty() {
            exact = all
                .iter()
                .enumerate()
                .filter(|(_, (x, _))| {
                    x.id.to_ascii_lowercase()
                        .starts_with(&n.to_ascii_lowercase())
                })
                .map(|(i, _)| i)
                .collect();
        }
        ensure!(exact.len() == 1, "unknown or ambiguous chapter {n}");
        let i = exact[0];
        let (item, depth) = all[i];
        let first = usize::try_from(item.page_index)?;
        let end = all[i + 1..]
            .iter()
            .find(|(x, d)| *d <= depth && x.page_index > item.page_index)
            .map(|(x, _)| x.page_index as usize)
            .unwrap_or(count)
            .min(count);
        ensure!(first < end, "invalid chapter page range");
        result.extend(first..end);
    }
    Ok(result)
}
/// One occurrence for each ordered logical page, even for overlapping selections.
pub(super) fn new_occurrence(
    source: &str, page: usize, upstream: Option<&Value>, kind: &str,
    regions: &[CodableRect], ids: &[String],
) -> Value {
    json!({
        "id": new_id(),
        "documentID": upstream.map(|p| &p["documentID"]).cloned().unwrap_or_else(|| json!(source)),
        "pageIndex": upstream.and_then(|p| p["pageIndex"].as_i64()).unwrap_or(page as i64),
        "sourceOccurrenceID": upstream.map(|p| &p["id"]),
        "sourceSelection": {
            "documentID": source, "firstPage": page, "lastPage": page, "kind": kind,
            "rects": regions, "excerptIDs": ids,
        },
        "sourceExcerptIds": ids,
    })
}

// Serialized arrays contain full identities; only historical string inputs use CSV.
pub(super) fn stored_excerpt_ids(raw: &Value) -> Result<Vec<String>> {
    if let Some(ids) = raw.as_array().filter(|ids| ids.iter().all(Value::is_string)) {
        return ids.iter().map(|v| {
            v.as_str().filter(|id| !id.trim().is_empty()).map(str::to_owned).context("empty excerpt ID")
        }).collect();
    }
    tokens(raw, true)
}

pub(super) fn reject_region_source(value: &Value) -> Result<()> {
    ensure!(value.get("regionSource").is_none(), "regionSource requires a prepared organizer batch");
    Ok(())
}

fn push_selection(c: &Connection, spec: &Value, out: &mut Vec<Value>) -> Result<()> {
    reject_region_source(spec)?;
    let src = lookup(c, "documents", string(spec, "documentID")?)?;
    ensure!(src["format"] == "pdf", "source is not PDF");
    let count = page_count(&src)?;
    let start = spec["firstPage"].as_u64().context("missing firstPage")? as usize;
    let end = spec["lastPage"].as_u64().unwrap_or(start as u64) as usize;
    ensure!(start <= end && end < count, "source page out of bounds");
    let kind = spec["kind"].as_str().unwrap_or("pages");
    ensure!(
        matches!(kind, "pages" | "contents" | "selection"),
        "invalid selection kind"
    );
    let scopes = rects(&spec["rects"])?;
    let ids = tokens(&spec["excerptIDs"], true)?;
    ensure!(
        kind == "selection" || (scopes.is_empty() && ids.is_empty()),
        "ranges belong to selection"
    );
    for i in start..=end {
        let up = src.pointer("/virtualPDF/pages").and_then(|a| a.get(i));
        let src_id = string(&src, "id")?;
        ensure!(
            src["virtualPDF"].is_null() || up.is_some(),
            "stale source layout"
        );
        out.push(new_occurrence(src_id, i, up, kind, &scopes, &ids));
    }
    Ok(())
}
pub(super) fn edit(c: &Connection, entries: &Value, prior: &[Value]) -> Result<Vec<Value>> {
    let entries = entries
        .as_array()
        .context("edit requires ordered entries")?;
    let mut output = Vec::with_capacity(entries.len());
    let mut kept = HashSet::new();
    for entry in entries {
        reject_region_source(entry)?;
        match (entry.get("occurrenceID"), entry.get("selection")) {
            (Some(id), None) => {
                let id = id.as_str().context("invalid occurrence ID")?;
                uuid::Uuid::parse_str(id)?;
                let index = occurrence(prior, id)?;
                ensure!(
                    kept.insert(index),
                    "the same occurrence cannot appear twice"
                );
                output.push(prior[index].clone());
            }
            (None, Some(spec)) => {
                push_selection(c, spec, &mut output)?;
            }
            _ => bail!("each entry must specify one existing occurrence or a new selection"),
        }
        ensure!(
            output.len() <= u16::MAX as usize,
            "too many virtual PDF pages"
        );
    }
    Ok(output)
}
pub(super) fn input(c: &Connection, o: &Value, scope: &str) -> Result<Vec<Value>> {
    let mut out = vec![];
    if let Some(batch) = o["selections"].as_array() {
        ensure!(
            ["from", "page", "pages", "chapter", "rect", "excerpt", "kind"]
                .iter()
                .all(|k| o.get(*k).is_none_or(Value::is_null)),
            "batch conflicts with single-source options"
        );
        for s in batch {
            push_selection(c, s, &mut out)?;
        }
    } else {
        let src = lookup(c, "documents", string(o, "from")?)?;
        let id = string(&src, "id")?;
        let count = page_count(&src)?;
        let chapter = tokens(&o["chapter"], false)?;
        let ex = tokens(&o["excerpt"], true)?;
        let regions = rects(&o["rect"])?;
        let mut ex_by_page: HashMap<usize, Vec<String>> = HashMap::new();
        let mut in_order = vec![];
        for token in ex {
            let mut q=c.prepare("SELECT id,page_index FROM excerpts WHERE document_id=?1 AND study_set_id=?2 AND substr(lower(id),1,length(?3))=lower(?3)")?;
            let rows = q
                .query_map(params![id, scope, token], |r| {
                    Ok((r.get::<_, String>(0)?, r.get::<_, usize>(1)?))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            ensure!(rows.len() == 1, "unknown or ambiguous excerpt {token}");
            let (exid, p) = rows.into_iter().next().context("unknown excerpt")?;
            if !ex_by_page.contains_key(&p) {
                in_order.push(p);
            }
            ex_by_page.entry(p).or_default().push(exid);
        }
        let explicit = !o["page"].is_null() || !o["pages"].is_null();
        let kind = o["kind"].as_str().unwrap_or(if !chapter.is_empty() {
            "contents"
        } else if !regions.is_empty() || !ex_by_page.is_empty() {
            "selection"
        } else {
            "pages"
        });
        let pages = if !chapter.is_empty() {
            ensure!(
                !explicit && regions.is_empty() && ex_by_page.is_empty() && kind == "contents",
                "chapters require whole sections"
            );
            chapters(c, &src, &chapter, count)?
        } else if explicit {
            indices(o, count)?
        } else if !in_order.is_empty() {
            in_order
        } else {
            (0..count).collect()
        };
        ensure!(
            ex_by_page.keys().all(|k| pages.contains(k)),
            "excerpt outside requested pages"
        );
        let mut all_ids = ex_by_page.values().flatten().cloned().collect::<Vec<_>>();
        all_ids.sort();
        for p in pages {
            push_selection(
                c,
                &json!({"documentID":id,"firstPage":p,"kind":kind,"rects":regions,"excerptIDs":ex_by_page.get(&p).unwrap_or(&all_ids)}),
                &mut out,
            )?;
        }
    }
    ensure!(
        !out.is_empty() && out.len() <= u16::MAX as usize,
        "empty or oversized page selection"
    );
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chapters_share_virtual_payload_precedence_inside_an_existing_transaction() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let mut document = AexusDocument::new("Selection", "not-opened.pdf", DocumentFormat::Pdf, 3, 0);
        document.custom_toc = Some(vec![TocItem {
            id: "payload".into(), title: "Payload".into(), page_index: 0,
            level: 0, anchor: None, children: Vec::new(),
        }]);
        let legacy = json!([{
            "id": "legacy", "title": "Legacy", "pageIndex": 0, "level": 0, "children": [],
        }]);
        let virtual_tree = json!({"version":1,"items":[{
            "id": "active", "title": "Active", "pageIndex": 1, "level": 0, "children": [],
        }]});
        db.with_transaction(|connection| {
            let custom_key = format!("custom_toc.{}", document.id);
            let virtual_key = format!("virtual_toc.v1.{}", document.id);
            connection.execute("INSERT INTO app_kv(key,value) VALUES(?1,?2)",
                params![custom_key, legacy.to_string()])?;
            connection.execute("INSERT INTO app_kv(key,value) VALUES(?1,?2)",
                params![virtual_key, virtual_tree.to_string()])?;
            let payload = serde_json::to_value(&document)?;
            assert_eq!(chapters(connection, &payload, &["active".into()], 3)?, [1, 2]);
            assert!(chapters(connection, &payload, &["legacy".into()], 3).is_err());

            connection.execute("UPDATE app_kv SET value=?2 WHERE key=?1",
                params![virtual_key, r#"{"version":1,"items":[]}"#])?;
            assert!(chapters(connection, &payload, &["payload".into()], 3).is_err());

            connection.execute("UPDATE app_kv SET value=?2 WHERE key=?1",
                params![virtual_key, r#"{"version":2,"items":[]}"#])?;
            assert_eq!(chapters(connection, &payload, &["payload".into()], 3)?, [0, 1, 2]);
            document.custom_toc = Some(Vec::new());
            let payload = serde_json::to_value(&document)?;
            assert!(chapters(connection, &payload, &["legacy".into()], 3).is_err());
            Ok(())
        })
    }
}
