//! Destination checks, optimistic replacement, and atomic CLI publication.

use super::extension;
use aexus_mind::{write_xmind_bytes, write_xmind_to, Workbook};
use anyhow::Result;
use std::fs::File;
use std::io::{BufWriter, Write};
use std::path::Path;
use tempfile::NamedTempFile;

/// A replacement of a previously opened XMind file uses the same revision and
/// OS-level lock as a save from a desktop window. New files publish without clobbering.
pub(super) enum OutputTarget {
    New,
    Replace,
    ExistingWorkbook(String),
}

impl OutputTarget {
    pub(super) fn prepare(path: &Path, force: bool) -> Result<Self> {
        if !path.try_exists()? {
            return Ok(Self::New);
        }
        anyhow::ensure!(
            force,
            "{} exists; pass --force to replace it",
            path.display()
        );
        if matches!(extension(path).as_str(), "xmind" | "json") {
            let (_, revision) = aexus_core::exporters::open_workbook_file(path)?;
            return Ok(Self::ExistingWorkbook(revision));
        }
        Ok(Self::Replace)
    }

    pub(super) fn write(self, path: &Path, bytes: &[u8]) -> Result<()> {
        match self {
            Self::New => atomic_write(path, bytes, false),
            Self::Replace => atomic_write(path, bytes, true),
            Self::ExistingWorkbook(revision) => {
                let book = if extension(path) == "json" {
                    aexus_core::exporters::decode_workbook_json(bytes)?
                } else {
                    aexus_mind::read_xmind_bytes(bytes)?
                };
                aexus_core::exporters::save_workbook_file(path, &book, &revision)?;
                Ok(())
            }
        }
    }

    pub(super) fn write_xmind(self, path: &Path, book: &Workbook) -> Result<()> {
        match self {
            Self::New => atomic_write_xmind(path, book, false),
            Self::Replace => atomic_write_xmind(path, book, true),
            // Preserve the byte codec's normalization, destination-suffix decoding,
            // and core's revision/permission/lock contract for existing workbooks.
            target @ Self::ExistingWorkbook(_) => target.write(path, &write_xmind_bytes(book)?),
        }
    }
}

pub(super) fn atomic_write(path: &Path, bytes: &[u8], replace: bool) -> Result<()> {
    atomic_write_with(path, replace, |file| {
        file.write_all(bytes)?;
        Ok(())
    })
}

fn atomic_write_xmind(path: &Path, book: &Workbook, replace: bool) -> Result<()> {
    atomic_write_with(path, replace, |file| {
        let mut output = write_xmind_to(book, BufWriter::new(file))?;
        // ZIP completion may leave buffered bytes; propagate the flush error
        // before the publisher synchronizes and exposes the temporary file.
        output.flush()?;
        Ok(())
    })
}

fn atomic_write_with(
    path: &Path,
    replace: bool,
    write: impl FnOnce(&mut File) -> Result<()>,
) -> Result<()> {
    let dir = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let mut tmp = NamedTempFile::new_in(dir)?;
    write(tmp.as_file_mut())?;
    tmp.as_file_mut().flush()?;
    tmp.as_file().sync_all()?;
    if replace {
        tmp.persist(path)?;
    } else {
        tmp.persist_noclobber(path)?;
    }
    Ok(())
}

#[cfg(test)]
#[path = "output_tests.rs"]
mod tests;
