use super::{historical_path, Copier};
use crate::backup::package::{file_identity, transfer};
use crate::document_ops::{install_source_bookmarks, source_bookmarks, SourceBookmark};
use crate::models::VirtualPdfLayout;
use anyhow::{ensure, Context, Result};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use rusqlite::{Connection, OptionalExtension};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::{BTreeSet, HashMap};
use std::fs;
use std::path::{Path, PathBuf};
use tempfile::TempDir;
use uuid::Uuid;

/// Match both the pathname and the physical file, including hard links inside
/// directory documents. SQLite can recreate its WAL or journal during a backup.
pub(super) struct DatabaseFiles {
    paths: Vec<PathBuf>,
    initial: BTreeSet<[u64; 2]>,
}
impl DatabaseFiles {
    pub(super) fn new(db: &Path) -> Result<Self> {
        let mut guard = Self {
            paths: Vec::new(),
            initial: BTreeSet::new(),
        };
        if db == Path::new(":memory:") {
            return Ok(guard);
        }
        let canonical = db.canonicalize()?;
        let mut bases = vec![db.to_owned()];
        if canonical != db {
            bases.push(canonical);
        }
        for base in bases {
            for suffix in ["", "-wal", "-shm", "-journal"] {
                let mut name = base.as_os_str().to_owned();
                name.push(suffix);
                let name = PathBuf::from(name);
                match fs::metadata(&name) {
                    Ok(meta) => {
                        guard
                            .initial
                            .insert(file_identity(&name.canonicalize()?, &meta)?);
                    }
                    Err(err)
                        if err.kind() == std::io::ErrorKind::NotFound && !suffix.is_empty() => {}
                    Err(err) => return Err(err.into()),
                }
                guard.paths.push(name);
            }
        }
        Ok(guard)
    }

    pub(super) fn check(&self, input: &Path) -> Result<()> {
        if self.paths.is_empty() {
            return Ok(());
        }
        let path = input.canonicalize()?;
        let meta = fs::metadata(&path)?;
        let identity = file_identity(&path, &meta)?;
        ensure!(
            !self.initial.contains(&identity),
            "SQLite 文件不能作为备份资产：{}",
            input.display()
        );
        for blob in &self.paths {
            ensure!(
                path != *blob,
                "SQLite 文件不能作为备份资产：{}",
                input.display()
            );
            let m = match fs::metadata(blob) {
                Ok(m) => m,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
                Err(e) => return Err(e.into()),
            };
            let canonical = blob.canonicalize()?;
            ensure!(
                file_identity(&canonical, &m)? != identity
                    && !(meta.is_dir() && canonical.starts_with(&path)),
                "备份资产包含当前 SQLite 资料库或其日志：{}",
                input.display()
            );
        }
        Ok(())
    }
}

struct GeneratedPdf {
    pages: Vec<(String, i32)>,
    bookmarks: Vec<SourceBookmark>,
    output: PathBuf,
}

pub(super) struct VirtualSources {
    live: HashMap<String, Value>,
    private: Option<TempDir>,
    generated: HashMap<PathBuf, GeneratedPdf>,
    sources: HashMap<PathBuf, (PathBuf, String)>,
}
impl VirtualSources {
    pub(super) fn new(conn: &Connection, enabled: bool) -> Result<Self> {
        let mut live = HashMap::new();
        if enabled {
            let mut q=conn.prepare("SELECT id,json_object('id',id,'title',title,'filePath',json_extract(payload_json,'$.filePath'),
                'originalFilePath',json_extract(payload_json,'$.originalFilePath'),'virtualPDF',json_extract(payload_json,'$.virtualPDF'))
                FROM documents")?;
            let mut rows = q.query([])?;
            while let Some(row) = rows.next()? {
                live.insert(
                    row.get(0)?,
                    serde_json::from_str(&row.get::<_, String>(1)?)?,
                );
            }
        }
        Ok(Self {
            live,
            private: None,
            generated: HashMap::new(),
            sources: HashMap::new(),
        })
    }

    pub(super) fn current_virtual(&self, id: &str) -> Option<Value> {
        self.live
            .get(id)
            .filter(|d| d.pointer("/virtualPDF/pages").is_some_and(Value::is_array))
            .cloned()
    }

    fn workspace(&mut self) -> Result<PathBuf> {
        if self.private.is_none() {
            self.private = Some(
                tempfile::Builder::new()
                    .prefix("aexus-virtual-backup-")
                    .tempdir()?,
            );
        }
        Ok(self
            .private
            .as_ref()
            .context("无临时 PDF 目录")?
            .path()
            .to_owned())
    }

    fn original_version(conn: &Connection, version: &str, id: &str) -> Result<Option<Value>> {
        let name = format!("document-ref/{}", URL_SAFE_NO_PAD.encode(id));
        let found:Option<(String,Vec<u8>)>=conn.query_row(
            "SELECT r.hash,o.bytes FROM notebook_version_refs r LEFT JOIN notebook_version_objects o ON o.hash=r.hash
             WHERE r.version_id=?1 AND r.role='record' AND r.name=?2",
            rusqlite::params![version,name],|r|Ok((r.get(0)?,r.get(1)?))).optional()?;
        let Some((hash, bytes)) = found else {
            return Ok(None);
        };
        ensure!(
            hex::encode(Sha256::digest(&bytes)) == hash,
            "历史 PDF 来源校验失败"
        );
        let doc: Value = serde_json::from_slice(&bytes)?;
        ensure!(doc["id"].as_str() == Some(id), "历史 PDF 来源身份不匹配");
        Ok(Some(doc))
    }

    fn source_path(
        &self,
        conn: &Connection,
        root: &Path,
        doc: &Value,
        historical: bool,
    ) -> Result<PathBuf> {
        let (primary, original) = if historical {
            (
                if doc["occurrences"].is_array() {
                    &doc["base"]
                } else {
                    &doc["file"]
                },
                &doc["original"],
            )
        } else {
            (
                if doc
                    .pointer("/virtualPDF/pages")
                    .is_some_and(Value::is_array)
                {
                    doc.pointer("/virtualPDF/basePDFPath")
                        .or_else(|| doc.pointer("/virtualPDF/basePdfPath"))
                        .unwrap_or(&Value::Null)
                } else {
                    &doc["filePath"]
                },
                &doc["originalFilePath"],
            )
        };
        for token in [primary, original]
            .into_iter()
            .filter_map(Value::as_str)
            .filter(|s| !s.is_empty())
        {
            let path = if historical {
                historical_path(conn, root, token)?
            } else {
                root.join(token)
            };
            if path.is_file() {
                return Ok(path);
            }
        }
        anyhow::bail!("找不到组成虚拟页的原 PDF：{}", doc["id"])
    }

    fn stage_source(&mut self, copier: &Copier<'_>, path: &Path) -> Result<(PathBuf, String)> {
        copier.protected.check(path)?;
        ensure!(
            fs::symlink_metadata(path)?.is_file(),
            "虚拟页来源必须为普通 PDF 文件"
        );
        let canonical = path.canonicalize()?;
        if let Some(saved) = self.sources.get(&canonical) {
            return Ok(saved.clone());
        }
        let temp = self
            .workspace()?
            .join(format!("{}-source.pdf", Uuid::new_v4()));
        let (_, hash) = transfer(path, Some(&temp))?;
        copier.protected.check(path)?;
        self.sources.insert(canonical, (temp.clone(), hash.clone()));
        Ok((temp, hash))
    }

    pub(super) fn build(
        &mut self,
        conn: &Connection,
        copier: &Copier<'_>,
        logical: &Path,
        doc: &Value,
        version: Option<&str>,
    ) -> Result<PathBuf> {
        let rows = if version.is_some() {
            doc.get("occurrences")
        } else {
            doc.pointer("/virtualPDF/pages")
        }
        .and_then(Value::as_array)
        .context("虚拟页来源清单缺失")?;
        // Older capture records carry only documentID/pageIndex. The renderer uses
        // those two coordinates. Nothing in the saved occurrence metadata is rewritten.
        let pages = rows
            .iter()
            .map(|row| -> Result<_> {
                Ok(crate::models::VirtualPdfPage {
                    id: row["id"].as_str().unwrap_or_default().to_owned(),
                    document_id: row["documentID"]
                        .as_str()
                        .filter(|id| !id.is_empty())
                        .context("虚拟页缺少来源文档")?
                        .to_owned(),
                    page_index: i32::try_from(
                        row["pageIndex"]
                            .as_u64()
                            .context("虚拟页缺少有效来源页码")?,
                    )?,
                    source_excerpt_ids: Vec::new(),
                })
            })
            .collect::<Result<Vec<_>>>()?;
        let layout = VirtualPdfLayout { pages };
        ensure!(!layout.pages.is_empty(), "不能从空清单还原虚拟 PDF");
        let owner = doc["id"].as_str().context("虚拟文档缺少 ID")?;
        let mut inputs = HashMap::<String, PathBuf>::new();
        let mut content = HashMap::<String, String>::new();
        let mut titles = HashMap::<String, String>::new();
        let mut fingerprint = Vec::new();
        for page in &layout.pages {
            let key = &page.document_id;
            if !inputs.contains_key(key) {
                let snapshot = if key == owner {
                    None
                } else {
                    version
                        .map(|vid| Self::original_version(conn, vid, key))
                        .transpose()?
                        .flatten()
                };
                let (record, historical) = if key == owner {
                    (doc, version.is_some())
                } else if let Some(record) = snapshot.as_ref() {
                    (record, true)
                } else {
                    (
                        self.live
                            .get(key)
                            .with_context(|| format!("缺少虚拟页源文档 {key}"))?,
                        false,
                    )
                };
                let path = self.source_path(conn, copier.source, record, historical)?;
                // A retired source may exist only in its immutable historical record.
                // Older records without a title use an actual catalog title or PDF stem.
                let title = record["title"]
                    .as_str()
                    .filter(|s| !historical || !s.trim().is_empty())
                    .or_else(|| {
                        self.live
                            .get(key)?
                            .get("title")?
                            .as_str()
                            .filter(|s| !s.trim().is_empty())
                    })
                    .or_else(|| path.file_stem()?.to_str())
                    .context("虚拟页来源缺少标题与可读文件名")?
                    .to_owned();
                titles.insert(key.clone(), title);
                let (path, hash) = self.stage_source(copier, &path)?;
                inputs.insert(key.clone(), path);
                content.insert(key.clone(), hash);
            }
            fingerprint.push((
                content.get(key).context("缺少页来源摘要")?.clone(),
                page.page_index,
            ));
        }
        let bookmarks = source_bookmarks(
            layout
                .pages
                .iter()
                .map(|p| (p.document_id.as_str(), p.page_index)),
            |id| titles.get(id).cloned().context("缺少虚拟页来源标题"),
        )?;
        let logical = super::canonical_locator(logical)?;
        if let Some(first) = self.generated.get(&logical) {
            ensure!(
                first.pages == fingerprint && first.bookmarks == bookmarks,
                "不同虚拟页版本共用相同的缺失文件位置 {}",
                logical.display()
            );
            return Ok(first.output.clone());
        }
        let out = self
            .workspace()?
            .join(format!("{}-assembled.pdf", Uuid::new_v4()));
        let count = crate::pdf_engine::materialize_virtual_pdf(&layout, &inputs, &out)?;
        ensure!(
            usize::try_from(count)? == layout.pages.len(),
            "虚拟 PDF 实体页数与原清单不符"
        );
        install_source_bookmarks(&out, layout.pages.len(), &bookmarks)?;
        self.generated.insert(
            logical,
            GeneratedPdf {
                pages: fingerprint,
                bookmarks,
                output: out.clone(),
            },
        );
        Ok(out)
    }
}

#[cfg(test)]
mod tests;
