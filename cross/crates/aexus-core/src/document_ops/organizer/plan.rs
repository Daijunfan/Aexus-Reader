//! Validate the exact participants before making any library or filesystem changes.
use super::super::selection;
use super::regions::{self, ResolvedRegion};
use super::vault::{self, Verified};
use super::{
    OrganizerBatch, OrganizerDestination, OrganizerError, OrganizerResult, OrganizerSelection,
    OrganizerSelectionKind, OrganizerSourceGuard,
};
use crate::models::AexusDocument;
use rusqlite::Connection;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};

pub(super) struct Plan<'a> {
    pub guards: HashMap<&'a OrganizerSourceGuard, Verified>,
    pub target: Option<String>,
    pub options: Value,
    pub pages: Vec<Value>,
}

fn check_order(document: &AexusDocument, expected: Option<&[String]>) -> OrganizerResult<()> {
    match (&document.virtual_pdf, expected) {
        (None, None) => Ok(()),
        (Some(layout), Some(ids)) if layout.pages.iter().map(|p| &p.id).eq(ids) => Ok(()),
        (Some(_), Some(_)) => Err(OrganizerError::conflict("追加目标的页顺序已更改")),
        _ => Err(OrganizerError::invalid("虚拟目标必须提供完整顺序，普通文档不可指定顺序")),
    }
}

fn append_selection(
    conn: &Connection, owner: &str, selection: &OrganizerSelection, verified: &Verified,
    remaining: usize, pages: &mut Vec<Value>,
) -> OrganizerResult<()> {
    let document = &verified.source.document;
    let (first, last) = (selection.first_page, selection.last_page);
    if first < 0 || last < first || last >= document.page_count
        || (last - first) as usize >= remaining
    {
        return Err(OrganizerError::invalid("来源页范围无效或超过 PDF 页数上限"));
    }
    let mut region = ResolvedRegion { rects: Vec::new(), excerpt_ids: Vec::new() };
    let kind = match (selection.kind, &selection.region_source) {
        (OrganizerSelectionKind::Pages, None) => "pages",
        (OrganizerSelectionKind::Contents, None) => "contents",
        (OrganizerSelectionKind::Selection, Some(source)) if first == last => {
            region = regions::resolve(conn, owner, document, first, source, &verified.pending)?;
            "selection"
        }
        _ => return Err(OrganizerError::invalid("仅单页选区可指定区域来源，且必须有定位信息")),
    };
    for page in first as usize..=last as usize {
        let upstream = document.virtual_pdf.as_ref().map(|layout| {
            layout.pages.get(page).ok_or_else(|| OrganizerError::conflict("来源页顺序已改变"))
        }).transpose()?.map(serde_json::to_value).transpose()?;
        pages.push(selection::new_occurrence(
            &document.id, page, upstream.as_ref(), kind, &region.rects, &region.excerpt_ids,
        ));
    }
    Ok(())
}

pub(super) fn build<'a>(conn: &Connection, batch: &'a OrganizerBatch) -> OrganizerResult<Plan<'a>> {
    let owner = batch.owner_study_set_id.as_str();
    let participants: HashSet<_> = batch.selections.iter().map(|s| s.document_id.as_str()).collect();
    if participants.is_empty() || participants.len() != batch.sources.len()
        || batch.sources.len() > vault::CAPACITY || batch.selections.len() > usize::from(u16::MAX)
    {
        return Err(OrganizerError::invalid("请为每份来源文档提供唯一的有效凭据"));
    }
    let mut guards = HashMap::new();
    let mut sources = HashMap::new();
    for guard in &batch.sources {
        let verified = vault::verify(conn, guard, owner)?;
        let id = verified.source.document.id.as_str();
        if !participants.contains(id) || sources.insert(id.to_owned(), guard).is_some() {
            return Err(OrganizerError::invalid("选页与来源凭据不匹配"));
        }
        guards.insert(guard, verified);
    }

    let mut options = json!({});
    if !owner.is_empty() { options["studyset"] = json!(owner); }
    let mut capacity = usize::from(u16::MAX);
    let target = match &batch.destination {
        OrganizerDestination::Create { title, folder_id } => {
            options["title"] = json!(title);
            if let Some(folder) = folder_id {
                let exists: bool = conn.query_row(
                    "SELECT EXISTS(SELECT 1 FROM folders WHERE id=?1 AND json_extract(payload_json,'$.id')=?1)",
                    [folder], |row| row.get(0),
                )?;
                if folder.trim().is_empty() || !exists {
                    return Err(OrganizerError::conflict("目标文件夹已经失效"));
                }
                options["folder"] = json!(folder);
            }
            None
        }
        OrganizerDestination::Append { target, if_order } => {
            let verified = match guards.entry(target) {
                std::collections::hash_map::Entry::Occupied(entry) => entry.into_mut(),
                std::collections::hash_map::Entry::Vacant(entry) => {
                    entry.insert(vault::verify(conn, target, owner)?)
                }
            };
            let document = &verified.source.document;
            check_order(document, if_order.as_deref())?;
            capacity = capacity.saturating_sub(document.page_count as usize);
            Some(document.id.clone())
        }
    };

    let mut pages = Vec::with_capacity(batch.selections.len());
    for selection in &batch.selections {
        let verified = sources.get(&selection.document_id).and_then(|guard| guards.get(guard))
            .ok_or_else(|| OrganizerError::invalid("没有与选页对应的整理来源"))?;
        append_selection(conn, owner, selection, verified, capacity - pages.len(), &mut pages)?;
    }
    Ok(Plan { guards, target, options, pages })
}
