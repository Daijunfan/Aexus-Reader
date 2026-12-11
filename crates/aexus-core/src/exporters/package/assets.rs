//! Collect source assets without retaining file contents in memory.

use super::manifest::{digest_file, hash, valid_name};
use anyhow::{anyhow, ensure, Result};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Path, PathBuf};

pub(super) struct Assets {
    pub(super) members: BTreeMap<String, (PathBuf, String)>,
    pub(super) directories: BTreeMap<String, Vec<String>>,
    pub(super) protected: BTreeSet<PathBuf>,
}
impl Assets {
    pub(super) fn add(&mut self, path: &Path, role: &str, document: bool) -> Result<String> {
        ensure!(
            !fs::symlink_metadata(path)?.file_type().is_symlink(),
            "学习包源文件不能是符号链接 {}",
            path.display()
        );
        let actual = fs::canonicalize(path)?;
        self.protected.insert(actual.clone());
        let basename = path
            .file_name()
            .and_then(|s| s.to_str())
            .ok_or_else(|| anyhow!("文件名无效"))?;
        let safe: String = basename
            .chars()
            .map(|c| {
                if c.is_control() || "<>:\"/\\|?*".contains(c) {
                    '_'
                } else {
                    c
                }
            })
            .collect();
        let prefix = if document { "Documents" } else { "Media" };
        let digest = if actual.is_dir() {
            hash(actual.to_string_lossy().as_bytes())
        } else {
            digest_file(&actual)?
        };
        let relative = format!("{prefix}/{}_{role}_{safe}", &digest[..24]);
        ensure!(valid_name(&relative), "不可跨平台携带的文件名 {relative}");
        if actual.is_dir() {
            let mut files = Vec::new();
            for item in walkdir::WalkDir::new(&actual).min_depth(1) {
                let item = item?;
                ensure!(!item.file_type().is_symlink(), "文档目录含有符号链接");
                if item.file_type().is_dir() {
                    continue;
                }
                ensure!(item.file_type().is_file(), "不支持的源文件类型");
                let tail = item
                    .path()
                    .strip_prefix(&actual)?
                    .to_str()
                    .ok_or_else(|| anyhow!("文件名不是 UTF-8"))?
                    .replace(std::path::MAIN_SEPARATOR, "/");
                let name = format!("{relative}/{tail}");
                ensure!(valid_name(&name), "无效的文档成员名");
                self.members.insert(
                    name.clone(),
                    (item.path().into(), digest_file(item.path())?),
                );
                files.push(name);
            }
            files.sort();
            self.directories.insert(relative.clone(), files);
        } else {
            self.members.insert(relative.clone(), (actual, digest));
        }
        Ok(relative)
    }
}
