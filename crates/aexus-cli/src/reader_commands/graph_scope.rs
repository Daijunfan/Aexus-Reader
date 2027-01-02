use super::*;

pub(super) fn branch_ids(t: &Topic) -> HashSet<String> {
    let mut ids = HashSet::new();
    let mut q = vec![t];
    while let Some(t) = q.pop() {
        ids.insert(t.id.clone());
        q.extend(&t.children);
    }
    ids
}
pub(super) fn owned(g: &Graph, k: &Key) -> Result<Option<usize>> {
    let topic = g.get(k)?;
    let mut hits = g.book.sheets.iter().enumerate().filter(|(_, s)| {
        s.extras
            .get(OWNER)
            .and_then(Value::as_str)
            .is_some_and(|s| ex::aliases(topic).any(|id| id == s))
    });
    let i = hits.next().map(|(i, _)| i);
    ensure!(hits.next().is_none(), "duplicate child maps for owner");
    Ok(i)
}
fn parent(g: &Graph, k: &Key) -> Option<Key> {
    g.book.sheets[k.0].parent_of(&k.1).map(|id| (k.0, id))
}
fn logical_parent(g: &Graph, k: &Key) -> Result<Option<Key>> {
    if let Some(p) = parent(g, k) {
        return Ok(Some(p));
    }
    g.book.sheets[k.0]
        .extras
        .get(OWNER)
        .and_then(Value::as_str)
        .map(|s| g.resolve(s))
        .transpose()
}
fn target_parent(g: &Graph, k: &Key) -> Result<Key> {
    if let Some(i) = owned(g, k)? {
        Ok((i, g.book.sheets[i].root.id.clone()))
    } else {
        Ok(k.clone())
    }
}
fn roots(g: &Graph) -> usize {
    g.book
        .sheets
        .iter()
        .position(|s| !s.extras.contains_key(OWNER))
        .unwrap_or_else(|| active(&g.book))
}
fn siblings<'a>(s: &'a Sheet, parent: Option<&str>) -> Result<&'a [Topic]> {
    Ok(match parent {
        Some(id) => &s.find(id).context("missing parent")?.children,
        None => &s.floating,
    })
}
fn insert(g: &mut Graph, si: usize, p: Option<&str>, at: Option<usize>, t: Topic) -> Result<()> {
    let s = &mut g.book.sheets[si];
    let dst = match p {
        Some(id) => {
            let t = s.find_mut(id).context("missing destination parent")?;
            t.collapsed = false;
            &mut t.children
        }
        None => &mut s.floating,
    };
    let idx = at.unwrap_or(dst.len());
    ensure!(idx <= dst.len(), "sibling order out of range");
    dst.insert(idx, t);
    Ok(())
}

// Includes only annotations entirely contained in the transferred set. Annotations
// connecting the owner to its children use the new child-sheet root as their endpoint.
fn annotations(
    g: &mut Graph,
    from: usize,
    to: usize,
    ids: &HashSet<String>,
    bridge: Option<(&str, &str)>,
) -> Result<()> {
    if from == to {
        return Ok(());
    }
    let canon = |s: &str| -> Result<String> {
        if let Some(topic) = g.book.sheets[from].find(s) {
            return Ok(topic.id.clone());
        }
        let (i, id) = g.resolve(s)?;
        ensure!(i == from, "annotation endpoint is on a different sheet");
        Ok(id)
    };
    let transfer = |refs: Vec<&str>| -> Result<Option<Vec<String>>> {
        let refs = refs.into_iter().map(&canon).collect::<Result<Vec<_>>>()?;
        if !refs.iter().any(|s| ids.contains(s)) {
            return Ok(None);
        }
        let mut next = Vec::new();
        for id in refs {
            if let Some((old, new)) = bridge {
                if id == old {
                    next.push(new.to_owned());
                    continue;
                }
            }
            ensure!(
                ids.contains(&id),
                "a cross-branch annotation prevents moving these nodes between sheets"
            );
            next.push(id);
        }
        Ok(Some(next))
    };
    let mut rels = Vec::new();
    let mut bounds = Vec::new();
    let mut sums = Vec::new();
    for r in &g.book.sheets[from].relationships {
        if let Some(ids) = transfer(vec![&r.source, &r.target])? {
            let mut r = r.clone();
            r.source = ids[0].clone();
            r.target = ids[1].clone();
            rels.push(r);
        }
    }
    for b in &g.book.sheets[from].boundaries {
        if let Some(ids) = transfer(b.topics.iter().map(String::as_str).collect())? {
            let mut b = b.clone();
            b.topics = ids;
            bounds.push(b);
        }
    }
    for s in &g.book.sheets[from].summaries {
        if let Some(ids) = transfer(s.topics.iter().map(String::as_str).collect())? {
            let mut s = s.clone();
            s.topics = ids;
            sums.push(s);
        }
    }
    let src = &mut g.book.sheets[from];
    src.relationships
        .retain(|r| !rels.iter().any(|x| x.id == r.id));
    src.boundaries
        .retain(|b| !bounds.iter().any(|x| x.id == b.id));
    src.summaries.retain(|s| !sums.iter().any(|x| x.id == s.id));
    let dst = &mut g.book.sheets[to];
    dst.relationships.extend(rels);
    dst.boundaries.extend(bounds);
    dst.summaries.extend(sums);
    Ok(())
}
pub(super) fn child_sheet(g: &mut Graph, k: &Key, want: bool) -> Result<Option<String>> {
    let old = owned(g, k)?;
    if want && old.is_some() {
        return Ok(old.map(|i| g.book.sheets[i].id.clone()));
    }
    if !want && old.is_none() {
        put(g.edit(k)?, "hasChildMindMap", json!(false));
        return Ok(None);
    }
    if let Some(i) = old {
        ensure!(i != k.0, "cyclic child-map ownership");
        let bridge = g.book.sheets[i].root.id.clone();
        let mut ids = branch_ids(&g.book.sheets[i].root);
        for t in &g.book.sheets[i].floating {
            ids.extend(branch_ids(t));
        }
        let root = &g.book.sheets[i].root;
        let explicit = root
            .extras
            .get("aexus.margin.syntheticChildRoot")
            .and_then(Value::as_bool)
            == Some(true);
        let plain = root
            .extras
            .keys()
            .all(|s| s == "aexus.margin.syntheticChildRoot")
            && root.native_fields.is_empty()
            && root.foreign_id.is_none()
            && root.notes.is_empty()
            && root.labels.is_empty()
            && root.markers.is_empty()
            && root.task.is_none()
            && root.callout.is_none()
            && root.equation.is_none()
            && root.sticker.is_none()
            && root.title == g.get(k)?.title
            && root
                .link
                .as_deref()
                .is_none_or(|s| s == format!("xmind:#{}", k.1));
        // Native migration can use an actual legacy node as a child-sheet root.
        // Keep its ID, evidence, comments and descendants when returning to the owner.
        let synthetic = plain && (explicit || root.extras.is_empty());
        let map = synthetic.then_some((bridge.as_str(), k.1.as_str()));
        annotations(g, i, k.0, &ids, map)?;
        let fixed = std::mem::take(&mut g.book.sheets[i].boundaries);
        ensure!(
            fixed
                .iter()
                .all(|b| b.topics.is_empty() && b.fixed_rect().is_some())
                && g.book.sheets[i].relationships.is_empty()
                && g.book.sheets[i].summaries.is_empty(),
            "child map contains an unresolvable annotation"
        );
        g.book.sheets[k.0].boundaries.extend(fixed);
        let mut children = if synthetic {
            std::mem::take(&mut g.book.sheets[i].root.children)
        } else {
            vec![std::mem::replace(
                &mut g.book.sheets[i].root,
                Topic::new(""),
            )]
        };
        children.append(&mut g.book.sheets[i].floating);
        g.edit(k)?.children.extend(children);
        put(g.edit(k)?, "hasChildMindMap", json!(false));
        if selected_sheet(&g.book) == Some(i) {
            select_sheet(&mut g.book, k.0);
        }
        g.book.sheets.remove(i);
        return Ok(None);
    }
    let owner = g.get(k)?;
    let mut root = Topic::new(&owner.title);
    root.style = owner.style.clone();
    root.link = Some(format!("xmind:#{}", owner.id));
    root.extras
        .insert("aexus.margin.syntheticChildRoot".into(), json!(true));
    let root_id = root.id.clone();
    let mut child = Sheet::new(&owner.title, root);
    let src = &g.book.sheets[k.0];
    child.theme = src.theme.clone();
    child.skeleton = owner.skeleton.unwrap_or(src.skeleton);
    child.options = src.options.clone();
    child.global_font = src.global_font.clone();
    child.numbering_style = src.numbering_style.clone();
    child.show_legend = src.show_legend;
    child.allow_overlap = src.allow_overlap;
    child.tapered_default = src.tapered_default;
    child.extras.insert(OWNER.into(), json!(ex::row_key(owner)));
    let mut ids = branch_ids(owner);
    ids.remove(&k.1);
    let id = child.id.clone();
    let new = g.book.sheets.len();
    g.book.sheets.push(child);
    annotations(g, k.0, new, &ids, Some((&k.1, &root_id)))?;
    let children = std::mem::take(&mut g.edit(k)?.children);
    g.book.sheets[new].root.children = children;
    put(g.edit(k)?, "hasChildMindMap", json!(true));
    Ok(Some(id))
}
pub(super) fn reposition(
    g: &mut Graph,
    k: &Key,
    dst: Option<Key>,
    at: Option<usize>,
) -> Result<()> {
    ensure!(
        g.book.sheets[k.0].root.id != k.1,
        "cannot reparent the central sheet root"
    );
    let mut cursor = dst.clone();
    let mut seen = HashSet::new();
    while let Some(p) = cursor {
        ensure!(&p != k && seen.insert(p.clone()), "cyclic reparent");
        cursor = logical_parent(g, &p)?;
    }
    let si = dst.as_ref().map(|p| p.0).unwrap_or_else(|| roots(g));
    if si != k.0 {
        let ids = branch_ids(g.get(k)?);
        annotations(g, k.0, si, &ids, None)?;
    }
    let topic = ex::detach(&mut g.book.sheets[k.0], &k.1).context("cannot detach node")?;
    insert(g, si, dst.as_ref().map(|p| p.1.as_str()), at, topic)
}
fn props(c: &Connection, g: &mut Graph, k: &Key, p: &Properties) -> Result<()> {
    let doc=p.doc.as_deref().map(|s|->Result<String>{
        let mut stmt=c.prepare("SELECT id FROM documents WHERE is_trashed=0 AND (substr(id,1,length(?1))=?1 COLLATE NOCASE OR title=?1) ORDER BY (id=?1 COLLATE NOCASE) DESC LIMIT 2")?;
        let rows=stmt.query_map([s],|r|r.get::<_,String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        let first=rows.first().context("unknown document")?;ensure!(rows.len()==1||first.eq_ignore_ascii_case(s),"ambiguous document");Ok(first.clone())
    }).transpose()?;
    if let Some(page) = p.page {
        crate::ai_guard::check_optional_page(doc.as_deref(), Some(page.max(0)))?;
    } else if let Some(doc_id) = doc.as_deref() {
        crate::ai_guard::check_document_allowed(doc_id)?;
    }
    let t = g.edit(k)?;
    if let Some(title) = &p.title {
        t.title = title.clone();
    }
    if let Some(body) = p
        .text_file
        .as_deref()
        .map(input)
        .transpose()?
        .or_else(|| p.text.clone())
    {
        put(t, "bodyText", json!(body));
        t.notes = body;
    }
    let hue = p.color.as_deref().map(ex::color).transpose()?;
    t.set_source_metadata(None, doc.as_deref(), p.page.map(|v| v.max(0)), hue);
    if let Some(color) = hue {
        t.style.fill = Some(
            aexus_core::tokens::highlight_palette()[color as usize]
                .card_header
                .into(),
        );
        for id in ex::source_ids(t) {
            c.execute("UPDATE excerpts SET color_index=?1,payload_json=json_set(payload_json,'$.colorIndex',?1,'$.updatedAt',?2) WHERE id=?3",params![color,now_millis(),id])?;
        }
    }
    if let Some(v) = p.collapsed {
        t.collapsed = v;
    }
    for (v, name, min) in [(p.width, "width", 140.0), (p.height, "height", 54.0)] {
        if let Some(v) = v {
            ensure!(v.is_finite(), "nonfinite size");
            put(t, name, json!(v.max(min)));
        }
    }
    if p.x.is_some() || p.y.is_some() {
        let old = t.position.unwrap_or_else(|| {
            Point2D::new(
                field(t, "x").as_f64().unwrap_or(80.0),
                field(t, "y").as_f64().unwrap_or(140.0),
            )
        });
        let (x, y) = (p.x.unwrap_or(old.x), p.y.unwrap_or(old.y));
        ensure!(x.is_finite() && y.is_finite(), "nonfinite node position");
        t.position = Some(Point2D::new(x, y));
    }
    tag_edit(t, &p.tags, &[], p.clear_tags || !p.tags.is_empty());
    tag_edit(t, &p.add_tags, &p.remove_tags, false);
    if let Some(want) = p.child_mindmap {
        child_sheet(g, k, want)?;
    }
    Ok(())
}
fn fold(
    t: &mut Topic,
    state: bool,
    recursive: bool,
    branches_only: bool,
    caps: Option<&ex::Captures>,
) -> usize {
    let mut count = 0;
    if caps.is_none_or(|c| crate::ai_guard::topic_allowed(t, Some(c)))
        && (!branches_only || !t.children.is_empty())
        && t.collapsed != state
    {
        t.collapsed = state;
        count += 1;
    }
    if recursive {
        for c in &mut t.children {
            count += fold(c, state, true, branches_only, caps);
        }
    }
    count
}
fn check_nodes(c: &Connection, g: &Graph, keys: &[&Key]) -> Result<()> {
    if crate::ai_guard::is_page_restricted() {
        let caps = ex::all_captures(c, &g.study.id)?;
        for k in keys {
            crate::ai_guard::check_topic_allowed(g.get(k)?, Some(&caps))?;
        }
    }
    Ok(())
}
pub(super) fn clean_annotations(s: &mut Sheet, removed: &HashSet<String>) {
    s.relationships
        .retain(|r| !removed.contains(&r.source) && !removed.contains(&r.target));
    for b in &mut s.boundaries {
        b.topics.retain(|id| !removed.contains(id));
    }
    s.boundaries
        .retain(|b| !b.topics.is_empty() || b.fixed_rect().is_some());
    for b in &mut s.summaries {
        b.topics.retain(|id| !removed.contains(id));
    }
    s.summaries.retain(|b| !b.topics.is_empty());
}
pub(super) fn apply(c: &Connection, g: &mut Graph, a: &GraphExtras) -> Result<Value> {
    use GraphExtras::*;
    match a {
        NodeCreate { parent, fields, .. } => {
            let parent = match parent.as_deref() {
                Some("root" | "none") => None,
                Some(s) => Some(target_parent(g, &g.resolve(s)?)?),
                None => {
                    let i = active(&g.book);
                    Some((i, g.book.sheets[i].root.id.clone()))
                }
            };
            if let Some(ref pk) = parent {
                check_nodes(c, g, &[pk])?;
            }
            let si = parent.as_ref().map(|p| p.0).unwrap_or_else(|| roots(g));
            let name = fields
                .title
                .as_deref()
                .or_else(|| fields.text.as_deref().and_then(|t| t.lines().next()))
                .context("provide --title or --text")?;
            let t = Topic::new(name);
            let key = (si, t.id.clone());
            insert(g, si, parent.as_ref().map(|p| p.1.as_str()), None, t)?;
            props(c, g, &key, fields)?;
            Ok(json!({"id":key.1,"title":name}))
        }
        ImportTree { parent, items, .. } => import_tree(c, g, parent.as_deref(), items.as_deref()),
        NodeEdit { target, fields } => {
            let k = g.resolve(&target.id)?;
            check_nodes(c, g, &[&k])?;
            props(c, g, &k, fields)?;
            Ok(json!({"id":k.1}))
        }
        NodeReparent {
            target,
            parent,
            order,
            ..
        } => {
            let k = g.resolve(&target.id)?;
            let p = parent
                .as_deref()
                .filter(|s| !matches!(*s, "root" | "none"))
                .map(|s| g.resolve(s).and_then(|k| target_parent(g, &k)))
                .transpose()?;
            if let Some(ref pk) = p {
                check_nodes(c, g, &[&k, pk])?;
            } else {
                check_nodes(c, g, &[&k])?;
            }
            reposition(g, &k, p.clone(), *order)?;
            Ok(json!({"id":k.1,"parentID":p.map(|v|v.1),"sortOrder":order}))
        }
        Indent(t) | Outdent(t) => {
            let k = g.resolve(&t.id)?;
            let p = parent(g, &k);
            let peers = siblings(&g.book.sheets[k.0], p.as_ref().map(|p| p.1.as_str()))?;
            let idx = peers
                .iter()
                .position(|n| n.id == k.1)
                .context("cannot change sheet-root indentation")?;
            let (dest, at) = if matches!(a, Indent(_)) {
                ensure!(idx > 0, "first sibling cannot be indented");
                (
                    Some(target_parent(g, &(k.0, peers[idx - 1].id.clone()))?),
                    None,
                )
            } else {
                let p = p.context("top-level node cannot be outdented")?;
                let grand = parent(g, &p);
                let peers = siblings(&g.book.sheets[p.0], grand.as_ref().map(|p| p.1.as_str()))?;
                let at = peers.iter().position(|t| t.id == p.1).map(|i| i + 1);
                (grand, at)
            };
            if let Some(ref dk) = dest {
                check_nodes(c, g, &[&k, dk])?;
            } else {
                check_nodes(c, g, &[&k])?;
            }
            reposition(g, &k, dest.clone(), at)?;
            Ok(json!({"id":k.1,"parentID":dest.map(|p|p.1)}))
        }
        CommentAdd(args) => {
            let k = g.resolve(&args.target.id)?;
            check_nodes(c, g, &[&k])?;
            let block = args.block()?;
            comment(g.edit(&k)?, &block);
            Ok(json!({"id":block["id"],"nodeID":k.1,"comment":block}))
        }
        TagAdd {
            target,
            tag,
            remove,
            clear,
            positional,
        } => {
            let k = g.resolve(&target.id)?;
            check_nodes(c, g, &[&k])?;
            let t = g.edit(&k)?;
            let mut tags = tag.clone();
            tags.extend(positional.iter().filter(|v| v.as_str() != "clear").cloned());
            ensure!(
                *clear || !remove.is_empty() || !tags.is_empty() || !positional.is_empty(),
                "provide --tag, --remove, or --clear"
            );
            tag_edit(
                t,
                &tags,
                remove,
                *clear || positional.iter().any(|v| v == "clear"),
            );
            Ok(json!({"id":t.id,"tags":t.labels}))
        }
        ChildMap(t) => {
            let k = g.resolve(&t.id)?;
            check_nodes(c, g, &[&k])?;
            let sheet = child_sheet(g, &k, true)?;
            Ok(json!({"id":k.1,"childSheetID":sheet}))
        }
        NodeFocus { id, clear, .. } => {
            if *clear || id.as_deref().is_some_and(|s| matches!(s, "clear" | "none")) {
                for tag in ["focused_branch", "focused_node"] {
                    set_pref(c, format!("{tag}_{}", g.study.id), "")?;
                }
                return Ok(json!({"focusedNodeID":null,"ipcSynced":false}));
            }
            let k = g.resolve(id.as_deref().context("provide node ID or --clear")?)?;
            check_nodes(c, g, &[&k])?;
            let mut p = logical_parent(g, &k)?;
            let mut seen = HashSet::new();
            let mut unfolded = Vec::new();
            while let Some(key) = p {
                ensure!(seen.insert(key.clone()), "cyclic parent graph");
                let t = g.edit(&key)?;
                if t.collapsed {
                    t.collapsed = false;
                    unfolded.push(key.1.clone());
                }
                p = logical_parent(g, &key)?;
            }
            for tag in ["focused_branch", "focused_node"] {
                set_pref(c, format!("{tag}_{}", g.study.id), &k.1)?;
            }
            set_pref(c, "active_studyset_id".into(), &g.study.id)?;
            let branch = branch_ids(g.get(&k)?);
            let layout = aexus_mind::layout::compute_sheet_layout_with_resources(
                &g.book.sheets[k.0],
                false,
                &g.book.resources,
            );
            let (mut x, mut y, mut r, mut b) = (
                f64::INFINITY,
                f64::INFINITY,
                f64::NEG_INFINITY,
                f64::NEG_INFINITY,
            );
            for n in layout.nodes.iter().filter(|n| branch.contains(&n.id)) {
                x = x.min(n.x);
                y = y.min(n.y);
                r = r.max(n.x + n.width);
                b = b.max(n.y + n.height);
            }
            Ok(
                json!({"focusedNodeID":k.1,"focusedTitle":g.get(&k)?.title,"unfoldedAncestorIDs":unfolded,"branchSubtreeCount":branch.len(),"branchBounds":{"x":x,"y":y,"width":r-x,"height":b-y},"ipcSynced":false}),
            )
        }
        Fold {
            id,
            state,
            all,
            recursive,
            ..
        } => {
            let caps = if crate::ai_guard::is_page_restricted() {
                Some(ex::all_captures(c, &g.study.id)?)
            } else {
                None
            };
            let mut count = 0;
            if *all {
                let state = !matches!(state.as_deref(), Some("unfold" | "expand"));
                for s in &mut g.book.sheets {
                    for t in std::iter::once(&mut s.root).chain(&mut s.floating) {
                        count += fold(t, state, true, state, caps.as_ref());
                    }
                }
            } else {
                let k = g.resolve(id.as_deref().context("--all or a node is required")?)?;
                if let Some(ref caps) = caps {
                    crate::ai_guard::check_topic_allowed(g.get(&k)?, Some(caps))?;
                }
                let t = g.edit(&k)?;
                let value = match state.as_deref() {
                    Some("toggle") => !t.collapsed,
                    Some("unfold" | "expand") => false,
                    _ => true,
                };
                count = fold(t, value, *recursive, false, caps.as_ref());
            }
            Ok(json!({"updatedCount":count}))
        }
        Clone { target, parent } => {
            let k = g.resolve(&target.id)?;
            let p = match parent.as_deref() {
                Some("root" | "none") => None,
                Some(s) => Some(target_parent(g, &g.resolve(s)?)?),
                None => self::parent(g, &k),
            };
            if let Some(ref pk) = p {
                check_nodes(c, g, &[&k, pk])?;
            } else {
                check_nodes(c, g, &[&k])?;
            }
            let mut t = g.get(&k)?.clone();
            t.children.clear();
            t.id = uuid::Uuid::new_v4().to_string().to_uppercase();
            t.foreign_id = None;
            let si = p.as_ref().map(|p| p.0).unwrap_or(k.0);
            let old = t.position.unwrap_or_else(|| {
                Point2D::new(
                    field(&t, "x").as_f64().unwrap_or(80.0),
                    field(&t, "y").as_f64().unwrap_or(140.0),
                )
            });
            t.position = Some(Point2D::new(old.x + 36., old.y + 48.));
            for name in [
                "aexus.margin.legacyNodeID",
                "aexusLegacyNodeID",
                "aexusExcerptID",
                "excerptID",
                "aexus.margin.excerptIDs",
                "aexusMergedExcerptIDs",
                "mergedExcerptIDs",
                "aexus.margin.syntheticChildRoot",
                "aexusMergedSources",
                "aexusSources",
                "aexusMergedTopics",
            ] {
                t.extras.remove(name);
            }
            for (name, val) in [
                ("id", json!(t.id)),
                ("excerptID", Value::Null),
                ("mergedExcerptIDs", json!([])),
                ("linkedNodeIDs", json!([])),
                ("hasChildMindMap", json!(false)),
                ("createdAt", json!(now_millis())),
            ] {
                put(&mut t, name, val);
            }
            let id = t.id.clone();
            insert(g, si, p.as_ref().map(|x| x.1.as_str()), None, t)?;
            Ok(json!({"id":id,"clonedFrom":k.1}))
        }
        Delete { target, cascade } => merge_nodes::delete(c, g, &target.id, *cascade),
        NodeMerge {
            target,
            from,
            sources,
            keep_sources,
        } => merge_nodes::merge(
            c,
            g,
            &target.id,
            from.iter().chain(sources).map(String::as_str),
            *keep_sources,
        ),
        _ => bail!("not an editing command"),
    }
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct ImportTreeNode {
    title: String,
    #[serde(default, alias = "body", alias = "bodyText", alias = "content")]
    notes: Option<String>,
    #[serde(default, alias = "colorIndex")]
    color: Option<Value>,
    #[serde(default, alias = "labels")]
    tags: Vec<String>,
    #[serde(default, alias = "documentID", alias = "doc")]
    document_id: Option<String>,
    #[serde(default, alias = "page")]
    page_index: Option<i32>,
    #[serde(default)]
    collapsed: Option<bool>,
    #[serde(default)]
    children: Vec<ImportTreeNode>,
}

fn build_import_topics(
    c: &Connection,
    nodes: Vec<ImportTreeNode>,
    depth: usize,
    counter: &mut usize,
    all_ids: &mut Vec<String>,
) -> Result<Vec<Topic>> {
    ensure!(depth <= 64, "mindmap import tree exceeds max depth (64)");
    let mut out = Vec::with_capacity(nodes.len());
    for node in nodes {
        let title = node.title.trim();
        ensure!(!title.is_empty(), "mindmap node title cannot be empty");
        let mut topic = Topic::new(title);
        if let Some(body) = node.notes {
            put(&mut topic, "bodyText", json!(body));
            topic.notes = body;
        }
        let hue = match &node.color {
            Some(Value::Number(n)) => n
                .as_i64()
                .map(|v| {
                    ensure!((0..=15).contains(&v), "color index must be 0..=15");
                    Ok(v as i32)
                })
                .transpose()?,
            Some(Value::String(s)) => Some(ex::color(s)?),
            _ => None,
        };
        let resolved_doc = node
            .document_id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| -> Result<String> {
                let mut stmt = c.prepare(
                    "SELECT id FROM documents WHERE is_trashed=0 AND (substr(id,1,length(?1))=?1 COLLATE NOCASE OR title=?1) ORDER BY (id=?1 COLLATE NOCASE) DESC LIMIT 2",
                )?;
                let rows = stmt
                    .query_map([s], |r| r.get::<_, String>(0))?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                let first = rows.first().context("unknown document")?;
                ensure!(
                    rows.len() == 1 || first.eq_ignore_ascii_case(s),
                    "ambiguous document"
                );
                Ok(first.clone())
            })
            .transpose()?;
        if let Some(page) = node.page_index {
            crate::ai_guard::check_optional_page(resolved_doc.as_deref(), Some(page.max(0)))?;
        } else if let Some(doc_id) = resolved_doc.as_deref() {
            crate::ai_guard::check_document_allowed(doc_id)?;
        }
        topic.set_source_metadata(
            None,
            resolved_doc.as_deref(),
            node.page_index.map(|v| v.max(0)),
            hue,
        );
        if let Some(color) = hue {
            topic.style.fill = Some(
                aexus_core::tokens::highlight_palette()[color as usize]
                    .card_header
                    .into(),
            );
        }
        if let Some(collapsed) = node.collapsed {
            topic.collapsed = collapsed;
        }
        tag_edit(&mut topic, &node.tags, &[], false);
        let x = (120 + depth * 280) as f64;
        let y = (100 + (*counter) * 100) as f64;
        topic.position = Some(Point2D::new(x, y));
        *counter += 1;
        all_ids.push(topic.id.clone());
        topic.children = build_import_topics(c, node.children, depth + 1, counter, all_ids)?;
        out.push(topic);
    }
    Ok(out)
}

fn import_tree(
    c: &Connection,
    g: &mut Graph,
    parent: Option<&str>,
    items: Option<&str>,
) -> Result<Value> {
    let raw = if let Some(s) = items {
        s.to_owned()
    } else {
        ensure!(
            !std::io::stdin().is_terminal(),
            "supply --items <json> or pipe tree JSON on stdin"
        );
        input(std::path::Path::new("-"))?
    };
    let val: Value = serde_json::from_str(raw.trim()).context("invalid mindmap tree JSON")?;
    let nodes: Vec<ImportTreeNode> = if val.is_array() {
        serde_json::from_value(val).context("invalid mindmap tree array")?
    } else if let Some(arr) = val.get("items").or_else(|| val.get("nodes")) {
        serde_json::from_value(arr.clone()).context("invalid mindmap items array")?
    } else if val.is_object() {
        vec![serde_json::from_value(val).context("invalid mindmap tree root object")?]
    } else {
        bail!("mindmap tree JSON must be an array or object");
    };
    ensure!(!nodes.is_empty(), "mindmap tree must contain at least one node");

    let parent_key = match parent {
        Some("root" | "none") => None,
        Some(sel) => Some(target_parent(g, &g.resolve(sel)?)?),
        None => {
            let i = active(&g.book);
            Some((i, g.book.sheets[i].root.id.clone()))
        }
    };
    if let Some(ref pk) = parent_key {
        check_nodes(c, g, &[pk])?;
    }
    let si = parent_key.as_ref().map(|p| p.0).unwrap_or_else(|| roots(g));
    let mut counter = 0usize;
    let mut all_ids = Vec::new();
    let topics = build_import_topics(c, nodes, 1, &mut counter, &mut all_ids)?;
    let root_node_ids: Vec<String> = topics.iter().map(|t| t.id.clone()).collect();
    let parent_id = parent_key.as_ref().map(|p| p.1.clone());
    for topic in topics {
        insert(g, si, parent_id.as_deref(), None, topic)?;
    }
    Ok(json!({
        "parentID": parent_id,
        "importedCount": all_ids.len(),
        "rootNodeIDs": root_node_ids,
        "nodeIDs": all_ids,
    }))
}
