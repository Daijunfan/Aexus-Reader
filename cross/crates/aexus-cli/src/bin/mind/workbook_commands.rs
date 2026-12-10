use super::inspection::{self, Query};
use super::topic_fields::{string_list, TopicFields};
use aexus_mind::{
    layout::compute_sheet_layout_with_resources, Boundary, Relationship, Sheet, Skeleton, Summary,
    Topic, Workbook,
};
use anyhow::{anyhow, bail, ensure, Result};
use clap::{Args, Parser, Subcommand, ValueEnum};
use serde_json::{json, Value};
use std::io::Read;
use std::path::{Path, PathBuf};

#[derive(Args)]
pub struct Source {
    /// Workbook path. Within a study session this can be omitted or written as @study.
    pub file: Option<PathBuf>,
    #[arg(long = "file", alias = "input", conflicts_with = "file")]
    pub input_path: Option<PathBuf>,
    #[arg(short, long)]
    pub output: Option<PathBuf>,
    #[arg(long)]
    pub force: bool,
    /// Sheet UUID, unique exact title, or one-based index.
    #[arg(long)]
    pub sheet: Option<String>,
    /// SHA-256 revision returned by the standalone revision command.
    #[arg(long)]
    pub if_file_revision: Option<String>,
}

impl Source {
    pub fn path(&self) -> Option<&Path> {
        self.file.as_deref().or(self.input_path.as_deref())
    }
}

#[derive(Clone, ValueEnum)]
pub enum GroupAction {
    List,
    Add,
    Update,
    Remove,
}

#[derive(Args)]
pub struct Group {
    #[arg(value_enum)]
    action: GroupAction,
    #[command(flatten)]
    source: Source,
    #[arg(long)]
    id: Option<String>,
    #[arg(long)]
    title: Option<String>,
    #[arg(long)]
    topics: Option<String>,
    #[arg(long = "source", alias = "from")]
    from: Option<String>,
    #[arg(long = "target", alias = "to")]
    to: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    control1: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    control2: Option<String>,
}

#[derive(Args, Default)]
pub(super) struct Content {
    #[command(flatten)]
    fields: TopicFields,
    #[arg(long, alias = "note")]
    notes: Option<String>,
    #[arg(long, alias = "label")]
    labels: Option<String>,
    #[arg(long)]
    skeleton: Option<String>,
}

impl Content {
    pub(super) fn apply(&self, topic: &mut Topic) -> Result<()> {
        self.fields.apply(topic)?;
        if let Some(notes) = &self.notes {
            topic.notes = notes.clone();
        }
        if let Some(labels) = &self.labels {
            topic.labels = string_list(labels)?;
        }
        if let Some(skeleton) = &self.skeleton {
            topic.skeleton = if matches!(
                skeleton.trim().to_ascii_lowercase().as_str(),
                "inherit" | "none" | "null"
            ) {
                None
            } else {
                Some(parse_skeleton(skeleton)?)
            };
        }
        Ok(())
    }
}

#[derive(Subcommand)]
pub(super) enum Edit {
    #[command(flatten)]
    Topic(super::topic_edit::TopicEdit),
    Batch {
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        script: PathBuf,
        #[arg(long)]
        dry_run: bool,
        #[arg(long)]
        strict: bool,
    },
    Tasks {
        #[command(flatten)]
        source: Source,
        #[arg(long, conflicts_with = "sheet")]
        all: bool,
    },
    Markers {
        #[command(flatten)]
        source: Source,
        #[arg(long, conflicts_with = "sheet")]
        all: bool,
    },
    List {
        #[command(flatten)]
        source: Source,
        #[arg(long, conflicts_with = "sheet")]
        all: bool,
    },
    Search {
        #[command(flatten)]
        source: Source,
        #[arg(long, conflicts_with = "sheet")]
        all: bool,
        #[arg(long)]
        query: String,
        #[arg(long)]
        case_sensitive: bool,
    },
    Show {
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        id: String,
    },
    Add {
        #[command(flatten)]
        source: Source,
        #[command(flatten)]
        content: Content,
        #[arg(long)]
        id: Option<String>,
        #[arg(long, alias = "text")]
        title: String,
        #[arg(long)]
        parent: Option<String>,
        #[arg(long, conflicts_with = "parent")]
        detached: bool,
        #[arg(long)]
        index: Option<usize>,
    },
    #[command(visible_alias = "rename")]
    Update {
        #[command(flatten)]
        content: Content,
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        id: String,
        #[arg(long, alias = "text")]
        title: Option<String>,
    },
    Remove {
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        id: String,
    },
    Move {
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        id: String,
        #[arg(long, alias = "to")]
        parent: Option<String>,
        #[arg(long, conflicts_with = "parent", required_unless_present = "parent")]
        detached: bool,
        #[arg(long)]
        index: Option<usize>,
        #[arg(long, allow_hyphen_values = true, conflicts_with_all = ["x", "y"])]
        position: Option<String>,
        #[arg(long, requires = "y", allow_hyphen_values = true)]
        x: Option<f64>,
        #[arg(long, requires = "x", allow_hyphen_values = true)]
        y: Option<f64>,
    },
    Collapse {
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        id: String,
        #[arg(long)]
        collapsed: Option<bool>,
    },
    Expand {
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        id: String,
        #[arg(long)]
        collapsed: Option<bool>,
    },
    Sheet(super::sheet_edit::SheetEdit),
    #[command(visible_alias = "relation")]
    Relationship(Group),
    Boundary(Group),
    Summary(Group),
    Geometry {
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        dark: bool,
    },
    Layout {
        #[arg(long)]
        geometry: bool,
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        dark: bool,
    },
    Dump {
        #[command(flatten)]
        source: Source,
    },
    Validate {
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        geometry: bool,
        #[arg(long)]
        strict: bool,
    },
    MarkerAdd {
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        id: String,
        #[arg(long, visible_alias = "marker")]
        markers: Vec<String>,
    },
    MarkerRemove {
        #[command(flatten)]
        source: Source,
        #[arg(long)]
        id: String,
        #[arg(long, visible_alias = "marker")]
        markers: Vec<String>,
    },
    StructureList {
        #[command(flatten)]
        source: Source,
    },
    Replace {
        #[command(flatten)]
        source: Source,
        #[arg(long, visible_alias = "find")]
        query: String,
        #[arg(long, visible_alias = "with")]
        replacement: String,
        #[arg(long)]
        case_sensitive: bool,
    },
}

impl Edit {
    pub fn source(&self) -> &Source {
        match self {
            Self::Topic(edit) => edit.source(),
            Self::Sheet(edit) => &edit.source,
            Self::Batch { source, .. }
            | Self::Tasks { source, .. }
            | Self::Markers { source, .. }
            | Self::List { source, .. }
            | Self::Search { source, .. }
            | Self::Show { source, .. }
            | Self::Add { source, .. }
            | Self::Update { source, .. }
            | Self::Remove { source, .. }
            | Self::Move { source, .. }
            | Self::Collapse { source, .. }
            | Self::Expand { source, .. }
            | Self::Layout { source, .. }
            | Self::Geometry { source, .. }
            | Self::Dump { source }
            | Self::Validate { source, .. }
            | Self::Replace { source, .. }
            | Self::StructureList { source }
            | Self::MarkerAdd { source, .. }
            | Self::MarkerRemove { source, .. } => source,
            Self::Relationship(g) | Self::Boundary(g) | Self::Summary(g) => &g.source,
        }
    }

    pub fn apply(&self, book: &mut Workbook) -> Result<(Value, bool)> {
        if let Self::Sheet(edit) = self {
            return edit.apply(book);
        }
        if let Self::Topic(edit) = self {
            return edit.apply(book);
        }
        if let Self::Batch {
            source,
            script,
            dry_run,
            strict,
        } = self
        {
            return batch(book, source, script, *dry_run, *strict);
        }
        if let Self::Dump { .. } = self {
            return Ok((serde_json::to_value(book)?, false));
        }
        if let Self::Validate {
            geometry, strict, ..
        } = self
        {
            return Ok((inspection::validate(book, *geometry || *strict)?, false));
        }
        let i = select_sheet(book, self.source().sheet.as_deref())?;
        let query = match self {
            Self::List { all, .. } => Some((Query::List, *all)),
            Self::Tasks { all, .. } => Some((Query::Tasks, *all)),
            Self::Markers { all, .. } => Some((Query::Markers, *all)),
            Self::Search {
                all,
                query,
                case_sensitive,
                ..
            } => {
                ensure!(!query.is_empty(), "empty search query");
                Some((Query::Search(query, *case_sensitive), *all))
            }
            Self::StructureList { .. } => Some((Query::Structure, false)),
            _ => None,
        };
        if let Some((query, all)) = query {
            let mut result = Vec::new();
            for (index, sheet) in book.sheets.iter().enumerate() {
                if all || index == i {
                    inspection::rows(sheet, &query, &mut result);
                }
            }
            return Ok((json!(result), false));
        }
        if let Self::Layout { dark, .. } | Self::Geometry { dark, .. } = self {
            let layout =
                compute_sheet_layout_with_resources(&book.sheets[i], *dark, &book.resources);
            let mut frames: Vec<_> = layout
                .nodes
                .iter()
                .map(|n| json!({"id":n.id,"x":n.x,"y":n.y,"width":n.width,"height":n.height}))
                .collect();
            frames.sort_by(|a, b| a["id"].as_str().cmp(&b["id"].as_str()));
            let mut payload = serde_json::to_value(&layout)?;
            payload["frames"] = json!(frames);
            let mut edges = Vec::new();
            for edge in &layout.edges {
                if edge.from_id == edge.to_id {
                    continue;
                }
                let mut row = serde_json::to_value(edge)?;
                row["parent"] = json!(edge.from_id);
                row["child"] = json!(edge.to_id);
                edges.push(row);
            }
            payload["edges"] = json!(edges);
            if matches!(
                self,
                Self::Geometry { .. } | Self::Layout { geometry: true, .. }
            ) {
                let geometry = aexus_mind::structure_geometry::compute(
                    &layout,
                    book.sheets[i].options.compact,
                );
                payload["sheet"] = json!(layout.sheet_id);
                payload["connections"] = json!(geometry.connections);
                payload["decorations"] = json!(geometry.decorations);
                payload["bounds"] = json!(geometry.bounds);
            }
            return Ok((payload, false));
        }
        let sheet = &mut book.sheets[i];
        let result = match self {
            Self::Replace {
                query,
                replacement,
                case_sensitive,
                ..
            } => {
                ensure!(!query.is_empty(), "empty search query");
                let mut replaced = 0;
                let mut stack = vec![&mut sheet.root];
                stack.extend(&mut sheet.floating);
                while let Some(topic) = stack.pop() {
                    let next = if *case_sensitive {
                        topic.title.replace(query.as_str(), replacement)
                    } else {
                        replace_ignoring_case(&topic.title, query, replacement)
                    };
                    if topic.title != next {
                        topic.title = next;
                        replaced += 1;
                    }
                    stack.extend(&mut topic.children);
                }
                return Ok((json!({"replaced":replaced}), replaced != 0));
            }
            Self::MarkerAdd { id, markers, .. } | Self::MarkerRemove { id, markers, .. } => {
                let key = resolve(sheet, id)?.id.clone();
                let t = sheet
                    .find_mut(&key)
                    .ok_or_else(|| anyhow!("unknown topic"))?;
                ensure!(
                    !markers.is_empty() && markers.iter().all(|m| !m.trim().is_empty()),
                    "at least one marker is required"
                );
                let mut keys = Vec::new();
                for marker in markers {
                    keys.extend(super::topic_fields::string_list(marker)?);
                }
                ensure!(!keys.is_empty(), "at least one marker is required");
                let old = t.markers.clone();
                aexus_mind::templates::edit_markers(
                    &mut t.markers,
                    &keys,
                    matches!(self, Self::MarkerAdd { .. }),
                );
                return Ok((json!({"id":t.id,"markers":t.markers}), old != t.markers));
            }
            Self::Show { id, .. } => {
                return Ok((serde_json::to_value(resolve(sheet, id)?)?, false))
            }
            Self::Add {
                title,
                id,
                content,
                parent,
                detached,
                index,
                ..
            } => {
                ensure!(!title.trim().is_empty(), "empty topic title");
                let mut t = Topic::new(title.as_str());
                if let Some(id) = id {
                    t.id = new_id(id, |key| sheet.find(key).is_some())?;
                }
                content.apply(&mut t)?;
                let result = json!({"id":t.id,"title":t.title});
                let children = if *detached || parent.as_deref().is_some_and(floating_selector) {
                    &mut sheet.floating
                } else {
                    let key = resolve(sheet, parent.as_deref().unwrap_or("root"))?
                        .id
                        .clone();
                    let p = sheet
                        .find_mut(&key)
                        .ok_or_else(|| anyhow!("unknown parent"))?;
                    p.collapsed = false;
                    &mut p.children
                };
                let at = index.unwrap_or(children.len());
                ensure!(at <= children.len(), "index out of range");
                children.insert(at, t);
                result
            }
            Self::Update {
                id, title, content, ..
            } => {
                let key = resolve(sheet, id)?.id.clone();
                let root = key == sheet.root.id;
                let t = sheet
                    .find_mut(&key)
                    .ok_or_else(|| anyhow!("unknown topic"))?;
                if let Some(title) = title {
                    ensure!(!title.trim().is_empty(), "empty title");
                    t.title = title.clone();
                }
                content.apply(t)?;
                let result = json!({"id":t.id,"title":t.title});
                if root && content.skeleton.is_some() {
                    if let Some(skeleton) = t.skeleton.take() {
                        sheet.skeleton = skeleton;
                    }
                }
                result
            }
            Self::Move {
                id,
                parent,
                detached,
                index,
                position,
                x,
                y,
                ..
            } => {
                let topic = resolve(sheet, id)?;
                let key = topic.id.clone();
                let old_position = topic.position;
                let old_parent = sheet.parent_of(&key);
                let target = if *detached || parent.as_deref().is_some_and(floating_selector) {
                    None
                } else {
                    Some(
                        resolve(
                            sheet,
                            parent
                                .as_deref()
                                .ok_or_else(|| anyhow!("--parent or --detached required"))?,
                        )?
                        .id
                        .clone(),
                    )
                };
                ensure!(key != sheet.root.id, "cannot move root");
                let same = old_parent == target;
                let point = match (position.as_deref(), x, y) {
                    (Some(raw), _, _) => control_point(raw, true)?,
                    (_, Some(x), Some(y)) => {
                        ensure!(x.is_finite() && y.is_finite(), "position must be finite");
                        Some(aexus_mind::Point2D::new(*x, *y))
                    }
                    _ if same => old_position,
                    _ => None,
                };
                if let Some(parent) = &target {
                    let parent_topic = sheet
                        .find(parent)
                        .ok_or_else(|| anyhow!("unknown parent"))?;
                    let capacity = parent_topic.children.len() - usize::from(same);
                    ensure!(index.is_none_or(|at| at <= capacity), "index out of range");
                    ensure!(sheet.move_topic(&key, parent, *index), "invalid move");
                    sheet
                        .find_mut(&key)
                        .ok_or_else(|| anyhow!("moved topic missing"))?
                        .position = point;
                } else {
                    let capacity = sheet.floating.len() - usize::from(same);
                    let at = index.unwrap_or(capacity);
                    ensure!(at <= capacity, "index out of range");
                    let (container, offset) = super::topic_edit::container(sheet, &key)?;
                    let mut branch = container.remove(offset);
                    branch.position = point;
                    sheet.floating.insert(at, branch);
                }
                json!({"id":key,"parent":target})
            }
            Self::Remove { id, .. } => {
                let key = resolve(sheet, id)?.id.clone();
                ensure!(sheet.remove_topic(&key).is_some(), "cannot remove root");
                json!({"id":key})
            }
            Self::Collapse { id, collapsed, .. } | Self::Expand { id, collapsed, .. } => {
                let key = resolve(sheet, id)?.id.clone();
                let t = sheet
                    .find_mut(&key)
                    .ok_or_else(|| anyhow!("unknown topic"))?;
                t.collapsed = collapsed.unwrap_or(matches!(self, Self::Collapse { .. }));
                json!({"id":key,"collapsed":t.collapsed})
            }
            Self::Relationship(g) => return relations(sheet, g),
            Self::Boundary(g) => return group_topics(sheet, g, true),
            Self::Summary(g) => return group_topics(sheet, g, false),
            _ => bail!("command does not operate on a sheet"),
        };
        Ok((result, true))
    }
}

// Keep original UTF-8 boundaries, including characters whose lowercase form expands.
fn replace_ignoring_case(original: &str, query: &str, replacement: &str) -> String {
    let mut folded = String::new();
    let mut boundaries = Vec::new();
    for (offset, c) in original.char_indices() {
        boundaries.push((folded.len(), offset));
        folded.extend(c.to_lowercase());
    }
    boundaries.push((folded.len(), original.len()));
    let needle = query.to_lowercase();
    let mut result = String::new();
    let mut start = 0;
    for (from, part) in folded.match_indices(&needle) {
        let locate = |offset| {
            boundaries
                .binary_search_by_key(&offset, |p| p.0)
                .ok()
                .map(|i| boundaries[i].1)
        };
        if let (Some(a), Some(b)) = (locate(from), locate(from + part.len())) {
            result.push_str(&original[start..a]);
            result.push_str(replacement);
            start = b;
        }
    }
    result.push_str(&original[start..]);
    result
}
fn topics(sheet: &Sheet) -> Vec<&Topic> {
    let mut stack: Vec<_> = sheet.floating.iter().rev().collect();
    stack.push(&sheet.root);
    let mut all = Vec::new();
    while let Some(t) = stack.pop() {
        all.push(t);
        stack.extend(t.children.iter().rev());
    }
    all
}

pub(super) fn resolve<'a>(sheet: &'a Sheet, key: &str) -> Result<&'a Topic> {
    if key.eq_ignore_ascii_case("root") {
        return Ok(&sheet.root);
    }
    if let Some(t) = sheet.find(key) {
        return Ok(t);
    }
    let all = topics(sheet);
    let mut hits = all.iter().copied().filter(|t| {
        t.foreign_id.as_deref() == Some(key)
            || t.title == key
            || ["aexus.margin.legacyNodeID", "aexusLegacyNodeID"]
                .iter()
                .any(|field| {
                    t.extras
                        .get(*field)
                        .and_then(Value::as_str)
                        .is_some_and(|id| id.eq_ignore_ascii_case(key))
                })
    });
    if let Some(t) = hits.next() {
        ensure!(hits.next().is_none(), "ambiguous topic {key}; use its ID");
        return Ok(t);
    }
    ensure!(!key.is_empty(), "empty topic reference");
    let prefix = key.to_ascii_lowercase();
    let mut hits = all
        .iter()
        .copied()
        .filter(|t| t.id.to_ascii_lowercase().starts_with(&prefix));
    let t = hits.next().ok_or_else(|| anyhow!("unknown topic {key}"))?;
    ensure!(hits.next().is_none(), "ambiguous ID prefix {key}");
    Ok(t)
}

pub fn select_sheet(book: &Workbook, key: Option<&str>) -> Result<usize> {
    ensure!(!book.sheets.is_empty(), "empty workbook");
    let Some(key) = key else {
        return Ok(["activeSheetId", "activeSheetID", "aexusActiveSheetID"]
            .iter()
            .find_map(|key| book.metadata.get(*key).and_then(Value::as_str))
            .and_then(|id| {
                book.sheets.iter().position(|s| {
                    s.id.eq_ignore_ascii_case(id) || s.foreign_id.as_deref() == Some(id)
                })
            })
            .unwrap_or(0));
    };
    if let Some(i) = book
        .sheets
        .iter()
        .position(|s| s.id.eq_ignore_ascii_case(key) || s.foreign_id.as_deref() == Some(key))
    {
        return Ok(i);
    }
    if let Ok(n) = key.parse::<usize>() {
        ensure!(
            (1..=book.sheets.len()).contains(&n),
            "sheet index out of range"
        );
        return Ok(n - 1);
    }
    let mut hits = book
        .sheets
        .iter()
        .enumerate()
        .filter(|(_, s)| s.title == key);
    let (i, _) = hits.next().ok_or_else(|| anyhow!("unknown sheet {key}"))?;
    ensure!(hits.next().is_none(), "ambiguous sheet name {key}");
    Ok(i)
}

pub fn parse_skeleton(key: &str) -> Result<Skeleton> {
    Skeleton::from_str_loose(key).ok_or_else(|| anyhow!("unknown skeleton {key}"))
}

fn floating_selector(raw: &str) -> bool {
    matches!(
        raw.to_ascii_lowercase().as_str(),
        "floating" | "none" | "detached"
    )
}

fn new_id(raw: &str, exists: impl FnOnce(&str) -> bool) -> Result<String> {
    let id = uuid::Uuid::parse_str(raw)?.to_string().to_ascii_uppercase();
    ensure!(!exists(&id), "--id must be a new UUID");
    Ok(id)
}

fn control_point(raw: &str, allow_clear: bool) -> Result<Option<aexus_mind::Point2D>> {
    if allow_clear
        && matches!(
            raw.trim().to_ascii_lowercase().as_str(),
            "none" | "null" | "inherit"
        )
    {
        return Ok(None);
    }
    super::topic_edit::parse_point(raw)
        .map(Some)
        .map_err(anyhow::Error::msg)
}

fn index_by_id<T>(items: &[T], id: Option<&str>, f: impl Fn(&T) -> &str) -> Result<usize> {
    let id = id.ok_or_else(|| anyhow!("--id is required"))?;
    if let Some(i) = items.iter().position(|x| f(x).eq_ignore_ascii_case(id)) {
        return Ok(i);
    }
    ensure!(
        id.len() >= 6,
        "annotation ID prefixes must have at least six characters"
    );
    let key = id.to_ascii_lowercase();
    let mut hits = items
        .iter()
        .enumerate()
        .filter(|(_, v)| f(v).to_ascii_lowercase().starts_with(&key));
    let (i, _) = hits
        .next()
        .ok_or_else(|| anyhow!("unknown annotation {id}"))?;
    ensure!(hits.next().is_none(), "ambiguous annotation ID prefix {id}");
    Ok(i)
}

fn relations(sheet: &mut Sheet, g: &Group) -> Result<(Value, bool)> {
    if matches!(g.action, GroupAction::List) {
        return Ok((json!(sheet.relationships), false));
    }
    let from = g
        .from
        .as_deref()
        .map(|s| resolve(sheet, s).map(|t| t.id.clone()))
        .transpose()?;
    let to =
        g.to.as_deref()
            .map(|s| resolve(sheet, s).map(|t| t.id.clone()))
            .transpose()?;
    let list = &mut sheet.relationships;
    let result = match g.action {
        GroupAction::Add => {
            let mut r = Relationship::new(
                from.ok_or_else(|| anyhow!("--source required"))?,
                to.ok_or_else(|| anyhow!("--target required"))?,
                g.title.clone().unwrap_or_default(),
            );
            ensure!(r.source != r.target, "self relationship");
            if let Some(id) = &g.id {
                r.id = new_id(id, |k| list.iter().any(|r| r.id.eq_ignore_ascii_case(k)))?;
            }
            if let Some(raw) = &g.control1 {
                r.control1 = control_point(raw, false)?;
            }
            if let Some(raw) = &g.control2 {
                r.control2 = control_point(raw, false)?;
            }
            let id = r.id.clone();
            list.push(r);
            id
        }
        GroupAction::Update | GroupAction::Remove => {
            let i = index_by_id(list, g.id.as_deref(), |r| &r.id)?;
            if matches!(g.action, GroupAction::Remove) {
                list.remove(i).id
            } else {
                let r = &mut list[i];
                if let Some(from) = from {
                    r.source = from;
                }
                if let Some(to) = to {
                    r.target = to;
                }
                ensure!(r.source != r.target, "self relationship");
                if let Some(title) = &g.title {
                    r.title = title.clone();
                }
                if let Some(raw) = &g.control1 {
                    r.control1 = control_point(raw, true)?;
                }
                if let Some(raw) = &g.control2 {
                    r.control2 = control_point(raw, true)?;
                }
                r.id.clone()
            }
        }
        GroupAction::List => unreachable!(),
    };
    Ok((json!({"id":result}), true))
}

fn group_topics(sheet: &mut Sheet, g: &Group, boundary: bool) -> Result<(Value, bool)> {
    let mut members = Vec::new();
    let mut seen = std::collections::HashSet::new();
    if let Some(raw) = &g.topics {
        for key in super::topic_fields::string_list(raw)? {
            let id = resolve(sheet, &key)?.id.clone();
            if seen.insert(id.clone()) {
                members.push(id);
            }
        }
        ensure!(!members.is_empty(), "--topics requires at least one member");
    }
    ensure!(
        g.control1.is_none() && g.control2.is_none(),
        "control points belong to relationships"
    );
    let title = g.title.clone().unwrap_or_else(|| {
        if boundary {
            String::new()
        } else {
            "Summary".into()
        }
    });
    macro_rules! edit_group {
        ($list:expr, $ty:ident) => {{
            let list = &mut $list;
            match g.action {
                GroupAction::List => return Ok((json!(list), false)),
                GroupAction::Add => {
                    ensure!(!members.is_empty(), "--topics is required");
                    let mut group = $ty::new(members, title);
                    if let Some(id) = &g.id {
                        group.id =
                            new_id(id, |k| list.iter().any(|r| r.id.eq_ignore_ascii_case(k)))?;
                    }
                    let id = group.id.clone();
                    list.push(group);
                    id
                }
                GroupAction::Update | GroupAction::Remove => {
                    let i = index_by_id(list, g.id.as_deref(), |r| &r.id)?;
                    if matches!(g.action, GroupAction::Remove) {
                        list.remove(i).id
                    } else {
                        let group = &mut list[i];
                        if !members.is_empty() {
                            group.topics = members;
                        }
                        if g.title.is_some() {
                            group.title = title;
                        }
                        group.id.clone()
                    }
                }
            }
        }};
    }
    let id = if boundary {
        edit_group!(sheet.boundaries, Boundary)
    } else {
        edit_group!(sheet.summaries, Summary)
    };
    Ok((json!({"id":id}), true))
}

#[derive(Parser)]
struct BatchInvocation {
    #[command(subcommand)]
    operation: Edit,
}

fn batch(
    book: &mut Workbook,
    source: &Source,
    script: &std::path::Path,
    dry: bool,
    strict: bool,
) -> Result<(Value, bool)> {
    let json: Value = if script == std::path::Path::new("-") {
        let mut text = String::new();
        std::io::stdin().read_to_string(&mut text)?;
        serde_json::from_str(&text)?
    } else {
        serde_json::from_reader(std::fs::File::open(script)?)?
    };
    let operations = json
        .as_array()
        .or_else(|| json["operations"].as_array())
        .ok_or_else(|| anyhow!("expected an operations array"))?;
    let default_sheet = book.sheets[select_sheet(book, source.sheet.as_deref())?]
        .id
        .clone();
    let mut edited = book.clone();
    let mut results = Vec::new();
    let mut aliases = std::collections::HashMap::<String, Value>::new();
    let mut changed = false;
    for (i, operation) in operations.iter().enumerate() {
        let args = operation
            .as_array()
            .or_else(|| operation["args"].as_array())
            .ok_or_else(|| anyhow!("operation {} needs an argument array", i + 1))?;
        let mut command = vec![String::from("batch-operation")];
        for arg in args {
            let value = arg
                .as_str()
                .ok_or_else(|| anyhow!("operation {} contains a non-string argument", i + 1))?;
            let value = if let Some((name, key)) =
                value.strip_prefix('$').and_then(|s| s.split_once('.'))
            {
                aliases
                    .get(name)
                    .and_then(|v| v.get(key))
                    .and_then(Value::as_str)
                    .ok_or_else(|| anyhow!("unknown result alias {value}"))?
            } else {
                value
            };
            command.push(value.to_owned());
        }
        if !command
            .iter()
            .any(|s| s == "--sheet" || s.starts_with("--sheet="))
        {
            command.extend(["--sheet".to_owned(), default_sheet.clone()]);
        }
        let args =
            super::normalize_aliases(command.into_iter().map(std::ffi::OsString::from).collect());
        let edit = BatchInvocation::try_parse_from(args)
            .map_err(|e| anyhow!("operation {}: {e}", i + 1))?
            .operation;
        ensure!(
            !matches!(&edit, Edit::Batch { .. }),
            "nested batches are not supported"
        );
        ensure!(
            edit.source().path().is_none()
                && edit.source().output.is_none()
                && edit.source().if_file_revision.is_none(),
            "a batch operates on a single workbook"
        );
        let (result, modified) = edit
            .apply(&mut edited)
            .map_err(|e| anyhow!("operation {}: {e}", i + 1))?;
        if let Some(name) = operation.get("as").and_then(Value::as_str) {
            ensure!(
                !name.is_empty() && !aliases.contains_key(name),
                "duplicate or empty result alias {name}"
            );
            aliases.insert(name.to_owned(), result.clone());
        }
        results.push(result);
        changed |= modified;
    }
    super::topic_fields::sync_topic_resources(&mut edited)?;
    let verification = inspection::validate(&edited, strict)?;
    let mut report = json!({"ok":true,"dryRun":dry,"operations":results,"results":results});
    if strict {
        report["geometry"] = verification["geometry"].clone();
    }
    if changed && !dry {
        *book = edited;
    }
    Ok((report, changed && !dry))
}
