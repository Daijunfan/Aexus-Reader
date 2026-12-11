//! Preserve existing identities and canvas-only fields across live edits.

use super::syntax::{mermaid_shape, parse_mermaid_node_text};
use super::LiveCodeFormat;
use crate::model::{Sheet, Topic};
use std::collections::{HashMap, HashSet};

pub(super) fn reconcile_sheet(sheet: &mut Sheet, previous: &Sheet, format: LiveCodeFormat) {
    let mut by_title = HashMap::new();
    let mut title_counts = HashMap::new();
    index_titles(&previous.root, &mut by_title);
    count_titles(&sheet.root, &mut title_counts);
    let mut new_ids = HashSet::new();
    sheet.root.collect_ids(&mut new_ids);
    let explicit: HashMap<&str,&Topic> = by_title.values().flatten().copied()
        .filter(|t| new_ids.contains(&t.id)).map(|t| (t.id.as_str(),t)).collect();
    let mut used = HashSet::new();
    reconcile(&mut sheet.root, Some(&previous.root), format,
              &by_title, &title_counts, &explicit, &mut used);
    let mut ids = HashSet::new();
    sheet.root.collect_ids(&mut ids);
    for topic in &sheet.floating { topic.collect_ids(&mut ids); }
    sheet.relationships.retain(|r| ids.contains(&r.source) && ids.contains(&r.target));
    for b in &mut sheet.boundaries { b.topics.retain(|id| ids.contains(id)); }
    sheet.boundaries.retain(|b| !b.topics.is_empty() || b.fixed_rect().is_some());
    for s in &mut sheet.summaries { s.topics.retain(|id| ids.contains(id)); }
    sheet.summaries.retain(|s| !s.topics.is_empty());
}

fn index_titles<'a>(topic: &'a Topic, index: &mut HashMap<&'a str, Vec<&'a Topic>>) {
    index.entry(topic.title.as_str()).or_default().push(topic);
    for t in &topic.children { index_titles(t, index); }
}

pub(super) fn count_titles(topic: &Topic, counts: &mut HashMap<String, usize>) {
    *counts.entry(topic.title.clone()).or_default() += 1;
    for t in &topic.children { count_titles(t, counts); }
}

fn reconcile<'a>(
    new: &mut Topic, old: Option<&'a Topic>, format: LiveCodeFormat,
    index: &HashMap<&'a str, Vec<&'a Topic>>, counts: &HashMap<String, usize>,
    explicit: &HashMap<&'a str,&'a Topic>, used: &mut HashSet<&'a str>,
) {
    if let Some(previous) = old {
        used.insert(previous.id.as_str());
        let shape = new.style.shape.clone();
        new.style = previous.style.clone();
        new.id.clone_from(&previous.id);
        new.extras.clone_from(&previous.extras);
        new.native_fields.clone_from(&previous.native_fields);
        new.foreign_id.clone_from(&previous.foreign_id);
        new.collapsed = previous.collapsed;
        new.position = previous.position;
        new.skeleton = previous.skeleton;
        new.sticker.clone_from(&previous.sticker);
        new.callout_offset = previous.callout_offset;
        new.callout_style.clone_from(&previous.callout_style);
        let parsed_markers = std::mem::take(&mut new.markers);
        new.markers.clone_from(&previous.markers);
        for marker in parsed_markers {
            if !new.markers.contains(&marker) {
                new.markers.push(marker);
            }
        }
        new.link.clone_from(&previous.link);
        if format == LiveCodeFormat::Mermaid {
            // Mermaid edits the shape and title. Everything outside its grammar is canvas state.
            // Some inspector shapes share Mermaid's rounded fallback. Keep the richer
            // original shape when its textual projection did not change.
            if parse_mermaid_node_text(&mermaid_shape(previous)).1 != shape { new.style.shape = shape; }
            new.labels.clone_from(&previous.labels);
            new.equation.clone_from(&previous.equation);
            new.notes.clone_from(&previous.notes);
            new.task.clone_from(&previous.task);
            new.callout.clone_from(&previous.callout);
        } else if let Some(prior) = &previous.task {
            if let Some(task) = &mut new.task {
                // A bare checkbox updates completion while retaining task fields it cannot represent.
                if task.start.is_none() && task.due.is_none() && task.assignee.is_empty() {
                    task.start.clone_from(&prior.start);
                    task.due.clone_from(&prior.due);
                    task.assignee.clone_from(&prior.assignee);
                }
            } else {
                new.task = Some(prior.clone());
            }
        }
    }
    let siblings = old.map_or(&[][..], |o| o.children.as_slice());
    let mut matches = vec![None; new.children.len()];

    // An explicit identity may have moved to any branch, even under a new title.
    for (slot, child) in matches.iter_mut().zip(&new.children) {
        if let Some(&original) = explicit.get(child.id.as_str()) {
            if used.insert(original.id.as_str()) { *slot = Some(original); }
        }
    }
    // Keep sibling order within each title so duplicate and moved labels resolve as before.
    let mut siblings_by_title: HashMap<&str, Vec<&Topic>> = HashMap::new();
    if matches.iter().any(Option::is_none) {
        for sibling in siblings {
            siblings_by_title.entry(&sibling.title).or_default().push(sibling);
        }
    }
    // Reserve all exact matches before assigning an old position to a renamed sibling.
    for (slot, child) in matches.iter_mut().zip(&new.children) {
        if slot.is_some() { continue; }
        let available = |t: &Topic| !used.contains(t.id.as_str()) && !explicit.contains_key(t.id.as_str());
        let same_title = siblings_by_title.get(child.title.as_str())
            .into_iter().flatten().copied().filter(|t| available(t));
        let candidate = same_title.clone().find(|t| t.children.iter().map(|v| &v.title)
            .eq(child.children.iter().map(|v| &v.title)))
            .or_else(|| same_title.into_iter().next())
            .or_else(|| {
                let group = index.get(child.title.as_str())?;
                (group.len() == 1 && counts.get(&child.title) == Some(&1)
                    && available(group[0])).then_some(group[0])
            });
        if let Some(original) = candidate {
            used.insert(original.id.as_str());
            *slot = Some(original);
        }
    }
    for (position, slot) in matches.iter_mut().enumerate() {
        if slot.is_some() { continue; }
        if let Some(original) = siblings.get(position) {
            let named_elsewhere = counts.get(&original.title) == Some(&1)
                && index.get(original.title.as_str()).is_some_and(|group| group.len() == 1);
            if !named_elsewhere && !explicit.contains_key(original.id.as_str()) && used.insert(original.id.as_str()) {
                *slot = Some(original);
            }
        }
    }
    for (child, candidate) in new.children.iter_mut().zip(matches) {
        if candidate.is_none() && explicit.contains_key(child.id.as_str()) {
            child.id = uuid::Uuid::new_v4().to_string();
        }
        reconcile(child, candidate, format, index, counts, explicit, used);
    }
}

/// Identity hints address attached descendants only. The root is always
/// reconciled separately, and floating trees are copied unchanged. Resolve
/// import aliases to local IDs before matching so edges keep their endpoints.
pub(super) fn identity_resolver(base: Option<&Sheet>) -> impl FnMut(&str) -> Option<String> + '_ {
    let mut known = None;
    move |id| {
        let sheet = base?;
        let ids = known.get_or_insert_with(|| {
            let mut ids = HashMap::new();
            let mut pending: Vec<_> = sheet.root.children.iter().rev().collect();
            while let Some(topic) = pending.pop() {
                ids.insert(topic.id.to_ascii_lowercase(), topic.id.as_str());
                if let Some(alias) = topic.foreign_id.as_deref().filter(|s| !s.is_empty()) {
                    ids.entry(alias.to_ascii_lowercase()).or_insert(topic.id.as_str());
                }
                pending.extend(topic.children.iter().rev());
            }
            ids
        });
        ids.get(&id.to_ascii_lowercase()).map(|local| (*local).to_owned())
    }
}
