use super::workbook_commands::{resolve, select_sheet, Content, Source};
use aexus_mind::{Boundary, Point2D, Relationship, Sheet, Summary, Topic, Workbook};
use anyhow::{anyhow, ensure, Context, Result};
use clap::Subcommand;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

#[derive(Subcommand)]
pub(super) enum TopicEdit {
    /// Copy a topic and its descendants, including annotations wholly within the branch.
    Duplicate {
        #[command(flatten)]
        source: Source,
        #[arg(long, alias = "topic")]
        id: String,
        #[arg(long, conflicts_with = "detached")]
        parent: Option<String>,
        #[arg(long)]
        detached: bool,
        #[arg(long)]
        index: Option<usize>,
        #[arg(long, alias = "text")]
        title: Option<String>,
        #[command(flatten)]
        content: Content,
    },
    #[command(name = "add-sibling", visible_alias = "sibling")]
    AddSibling {
        #[command(flatten)]
        source: Source,
        #[arg(long, alias = "topic")]
        id: String,
        #[arg(long, alias = "text", default_value = "Topic")]
        title: String,
        #[arg(long)]
        before: bool,
        #[command(flatten)]
        content: Content,
    },
    #[command(name = "add-parent", visible_alias = "insert-parent")]
    AddParent {
        #[command(flatten)]
        source: Source,
        #[arg(long, alias = "topic")]
        id: String,
        #[arg(long, alias = "text", default_value = "Parent Topic")]
        title: String,
        #[command(flatten)]
        content: Content,
    },
    /// Move to the sheet's floating forest, preserving the original ID and annotations.
    DetachFloating {
        #[command(flatten)]
        source: Source,
        #[arg(long, alias = "topic")]
        id: String,
        #[arg(long,value_parser=parse_point)]
        position: Option<Point2D>,
        #[arg(long)]
        index: Option<usize>,
    },
    /// Duplicate the selected sheet and optionally other sheets as one linked group.
    SheetDuplicate {
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        id: Option<String>,
        #[arg(long, alias = "name")]
        title: Option<String>,
        #[arg(long)]
        index: Option<usize>,
        #[arg(long = "also-sheet")]
        also_sheet: Vec<String>,
    },
}

pub(super) fn parse_point(raw: &str) -> std::result::Result<Point2D, String> {
    let (x, y) = raw
        .split_once(',')
        .ok_or_else(|| "Expected --position X,Y".to_owned())?;
    let component = |s: &str| {
        s.trim()
            .parse::<f64>()
            .ok()
            .filter(|v| v.is_finite())
            .ok_or_else(|| "Position must contain two finite coordinates".to_owned())
    };
    Ok(Point2D::new(component(x)?, component(y)?))
}

impl TopicEdit {
    pub(super) fn source(&self) -> &Source {
        match self {
            Self::Duplicate { source, .. }
            | Self::AddSibling { source, .. }
            | Self::AddParent { source, .. }
            | Self::DetachFloating { source, .. }
            | Self::SheetDuplicate { source, .. } => source,
        }
    }

    pub(super) fn apply(&self, book: &mut Workbook) -> Result<(Value, bool)> {
        if let Self::SheetDuplicate {
            source,
            id,
            title,
            also_sheet,
            index,
        } = self
        {
            if let Some(title) = title {
                ensure!(!title.trim().is_empty(), "Empty sheet title");
            }
            let first = select_sheet(book, id.as_deref().or(source.sheet.as_deref()))?;
            let mut selection = vec![first];
            for key in also_sheet {
                let i = select_sheet(book, Some(key))?;
                ensure!(!selection.contains(&i), "Sheet selected twice: {key}");
                selection.push(i);
            }
            return Ok((
                duplicate_sheets(book, &selection, title.as_deref(), *index)?,
                true,
            ));
        }
        let i = select_sheet(book, self.source().sheet.as_deref())?;
        let sheet = &mut book.sheets[i];
        let result = match self {
            Self::Duplicate {
                id,
                parent,
                detached,
                index,
                title,
                content,
                ..
            } => {
                if let Some(title) = title {
                    ensure!(!title.trim().is_empty(), "Empty topic title");
                }
                let original = resolve(sheet, id)?;
                let parent = if *detached
                    || parent
                        .as_deref()
                        .is_some_and(|s| s.eq_ignore_ascii_case("floating"))
                {
                    None
                } else if let Some(key) = parent {
                    Some(resolve(sheet, key)?.id.clone())
                } else if original.id == sheet.root.id {
                    Some(sheet.root.id.clone())
                } else {
                    sheet.parent_of(&original.id)
                };
                let mut copy = original.clone();
                let map = collect_ids(std::iter::once(original), sheet, false)?;
                let links = Annotations::copy(sheet, &map, false);
                clone_topic(&mut copy, &map, &HashMap::new(), true);
                if let Some(title) = title {
                    copy.title = title.clone();
                }
                content.apply(&mut copy)?;
                let new_id = copy.id.clone();
                let count = match &parent {
                    Some(key) => sheet
                        .find(key)
                        .context("Parent disappeared")?
                        .children
                        .len(),
                    None => sheet.floating.len(),
                };
                let at = index.unwrap_or(count);
                ensure!(at <= count, "Index out of range");
                if let Some(p) = &parent {
                    let target = sheet.find_mut(p).context("Parent disappeared")?;
                    target.children.insert(at, copy);
                    reveal(sheet, &new_id);
                } else {
                    sheet.floating.insert(at, copy);
                }
                sheet.relationships.extend(links.relationships);
                sheet.boundaries.extend(links.boundaries);
                sheet.summaries.extend(links.summaries);
                json!({"id":new_id,"parent":parent,"index":at})
            }
            Self::AddSibling {
                id,
                title,
                before,
                content,
                ..
            } => {
                ensure!(!title.trim().is_empty(), "Empty topic title");
                let id = resolve(sheet, id)?.id.clone();
                let mut new = Topic::new(title.as_str());
                content.apply(&mut new)?;
                let created = new.id.clone();
                if id == sheet.root.id {
                    sheet.root.children.push(new);
                } else {
                    let (items, at) = container(sheet, &id)?;
                    items.insert(at + (!*before) as usize, new);
                }
                reveal(sheet, &created);
                json!({"id":created})
            }
            Self::AddParent {
                id, title, content, ..
            } => {
                ensure!(!title.trim().is_empty(), "Empty topic title");
                let id = resolve(sheet, id)?.id.clone();
                ensure!(id != sheet.root.id, "Cannot wrap the central root");
                let (items, at) = container(sheet, &id)?;
                let wrapper = Topic::new(title.as_str());
                let created = wrapper.id.clone();
                let mut child = std::mem::replace(&mut items[at], wrapper);
                let previous = child.position.take();
                items[at].position = previous;
                items[at].children.push(child);
                content.apply(&mut items[at])?;
                reveal(sheet, &created);
                json!({"id":created,"child":id})
            }
            Self::DetachFloating {
                id,
                position,
                index,
                ..
            } => {
                let item = resolve(sheet, id)?;
                let id = item.id.clone();
                ensure!(id != sheet.root.id, "Cannot detach the central root");
                let old = sheet.floating.iter().position(|t| t.id == id);
                let capacity = sheet.floating.len() - old.is_some() as usize;
                let new_index = index.unwrap_or(old.unwrap_or(capacity));
                ensure!(new_index <= capacity, "Floating index out of range");
                let next_position = position.or(if old.is_some() { item.position } else { None });
                if old == Some(new_index) && next_position == item.position {
                    return Ok((json!({"id":id,"index":new_index}), false));
                }
                // remove_topic performs deletion cleanup. A move must retain group's
                // membership and both relationship ends.
                let (container, offset) = container(sheet, &id)?;
                let mut topic = container.remove(offset);
                topic.position = next_position;
                sheet.floating.insert(new_index, topic);
                json!({"id":id,"index":new_index})
            }
            Self::SheetDuplicate { .. } => unreachable!(),
        };
        Ok((result, true))
    }
}

fn reveal(sheet: &mut Sheet, created: &str) {
    let mut parent = sheet.parent_of(created);
    while let Some(id) = parent {
        if let Some(t) = sheet.find_mut(&id) {
            t.collapsed = false;
        }
        parent = sheet.parent_of(&id);
    }
}

pub(super) fn container<'a>(sheet: &'a mut Sheet, id: &str) -> Result<(&'a mut Vec<Topic>, usize)> {
    let parent = sheet.parent_of(id);
    let items = if let Some(parent) = parent {
        &mut sheet
            .find_mut(&parent)
            .context("Topic parent missing")?
            .children
    } else {
        &mut sheet.floating
    };
    let index = items
        .iter()
        .position(|t| t.id == id)
        .context("Topic is absent from its parent")?;
    Ok((items, index))
}

fn fresh() -> String {
    Uuid::new_v4().to_string().to_ascii_uppercase()
}

type IdMap = HashMap<String, String>;
type SharedMap = HashMap<String, Option<String>>;

fn key(s: &str) -> String {
    s.to_ascii_lowercase()
}

fn lookup<'a>(id: &str, local: &'a IdMap, shared: &'a SharedMap) -> Option<&'a String> {
    let k = key(id);
    local
        .get(&k)
        .or_else(|| shared.get(&k).and_then(Option::as_ref))
}

fn collect_ids<'a>(
    roots: impl Iterator<Item = &'a Topic>,
    sheet: &Sheet,
    whole: bool,
) -> Result<IdMap> {
    let mut local = IdMap::new();
    let mut aliases = Vec::new();
    let mut pending: Vec<_> = roots.collect();
    let mut raw_ids = Vec::new();
    while let Some(t) = pending.pop() {
        let id = fresh();
        ensure!(
            local.insert(key(&t.id), id.clone()).is_none(),
            "Duplicate topic ID in sheet: {}",
            t.id
        );
        if let Some(old) = &t.foreign_id {
            aliases.push((key(old), id.clone()));
        }
        if let Some(old) = t
            .extras
            .get("aexus.margin.legacyNodeID")
            .and_then(Value::as_str)
        {
            aliases.push((key(old), id));
        }
        // Vendor-only callouts/summary topics have their own identities, even
        // when only their text is editable in the native model.
        if let Some(groups) = t.extras.get("children") {
            for k in ["summary", "callout"] {
                if let Some(items) = groups[k].as_array() {
                    for item in items {
                        if let Some(id) = item["id"].as_str() {
                            raw_ids.push(key(id));
                        }
                    }
                }
            }
        }
        pending.extend(t.children.iter());
    }
    for (alias, id) in aliases {
        local.entry(alias).or_insert(id);
    }
    let topics: HashSet<_> = local.keys().cloned().collect();
    for id in raw_ids {
        local.entry(id).or_insert_with(fresh);
    }
    let inside = |id: &str| topics.contains(&key(id));
    for r in &sheet.relationships {
        if inside(&r.source) && inside(&r.target) {
            local.insert(key(&r.id), fresh());
        }
    }
    for (id, members, fixed) in sheet
        .boundaries
        .iter()
        .map(|b| (&b.id, &b.topics, b.fixed_rect().is_some()))
        .chain(sheet.summaries.iter().map(|s| (&s.id, &s.topics, false)))
    {
        if (whole && fixed) || (!members.is_empty() && members.iter().all(|id| inside(id))) {
            local.insert(key(id), fresh());
        }
    }
    if whole {
        let new_id = fresh();
        local.insert(key(&sheet.id), new_id.clone());
        if let Some(old) = &sheet.foreign_id {
            local.entry(key(old)).or_insert(new_id);
        }
    }
    Ok(local)
}

fn decode_fragment(s: &str) -> Option<String> {
    let mut out = Vec::with_capacity(s.len());
    let mut chars = s.as_bytes().iter().copied();
    while let Some(c) = chars.next() {
        if c == b'%' {
            let a = (chars.next()? as char).to_digit(16)?;
            let b = (chars.next()? as char).to_digit(16)?;
            out.push((16 * a + b) as u8);
        } else {
            out.push(c);
        }
    }
    String::from_utf8(out).ok()
}

fn relink(s: &mut String, local: &IdMap, shared: &SharedMap) {
    let original = s.trim();
    let (prefix, fragment) = if original
        .get(..7)
        .is_some_and(|p| p.eq_ignore_ascii_case("xmind:#"))
    {
        ("xmind:#", &original[7..])
    } else if let Some(f) = original.strip_prefix('#') {
        ("#", f)
    } else {
        return;
    };
    let decoded = decode_fragment(fragment);
    if let Some(new) = lookup(decoded.as_deref().unwrap_or(fragment), local, shared) {
        *s = format!("{prefix}{new}");
    }
}

// Remove ownership of DB excerpt rows from independent copies. Document/page
// navigation, tags, notes, image data and attachment-resource keys stay usable.
fn ownership(k: &str) -> bool {
    matches!(
        k,
        "aexusExcerptID"
            | "excerptID"
            | "aexusMergedExcerptIDs"
            | "mergedExcerptIDs"
            | "aexus.margin.excerptIDs"
            | "aexus.margin.legacyNodeID"
            | "aexusLegacyNodeID"
            | "aexus.margin.childMapID"
            | "linkedNodeID"
    )
}

fn rewrite(k: &str, value: &mut Value, local: &IdMap, shared: &SharedMap) {
    match value {
        Value::String(s) => match k {
            "href" | "link" | "hyperlink" => relink(s, local, shared),
            "id" | "topicId" | "topicID" | "nodeId" | "nodeID" | "end1Id" | "end2Id"
            | "sourceID" | "targetID" | "linkedNodeIDs" | "topicIds" | "topicIDs" | "topics"
            | "localTopicId" | "localSheetId" => {
                if let Some(new) = lookup(s, local, shared) {
                    *s = new.clone();
                }
            }
            _ => (),
        },
        Value::Array(items) => {
            for item in items {
                rewrite(k, item, local, shared);
            }
        }
        Value::Object(obj) => {
            obj.retain(|k, _| !ownership(k));
            for (k, v) in obj {
                rewrite(k, v, local, shared);
            }
        }
        _ => (),
    }
}

fn rewrite_fields(fields: &mut HashMap<String, Value>, local: &IdMap, shared: &SharedMap) {
    fields.retain(|k, _| !ownership(k));
    for (k, v) in fields {
        rewrite(k, v, local, shared);
    }
}

fn clone_topic(t: &mut Topic, local: &IdMap, shared: &SharedMap, clear_positions: bool) {
    t.id = local[&key(&t.id)].clone();
    t.foreign_id = None;
    if clear_positions {
        t.position = None;
    }
    if let Some(link) = &mut t.link {
        relink(link, local, shared);
    }
    rewrite_fields(&mut t.extras, local, shared);
    rewrite_fields(&mut t.native_fields, local, shared);
    for child in &mut t.children {
        clone_topic(child, local, shared, clear_positions);
    }
}

struct Annotations {
    relationships: Vec<Relationship>,
    boundaries: Vec<Boundary>,
    summaries: Vec<Summary>,
}

impl Annotations {
    fn copy(s: &Sheet, map: &IdMap, retain_positions: bool) -> Self {
        let shared = SharedMap::new();
        let relationships = s
            .relationships
            .iter()
            .filter_map(|old| {
                let mut r = old.clone();
                r.id = map.get(&key(&old.id))?.clone();
                r.source = map.get(&key(&old.source))?.clone();
                r.target = map.get(&key(&old.target))?.clone();
                if !retain_positions {
                    r.control1 = None;
                    r.control2 = None;
                }
                rewrite_fields(&mut r.native_fields, map, &shared);
                Some(r)
            })
            .collect();
        let boundaries = s
            .boundaries
            .iter()
            .filter_map(|old| {
                let mut b = old.clone();
                b.id = map.get(&key(&old.id))?.clone();
                b.topics = old
                    .topics
                    .iter()
                    .map(|id| map.get(&key(id)).cloned())
                    .collect::<Option<_>>()?;
                rewrite_fields(&mut b.native_fields, map, &shared);
                Some(b)
            })
            .collect();
        let summaries = s
            .summaries
            .iter()
            .filter_map(|old| {
                let mut g = old.clone();
                g.id = map.get(&key(&old.id))?.clone();
                g.topics = old
                    .topics
                    .iter()
                    .map(|id| map.get(&key(id)).cloned())
                    .collect::<Option<_>>()?;
                rewrite_fields(&mut g.native_fields, map, &shared);
                Some(g)
            })
            .collect();
        Self {
            relationships,
            boundaries,
            summaries,
        }
    }
}

fn duplicate_sheets(
    book: &mut Workbook,
    selection: &[usize],
    title: Option<&str>,
    index: Option<usize>,
) -> Result<Value> {
    ensure!(
        index.is_none_or(|at| at <= book.sheets.len()),
        "sheet insertion index out of range"
    );
    let mut maps = Vec::with_capacity(selection.len());
    let mut shared = SharedMap::new();
    for &i in selection {
        let s = &book.sheets[i];
        let map = collect_ids(std::iter::once(&s.root).chain(s.floating.iter()), s, true)?;
        for (id, new) in &map {
            shared
                .entry(id.clone())
                .and_modify(|current| {
                    if current.as_ref() != Some(new) {
                        *current = None;
                    }
                })
                .or_insert_with(|| Some(new.clone()));
        }
        maps.push(map);
    }
    let mut copies = Vec::with_capacity(selection.len());
    for (&i, map) in selection.iter().zip(&maps) {
        let original = &book.sheets[i];
        let mut s = original.clone();
        s.id = map[&key(&original.id)].clone();
        s.foreign_id = None;
        s.title = if i == selection[0] {
            title.map(str::to_owned)
        } else {
            None
        }
        .unwrap_or_else(|| format!("{} Copy", original.title));
        clone_topic(&mut s.root, map, &shared, false);
        for t in &mut s.floating {
            clone_topic(t, map, &shared, false);
        }
        let annotations = Annotations::copy(original, map, true);
        s.relationships = annotations.relationships;
        s.boundaries = annotations.boundaries;
        s.summaries = annotations.summaries;
        rewrite_fields(&mut s.extras, map, &shared);
        rewrite_fields(&mut s.native_fields, map, &shared);
        copies.push((i, s));
    }
    let active = copies
        .first()
        .ok_or_else(|| anyhow!("No sheet selected"))?
        .1
        .id
        .clone();
    let ids = copies.iter().map(|(_, s)| s.id.clone()).collect::<Vec<_>>();
    if let Some(at) = index {
        book.sheets
            .splice(at..at, copies.into_iter().map(|(_, sheet)| sheet));
    } else {
        copies.sort_by_key(|(i, _)| *i);
        for (i, s) in copies.into_iter().rev() {
            book.sheets.insert(i + 1, s);
        }
    }
    book.metadata.insert("activeSheetId".into(), json!(active));
    Ok(json!({"id":active,"sheetIDs":ids}))
}
