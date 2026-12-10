use super::{AexusDocument, Connection, Excerpt, OrganizerError, OrganizerResult, Page, PageAnnotation};
use rusqlite::{params, OptionalExtension};
use serde::de::DeserializeOwned;

impl<'a> Page<'a> {
    pub(super) fn checked(
        conn: &'a Connection,
        owner: &'a str,
        document: &'a AexusDocument,
        index: i32,
    ) -> OrganizerResult<Self> {
        if !(0..document.page_count).contains(&index) {
            return Err(OrganizerError::invalid("来源区域页码超出文档范围"));
        }
        // Inheritance reads standalone rows as well as the mounted study's rows.
        // Pending native geometry is still bottom-left PDF space, even when normalized.
        let waiting: bool = conn.query_row(
            "SELECT EXISTS(
                SELECT 1 FROM excerpts AS e
                JOIN native_geometry AS g ON g.table_name='excerpts' AND g.row_id=e.id
                WHERE e.document_id=?1 AND e.page_index=?2 AND e.study_set_id IN ('',?3)
                UNION ALL
                SELECT 1 FROM page_annotations AS a
                JOIN native_geometry AS g ON g.table_name='page_annotations' AND g.row_id=a.id
                WHERE a.document_id=?1 AND a.page_index=?2 AND a.study_set_id IN ('',?3)
            )",
            params![document.id, index, owner], |row| row.get(0),
        )?;
        if waiting {
            return Err(OrganizerError::unavailable("来源页仍有原生坐标待转换，请重新加载文档"));
        }
        Ok(Self { conn, owner, document, index })
    }

    fn check_binding(&self, id: &str, owner: &str, document: &str, page: i32) -> OrganizerResult<()> {
        if id.trim().is_empty() || owner != self.owner || document != self.document.id || page != self.index {
            return Err(OrganizerError::conflict("来源记录与当前文档、页面或学习集不匹配"));
        }
        Ok(())
    }

    fn verify<T: DeserializeOwned + PartialEq>(&self, sql: &str, id: &str, expected: &T) -> OrganizerResult<()> {
        let raw: Option<String> = self.conn.query_row(
            sql, params![id, self.owner, self.document.id, self.index], |row| row.get(0),
        ).optional()?;
        let actual = raw.as_deref().and_then(|value| serde_json::from_str::<T>(value).ok());
        if actual.as_ref() != Some(expected) {
            return Err(OrganizerError::conflict("来源标注或摘录已变化，请重新选择"));
        }
        Ok(())
    }

    pub(super) fn verify_annotation(&self, expected: &PageAnnotation) -> OrganizerResult<()> {
        self.check_binding(&expected.id, &expected.study_set_id, &expected.document_id, expected.page_index)?;
        self.verify(
            "SELECT payload_json FROM page_annotations
             WHERE id=?1 AND study_set_id=?2 AND document_id=?3 AND page_index=?4",
            &expected.id, expected,
        )
    }

    pub(super) fn verify_excerpt(&self, expected: &Excerpt) -> OrganizerResult<()> {
        self.check_binding(&expected.id, &expected.study_set_id, &expected.document_id, expected.page_index)?;
        self.verify(
            "SELECT payload_json FROM excerpts
             WHERE id=?1 AND study_set_id=?2 AND document_id=?3 AND page_index=?4",
            &expected.id, expected,
        )
    }

    pub(super) fn visit_excerpts(
        &self,
        mut visit: impl FnMut(Excerpt, String) -> OrganizerResult<()>,
    ) -> OrganizerResult<()> {
        let mut statement = self.conn.prepare(
            "SELECT id, payload_json FROM excerpts
             WHERE study_set_id=?1 AND document_id=?2 AND page_index=?3 ORDER BY created_at,id",
        )?;
        let mut rows = statement.query(params![self.owner, self.document.id, self.index])?;
        while let Some(row) = rows.next()? {
            let id: String = row.get(0)?;
            let raw: String = row.get(1)?;
            let excerpt: Excerpt = serde_json::from_str(&raw)
                .map_err(|_| OrganizerError::conflict("来源页摘录内容已失效"))?;
            self.check_binding(&excerpt.id, &excerpt.study_set_id, &excerpt.document_id, excerpt.page_index)?;
            if excerpt.id != id {
                return Err(OrganizerError::conflict("来源摘录标识与索引不匹配"));
            }
            visit(excerpt, raw)?;
        }
        Ok(())
    }
}
