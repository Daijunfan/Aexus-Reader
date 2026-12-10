use super::{ClipboardError, ClipboardIntent};
use crate::model::{Sheet, Topic, Workbook};
use anyhow::Result;
use std::collections::{hash_map::Entry, HashMap, HashSet};
use uuid::Uuid;

/// UUID spelling is insignificant; imported non-UUID identifiers remain case-sensitive.
pub(super) fn identity(id: &str) -> String {
    Uuid::parse_str(id).map_or_else(|_| id.to_owned(), |value| value.to_string())
}

pub(super) fn find_sheet<'a>(workbook: &'a Workbook, requested: &str) -> Result<&'a Sheet> {
    let key = identity(requested);
    let mut actual = None;
    let mut alias = None;
    let mut ambiguous_alias = false;
    for sheet in &workbook.sheets {
        if identity(&sheet.id) == key && actual.replace(sheet).is_some() {
            return Err(ClipboardError::AmbiguousIdentity {
                kind: "sheet", id: requested.to_owned(),
            }.into());
        }
        if sheet.foreign_id.as_deref().filter(|id| !id.is_empty())
            .is_some_and(|id| identity(id) == key)
        {
            ambiguous_alias |= alias.replace(sheet).is_some();
        }
    }
    // A current identity remains authoritative even if imported aliases reuse it.
    if let Some(sheet) = actual {
        return Ok(sheet);
    }
    if ambiguous_alias {
        return Err(ClipboardError::AmbiguousIdentity {
            kind: "sheet", id: requested.to_owned(),
        }.into());
    }
    alias.ok_or_else(|| ClipboardError::SheetNotFound { id: requested.to_owned() }.into())
}

#[derive(Clone, Copy)]
enum Root {
    Central,
    Floating(usize),
}

struct Node<'a> {
    topic: &'a Topic,
    parent: Option<usize>,
    child_index: usize,
    root: Root,
}

#[derive(Clone, Copy)]
enum Lookup {
    Unique(usize),
    Ambiguous,
}

/// One preorder traversal supplies selection order, identity lookup, and ancestor paths.
pub(super) struct GraphIndex<'a> {
    nodes: Vec<Node<'a>>,
    aliases: HashMap<String, Lookup>,
}

impl<'a> GraphIndex<'a> {
    pub(super) fn new(sheet: &'a Sheet) -> Result<Self> {
        let mut pending: Vec<_> = sheet.floating.iter().enumerate().rev()
            .map(|(index, topic)| (topic, None, 0, Root::Floating(index))).collect();
        pending.push((&sheet.root, None, 0, Root::Central));
        let mut actual_ids = HashSet::new();
        let mut index = Self { nodes: Vec::new(), aliases: HashMap::new() };
        while let Some((topic, parent, child_index, root)) = pending.pop() {
            validate_identity("topic", &topic.id)?;
            if !actual_ids.insert(identity(&topic.id)) {
                return Err(ClipboardError::DuplicateIdentity {
                    kind: "topic", id: topic.id.clone(),
                }.into());
            }
            let position = index.nodes.len();
            Self::add_alias(&mut index.aliases, identity(&topic.id), position);
            index.nodes.push(Node { topic, parent, child_index, root });
            pending.extend(topic.children.iter().enumerate().rev()
                .map(|(offset, child)| (child, Some(position), offset, root)));
        }
        for (position, node) in index.nodes.iter().enumerate() {
            if let Some(foreign) = node.topic.foreign_id.as_deref().filter(|id| !id.is_empty()) {
                let key = identity(foreign);
                if !actual_ids.contains(&key) {
                    Self::add_alias(&mut index.aliases, key, position);
                }
            }
        }
        Ok(index)
    }

    fn add_alias(aliases: &mut HashMap<String, Lookup>, key: String, index: usize) {
        match aliases.entry(key) {
            Entry::Vacant(entry) => { entry.insert(Lookup::Unique(index)); }
            Entry::Occupied(mut entry) => {
                if !matches!(entry.get(), Lookup::Unique(previous) if *previous == index) {
                    entry.insert(Lookup::Ambiguous);
                }
            }
        }
    }

    fn resolve(&self, requested: &str) -> Result<Option<usize>> {
        match self.aliases.get(&identity(requested)) {
            None => Ok(None),
            Some(Lookup::Unique(index)) => Ok(Some(*index)),
            Some(Lookup::Ambiguous) => Err(ClipboardError::AmbiguousIdentity {
                kind: "topic", id: requested.to_owned(),
            }.into()),
        }
    }

    pub(super) fn selected_roots(
        &self, selected_ids: &[String], intent: ClipboardIntent,
    ) -> Result<Vec<String>> {
        let mut selected = HashSet::new();
        for requested in selected_ids {
            if let Some(index) = self.resolve(requested)? {
                // Resolve first, so a foreign alias cannot accidentally cut the central topic.
                if intent != ClipboardIntent::Cut || index != 0 {
                    selected.insert(index);
                }
            }
        }
        let mut roots = Vec::new();
        let mut covered = vec![false; self.nodes.len()];
        for (index, node) in self.nodes.iter().enumerate() {
            let ancestor_selected = node.parent.is_some_and(|parent| covered[parent]);
            let is_selected = selected.contains(&index);
            covered[index] = ancestor_selected || is_selected;
            if is_selected && !ancestor_selected {
                roots.push(node.topic.id.clone());
            }
        }
        Ok(roots)
    }

    pub(super) fn insertion_path(&self, requested: Option<&str>) -> Result<InsertionPath> {
        let mut index = requested.map(|id| self.resolve(id)).transpose()?.flatten().unwrap_or(0);
        let root = self.nodes[index].root;
        let mut children = Vec::new();
        while let Some(parent) = self.nodes[index].parent {
            children.push(self.nodes[index].child_index);
            index = parent;
        }
        children.reverse();
        Ok(InsertionPath { root, children })
    }

    fn require_reference(&self, annotation: &str, reference: &str) -> Result<()> {
        if self.resolve(reference)?.is_none() {
            return Err(ClipboardError::UnresolvedReference {
                annotation: annotation.to_owned(), topic: reference.to_owned(),
            }.into());
        }
        Ok(())
    }
}

pub(super) struct InsertionPath {
    root: Root,
    children: Vec<usize>,
}

impl InsertionPath {
    pub(super) fn append(self, sheet: &mut Sheet, topics: Vec<Topic>) -> Result<()> {
        let mut parent = match self.root {
            Root::Central => &mut sheet.root,
            Root::Floating(index) => sheet.floating.get_mut(index)
                .ok_or(ClipboardError::InvalidInsertionPath)?,
        };
        parent.collapsed = false;
        for index in self.children {
            parent = parent.children.get_mut(index)
                .ok_or(ClipboardError::InvalidInsertionPath)?;
            parent.collapsed = false;
        }
        parent.children.extend(topics);
        Ok(())
    }
}

pub(super) fn validate_identity(kind: &'static str, id: &str) -> Result<()> {
    if id.is_empty() {
        return Err(ClipboardError::InvalidIdentity { kind }.into());
    }
    Ok(())
}

fn unique_ids<'a>(kind: &'static str, ids: impl Iterator<Item = &'a str>) -> Result<()> {
    let mut seen = HashSet::new();
    for id in ids {
        validate_identity(kind, id)?;
        if !seen.insert(identity(id)) {
            return Err(ClipboardError::DuplicateIdentity { kind, id: id.to_owned() }.into());
        }
    }
    Ok(())
}

fn validate_annotation_ids(sheet: &Sheet) -> Result<()> {
    unique_ids("relationship", sheet.relationships.iter().map(|item| item.id.as_str()))?;
    unique_ids("boundary", sheet.boundaries.iter().map(|item| item.id.as_str()))?;
    unique_ids("summary", sheet.summaries.iter().map(|item| item.id.as_str()))
}

/// Input clipboard annotations must be a closed graph before origin extraction.
pub(super) fn validate_capsule(sheet: &Sheet) -> Result<()> {
    let index = GraphIndex::new(sheet)?;
    validate_annotation_ids(sheet)?;
    for relation in &sheet.relationships {
        index.require_reference(&relation.id, &relation.source)?;
        index.require_reference(&relation.id, &relation.target)?;
    }
    for boundary in &sheet.boundaries {
        for member in &boundary.topics {
            index.require_reference(&boundary.id, member)?;
        }
    }
    for summary in &sheet.summaries {
        for member in &summary.topics {
            index.require_reference(&summary.id, member)?;
        }
    }
    Ok(())
}

/// Reject an identity collision without interpreting unrelated pre-existing destination records.
pub(super) fn validate_result(sheet: &Sheet) -> Result<()> {
    GraphIndex::new(sheet)?;
    validate_annotation_ids(sheet)
}
