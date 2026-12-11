use super::{AexusDocument, OrganizerError, OrganizerResult, Version};
use crate::models::DocumentFormat;
use rusqlite::{Connection, OptionalExtension};
use serde::Deserialize;

#[derive(Deserialize)]
struct Mount {
    id: String,
    #[serde(rename = "isTrashed", default)]
    trashed: bool,
    #[serde(rename = "documentIDs")]
    documents: Vec<String>,
}

pub(super) fn check_mount(c: &Connection, id: &str, owner: &str) -> OrganizerResult<()> {
    if owner.is_empty() {
        return Ok(());
    }
    let unavailable = || OrganizerError::unavailable("整理文档未挂载到当前学习集");
    let raw: String = c.prepare_cached(
        "SELECT payload_json FROM study_sets WHERE id=?1 COLLATE BINARY AND is_trashed=0",
    )?.query_row([owner], |r| r.get(0)).optional()?.ok_or_else(unavailable)?;
    let mount: Mount = serde_json::from_str(&raw).map_err(|_| unavailable())?;
    if mount.trashed || mount.id != owner || !mount.documents.iter().any(|item| item == id) {
        return Err(unavailable());
    }
    Ok(())
}

pub(super) struct Record {
    pub document: AexusDocument,
    layout: Option<String>,
}

impl Record {
    pub(super) fn read(c: &Connection, id: &str) -> OrganizerResult<Self> {
        // Keep SQLite's JSON text projection so unknown layout fields and
        // number tokens never round-trip through serde_json::Value.
        let unavailable = || OrganizerError::unavailable("整理来源 PDF 记录不可用");
        let (raw, path, layout): (String, String, Option<String>) = c.prepare_cached(
            "SELECT payload_json,file_path,payload_json -> '$.virtualPDF'
             FROM documents WHERE id=?1 COLLATE BINARY AND is_trashed=0 AND format='pdf'
             AND CASE WHEN json_valid(payload_json) THEN json_type(payload_json,'$.pageCount')='integer'
                      ELSE 0 END",
        )?.query_row([id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .optional()?.ok_or_else(unavailable)?;
        let document: AexusDocument = serde_json::from_str(&raw).map_err(|_| unavailable())?;
        if document.is_trashed || document.id != id || document.format != DocumentFormat::Pdf
            || path.trim().is_empty() || document.file_path != path || document.file_size < 0
            || !(1..=i32::from(u16::MAX)).contains(&document.page_count)
        {
            return Err(unavailable());
        }
        let layout = layout.filter(|value| value != "null");
        if layout.is_some() != document.virtual_pdf.is_some() {
            return Err(unavailable());
        }
        Ok(Self { document, layout })
    }

    pub(super) fn version(&self) -> Version {
        Version {
            file_path: self.document.file_path.clone(),
            file_size: self.document.file_size,
            page_count: self.document.page_count,
            layout_digest: self.layout.as_ref().map(|raw| crate::sha256_hex(raw.as_bytes())),
        }
    }

    pub(super) fn physical_path(&self) -> OrganizerResult<String> {
        #[derive(Deserialize)]
        struct Base {
            #[serde(rename = "basePDFPath")]
            path: String,
        }
        let Some(layout) = &self.layout else { return Ok(self.document.file_path.clone()) };
        serde_json::from_str::<Base>(layout).ok()
            .filter(|base| !base.path.trim().is_empty())
            .map(|base| base.path)
            .ok_or_else(|| OrganizerError::unavailable("虚拟 PDF 缺少物理源文件"))
    }
}
