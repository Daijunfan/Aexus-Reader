use super::*;

pub(super) fn capture(conn: &Connection, mut excerpt: Excerpt, add_to_map: Option<bool>, sheet_index: usize, parent: Option<&str>) -> Result<Excerpt> {
    let doc: String = conn.query_row(
        "SELECT payload_json FROM documents WHERE id = ?1 AND is_trashed = 0", [&excerpt.document_id], |r| r.get(0),
    ).optional()?.context("来源文档已移除")?;
    let doc: AexusDocument = serde_json::from_str(&doc)?;
    anyhow::ensure!((0..doc.page_count).contains(&excerpt.page_index), "来源页码超出范围");
    if !excerpt.study_set_id.is_empty() {
        let study = read_study(conn, &excerpt.study_set_id)?.context("学习集已移除")?;
        anyhow::ensure!(!study.is_trashed && study.document_ids.contains(&doc.id), "文档不属于当前学习集");
        if add_to_map.unwrap_or(study.auto_add_to_mind_map) {
            let (revision, mut wb) = native::materialize_workbook(conn, &study)?;
            let sheet = wb.sheets.get_mut(sheet_index).context("脑图工作表已移除")?;
            let text: String = excerpt.text.split_whitespace().collect::<Vec<_>>().join(" ");
            let title = if text.is_empty() { format!("{} · P.{}", doc.title, excerpt.page_index + 1) }
                else { text.chars().take(240).collect() };
            let mut topic = aexus_mind::Topic::new(title);
            let palette = crate::tokens::highlight_palette();
            let color = &palette[excerpt.color_index.clamp(0, 15) as usize];
            topic.notes = excerpt.text.clone();
            topic.labels = excerpt.tags.clone();
            topic.style.fill = Some(color.card_header.to_owned());
            topic.style.border = Some(color.branch_wire.to_owned());
            topic.style.text_color = Some("#101820".to_owned());
            topic.set_source_metadata(Some(&excerpt.id), Some(&doc.id), Some(excerpt.page_index), Some(excerpt.color_index));
            let topic_id = topic.id.clone();
            let parent_id = parent.map(str::to_owned).unwrap_or_else(|| sheet.root.id.clone());
            anyhow::ensure!(sheet.add_child(&parent_id, topic), "选中的父主题已移除");
            write_workbook(conn, &study.id, &wb, Some(revision))?;
            excerpt.linked_node_id = Some(topic_id);
        }
    }
    write_excerpt(conn, &excerpt)?;
    Ok(excerpt)
}

impl AexusDatabase {
    /// Attach a saved source without duplicating its excerpt or overwriting a concurrent edit.
    pub fn attach_existing_excerpt(&self, id: &str, expected_updated_at: f64, sheet_index: usize, parent: Option<&str>) -> Result<Excerpt> {
        self.with_transaction(|conn| {
            let mut excerpt: Excerpt = single_payload(conn, "SELECT payload_json FROM excerpts WHERE id=?1", id)?
                .context("摘录已移除")?;
            anyhow::ensure!(!excerpt.study_set_id.is_empty(), "请在学习集中添加脑图卡片");
            if excerpt.linked_node_id.is_some() { return Ok(excerpt); }
            anyhow::ensure!(excerpt.updated_at == expected_updated_at, "摘录已更新，请重新选择后重试");
            excerpt.updated_at = now_millis().max(excerpt.updated_at + 1.);
            capture(conn, excerpt, Some(true), sheet_index, parent)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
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
}
