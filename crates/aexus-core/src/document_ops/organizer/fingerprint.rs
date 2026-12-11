use super::{OrganizerError, OrganizerResult};
use crate::models::AexusDocument;
use crate::pdf_engine::SourceStamp;
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};
use std::path::Path;

mod records;
use records::Record;

#[derive(Debug)]
pub(super) struct Source {
    pub document: AexusDocument,
    pub fingerprint: Fingerprint,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub(super) struct Fingerprint {
    id: String,
    owner: String,
    documents: BTreeMap<String, Version>,
    files: BTreeMap<String, SourceStamp>,
}

// Only live PDFs can enter this map. Page navigation, progress and updatedAt
// are not source versions. The complete virtual layout includes occurrence IDs,
// selections, basePDFPath and sourceVersions omitted by the typed reader model.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct Version {
    file_path: String,
    file_size: i64,
    page_count: i32,
    layout_digest: Option<String>,
}

impl Fingerprint {
    fn bind(&mut self, path: &str) -> OrganizerResult<()> {
        if !self.files.contains_key(path) {
            // Keep the original locator to re-resolve symlinks at publication.
            // handle and inherit resolve relative paths against the same cwd.
            let stamp = SourceStamp::read(Path::new(path))
                .ok_or_else(|| OrganizerError::unavailable("整理来源 PDF 文件不可用"))?;
            self.files.insert(path.to_owned(), stamp);
        }
        Ok(())
    }

    pub(super) fn verify_files(&self) -> OrganizerResult<()> {
        for (path, expected) in &self.files {
            if SourceStamp::read(Path::new(path)).as_ref() != Some(expected) {
                return Err(OrganizerError::conflict("整理来源 PDF 文件已变化，请重新选择"));
            }
        }
        Ok(())
    }
}

pub(super) fn capture(c: &Connection, id: &str, owner: &str) -> OrganizerResult<Source> {
    if id.trim().is_empty() || (!owner.is_empty() && owner.trim().is_empty()) {
        return Err(OrganizerError::invalid("整理文档或学习集 ID 无效"));
    }
    records::check_mount(c, id, owner)?;
    let logical = Record::read(c, id)?;
    let mut fingerprint = Fingerprint {
        id: id.to_owned(),
        owner: owner.to_owned(),
        documents: BTreeMap::from([(id.to_owned(), logical.version())]),
        files: BTreeMap::new(),
    };
    fingerprint.bind(&logical.document.file_path)?;
    for (source_id, last_page) in physical_sources(&logical.document)? {
        // Virtual occurrences are already flattened. A self reference reads
        // the original base PDF, never the current materialized page order.
        let dependency;
        let source = if source_id == id {
            &logical
        } else {
            dependency = Record::read(c, source_id)?;
            fingerprint.documents.insert(source_id.to_owned(), dependency.version());
            &dependency
        };
        if source.document.virtual_pdf.is_none() && last_page >= source.document.page_count {
            return Err(OrganizerError::unavailable("整理来源页超出物理文档范围"));
        }
        fingerprint.bind(&source.physical_path()?)?;
    }
    Ok(Source { document: logical.document, fingerprint })
}

fn physical_sources(document: &AexusDocument) -> OrganizerResult<BTreeMap<&str, i32>> {
    let mut sources = BTreeMap::<&str, i32>::new();
    let Some(layout) = &document.virtual_pdf else { return Ok(sources) };
    if layout.pages.len() != document.page_count as usize {
        return Err(OrganizerError::unavailable("虚拟 PDF 页数不一致"));
    }
    let mut occurrences = HashSet::new();
    for page in &layout.pages {
        if page.id.trim().is_empty()
            || !occurrences.insert(&page.id)
            || page.document_id.trim().is_empty()
            || !(0..i32::from(u16::MAX)).contains(&page.page_index)
        {
            return Err(OrganizerError::unavailable("虚拟 PDF 页来源无效"));
        }
        sources.entry(&page.document_id)
            .and_modify(|last| *last = (*last).max(page.page_index))
            .or_insert(page.page_index);
    }
    Ok(sources)
}
