use aexus_mind::{layout::compute_sheet_layout_with_resources, Point2D, Sheet, Topic, Workbook};
use anyhow::{ensure, Result};
use serde_json::{json, Value};
use std::collections::HashSet;

pub(super) enum Query<'a> {
    List,
    Search(&'a str, bool),
    Tasks,
    Markers,
    Structure,
}

fn search_fold(text: &str) -> String {
    let nfd = icu_normalizer::DecomposingNormalizer::new_nfd();
    let marks = icu_properties::CodePointSetData::new::<icu_properties::props::Diacritic>();
    nfd.normalize_iter(text.chars().flat_map(char::to_lowercase))
        .filter(|c| !marks.contains(*c))
        .collect()
}

pub(super) fn rows(sheet: &Sheet, query: &Query<'_>, out: &mut Vec<Value>) {
    let insensitive = match query {
        Query::Search(text, false) => Some(search_fold(text)),
        _ => None,
    };
    let mut stack: Vec<_> = sheet
        .floating
        .iter()
        .rev()
        .map(|t| (t, None::<&str>, 0, true, sheet.skeleton))
        .collect();
    stack.push((&sheet.root, None, 0, false, sheet.skeleton));
    while let Some((t, parent, depth, floating, inherited)) = stack.pop() {
        let effective = t.skeleton.unwrap_or(inherited);
        let mut item = json!({"id":t.id,"title":t.title,"parent":parent,"sheet":sheet.id,"sheetTitle":sheet.title,"depth":depth,"floating":floating,"collapsed":t.collapsed,"skeleton":t.skeleton,"children":t.children.len()});
        let include = match query {
            Query::List => true,
            Query::Search(query, sensitive) => [&t.title, &t.notes]
                .into_iter()
                .chain(t.link.iter())
                .chain(t.callout.iter())
                .chain(t.equation.iter())
                .chain(t.labels.iter())
                .chain(t.markers.iter())
                .any(|v| {
                    if *sensitive {
                        v.contains(*query)
                    } else {
                        insensitive
                            .as_deref()
                            .is_some_and(|q| search_fold(v).contains(q))
                    }
                }),
            Query::Markers => {
                item["markers"] = json!(t.markers);
                !t.markers.is_empty()
            }
            Query::Tasks => {
                if let Some(task) = &t.task {
                    let task_value = json!(task);
                    item["progress"] = task_value["progress"].clone();
                    item["assignee"] = json!(task.assignee);
                    item["start"] = json!(task.start);
                    item["due"] = json!(task.due);
                    item["task"] = task_value;
                    true
                } else {
                    false
                }
            }
            Query::Structure => {
                item["effectiveSkeleton"] = json!(effective);
                item["override"] = json!(t.skeleton);
                true
            }
        };
        if include {
            out.push(item);
        }
        stack.extend(
            t.children
                .iter()
                .rev()
                .map(|child| (child, Some(t.id.as_str()), depth + 1, floating, effective)),
        );
    }
}

fn finite(p: &Point2D) -> bool {
    p.x.is_finite() && p.y.is_finite()
}

fn check_topic(t: &Topic) -> Result<()> {
    let style = &t.style;
    ensure!(
        t.position.as_ref().is_none_or(finite),
        "non-finite topic position {}",
        t.id
    );
    ensure!(
        style.font_size.is_none_or(|s| s.is_finite() && s > 0.0),
        "invalid font size on {}",
        t.id
    );
    ensure!(
        style.line_width.is_finite() && style.line_width >= 0.0,
        "invalid line width on {}",
        t.id
    );
    ensure!(
        style.fill_opacity.is_none_or(|v| (0.0..=1.0).contains(&v)),
        "invalid fill opacity on {}",
        t.id
    );
    ensure!(
        style.border_width.is_none_or(|v| (0.0..=12.0).contains(&v)),
        "invalid border width on {}",
        t.id
    );
    ensure!(
        style
            .border_dash
            .as_deref()
            .is_none_or(|v| matches!(v, "solid" | "dashed" | "dotted")),
        "invalid border dash on {}",
        t.id
    );
    ensure!(
        style
            .text_alignment
            .as_deref()
            .is_none_or(|v| matches!(v, "left" | "center" | "right")),
        "invalid text alignment on {}",
        t.id
    );
    ensure!(
        t.task
            .as_ref()
            .is_none_or(|v| (0..=100).contains(&v.progress)),
        "invalid task progress on {}",
        t.id
    );
    Ok(())
}

pub(super) fn validate(book: &Workbook, geometry: bool) -> Result<Value> {
    ensure!(!book.sheets.is_empty(), "empty workbook");
    let mut sheet_ids = HashSet::new();
    let mut total = 0;
    let mut layouts = Vec::new();
    for sheet in &book.sheets {
        ensure!(
            !sheet.id.is_empty() && sheet_ids.insert(sheet.id.to_ascii_lowercase()),
            "duplicate or missing sheet identity {}",
            sheet.id
        );
        let mut ids = HashSet::new();
        let mut stack = vec![&sheet.root];
        stack.extend(&sheet.floating);
        while let Some(t) = stack.pop() {
            check_topic(t)?;
            ensure!(
                !t.id.is_empty() && ids.insert(t.id.to_ascii_lowercase()),
                "duplicate or missing topic identity {}",
                t.id
            );
            stack.extend(&t.children);
        }
        total += ids.len();
        let mut relationships = HashSet::new();
        for r in &sheet.relationships {
            ensure!(
                relationships.insert(r.id.to_ascii_lowercase()) && !r.id.is_empty(),
                "duplicate or missing relationship identity {}",
                r.id
            );
            ensure!(
                ids.contains(&r.source.to_ascii_lowercase())
                    && ids.contains(&r.target.to_ascii_lowercase()),
                "dangling relationship {}",
                r.id
            );
            ensure!(
                r.control1.as_ref().is_none_or(finite) && r.control2.as_ref().is_none_or(finite),
                "non-finite relationship control {}",
                r.id
            );
        }
        for groups in [
            sheet
                .boundaries
                .iter()
                .map(|g| (&g.id, &g.topics, g.fixed_rect().is_some()))
                .collect::<Vec<_>>(),
            sheet
                .summaries
                .iter()
                .map(|g| (&g.id, &g.topics, false))
                .collect(),
        ] {
            let mut group_ids = HashSet::new();
            for (id, topics, free_frame) in groups {
                ensure!(
                    !id.is_empty() && group_ids.insert(id.to_ascii_lowercase()),
                    "duplicate or missing group identity {id}"
                );
                ensure!(
                    (free_frame || !topics.is_empty())
                        && topics
                            .iter()
                            .all(|id| ids.contains(&id.to_ascii_lowercase())),
                    "empty or dangling group {id}"
                );
            }
        }
        if geometry {
            layouts.push(check_geometry(sheet, book)?);
        }
    }
    let mut result = json!({"ok":true,"valid":true,"sheets":book.sheets.len(),"topics":total});
    if geometry {
        result["geometry"] = json!(layouts);
    }
    Ok(result)
}

fn check_geometry(sheet: &Sheet, book: &Workbook) -> Result<Value> {
    let layout = compute_sheet_layout_with_resources(sheet, false, &book.resources);
    let mut visible = HashSet::new();
    let mut expected_edges = HashSet::new();
    let mut stack = vec![&sheet.root];
    stack.extend(&sheet.floating);
    while let Some(t) = stack.pop() {
        visible.insert(t.id.as_str());
        if !t.collapsed {
            for c in &t.children {
                expected_edges.insert((t.id.as_str(), c.id.as_str()));
                stack.push(c);
            }
        }
    }
    let frames: HashSet<_> = layout.nodes.iter().map(|t| t.id.as_str()).collect();
    ensure!(
        visible == frames && frames.len() == layout.nodes.len(),
        "visible frame mismatch in {}",
        sheet.title
    );
    for t in &layout.nodes {
        ensure!(
            [t.x, t.y, t.width, t.height]
                .into_iter()
                .all(f64::is_finite)
                && t.width > 0.0
                && t.height > 0.0,
            "invalid frame for {}",
            t.id
        );
    }
    let geometry = aexus_mind::structure_geometry::compute(&layout, sheet.options.compact);
    let edges: HashSet<_> = geometry
        .connections
        .iter()
        .map(|e| (e.parent.as_str(), e.child.as_str()))
        .collect();
    ensure!(
        edges == expected_edges && edges.len() == geometry.connections.len(),
        "edge topology mismatch in {}",
        sheet.title
    );
    for e in &geometry.connections {
        ensure!(
            e.points.len() >= 2 && e.points.iter().all(finite),
            "invalid edge {} to {}",
            e.parent,
            e.child
        );
    }
    for d in &geometry.decorations {
        ensure!(
            visible.contains(d.owner.as_str())
                && (!d.points.is_empty() || d.rect.is_some())
                && d.points.iter().all(finite)
                && d.rect.is_none_or(|r| [r.x, r.y, r.width, r.height]
                    .into_iter()
                    .all(f64::is_finite)
                    && r.width >= 0.
                    && r.height >= 0.),
            "invalid structure decoration {}",
            d.owner
        );
    }
    for r in &layout.relationships {
        ensure!(
            [&r.p0, &r.c1, &r.c2, &r.p3].into_iter().all(finite),
            "non-finite relationship {}",
            r.id
        );
    }
    for b in &layout.boundaries {
        ensure!(
            [b.x, b.y, b.width, b.height]
                .into_iter()
                .all(f64::is_finite)
                && b.width >= 0.0
                && b.height >= 0.0,
            "invalid boundary frame {}",
            b.id
        );
    }
    for s in &layout.summaries {
        ensure!(
            [s.brace_x, s.brace_y1, s.brace_y2, s.label_x, s.label_y]
                .into_iter()
                .all(f64::is_finite),
            "invalid summary frame {}",
            s.id
        );
    }
    Ok(
        json!({"sheet":sheet.id,"skeleton":sheet.skeleton,"frames":frames.len(),"edges":edges.len(),"connections":geometry.connections.len(),"decorations":geometry.decorations.len(),"boundaries":layout.boundaries.len(),"summaries":layout.summaries.len(),"relationships":layout.relationships.len()}),
    )
}

#[cfg(test)]
#[path = "inspection_task_progress_tests.rs"]
mod inspection_task_progress_tests;
