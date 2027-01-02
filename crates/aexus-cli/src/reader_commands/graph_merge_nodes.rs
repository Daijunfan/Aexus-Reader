use super::*;

fn sql_cleanup(
    c: &Connection,
    study: &str,
    id: &str,
    target: Option<&str>,
    color: i32,
) -> Result<()> {
    c.execute("DELETE FROM cross_links WHERE study_set_id=?1 AND (source_node_id=?2 OR target_node_id=?2)",params![study,id])?;
    c.execute("UPDATE excerpts SET payload_json=json_set(payload_json,'$.linkedNodeID',?1,'$.updatedAt',?2) WHERE study_set_id=?3 AND json_extract(payload_json,'$.linkedNodeID')=?4",params![target,now_millis(),study,id])?;
    c.execute("UPDATE flashcards SET payload_json=json_set(payload_json,'$.sourceNodeID',?1,'$.colorIndex',CASE WHEN ?1 IS NULL THEN json_extract(payload_json,'$.colorIndex') ELSE ?2 END) WHERE study_set_id=?3 AND json_extract(payload_json,'$.sourceNodeID')=?4",params![target,color,study,id])?;
    c.execute("UPDATE card_link_origins SET original_node_id=?1 WHERE study_set_id=?2 AND original_node_id=?3 AND ?1 IS NOT NULL",params![target,study,id])?;
    if target.is_none() {
        c.execute(
            "DELETE FROM card_link_origins WHERE study_set_id=? AND original_node_id=?",
            params![study, id],
        )?;
    }
    let mut q=c.prepare("SELECT id,payload_json FROM mindmap_frames WHERE study_set_id=?1 AND (json_extract(payload_json,'$.childMindMapOwnerID')=?2 OR EXISTS(SELECT 1 FROM json_each(payload_json,'$.nodeIDs') WHERE value=?2))")?;
    let frames = q
        .query_map(params![study, id], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for (frame, raw) in frames {
        let mut v: Value = serde_json::from_str(&raw)?;
        if v["childMindMapOwnerID"] == id {
            v["childMindMapOwnerID"] = json!(target);
        }
        if let Some(ids) = v["nodeIDs"].as_array_mut() {
            ids.retain(|v| v != id);
        }
        c.execute(
            "UPDATE mindmap_frames SET payload_json=? WHERE id=?",
            params![v.to_string(), frame],
        )?;
    }
    for key in ["focused_node", "focused_branch"] {
        c.execute(
            "UPDATE app_kv SET value=?1 WHERE key=?2 AND value=?3",
            params![target.unwrap_or(""), format!("{key}_{study}"), id],
        )?;
    }
    Ok(())
}
fn clean(g: &mut Graph, removed: &HashSet<String>) {
    for sheet in &mut g.book.sheets {
        scope::clean_annotations(sheet, removed);
        let mut stack = vec![&mut sheet.root];
        stack.extend(&mut sheet.floating);
        while let Some(t) = stack.pop() {
            if let Some(ids) = t
                .extras
                .get_mut(DETAILS)
                .and_then(|details| details.get_mut("linkedNodeIDs"))
                .and_then(Value::as_array_mut)
            {
                ids.retain(|id| !id.as_str().is_some_and(|s| removed.contains(s)));
            }
            if t.link
                .as_deref()
                .and_then(|s| s.strip_prefix("xmind:#"))
                .is_some_and(|s| removed.contains(s))
            {
                t.link = None;
            }
            stack.extend(&mut t.children);
        }
    }
}
fn detach_owner(g: &mut Graph, k: &Key) -> Result<Topic> {
    if k.1 == g.book.sheets[k.0].root.id {
        let sheet = &mut g.book.sheets[k.0];
        let replacement = Topic::new(&sheet.title);
        return Ok(std::mem::replace(&mut sheet.root, replacement));
    }
    ex::detach(&mut g.book.sheets[k.0], &k.1).context("node cannot be detached")
}
fn complete_branch(g: &Graph, k: &Key) -> Result<HashSet<String>> {
    let mut ids = scope::branch_ids(g.get(k)?);
    let mut scanned = HashSet::new();
    loop {
        let mut extra = Vec::new();
        for id in &ids {
            if !scanned.insert(id.clone()) {
                continue;
            }
            if let Some(i) = scope::owned(g, &g.resolve(id)?)? {
                let s = &g.book.sheets[i];
                extra.extend(scope::branch_ids(&s.root));
                for t in &s.floating {
                    extra.extend(scope::branch_ids(t));
                }
            }
        }
        let len = ids.len();
        ids.extend(extra);
        if ids.len() == len {
            return Ok(ids);
        }
    }
}
pub(super) fn delete(c: &Connection, g: &mut Graph, token: &str, cascade: bool) -> Result<Value> {
    let mut k = g.resolve(token)?;
    let id = k.1.clone();
    let ids = if cascade {
        complete_branch(g, &k)?
    } else {
        HashSet::from([id.clone()])
    };
    if crate::ai_guard::is_page_restricted() {
        let caps = ex::all_captures(c, &g.study.id)?;
        for node_id in &ids {
            let nk = g.resolve(node_id)?;
            crate::ai_guard::check_topic_allowed(g.get(&nk)?, Some(&caps))?;
        }
    }
    let mut aliases = HashSet::new();
    for id in &ids {
        let k = g.resolve(id)?;
        aliases.extend(ex::aliases(g.get(&k)?).map(str::to_owned));
    }
    if !cascade && scope::owned(g, &k)?.is_some() {
        scope::child_sheet(g, &k, false)?;
        k = g.resolve(&id)?;
    }
    let p = g.book.sheets[k.0].parent_of(&k.1);
    let index = if let Some(p) = &p {
        g.book.sheets[k.0]
            .find(p)
            .and_then(|t| t.children.iter().position(|n| n.id == id))
    } else {
        g.book.sheets[k.0].floating.iter().position(|n| n.id == id)
    };
    let root = g.book.sheets[k.0].root.id == k.1;
    let mut old = detach_owner(g, &k)?;
    if !cascade {
        let dst = if root {
            &mut g.book.sheets[k.0].root.children
        } else if let Some(p) = p {
            &mut g.book.sheets[k.0]
                .find_mut(&p)
                .context("parent disappeared")?
                .children
        } else {
            &mut g.book.sheets[k.0].floating
        };
        let at = index.unwrap_or(dst.len()).min(dst.len());
        dst.splice(at..at, old.children.drain(..));
    }
    g.book.sheets.retain(|s| {
        !s.extras
            .get(OWNER)
            .and_then(Value::as_str)
            .is_some_and(|id| aliases.contains(id))
    });
    ensure!(!g.book.sheets.is_empty(), "cannot delete every sheet");
    if g.book.metadata.contains_key("activeSheetId") && selected_sheet(&g.book).is_none() {
        select_sheet(&mut g.book, 0);
    }
    clean(g, &aliases);
    for alias in &aliases {
        sql_cleanup(c, &g.study.id, alias, None, 0)?;
    }
    let mut deleted: Vec<_> = ids.into_iter().collect();
    deleted.sort();
    Ok(json!({"id":id,"deletedNodeIDs":deleted,"deletedCount":deleted.len()}))
}
pub(super) fn merge<'a>(
    c: &Connection,
    g: &mut Graph,
    token: &str,
    sources: impl Iterator<Item = &'a str>,
    keep: bool,
) -> Result<Value> {
    let target = g.resolve(token)?.1;
    let mut ids = Vec::new();
    for raw in sources {
        let k = g.resolve(raw)?;
        ensure!(
            k.1 != target && !complete_branch(g, &k)?.contains(&target),
            "cannot merge a node or ancestor into itself"
        );
        unique(&mut ids, k.1);
    }
    ensure!(!ids.is_empty(), "provide distinct source nodes with --from");
    let caps = ex::all_captures(c, &g.study.id)?;
    let tk = g.resolve(&target)?;
    let t = g.get(&tk)?;
    crate::ai_guard::check_topic_allowed(t, Some(&caps))?;
    for id in &ids {
        let sk = g.resolve(id)?;
        crate::ai_guard::check_topic_allowed(g.get(&sk)?, Some(&caps))?;
    }
    let hue = t.color_index().unwrap_or(0);
    let mut cap_ids = ex::source_ids(t);
    let mut addr = ex::addresses(t);
    let mut comments = ex::objects(details(t).get("comments"));
    let mut labels = t.labels.clone();
    let mut body = field(t, "bodyText").as_str().unwrap_or(&t.notes).to_owned();
    let mut image = field(t, "imagePath");
    let mut archive = ex::objects(t.extras.get("aexusMergedTopics"));
    let mut removed = HashSet::new();
    let mut had_child = scope::owned(g, &tk)?.is_some();
    for id in &ids {
        let k = g.resolve(id)?;
        let src = g.get(&k)?.clone();
        let content = field(&src, "bodyText")
            .as_str()
            .unwrap_or(&src.notes)
            .to_owned();
        if !content.trim().is_empty() {
            if !body.is_empty() {
                body.push_str("\n\n");
            }
            body.push_str(&content);
        } else if !src.title.is_empty() && src.title != g.get(&g.resolve(&target)?)?.title {
            comments.push(json!({"id":uuid::Uuid::new_v4().to_string().to_uppercase(),"kind":"plainText","content":src.title,"drawingStrokes":[],"createdAt":now_millis()}));
        }
        comments.extend(ex::objects(details(&src).get("comments")));
        for label in &src.labels {
            unique(&mut labels, label.clone());
        }
        if image.is_null() {
            image = field(&src, "imagePath");
        }
        if keep {
            continue;
        }
        for id in ex::source_ids(&src) {
            unique(&mut cap_ids, id);
        }
        let aliases: HashSet<_> = ex::aliases(&src).map(str::to_owned).collect();
        for (id, (e, _)) in &caps {
            if e.linked_node_id
                .as_deref()
                .is_some_and(|id| aliases.contains(id))
            {
                unique(&mut cap_ids, id.clone());
            }
        }
        for item in ex::addresses(&src) {
            if !addr.contains(&item) {
                addr.push(item);
            }
        }
        let child = scope::owned(g, &k)?;
        if child.is_some() {
            had_child = true;
            scope::child_sheet(g, &k, false)?;
        }
        let k = g.resolve(id)?;
        let children: Vec<_> = g.get(&k)?.children.iter().map(|t| t.id.clone()).collect();
        for child in children {
            let tk = g.resolve(&target)?;
            let ck = g.resolve(&child)?;
            scope::reposition(g, &ck, Some(tk), None)?;
        }
        let k = g.resolve(id)?;
        let mut old = detach_owner(g, &k)?;
        old.children.clear();
        archive.push(serde_json::to_value(old)?);
        for alias in &aliases {
            sql_cleanup(c, &g.study.id, alias, Some(&target), hue)?;
        }
        removed.extend(aliases);
    }
    clean(g, &removed);
    let tk = g.resolve(&target)?;
    let t = g.edit(&tk)?;
    t.notes = body.clone();
    t.labels = labels;
    put(t, "bodyText", json!(body));
    put(t, "comments", json!(comments));
    put(t, "imagePath", image);
    let height = (field(t, "height").as_f64().unwrap_or(92.) + 34. * ids.len() as f64).min(260.);
    put(t, "height", json!(height));
    if !keep {
        ex::sync_sources(t, &cap_ids, &caps, addr, Some(hue));
        t.extras.insert("aexusMergedTopics".into(), json!(archive));
    }
    for id in &cap_ids {
        if !keep {
            c.execute("UPDATE excerpts SET color_index=?1,payload_json=json_set(payload_json,'$.linkedNodeID',?2,'$.colorIndex',?1,'$.updatedAt',?3) WHERE id=?4 AND study_set_id=?5",params![hue,target,now_millis(),id,g.study.id])?;
        }
    }
    if !keep && had_child {
        let tk = g.resolve(&target)?;
        scope::child_sheet(g, &tk, true)?;
    }
    Ok(
        json!({"id":target,"targetNodeID":target,"sourceNodeIDs":ids,"keptSources":keep,"mergedExcerptIDs":cap_ids}),
    )
}
