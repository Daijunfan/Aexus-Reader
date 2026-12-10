use super::*;

fn records(
    c: &Connection,
    table: &str,
    owner: &str,
    doc: &str,
    index: usize,
) -> Result<Vec<Value>> {
    let mut q=c.prepare(&format!("SELECT payload_json FROM {table} WHERE study_set_id=? AND document_id=? AND page_index=? AND payload_json IS NOT NULL ORDER BY id"))?;
    let rows = q
        .query_map(params![owner, doc, index as i64], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    rows.iter().map(|s| Ok(serde_json::from_str(s)?)).collect()
}
fn overlaps(a: &CodableRect, b: &CodableRect) -> bool {
    a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
}
fn contains(a: &CodableRect, x: f64, y: f64) -> bool {
    x >= a.x && x <= a.x + a.width && y >= a.y && y <= a.y + a.height
}
fn rect_values(v: &Value) -> Vec<CodableRect> {
    v.as_array()
        .into_iter()
        .flatten()
        .filter_map(|x| serde_json::from_value(x.clone()).ok())
        .collect()
}
pub(super) fn owners(c: &Connection, source: &str, scope: &str) -> Result<Vec<String>> {
    let mut owners = vec![String::new()];
    if !scope.is_empty() {
        let study = lookup(c, "study_sets", scope)?;
        if study["documentIDs"]
            .as_array()
            .into_iter()
            .flatten()
            .any(|x| x == source)
        {
            owners.push(scope.to_owned());
        }
    }
    Ok(owners)
}
pub(super) fn missing(
    c: &Connection,
    entry: &Value,
    target: &str,
    scope: &str,
) -> Result<Vec<String>> {
    let mut result = vec![];
    for owner in owners(c, string(entry, "documentID")?, scope)? {
        let exists:bool=c.query_row("SELECT EXISTS(SELECT 1 FROM virtual_excerpt_pages WHERE destination_doc=?1 AND occurrence_id=?2 AND study_set_id=?3)",params![target,string(entry,"id")?,owner],|r|r.get(0))?;
        if !exists {
            result.push(owner);
        }
    }
    Ok(result)
}
fn remap_layer(source: &Value, target: &mut Value, mark: &mut Value) {
    let Some(id) = mark["inkLayerID"]
        .as_str()
        .filter(|id| !id.is_empty() && *id != "default")
    else {
        return;
    };
    let Some(layer) = source["customLayers"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|l| l["id"] == id)
    else {
        mark["inkLayerID"] = Value::Null;
        return;
    };
    let name = layer["title"]
        .as_str()
        .or_else(|| layer["name"].as_str())
        .unwrap_or("");
    if !target.is_object() {
        *target = json!({"activeID":"default","customLayers":[]});
    }
    if !target["customLayers"].is_array() {
        target["customLayers"] = json!([]);
    }
    let list = target["customLayers"].as_array_mut().unwrap();
    let id = if let Some(l) = list
        .iter()
        .find(|l| l["title"] == name || l["name"] == name)
    {
        l["id"].clone()
    } else {
        let mut l = layer.clone();
        l["id"] = json!(new_id());
        let id = l["id"].clone();
        list.push(l);
        id
    };
    mark["inkLayerID"] = id;
}
fn segment_hits(points: &[Value], windows: &[CodableRect]) -> bool {
    let p = |v: &Value| v["x"].as_f64().zip(v["y"].as_f64());
    let mut last = None;
    for next in points.iter().filter_map(p) {
        let prior = last.unwrap_or(next);
        last = Some(next);
        for r in windows {
            let (mut a, mut b) = (0.0_f64, 1.0_f64);
            for (s, d, min, max) in [
                (prior.0, next.0 - prior.0, r.x, r.x + r.width),
                (prior.1, next.1 - prior.1, r.y, r.y + r.height),
            ] {
                if d == 0. {
                    if s < min || s > max {
                        a = 2.;
                        break;
                    }
                } else {
                    let u = (min - s) / d;
                    let v = (max - s) / d;
                    a = a.max(u.min(v));
                    b = b.min(u.max(v));
                }
            }
            if a <= b {
                return true;
            }
        }
    }
    false
}
pub(super) fn copy(
    c: &Connection,
    doc: &mut Value,
    index: usize,
    entry: &mut Value,
    scope: &str,
    creating: bool,
    recovery: bool,
) -> Result<()> {
    let s = entry["sourceSelection"].clone();
    let kind = s["kind"].as_str().unwrap_or("pages");
    if creating && kind != "selection" {
        return Ok(());
    }
    let source = lookup(c, "documents", string(&s, "documentID")?)?;
    let source_id = string(&source, "id")?;
    let target = string(doc, "id")?.to_owned();
    let occurrence = string(entry, "id")?.to_owned();
    let first = s["firstPage"].as_u64().context("invalid source page")? as usize;
    ensure!(
        s["lastPage"].as_u64().unwrap_or(first as u64) == first as u64,
        "invalid logical page selection"
    );
    let p = if let Some(upstream) = source
        .pointer("/virtualPDF/pages")
        .and_then(Value::as_array)
    {
        let result = if let Some(up) = entry["sourceOccurrenceID"].as_str() {
            upstream.iter().position(|v| v["id"] == up)
        } else {
            upstream.iter().position(|v| {
                v["sourceSelection"].is_null()
                    && v["documentID"] == source["id"]
                    && v["pageIndex"] == entry["pageIndex"]
            })
        }
        .context("upstream occurrence changed")?;
        ensure!(
            upstream[result]["documentID"] == entry["documentID"]
                && upstream[result]["pageIndex"] == entry["pageIndex"],
            "upstream physical source changed"
        );
        result
    } else {
        ensure!(
            entry["sourceOccurrenceID"].is_null()
                && entry["documentID"] == source["id"]
                && entry["pageIndex"].as_u64() == Some(first as u64)
                && first < page_count(&source)?,
            "physical source selection changed"
        );
        first
    };
    ensure!(
        source_id != target || p != index,
        "cannot subscribe a page to itself"
    );
    let raw_regions = selection::rects(&s["rects"])?;
    let visible = if raw_regions.is_empty() {
        vec![]
    } else {
        crate::pdf_engine::normalize_native_pdf_rects(
            Path::new(string(&source, "filePath")?),
            p as i32,
            &raw_regions,
        )?
    };
    let explicit = selection::stored_excerpt_ids(&s["excerptIDs"])?;
    let scoped = kind == "selection";
    let whole = !scoped || (explicit.is_empty() && visible.is_empty());
    let own = if recovery {
        missing(c, entry, &target, scope)?
    } else {
        owners(c, source_id, scope)?
    };
    if own.is_empty() {
        return Ok(());
    }
    let mut fold_regions = vec![];
    let mut page_size = None;
    for owner in own {
        let excerpts = records(c, "excerpts", &owner, source_id, p)?;
        let mut windows = visible.clone();
        for ex in &excerpts {
            if explicit.iter().any(|x| ex["id"] == x.as_str()) {
                windows.extend(rect_values(&ex["rects"]));
            }
        }
        fold_regions.extend(windows.iter().copied());
        let notes = if scoped {
            records(c, "pdf_extended_notes", &owner, source_id, p)?
        } else {
            vec![]
        };
        let mut ids: HashSet<String> = explicit.iter().cloned().collect();
        let mut anchored = HashSet::new();
        for n in &notes {
            let pos = n["anchorX"].as_f64().zip(n["anchorY"].as_f64());
            let native = n
                .pointer("/anchor/x")
                .and_then(Value::as_f64)
                .zip(n.pointer("/anchor/y").and_then(Value::as_f64));
            if whole
                || pos.is_some_and(|(x, y)| windows.iter().any(|r| contains(r, x, y)))
                || native.is_some_and(|(x, y)| raw_regions.iter().any(|r| contains(r, x, y)))
            {
                anchored.insert(string(n, "id")?.to_owned());
                if let Some(id) = n["sourceExcerptID"].as_str() {
                    ids.insert(id.into());
                }
            }
        }
        let mut mapped = HashMap::new();
        for original in &excerpts {
            let old = string(original, "id")?;
            let group = c
                .query_row(
                    "SELECT group_id FROM virtual_excerpt_members WHERE excerpt_id=?1",
                    [old],
                    |r| r.get::<_, String>(0),
                )
                .optional()?
                .unwrap_or(old.to_owned());
            if !whole
                && !ids.contains(old)
                && !ids.contains(&group)
                && !rect_values(&original["rects"])
                    .iter()
                    .any(|r| visible.iter().any(|w| overlaps(r, w)))
            {
                continue;
            }
            if ids.contains(old) {
                ids.insert(group.clone());
            }
            c.execute(
                "INSERT OR IGNORE INTO virtual_excerpt_members VALUES(?1,?2,?3,?4,?5,1,?6)",
                params![
                    old,
                    group,
                    owner,
                    source_id,
                    p as i64,
                    original["linkedNodeID"].as_str().unwrap_or("")
                ],
            )?;
            let existing:Option<String>=c.query_row("SELECT excerpt_id FROM virtual_excerpt_members WHERE group_id=? AND study_set_id=? AND document_id=? AND page_index=?",params![group,owner,target,index as i64],|r|r.get(0)).optional()?;
            let id = if let Some(id) = existing {
                id
            } else {
                let mut v = original.clone();
                let id = new_id();
                v["id"] = json!(id);
                v["documentID"] = json!(target);
                v["pageIndex"] = json!(index);
                v["linkedNodeID"] = Value::Null;
                crate::db::write_excerpt_row(c, &serde_json::from_value(v.clone())?)?;
                c.execute(
                    "UPDATE excerpts SET payload_json=?1 WHERE id=?2",
                    params![v.to_string(), id],
                )?;
                c.execute(
                    "INSERT INTO virtual_excerpt_members VALUES(?1,?2,?3,?4,?5,0,'')",
                    params![id, group, owner, target, index as i64],
                )?;
                id
            };
            mapped.insert(old.to_owned(), id);
        }
        let filters = if whole {
            json!([])
        } else {
            json!([{"rects":raw_regions,"excerptIDs":ids}])
        };
        c.execute(
            "INSERT INTO virtual_excerpt_pages VALUES(?1,?2,?3,?4,?5,?6,?7)",
            params![
                owner,
                source_id,
                p as i64,
                target,
                index as i64,
                occurrence,
                filters.to_string()
            ],
        )?;
        // Subscribe both existing ends. Destination-owned legacy captures remain origins and
        // propagate back through the identical page just as later edits do.
        for v in excerpts
            .into_iter()
            .chain(records(c, "excerpts", &owner, &target, index)?)
        {
            super::sync_virtual_excerpt_in(c, &serde_json::from_value(v)?)?;
        }
        for mut n in notes {
            let related = n["sourceExcerptID"]
                .as_str()
                .and_then(|id| mapped.get(id))
                .cloned();
            if !anchored.contains(string(&n, "id")?) && related.is_none() {
                continue;
            }
            n["id"] = json!(new_id());
            n["documentID"] = json!(target);
            n["pageIndex"] = json!(index);
            n["revision"] = json!(1);
            n["sourceExcerptID"] = json!(related);
            for key in ["blocks", "strokes"] {
                for x in n[key].as_array_mut().into_iter().flatten() {
                    x["id"] = json!(new_id());
                }
            }
            crate::db::write_note(c, &serde_json::from_value(n)?)?;
        }
        let mut study = if owner.is_empty() {
            Value::Null
        } else {
            lookup(c, "study_sets", &owner)?
        };
        for mut mark in records(c, "page_annotations", &owner, source_id, p)? {
            let intersects = if whole {
                true
            } else if let Some(pts) = mark["points"].as_array().filter(|v| !v.is_empty()) {
                let (w, h) = match page_size {
                    Some(size) => size,
                    None => {
                        let size = crate::pdf_engine::viewport_size(
                            Path::new(string(&source, "filePath")?),
                            p as i32,
                        )?;
                        page_size = Some(size);
                        size
                    }
                };
                let half = 0.5 * mark["lineWidth"].as_f64().unwrap_or(2.5).max(0.);
                let expanded = windows
                    .iter()
                    .map(|r| CodableRect {
                        x: r.x - half / w,
                        y: r.y - half / h,
                        width: r.width + 2. * half / w,
                        height: r.height + 2. * half / h,
                        is_normalized: true,
                    })
                    .collect::<Vec<_>>();
                segment_hits(pts, &expanded)
            } else {
                serde_json::from_value::<CodableRect>(mark["rect"].clone())
                    .ok()
                    .is_some_and(|r| windows.iter().any(|w| overlaps(&r, w)))
            };
            if !whole && !intersects {
                continue;
            }
            mark["id"] = json!(new_id());
            mark["documentID"] = json!(target);
            mark["pageIndex"] = json!(index);
            mark["linkedNodeID"] = Value::Null;
            mark["attachedNotebookAnchor"] = Value::Null;
            if mark["textGeometryAnchor"].is_object() {
                mark["textGeometryAnchor"]["sectionIndex"] = json!(index);
            }
            if source_id != target {
                if owner.is_empty() {
                    remap_layer(&source["inkLayers"], &mut doc["inkLayers"], &mut mark);
                } else if mark["inkLayerID"].as_str().is_some_and(|x| x != "default") {
                    let src = study["inkLayersByDocument"][source_id].clone();
                    remap_layer(&src, &mut study["inkLayersByDocument"][&target], &mut mark);
                }
            }
            crate::db::write_annotation(c, &serde_json::from_value(mark.clone())?)?;
            c.execute(
                "UPDATE page_annotations SET payload_json=? WHERE id=?",
                params![mark.to_string(), string(&mark, "id")?],
            )?;
        }
        if !study.is_null() {
            c.execute(
                "UPDATE study_sets SET payload_json=? WHERE id=?",
                params![study.to_string(), owner],
            )?;
        }
    }
    if scoped {
        let recovered = entry["recoveredFoldIDs"]
            .as_array()
            .cloned()
            .unwrap_or_default();
        let mut known = recovered;
        for f in source["pdfReadingFolds"].as_array().into_iter().flatten() {
            if recovery && known.contains(&f["id"]) {
                continue;
            }
            let mut bands = vec![];
            for b in f["bands"].as_array().into_iter().flatten() {
                if b["pageIndex"].as_u64() != Some(p as u64) {
                    continue;
                }
                if whole
                    || fold_regions.iter().any(|r| {
                        r.y < b["to"].as_f64().unwrap_or(1.)
                            && r.y + r.height > b["from"].as_f64().unwrap_or(0.)
                    })
                {
                    let mut band = b.clone();
                    band["pageIndex"] = json!(index);
                    bands.push(band);
                }
            }
            if !bands.is_empty() {
                if doc["pdfReadingFolds"].is_null() {
                    doc["pdfReadingFolds"] = json!([]);
                }
                let target_folds = doc["pdfReadingFolds"]
                    .as_array_mut()
                    .context("document reading folds must be an array")?;
                let group = format!("{}:{}", source_id, string(f, "id")?);
                // Both pages need real predecessors. Missing legacy metadata must
                // never make the first source/target page look like a continuation.
                let prior = if let Some((source_page, target_page)) =
                    p.checked_sub(1).zip(index.checked_sub(1))
                {
                    target_folds.iter_mut().rev().find(|candidate| {
                        candidate["aexusSourceFold"] == group
                            && candidate["aexusLastSourcePage"].as_u64()
                                == Some(source_page as u64)
                            && candidate["bands"].as_array().is_some_and(|existing| {
                                existing.last().and_then(|band| band["pageIndex"].as_u64())
                                    == Some(target_page as u64)
                            })
                    })
                } else {
                    None
                };
                if let Some(prior) = prior {
                    prior["bands"]
                        .as_array_mut()
                        .context("reading fold continuation requires existing bands")?
                        .extend(bands);
                    prior["aexusLastSourcePage"] = json!(p);
                } else {
                    let mut fold = f.clone();
                    fold["bands"] = json!(bands);
                    fold["id"] = json!(new_id());
                    fold["chapterID"] = Value::Null;
                    fold["aexusSourceFold"] = json!(group);
                    fold["aexusLastSourcePage"] = json!(p);
                    target_folds.push(fold);
                }
                if recovery {
                    known.push(f["id"].clone());
                }
            }
        }
        if recovery && !known.is_empty() {
            entry["recoveredFoldIDs"] = json!(known);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests;
