use super::*;
use crate::excerpt::ExcerptPlacement;
use crate::PreferenceCatalog;
use aexus_mind::{Sheet, Topic};
use base64::Engine as _;

fn is_default_image_caption(text: &str) -> bool {
    let trimmed = text.trim();
    trimmed.is_empty()
        || trimmed.starts_with("套索摘录 · ")
        || trimmed.starts_with("区域摘录 · ")
        || trimmed.starts_with("Lasso excerpt · ")
        || trimmed.starts_with("Region excerpt · ")
}

fn load_excerpt_image_payload(path: &str) -> Option<(String, f64, f64)> {
    let bytes = std::fs::read(path).ok()?;
    let (w, h) = image::ImageReader::new(std::io::Cursor::new(&bytes))
        .with_guessed_format()
        .ok()?
        .into_dimensions()
        .ok()?;
    if w == 0 || h == 0 {
        return None;
    }
    let iw = f64::from(w);
    let ih = f64::from(h);
    let scale = 1.0_f64.min(240.0 / iw).min(180.0 / ih);
    let display_w = (iw * scale).round().max(32.0);
    let display_h = (ih * scale).round().max(24.0);
    let encoded = base64::engine::general_purpose::STANDARD.encode(&bytes);
    Some((encoded, display_w, display_h))
}

fn resolve_insertion_mode(
    conn: &Connection, mode: Option<ExcerptInsertionMode>, target: Option<&str>,
) -> Result<ExcerptInsertionMode> {
    // Legacy callers (including CLI --parent) supply a parent without a mode.
    match (mode, target) {
        (Some(mode), _) => Ok(mode),
        (None, Some(_)) => Ok(ExcerptInsertionMode::Child),
        (None, None) => Ok(ExcerptInsertionMode::from_preference(
            PreferenceCatalog::get_in(conn, "excerpt.default-insertion-mode")?,
        )),
    }
}

fn insert_topic(
    sheet: &mut Sheet, mode: ExcerptInsertionMode, target_id: Option<&str>, topic: Topic,
) -> Result<()> {
    use ExcerptInsertionMode::*;
    match (mode, target_id) {
        (Floating, _) => sheet.floating.push(topic),
        (Root, _) | (_, None) => {
            sheet.root.collapsed = false;
            sheet.root.children.push(topic);
        }
        (Child, Some(id)) => anyhow::ensure!(sheet.add_child(id, topic), "选中的父主题已移除"),
        (Sibling, Some(id)) => anyhow::ensure!(sheet.add_sibling(id, topic), "选中的父主题已移除"),
    }
    Ok(())
}

fn is_thematic_break(line: &str) -> bool {
    let trimmed = line.trim();
    if trimmed.len() < 3 {
        return false;
    }
    let mut marker: Option<char> = None;
    let mut count = 0usize;
    for ch in trimmed.chars() {
        if ch.is_whitespace() {
            continue;
        }
        if matches!(ch, '-' | '*' | '_') && marker.is_none_or(|m| m == ch) {
            marker = Some(ch);
            count += 1;
        } else {
            return false;
        }
    }
    count >= 3
}

fn is_table_separator(line: &str) -> bool {
    let trimmed = line.trim().trim_matches('|').trim();
    !trimmed.is_empty()
        && trimmed.contains('-')
        && trimmed
            .chars()
            .all(|ch| matches!(ch, '-' | ':' | '|' | ' ' | '\t'))
}

fn strip_markdown_line_prefix(line: &str) -> &str {
    let mut cur = line.trim();
    loop {
        if let Some(rest) = cur.strip_prefix('>') {
            cur = rest.trim_start();
            continue;
        }
        let hashes = cur.bytes().take_while(|&b| b == b'#').count();
        if (1..=6).contains(&hashes) && cur.as_bytes().get(hashes).is_some_and(u8::is_ascii_whitespace) {
            cur = cur[hashes..].trim_start();
            continue;
        }
        if let Some(rest) = cur
            .strip_prefix("- ")
            .or_else(|| cur.strip_prefix("* "))
            .or_else(|| cur.strip_prefix("+ "))
        {
            let rest = rest.trim_start();
            if let Some(task) = rest
                .strip_prefix("[ ] ")
                .or_else(|| rest.strip_prefix("[x] "))
                .or_else(|| rest.strip_prefix("[X] "))
            {
                cur = task.trim_start();
            } else {
                cur = rest;
            }
            continue;
        }
        let digits = cur.bytes().take_while(u8::is_ascii_digit).count();
        if digits > 0
            && cur
                .as_bytes()
                .get(digits)
                .is_some_and(|&b| b == b'.' || b == b')')
            && cur
                .as_bytes()
                .get(digits + 1)
                .is_some_and(u8::is_ascii_whitespace)
        {
            cur = cur[digits + 2..].trim_start();
            continue;
        }
        break;
    }
    if cur.starts_with('|') && cur.ends_with('|') && cur.len() > 2 {
        cur = cur.trim_matches('|').trim();
    }
    cur
}

fn strip_balanced_inline(text: &str) -> String {
    let mut out = text.to_owned();
    for delim in ["**", "__", "~~", "`"] {
        let mut next = String::with_capacity(out.len());
        let mut rest = out.as_str();
        while let Some(start) = rest.find(delim) {
            next.push_str(&rest[..start]);
            let after = &rest[start + delim.len()..];
            if let Some(end) = after.find(delim) {
                next.push_str(&after[..end]);
                rest = &after[end + delim.len()..];
            } else {
                next.push_str(&rest[start..]);
                rest = "";
                break;
            }
        }
        next.push_str(rest);
        out = next;
    }
    out
}

fn clean_candidate_line(trimmed: &str) -> Option<String> {
    let cleaned = strip_markdown_line_prefix(trimmed);
    if cleaned.is_empty() {
        return None;
    }
    if cleaned.contains('|') {
        let cells: Vec<&str> = cleaned
            .split('|')
            .map(str::trim)
            .filter(|cell| !cell.is_empty() && !is_thematic_break(cell) && !is_table_separator(cell))
            .collect();
        if cells.is_empty() {
            return None;
        }
        return Some(cells.join(" · "));
    }
    if is_thematic_break(cleaned) || is_table_separator(cleaned) {
        return None;
    }
    Some(cleaned.to_owned())
}

pub(super) fn summarize_excerpt_title(raw: &str, max_chars: usize) -> String {
    if max_chars == 0 {
        return String::new();
    }
    let mut in_fence: Option<char> = None;
    let mut in_math = false;
    let mut picked: Option<String> = None;
    let mut fallback: Option<String> = None;
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(marker) = in_fence {
            if trimmed.starts_with(&marker.to_string().repeat(3)) {
                in_fence = None;
            }
            continue;
        }
        if trimmed.starts_with("```") {
            in_fence = Some('`');
            continue;
        }
        if trimmed.starts_with("~~~") {
            in_fence = Some('~');
            continue;
        }
        if trimmed == "$$" {
            in_math = !in_math;
            continue;
        }
        if in_math || is_thematic_break(trimmed) || is_table_separator(trimmed) {
            continue;
        }
        if let Some(candidate) = clean_candidate_line(trimmed) {
            picked = Some(candidate);
            break;
        }
    }
    if picked.is_none() {
        for line in raw.lines() {
            let trimmed = line.trim();
            if trimmed.is_empty()
                || trimmed.starts_with("```")
                || trimmed.starts_with("~~~")
                || trimmed == "$$"
                || is_thematic_break(trimmed)
                || is_table_separator(trimmed)
            {
                continue;
            }
            if let Some(candidate) = clean_candidate_line(trimmed) {
                fallback = Some(candidate);
                break;
            }
        }
    }
    let chosen = picked.or(fallback).unwrap_or_default();
    let stripped = strip_balanced_inline(&chosen)
        .replace("```", " ")
        .replace("~~~", " ")
        .replace("$$", " ");
    let collapsed = stripped.split_whitespace().collect::<Vec<_>>().join(" ");
    let truncated: String = collapsed.chars().take(max_chars).collect();
    if truncated.len() < collapsed.len() {
        truncated
            .trim_end_matches(|ch: char| ch.is_whitespace() || matches!(ch, '`' | '~' | '$' | '[' | '|'))
            .to_owned()
    } else {
        truncated
    }
}

fn excerpt_topic(excerpt: &Excerpt, doc: &AexusDocument) -> Topic {
    let text: String = excerpt.text.split_whitespace().collect::<Vec<_>>().join(" ");
    let embedded_image = excerpt
        .image_path
        .as_deref()
        .and_then(load_excerpt_image_payload);
    let is_pure_graphic = embedded_image.is_some()
        && matches!(excerpt.kind, ExcerptKind::RectImage | ExcerptKind::LassoImage)
        && is_default_image_caption(&text);
    let title = if is_pure_graphic {
        String::new()
    } else if text.is_empty() {
        format!("{} · P.{}", doc.title, excerpt.page_index + 1)
    } else {
        let summary = summarize_excerpt_title(&excerpt.text, 240);
        if summary.is_empty() {
            format!("{} · P.{}", doc.title, excerpt.page_index + 1)
        } else {
            summary
        }
    };
    let mut topic = Topic::new(title);
    let palette = crate::tokens::highlight_palette();
    let color = &palette[excerpt.color_index.clamp(0, 15) as usize];
    topic.notes = if is_pure_graphic {
        excerpt.comment_text.clone().unwrap_or_default()
    } else {
        excerpt.text.clone()
    };
    topic.labels = excerpt.tags.clone();
    topic.style.fill = Some(color.card_header.to_owned());
    topic.style.border = Some(color.branch_wire.to_owned());
    topic.style.text_color = Some("#101820".to_owned());
    topic.set_source_metadata(Some(&excerpt.id), Some(&doc.id), Some(excerpt.page_index), Some(excerpt.color_index));
    if let Some((encoded, display_w, display_h)) = embedded_image {
        topic.native_fields.insert("image".into(), serde_json::Value::String(encoded));
        topic.extras.insert(
            "image".into(),
            serde_json::json!({ "width": display_w, "height": display_h }),
        );
    }
    if let Some(image_path) = &excerpt.image_path {
        topic.extras.insert(
            "aexus.margin.nodeDetails".into(),
            serde_json::json!({
                "excerptID": excerpt.id,
                "documentID": doc.id,
                "pageIndex": excerpt.page_index,
                "highlightRect": excerpt.rects.first(),
                "imagePath": image_path,
                "colorIndex": excerpt.color_index,
            }),
        );
    }
    topic
}

pub(super) enum Map<'a> {
    Ordinary(Option<bool>),
    Recorded(&'a mut Workbook),
}

pub(super) fn capture_in_tx(
    conn: &Connection, excerpt: &mut Excerpt, placement: ExcerptPlacement<'_>, map: Map<'_>,
) -> Result<()> {
    let doc: String = conn.query_row(
        "SELECT payload_json FROM documents WHERE id = ?1 AND is_trashed = 0", [&excerpt.document_id], |r| r.get(0),
    ).optional()?.context("来源文档已移除")?;
    let doc: AexusDocument = serde_json::from_str(&doc)?;
    anyhow::ensure!((0..doc.page_count).contains(&excerpt.page_index), "来源页码超出范围");
    if !excerpt.study_set_id.is_empty() {
        let study = read_study(conn, &excerpt.study_set_id)?.context("学习集已移除")?;
        anyhow::ensure!(!study.is_trashed && study.document_ids.contains(&doc.id), "文档不属于当前学习集");
        let mut insert = |book: &mut Workbook| -> Result<()> {
            let sheet = book.sheets.get_mut(placement.sheet_index).context("脑图工作表已移除")?;
            let mode = resolve_insertion_mode(conn, placement.mode, placement.target_id)?;
            let topic = excerpt_topic(excerpt, &doc);
            let id = topic.id.clone();
            insert_topic(sheet, mode, placement.target_id, topic)?;
            excerpt.linked_node_id = Some(id);
            Ok(())
        };
        match map {
            Map::Ordinary(add) if add.unwrap_or(study.auto_add_to_mind_map) => {
                let (revision, mut book) = native::materialize_workbook(conn, &study)?;
                insert(&mut book)?;
                write_workbook(conn, &study.id, &book, Some(revision))?;
            }
            Map::Ordinary(_) => {}
            Map::Recorded(book) => insert(book)?,
        }
    }
    write_excerpt(conn, excerpt)
}

pub(super) fn load_for_attachment(conn: &Connection, id: &str, expected_updated_at: f64) -> Result<Excerpt> {
    let mut excerpt: Excerpt = single_payload(conn, "SELECT payload_json FROM excerpts WHERE id=?1", id)?
        .context("摘录已移除")?;
    anyhow::ensure!(!excerpt.study_set_id.is_empty(), "请在学习集中添加脑图卡片");
    if excerpt.linked_node_id.is_none() {
        anyhow::ensure!(excerpt.updated_at == expected_updated_at, "摘录已更新，请重新选择后重试");
        excerpt.updated_at = now_millis().max(excerpt.updated_at + 1.);
    }
    Ok(excerpt)
}

impl AexusDatabase {
    /// Attach a saved source without duplicating its excerpt or overwriting a concurrent edit.
    pub fn attach_existing_excerpt(&self, id: &str, expected_updated_at: f64, sheet_index: usize, parent: Option<&str>) -> Result<Excerpt> {
        self.attach_existing_excerpt_with_mode(id, expected_updated_at, ExcerptPlacement {
            sheet_index, target_id: parent, mode: None,
        })
    }

    pub fn attach_existing_excerpt_with_mode(
        &self, id: &str, expected_updated_at: f64, placement: ExcerptPlacement<'_>,
    ) -> Result<Excerpt> {
        self.with_transaction(|conn| {
            let mut excerpt = load_for_attachment(conn, id, expected_updated_at)?;
            if excerpt.linked_node_id.is_none() {
                capture_in_tx(conn, &mut excerpt, placement, Map::Ordinary(Some(true)))?;
            }
            Ok(excerpt)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn placement_matrix_preserves_order_expands_paths_and_ignores_irrelevant_targets() -> Result<()> {
        use ExcerptInsertionMode::*;
        fn branch(id: &str) -> Topic {
            let mut anchor = Topic::new("anchor");
            anchor.id = id.into();
            anchor.collapsed = true;
            let mut parent = Topic::with_children("parent", vec![anchor, Topic::new("after")]);
            parent.collapsed = true;
            parent
        }
        let mut sheet = Sheet::new("sheet", branch("main"));
        sheet.root.id = "root".into();
        let mut floating = branch("nested");
        floating.id = "float".into();
        sheet.floating = vec![floating, Topic::new("later")];
        for mode in [Sibling, Child, Root, Floating] {
            for target in [None, Some("root"), Some("main"), Some("float"), Some("nested"), Some("stale")] {
                let mut book = sheet.clone();
                let new = Topic::new("new");
                let id = new.id.clone();
                let result = insert_topic(&mut book, mode, target, new);
                if target == Some("stale") && matches!(mode, Sibling | Child) {
                    assert_eq!(result.unwrap_err().to_string(), "选中的父主题已移除");
                    assert_eq!(book, sheet);
                    continue;
                }
                result?;
                assert_eq!(book.topic_count(), sheet.topic_count() + 1);
                let inserted = match (mode, target) {
                    (Floating, _) => &book.floating[2],
                    (Root, _) | (_, None | Some("root")) => {
                        assert!(!book.root.collapsed);
                        &book.root.children[2]
                    }
                    (Sibling, Some("float")) => &book.floating[1],
                    (Sibling, Some(anchor)) => {
                        let parent = if anchor == "main" { &book.root } else { &book.floating[0] };
                        assert!(!parent.collapsed && parent.children[0].collapsed);
                        &parent.children[1]
                    }
                    (Child, Some(anchor)) => {
                        let parent = book.find(anchor).unwrap();
                        assert!(!parent.collapsed);
                        parent.children.last().unwrap()
                    }
                };
                assert_eq!(inserted.id, id, "{mode:?} at {target:?}");
                assert_eq!(inserted.position, None);
            }
        }
        Ok(())
    }

    #[test]
    fn global_mode_applies_without_target_and_explicit_mode_overrides_legacy_parent() -> Result<()> {
        let (db, study, before) = fixture()?;
        PreferenceCatalog::set(&db, "excerpt.default-insertion-mode", "floating")?;
        let new = || Excerpt::new(&study.id, &before.document_id, 0, "new", 1);
        let first = db.capture_excerpt(new(), None, 0, None)?;
        let anchor = first.linked_node_id.as_deref().context("floating anchor")?;
        let child = db.capture_excerpt(new(), None, 0, Some(anchor))?;
        let peer = db.attach_existing_excerpt_with_mode(&before.id, before.updated_at, ExcerptPlacement {
            sheet_index: 0, target_id: Some(anchor), mode: Some(ExcerptInsertionMode::Sibling),
        })?;
        let (_, book) = db.get_study_workbook(&study.id)?.unwrap();
        let floating = &book.sheets[0].floating;
        assert_eq!(floating.len(), 2);
        assert_eq!(floating[0].id, anchor);
        assert_eq!(floating[0].children[0].id, child.linked_node_id.unwrap());
        assert_eq!(floating[1].id, peer.linked_node_id.unwrap());
        Ok(())
    }

    #[test]
    fn legacy_child_and_migrated_study_modes_never_override_global_placement() -> Result<()> {
        use ExcerptInsertionMode::*;
        let (db, study, source) = fixture()?;
        let key = "excerpt.default-insertion-mode";
        db.with_conn(|conn| {
            conn.execute(
                "UPDATE study_sets SET payload_json=json_set(json_remove(payload_json,'$.excerptInsertionMode'),
                 '$.autoInsertAsChild',json('true')) WHERE id=?1", [&study.id],
            )?;
            assert_eq!(resolve_insertion_mode(conn, None, None)?, Sibling);
            Ok(())
        })?;
        let migrated = db.get_study_set(&study.id)?.context("study")?;
        assert_eq!(migrated.excerpt_insertion_mode, Child);
        assert_eq!(PreferenceCatalog::values(&db)?[key], "sibling");
        assert!(PreferenceCatalog::validate(key, "invalid").is_err());
        assert_eq!(PreferenceCatalog::set(&db, "excerpt.default_insertion_mode", " Floating ")?, "floating");
        let attached = db.attach_existing_excerpt(&source.id, source.updated_at, 0, None)?;
        db.upsert_study_set(&migrated)?;
        let saved = db.capture_excerpt(Excerpt::new(&study.id, &source.document_id, 0, "next", 1), None, 0, None)?;
        let (_, book) = db.load_or_create_workbook(&study.id)?;
        let floating = &book.sheets[0].floating;
        assert_eq!(floating.len(), 2);
        assert_eq!(floating[0].id, attached.linked_node_id.unwrap());
        assert_eq!(floating[1].id, saved.linked_node_id.unwrap());
        Ok(())
    }

    #[test]
    fn anchors_are_scoped_trimmed_and_removed_on_clear() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        assert!(db.set_excerpt_anchor(" ", Some("id")).is_err());
        db.set_excerpt_anchor("a", Some(" node "))?;
        db.set_kv("excerpt_anchor_b", " ")?;
        assert_eq!(db.get_excerpt_anchor("a")?.as_deref(), Some("node"));
        assert_eq!(db.get_excerpt_anchor("b")?, None);
        db.set_excerpt_anchor("a", Some(" "))?;
        assert_eq!(db.get_kv("excerpt_anchor_a")?, None);
        Ok(())
    }

    fn fixture() -> Result<(AexusDatabase, StudySet, Excerpt)> {
        let db = AexusDatabase::open_in_memory()?;
        let doc = AexusDocument::new("source", "/test/source.pdf", DocumentFormat::Pdf, 2, 0);
        db.upsert_document(&doc)?;
        let study = StudySet::new("study", vec![doc.id.clone()]);
        db.upsert_study_set(&study)?;
        let mut excerpt = Excerpt::new(&study.id, &doc.id, 0, "保留原文与 𠮷", 3);
        excerpt.tags = vec!["证据".into()];
        excerpt.comment_text = Some("keep this comment".into());
        excerpt.image_path = Some("/test/crop.png".into());
        let excerpt = db.capture_excerpt(excerpt, Some(false), 0, None)?;
        Ok((db, study, excerpt))
    }
    #[test]
    fn saved_excerpt_attachment_is_idempotent_and_preserves_source() -> Result<()> {
        let (db, study, before) = fixture()?;
        let saved = db.attach_existing_excerpt(&before.id, before.updated_at, 0, None)?;
        assert!(saved.linked_node_id.is_some());
        assert_eq!(saved.id, before.id);
        assert_eq!(saved.text, before.text);
        assert_eq!(saved.comment_text, before.comment_text);
        assert_eq!(saved.tags, before.tags);
        assert_eq!(saved.image_path, before.image_path);
        let map = db.get_study_workbook(&study.id)?.unwrap();
        let repeated = db.attach_existing_excerpt(&before.id, before.updated_at, 0, None)?;
        assert_eq!(repeated.linked_node_id, saved.linked_node_id);
        assert_eq!(db.get_study_workbook(&study.id)?.unwrap().0, map.0);
        assert_eq!(db.list_excerpts(Some(&study.id), None)?.len(), 1);
        Ok(())
    }
    #[test]
    fn saved_excerpt_attachment_rejects_stale_edits_and_rolls_back_bad_parent() -> Result<()> {
        let (db, study, before) = fixture()?;
        let map = db.get_study_workbook(&study.id)?;
        assert!(db.attach_existing_excerpt(&before.id, before.updated_at, 0, Some("missing-parent")).is_err());
        assert_eq!(db.get_excerpt(&before.id)?.unwrap().linked_node_id, None);
        assert_eq!(db.get_study_workbook(&study.id)?.map(|m|m.0), map.map(|m|m.0));
        let mut changed = before.clone();
        changed.comment_text = Some("new concurrent comment".into());
        let changed = db.save_excerpt_changes(&changed, Some(&before))?;
        assert!(db.attach_existing_excerpt(&before.id, before.updated_at, 0, None).is_err());
        let after = db.get_excerpt(&before.id)?.unwrap();
        assert_eq!(after.comment_text, changed.comment_text);
        assert_eq!(after.linked_node_id, None);
        Ok(())
    }

    #[test]
    fn graphic_excerpt_embeds_rectangular_image_into_mindmap_node_and_layout() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let png_path = dir.path().join("lasso-crop.png");
        let img = image::RgbaImage::from_pixel(320, 160, image::Rgba([45, 130, 220, 255]));
        img.save(&png_path)?;

        let db = AexusDatabase::open_in_memory()?;
        let doc = AexusDocument::new("source", "/test/source.pdf", DocumentFormat::Pdf, 2, 0);
        db.upsert_document(&doc)?;
        let study = StudySet::new("study", vec![doc.id.clone()]);
        db.upsert_study_set(&study)?;

        let mut lasso = Excerpt::new(&study.id, &doc.id, 0, "套索摘录 · P.1", 2);
        lasso.kind = ExcerptKind::LassoImage;
        lasso.image_path = Some(png_path.to_string_lossy().into_owned());
        let saved_lasso = db.capture_excerpt(lasso, Some(true), 0, None)?;
        let lasso_node_id = saved_lasso.linked_node_id.clone().context("lasso node id")?;

        let mut rect = Excerpt::new(&study.id, &doc.id, 0, "区域摘录 · P.1", 1);
        rect.kind = ExcerptKind::RectImage;
        rect.image_path = Some(png_path.to_string_lossy().into_owned());
        let saved_rect = db.capture_excerpt(rect, Some(true), 0, None)?;
        let rect_node_id = saved_rect.linked_node_id.clone().context("rect node id")?;

        let (_, wb) = db.get_study_workbook(&study.id)?.context("workbook")?;
        let sheet = &wb.sheets[0];
        for id in [&lasso_node_id, &rect_node_id] {
            let topic = sheet.root.find(id).context("image topic in sheet")?;
            assert!(topic.title.is_empty(), "pure graphic excerpt should omit boilerplate caption");
            let encoded = topic
                .native_fields
                .get("image")
                .and_then(serde_json::Value::as_str)
                .context("embedded base64 image")?;
            let decoded = base64::engine::general_purpose::STANDARD.decode(encoded)?;
            assert!(decoded.starts_with(b"\x89PNG\r\n\x1a\n"));
            let dims = topic.extras.get("image").context("image dimensions")?;
            assert_eq!(dims.get("width").and_then(serde_json::Value::as_f64), Some(240.0));
            assert_eq!(dims.get("height").and_then(serde_json::Value::as_f64), Some(120.0));
        }

        let layout = aexus_mind::layout::compute_sheet_layout(sheet, false);
        for id in [&lasso_node_id, &rect_node_id] {
            let node = layout.nodes.iter().find(|n| &n.id == id).context("laid out node")?;
            let rect = node.image_rect.context("laid out image rect")?;
            assert!((rect.width - 240.0).abs() < 1.0);
            assert!((rect.height - 120.0).abs() < 1.0);
            assert!(node.height < 160.0, "pure image node should wrap tightly around rectangular graphic");
        }
        Ok(())
    }

    #[test]
    fn multiline_markdown_excerpt_derives_clean_title_without_mid_fence_corruption() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let doc = AexusDocument::new("FSRS", "/test/fsrs.md", DocumentFormat::Markdown, 1, 0);
        db.upsert_document(&doc)?;
        let study = StudySet::new("study", vec![doc.id.clone()]);
        db.upsert_study_set(&study)?;

        let rich_md = [
            "---",
            "# {{c1::主动回忆}}与**间隔重复**核心模型",
            "---",
            "- [x] 完成 `FSRS v5` 参数标定",
            "| 指标 | 含义 |",
            "| :--- | :--- |",
            "| R(t,S) | 记忆保留率 |",
            "```python",
            "def fsrs_step(s: float, d: float) -> float:",
            "    return s * (1.0 + d)",
            "```",
            "$$",
            "R(t, S) = \\left(1 + \\frac{t}{9 S}\\right)^{-1}",
            "$$",
        ]
        .join("\n");

        let excerpt = Excerpt::new(&study.id, &doc.id, 0, &rich_md, 1);
        let saved = db.capture_excerpt(excerpt, Some(true), 0, None)?;
        let node_id = saved.linked_node_id.clone().context("missing node id")?;
        let (_, wb) = db.get_study_workbook(&study.id)?.context("missing workbook")?;
        let topic = wb.sheets[0].root.find(&node_id).context("missing topic")?;
        assert_eq!(topic.title, "{{c1::主动回忆}}与间隔重复核心模型");
        assert!(!topic.title.contains("```"));
        assert!(!topic.title.contains("---"));
        assert!(!topic.title.contains("$$"));
        assert_eq!(topic.notes, rich_md);

        db.sync_flashcards_from_study(&study.id)?;
        let cards = db.list_flashcards(Some(&study.id), None)?;
        let card = cards
            .iter()
            .find(|c| c.source_node_id.as_deref() == Some(node_id.as_str()))
            .context("missing generated card")?;
        assert!(!card.front_title.contains("```"));
        assert!(!card.front_title.contains("---"));
        assert!(!card.front_title.contains("$$"));
        assert!(!card.front_title.contains('#'));
        assert!(card.front_title.contains("间隔重复核心模型"));

        let fence_only = "```python\ndef only_code():\n    return 1\n```\n";
        let fallback_title = summarize_excerpt_title(fence_only, 240);
        assert_eq!(fallback_title, "def only_code():");
        assert!(!fallback_title.contains("```"));

        for syntax_only in ["---", "$$", "| | |", "| --- | --- |", "# ---"] {
            assert_eq!(summarize_excerpt_title(syntax_only, 240), "");
        }
        Ok(())
    }
}
