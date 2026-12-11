//! Resolve row-backed selections and uncommitted reader selections on the caller's transaction.
use super::{OrganizerError, OrganizerPendingRegion, OrganizerRegionSource, OrganizerResult};
use crate::models::{AexusDocument, CodableRect, Excerpt, PageAnnotation};
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::Path;

mod geometry;
mod records;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub(super) struct PreparedRegion {
    document_id: String,
    owner: String,
    page: i32,
    // Preserve exact viewport edges across the private TEMP snapshot's JSON round trip.
    viewport: Vec<[u64; 4]>,
    // Only the matching owner/page rows participate. Keep their actual SQL payloads.
    matches: BTreeMap<String, String>,
}

#[derive(Debug)]
pub(super) struct ResolvedRegion {
    pub rects: Vec<CodableRect>,
    pub excerpt_ids: Vec<String>,
}

struct Page<'a> {
    conn: &'a Connection,
    owner: &'a str,
    document: &'a AexusDocument,
    index: i32,
}

impl Page<'_> {
    fn media(&self, rects: &[CodableRect]) -> OrganizerResult<Vec<CodableRect>> {
        if rects.is_empty() {
            return Ok(Vec::new());
        }
        crate::pdf_engine::organizer_media_rects(
            Path::new(&self.document.file_path), self.index, rects,
        ).map_err(|err| OrganizerError::unavailable(format!("无法转换来源页几何：{err}")))
    }

    fn selection(&self, rects: &[CodableRect], excerpt_ids: Vec<String>) -> OrganizerResult<ResolvedRegion> {
        let rects = self.media(rects)?;
        if rects.is_empty() && excerpt_ids.is_empty() {
            return Err(OrganizerError::invalid("来源区域没有可定位的矩形或摘录"));
        }
        Ok(ResolvedRegion { rects, excerpt_ids })
    }

    fn pending(&self, viewport: &[CodableRect]) -> OrganizerResult<(Vec<CodableRect>, BTreeMap<String, String>)> {
        if viewport.is_empty() || viewport.iter().any(|r| !r.is_normalized || !geometry::finite_edges(r)) {
            return Err(OrganizerError::invalid("待摘录区域需要逐行归一化视口矩形"));
        }
        let media = self.media(viewport)?;
        if media.is_empty() {
            return Err(OrganizerError::invalid("待摘录区域未覆盖来源页"));
        }
        let mut matches = BTreeMap::new();
        self.visit_excerpts(|excerpt, raw| {
            if self.intersects(&excerpt.rects, viewport, &media)? {
                matches.insert(excerpt.id, raw);
            }
            Ok(())
        })?;
        Ok((media, matches))
    }

    fn annotation(&self, expected: &PageAnnotation) -> OrganizerResult<ResolvedRegion> {
        self.verify_annotation(expected)?;
        let mut ids = Vec::new();
        if let Some(node) = expected.linked_node_id.as_deref().filter(|id| !id.trim().is_empty()) {
            self.visit_excerpts(|excerpt, _| {
                if excerpt.linked_node_id.as_deref() == Some(node) {
                    ids.push(excerpt.id);
                }
                Ok(())
            })?;
        }
        self.selection(geometry::annotation_bounds(expected).as_slice(), ids)
    }

    fn excerpt(&self, expected: &Excerpt) -> OrganizerResult<ResolvedRegion> {
        self.verify_excerpt(expected)?;
        self.selection(&expected.rects, vec![expected.id.clone()])
    }
}

pub(super) fn prepare_pending(
    conn: &Connection,
    owner: &str,
    document: &AexusDocument,
    pending: &[OrganizerPendingRegion],
) -> OrganizerResult<Vec<PreparedRegion>> {
    pending.iter().map(|draft| {
        let page = Page::checked(conn, owner, document, draft.logical_page_index)?;
        let (_, matches) = page.pending(&draft.viewport_rects)?;
        let viewport = draft.viewport_rects.iter()
            .map(|r| [r.x, r.y, r.width, r.height].map(f64::to_bits))
            .collect();
        Ok(PreparedRegion {
            document_id: document.id.clone(),
            owner: owner.to_owned(),
            page: page.index,
            viewport,
            matches,
        })
    }).collect()
}

pub(super) fn resolve(
    conn: &Connection,
    owner: &str,
    document: &AexusDocument,
    page: i32,
    source: &OrganizerRegionSource,
    prepared: &[PreparedRegion],
) -> OrganizerResult<ResolvedRegion> {
    let current = Page::checked(conn, owner, document, page)?;
    match source {
        OrganizerRegionSource::Annotation { expected } => current.annotation(expected),
        OrganizerRegionSource::Excerpt { expected } => current.excerpt(expected),
        OrganizerRegionSource::Pending { pending_index } => {
            let draft = prepared.get(*pending_index)
                .ok_or_else(|| OrganizerError::invalid("待摘录区域序号无效"))?;
            if draft.page != page || draft.document_id != document.id || draft.owner != owner {
                return Err(OrganizerError::conflict("待摘录区域与来源不匹配"));
            }
            let viewport: Vec<_> = draft.viewport.iter().map(|bits| {
                let [x, y, width, height] = bits.map(f64::from_bits);
                CodableRect { x, y, width, height, is_normalized: true }
            }).collect();
            let (rects, matches) = current.pending(&viewport)?;
            if matches != draft.matches {
                return Err(OrganizerError::conflict("选区内的摘录已变化，请重新选择"));
            }
            Ok(ResolvedRegion { rects, excerpt_ids: matches.into_keys().collect() })
        }
    }
}
