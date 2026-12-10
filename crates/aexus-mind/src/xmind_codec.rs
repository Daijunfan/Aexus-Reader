//! XMind file and byte entry points backed by one bounded ZIP codec.

mod archive;
mod legacy;
mod modern;
mod structures;

use crate::model::Workbook;
use anyhow::{ensure, Context, Result};
use std::cell::Cell;
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufReader, BufWriter, Cursor, Seek, SeekFrom, Write};
use std::path::Path;
use uuid::Uuid;

/// Track failures at the file output boundary so resource-decoding errors keep
/// their original context while real disk failures retain the save-path context.
struct FileOutput<'a> {
    writer: BufWriter<File>,
    failed: &'a Cell<bool>,
}

impl FileOutput<'_> {
    fn record<T>(&self, result: io::Result<T>) -> io::Result<T> {
        if result.is_err() {
            self.failed.set(true);
        }
        result
    }
}

impl Write for FileOutput<'_> {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        let result = self.writer.write(bytes);
        self.record(result)
    }

    fn flush(&mut self) -> io::Result<()> {
        let result = self.writer.flush();
        self.record(result)
    }
}

impl Seek for FileOutput<'_> {
    fn seek(&mut self, position: SeekFrom) -> io::Result<u64> {
        let result = self.writer.seek(position);
        self.record(result)
    }
}

pub fn read_xmind_file(path: &Path) -> Result<Workbook> {
    let file = fs::File::open(path).with_context(|| format!("open {}", path.display()))?;
    ensure!(
        file.metadata()?.len() <= archive::MAX_WORKBOOK_BYTES,
        "XMind archive exceeds size limit"
    );
    archive::read(BufReader::new(file))
}

pub fn read_xmind_bytes(bytes: &[u8]) -> Result<Workbook> {
    ensure!(
        bytes.len() as u64 <= archive::MAX_WORKBOOK_BYTES,
        "XMind archive exceeds size limit"
    );
    archive::read(Cursor::new(bytes))
}

pub fn write_xmind_file(workbook: &Workbook, path: &Path) -> Result<()> {
    // Keep the last saved workbook intact until its complete replacement is
    // flushed and closed. All archive errors drop the temporary file handle
    // before cleanup, including on Windows.
    let temp = path.with_file_name(format!(".aexus-{}.tmp", Uuid::new_v4()));
    let file = OpenOptions::new().write(true).create_new(true).open(&temp)?;
    let output_failed = Cell::new(false);
    let output = FileOutput {
        writer: BufWriter::new(file),
        failed: &output_failed,
    };
    let result = write_xmind_to(workbook, output).map_err(|error| {
        if output_failed.get() {
            error.context(format!("save {}", path.display()))
        } else {
            error
        }
    }).and_then(|mut output| {
        (|| -> std::io::Result<()> {
            output.flush()?;
            output.writer.get_ref().sync_all()?;
            drop(output);
            fs::rename(&temp, path)
        })()
        .with_context(|| format!("save {}", path.display()))
    });
    if result.is_err() {
        let _ = fs::remove_file(&temp);
    }
    result
}

/// Encode a workbook into a seekable destination without retaining the complete
/// compressed archive. The caller owns flushing, durability, and publication.
pub fn write_xmind_to<W: Write + Seek>(workbook: &Workbook, output: W) -> Result<W> {
    archive::write(workbook, output)
}

pub fn write_xmind_bytes(workbook: &Workbook) -> Result<Vec<u8>> {
    Ok(write_xmind_to(workbook, Cursor::new(Vec::new()))?.into_inner())
}

#[cfg(test)]
mod tests;
