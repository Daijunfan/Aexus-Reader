use super::types::{require, FoldExportErrorKind};
use crate::pdf_engine::PdfExportWork;
use anyhow::{Context, Result};
use std::fs;
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::time::SystemTime;

mod identity;
pub(super) use identity::Identity;

pub(super) fn identity(path: &Path) -> Result<Identity> {
    Ok(identity::read(path, &fs::metadata(path)?)?.0)
}

/// Resolve missing leaf names through their deepest existing directory. Missing
/// tails containing '..' are rejected instead of guessing across an unresolved link.
pub(super) fn locator(path: &Path) -> Result<PathBuf> {
    let absolute = std::path::absolute(path)?;
    for ancestor in absolute.ancestors() {
        match fs::canonicalize(ancestor) {
            Ok(base) => {
                let tail = absolute.strip_prefix(ancestor)?;
                require(tail.components().all(|part| matches!(part, Component::Normal(_))),
                    FoldExportErrorKind::InvalidRequest, "Unresolved output/source parent components")?;
                return Ok(if tail.as_os_str().is_empty() { base } else { base.join(tail) });
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                match fs::symlink_metadata(ancestor) {
                    Ok(metadata) => require(!metadata.file_type().is_symlink(),
                        FoldExportErrorKind::ProtectedPath, "Path contains a dangling symbolic link")?,
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                    Err(error) => return Err(error.into()),
                }
            }
            Err(error) => return Err(error.into()),
        }
    }
    Err(std::io::Error::new(std::io::ErrorKind::NotFound, "No existing path ancestor").into())
}

pub(super) fn absolute_source(root: &Path, path: &str) -> Result<PathBuf> {
    let path = Path::new(path);
    let path = if let Ok(suffix) = path.strip_prefix("~") {
        dirs::home_dir().context("Cannot resolve the document's home directory")?.join(suffix)
    } else {
        path.to_owned()
    };
    Ok(if path.is_absolute() { path } else { root.join(path) })
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Stamp {
    canonical: PathBuf,
    identity: Identity,
    changed: i128,
    length: u64,
    modified: SystemTime,
}

impl Stamp {
    fn read(path: &Path) -> Result<Self> {
        let canonical = fs::canonicalize(path)?;
        let metadata = fs::metadata(&canonical)?;
        require(metadata.is_file(), FoldExportErrorKind::Unavailable, "PDF source is not a regular file")?;
        let (identity, changed) = identity::read(&canonical, &metadata)?;
        Ok(Self { canonical, identity, changed, length: metadata.len(), modified: metadata.modified()? })
    }
}

#[derive(Default)]
pub(super) struct SourceFiles(Vec<(PathBuf, Stamp)>);

impl SourceFiles {
    pub(super) fn remember(&mut self, path: &Path) -> Result<()> {
        if self.0.iter().any(|(stored, _)| stored == path) { return Ok(()); }
        self.0.push((path.to_owned(), Stamp::read(path)?));
        Ok(())
    }

    pub(super) fn verify(&self, work: &PdfExportWork) -> Result<()> {
        for (path, previous) in &self.0 {
            work.check()?;
            let unchanged = Stamp::read(path).is_ok_and(|current| current == *previous);
            require(unchanged, FoldExportErrorKind::Conflict,
                format!("PDF or attachment changed; retry export: {}", path.display()))?;
        }
        Ok(())
    }
}

pub(super) fn copy_file(source: &Path, target: &Path, work: &PdfExportWork) -> Result<u64> {
    let mut input = fs::File::open(source).with_context(|| format!("read {}", source.display()))?;
    let mut output = fs::File::create(target).with_context(|| format!("write {}", target.display()))?;
    copy(&mut input, &mut output, work)
}

pub(super) fn copy(input: &mut impl Read, output: &mut impl Write, work: &PdfExportWork) -> Result<u64> {
    work.copy(input, output)
}
