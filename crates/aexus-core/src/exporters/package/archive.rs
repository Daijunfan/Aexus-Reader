//! Bounded package archive I/O and path validation.

use super::manifest::valid_name;
use anyhow::{ensure, Context, Result};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use std::fs::{self, File};
use std::io::{self, Read, Seek, Write};
use std::path::Path;
use zip::{write::SimpleFileOptions, ZipArchive, ZipWriter};

pub(super) const COPY_BUFFER_BYTES: usize = 128 * 1024;
const MAX_JSON_MEMBER_BYTES: u64 = 256 * 1024 * 1024;

pub(super) fn options() -> SimpleFileOptions {
    SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated)
}
pub(super) fn read_zip_json(zip: &mut ZipArchive<File>, name: &str) -> Result<(Value, Vec<u8>)> {
    let f = zip.by_name(name)?;
    ensure!(f.size() <= MAX_JSON_MEMBER_BYTES, "学习包 JSON 成员过大 {name}");
    let mut bytes = Vec::new();
    f.take(MAX_JSON_MEMBER_BYTES + 1).read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() as u64 <= MAX_JSON_MEMBER_BYTES,
        "学习包 JSON 成员过大 {name}"
    );
    Ok((serde_json::from_slice(&bytes)?, bytes))
}

pub(super) fn archive_names(zip: &mut ZipArchive<File>) -> Result<BTreeSet<String>> {
    let mut names = BTreeSet::new();
    let mut folded = BTreeSet::new();
    for i in 0..zip.len() {
        let f = zip.by_index(i)?;
        let name = f.name().trim_end_matches('/');
        ensure!(
            valid_name(name) && folded.insert(name.to_lowercase()),
            "学习包存在无效或重复的成员 {name}"
        );
        if let Some(mode) = f.unix_mode() {
            ensure!(
                matches!(mode & 0o170000, 0 | 0o100000 | 0o040000),
                "不支持学习包中的链接或设备"
            );
        }
        if !f.is_dir() {
            names.insert(name.to_owned());
        }
    }
    Ok(names)
}
pub(super) fn directory_archive(path: &Path) -> Result<tempfile::NamedTempFile> {
    ensure!(fs::symlink_metadata(path)?.is_dir(), "学习包目录无效");
    let mut temp = tempfile::NamedTempFile::new()?;
    let mut writer = ZipWriter::new(temp.as_file_mut());
    for entry in walkdir::WalkDir::new(path).min_depth(1) {
        let entry = entry?;
        ensure!(!entry.file_type().is_symlink(), "学习包目录包含符号链接");
        if entry.file_type().is_dir() {
            continue;
        }
        ensure!(entry.file_type().is_file(), "学习包包含非常规文件");
        if entry.file_name() == ".DS_Store" {
            continue;
        }
        let name = entry
            .path()
            .strip_prefix(path)?
            .to_str()
            .context("学习包文件名不是 UTF-8")?
            .replace(std::path::MAIN_SEPARATOR, "/");
        ensure!(valid_name(&name), "学习包目录成员不合法");
        writer.start_file(
            name,
            SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored),
        )?;
        io::copy(&mut File::open(entry.path())?, &mut writer)?;
    }
    writer.finish()?;
    Ok(temp)
}

/// Copy a file into an archive and reject changes since its snapshot digest.
pub(super) fn write_verified_file<W: Write + Seek>(
    zip: &mut ZipWriter<W>,
    name: &str,
    path: &Path,
    expected: &str,
) -> Result<()> {
    zip.start_file(name, options())?;
    let mut file = File::open(path)?;
    let mut digest = Sha256::new();
    let mut buffer = vec![0u8; COPY_BUFFER_BYTES];
    loop {
        let count = file.read(&mut buffer)?;
        if count == 0 {
            break;
        }
        digest.update(&buffer[..count]);
        zip.write_all(&buffer[..count])?;
    }
    ensure!(
        hex::encode(digest.finalize()) == expected,
        "导出期间源文件发生变化 {}",
        path.display()
    );
    Ok(())
}
