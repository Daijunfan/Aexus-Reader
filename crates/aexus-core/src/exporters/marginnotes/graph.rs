use super::assets::Medium;
use super::read::{Board, Note};
use crate::{now_millis, AexusDocument, CommentBlock, CommentBlockKind, Excerpt, ExcerptKind, MindMapNode, StudySet};
use anyhow::{ensure, Context, Result};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::Path;
use unicode_segmentation::UnicodeSegmentation;
use uuid::Uuid;

fn uuid() -> String {
    Uuid::new_v4().to_string().to_uppercase()
}

fn comment(kind: CommentBlockKind, text: &str, path: Option<&str>) -> CommentBlock {
    CommentBlock {
        id: uuid(),
        kind,
        content: text.to_owned(),
        image_path: path.map(str::to_owned),
        drawing_strokes: Vec::new(),
        created_at: now_millis(),
    }
}

fn title(note: &Note, has_image: bool) -> String {
    if !note.title.trim().is_empty() {
        return note.title.trim().to_owned();
    }
    for text in [&note.body, &note.comment] {
        let text = text.trim().replace('\n', " ");
        if !text.is_empty() {
            return text.graphemes(true).take(40).collect();
        }
    }
    match (has_image, note.page) {
        (true, Some(page)) => format!("插图摘录 · P.{}", i64::from(page) + 1),
        (true, None) => "插图摘录".into(),
        (_, Some(page)) => format!("页码批注 · P.{}", i64::from(page) + 1),
        _ => "笔记卡片".into(),
    }
}

fn excerpt(note: &Note, study: &StudySet, doc_id: &str, node_id: &str, text: &str, color: i32, image: Option<&str>) -> Excerpt {
    let mut ex = Excerpt::new(&study.id, doc_id, note.page.unwrap_or(0), text, color);
    ex.kind = if text.is_empty() { ExcerptKind::RectImage } else { ExcerptKind::Text };
    ex.image_path = image.map(str::to_owned);
    ex.rects.extend(note.rect);
    ex.linked_node_id = Some(node_id.to_owned());
    ex
}

pub(super) fn build(
    notes: &[Note],
    board: &Board,
    study: &StudySet,
    documents: &BTreeMap<String, AexusDocument>,
    media: &BTreeMap<String, Medium>,
) -> Result<(Vec<MindMapNode>, Vec<Excerpt>)> {
    // Explicit tree membership wins over ZGROUPNOTEID. Some exports retain both links.
    let referenced: HashSet<&str> = notes.iter().flat_map(|n| n.children.iter().map(String::as_str)).collect();
    let mut groups: HashMap<&str, Vec<&Note>> = HashMap::new();
    let mut visible = Vec::new();
    for note in notes {
        if !note.group.is_empty() && !referenced.contains(note.id.as_str()) {
            groups.entry(&note.group).or_default().push(note);
        } else if !note.title.trim().is_empty() || !note.body.trim().is_empty()
            || !note.comment.trim().is_empty() || !note.children.is_empty() || !note.submap.is_empty()
            || note.listed_media || note.media.iter().any(|id| media.contains_key(id)) || referenced.contains(note.id.as_str())
        {
            visible.push(note);
        }
    }

    let mut ids = HashMap::new();
    let mut parent = HashMap::new();
    let mut owner = HashMap::new();
    for note in &visible {
        ensure!(ids.insert(note.id.as_str(), uuid()).is_none(), "duplicate note identity {}", note.id);
        if !note.submap.is_empty() {
            owner.insert(note.submap.as_str(), note.id.as_str());
        }
        for (order, child) in note.children.iter().enumerate() {
            parent.insert(child.as_str(), (note.id.as_str(), order));
        }
    }

    let mut root_order = HashMap::new();
    for (index, raw) in board.roots.iter().enumerate() {
        if let Some(id) = ids.get(raw.as_str()) {
            root_order.entry(id.as_str()).or_insert(index);
        }
    }
    let mut nodes = Vec::new();
    let mut excerpts = Vec::new();
    for (index, note) in visible.into_iter().enumerate() {
        let node_id = &ids[note.id.as_str()];
        let document = documents.get(&note.book).filter(|_| !note.book.is_empty());
        ensure!(note.book.is_empty() || document.is_some(), "missing source book {}", note.book);
        let attached: Vec<_> = note.media.iter().filter_map(|key| media.get(key)).collect();
        let mut images = attached.iter().filter(|m| m.image).map(|m| m.path.as_str());
        let image = images.next();
        let parent_record = parent.get(note.id.as_str());
        let main = note.board.is_empty() || note.board == board.id;
        let submap_owner = (!main).then(|| owner.get(note.board.as_str())).flatten().and_then(|id| ids.get(*id));
        let keep_node = main || submap_owner.is_some() || parent_record.is_some() || !note.children.is_empty();
        let mut excerpt_id = None;
        if let Some(doc) = document.filter(|_| !note.body.is_empty() || image.is_some()) {
            let mut ex = excerpt(note, study, &doc.id, node_id, &note.body, note.color, image);
            if !keep_node { ex.linked_node_id = None; }
            excerpt_id = Some(ex.id.clone());
            excerpts.push(ex);
        }
        // An independent document-board highlight remains searchable, without a ghost node.
        if !keep_node {
            continue;
        }

        let mut comments = Vec::new();
        if !note.comment.trim().is_empty() {
            comments.push(comment(CommentBlockKind::Markdown, note.comment.trim(), None));
        }
        for path in images {
            comments.push(comment(CommentBlockKind::Image, "", Some(path)));
        }
        for path in attached.iter().filter(|m| m.audio).map(|m| m.path.as_str()) {
            let filename = Path::new(path).file_name().and_then(|n| n.to_str()).unwrap_or(path);
            comments.push(comment(CommentBlockKind::Markdown, &format!("🔊 录音媒体：{filename}"), Some(path)));
        }
        let mut body = Vec::new();
        if !note.body.trim().is_empty() { body.push(note.body.trim()); }
        let mut merged = Vec::new();
        for grouped in groups.get(note.id.as_str()).into_iter().flatten() {
            let text = grouped.body.trim();
            if !text.is_empty() {
                body.push(text);
                let source = if grouped.book.is_empty() { document } else { documents.get(&grouped.book) };
                if let Some(doc) = source {
                    let ex = excerpt(grouped, study, &doc.id, node_id, text, note.color, None);
                    merged.push(ex.id.clone());
                    excerpts.push(ex);
                }
            }
            if !grouped.comment.trim().is_empty() {
                comments.push(comment(CommentBlockKind::Markdown, grouped.comment.trim(), None));
            }
        }
        let body_text = body.join("\n\n");
        let title = title(note, image.is_some());
        let pure_title = body_text.is_empty() && comments.is_empty() && image.is_none();
        // The Swift MindMapNode initializer clamps its estimated box to at least 140 × 54.
        let (width, height) = if pure_title {
            ((title.graphemes(true).count() as f64 * 13.5 + 34.0).clamp(140.0, 232.0), 54.0)
        } else {
            let lines = body_text.graphemes(true).count().div_ceil(18).max(1);
            let h = 36.0 + lines as f64 * 18.0 + comments.len() as f64 * 26.0 + if image.is_some() { 96.0 } else { 0.0 };
            (246.0, h.clamp(78.0, 220.0))
        };
        let mut sort = parent_record.map_or(index, |p| p.1);
        if parent_record.is_none() && submap_owner.is_none() && !root_order.is_empty() {
            sort = root_order.get(node_id.as_str()).copied().unwrap_or(index.saturating_add(root_order.len()).saturating_add(100));
        }
        let (x, y) = note.pos.unwrap_or((80.0 + (index % 4) as f64 * 280.0, 80.0 + (index / 4) as f64 * 116.0));
        let time = now_millis();
        nodes.push(MindMapNode {
            id: node_id.clone(), study_set_id: study.id.clone(),
            parent_id: parent_record.and_then(|(id, _)| ids.get(*id)).cloned(),
            child_mind_map_owner_id: submap_owner.cloned(), has_child_mind_map: !note.submap.is_empty(),
            title, body_text, excerpt_id, merged_excerpt_ids: merged, document_id: document.map(|d| d.id.clone()),
            page_index: note.page, highlight_rect: note.rect, image_path: image.map(str::to_owned), comments,
            tags: Vec::new(), color_index: note.color, x, y, width, height, is_collapsed: note.closed,
            sort_order: i32::try_from(sort).context("note sort order is too large")?,
            linked_node_ids: Vec::new(), created_at: time, updated_at: time,
        });
    }
    Ok((nodes, excerpts))
}
