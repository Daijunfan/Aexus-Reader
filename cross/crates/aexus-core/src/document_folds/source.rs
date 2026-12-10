use anyhow::{Context, Result};
use serde::Serialize;
use serde_json::{Map, Value};
use std::path::{Path, PathBuf};

/// Sort object keys recursively without converting integer values through f64.
pub(super) fn canonical_json(value: &Value) -> Result<String> {
    fn ordered(value: &Value) -> Value {
        match value {
            Value::Object(object) => {
                let mut entries: Vec<_> = object.iter().collect();
                entries.sort_unstable_by_key(|(key, _)| *key);
                Value::Object(entries.into_iter()
                    .map(|(key, value)| (key.clone(), ordered(value)))
                    .collect::<Map<_, _>>())
            }
            Value::Array(values) => Value::Array(values.iter().map(ordered).collect()),
            value => value.clone(),
        }
    }
    Ok(serde_json::to_string(&ordered(value))?)
}

#[derive(Serialize)]
#[serde(tag = "state", rename_all = "camelCase")]
enum FileStamp {
    Missing { path: PathBuf },
    Present {
        path: PathBuf,
        canonical: Option<PathBuf>,
        size: u64,
        modified: String,
        #[serde(rename = "isFile")]
        is_file: bool,
        #[cfg(unix)]
        device: u64,
        #[cfg(unix)]
        inode: u64,
    },
}

fn input_path(storage_root: &Path, stored: &str) -> Result<PathBuf> {
    let stored = Path::new(stored);
    let path = if let Ok(suffix) = stored.strip_prefix("~") {
        dirs::home_dir().context("cannot resolve the document's home directory")?.join(suffix)
    } else {
        stored.to_owned()
    };
    Ok(if path.is_absolute() { path } else { storage_root.join(path) })
}

/// Only metadata is read; no PDF parser, renderer or database lock is involved.
pub(super) fn file_stamp(storage_root: &Path, stored: &str) -> Result<(String, bool)> {
    let path = input_path(storage_root, stored)?;
    let stamp = match std::fs::metadata(&path) {
        Ok(metadata) => {
            let modified = match metadata.modified()?.duration_since(std::time::UNIX_EPOCH) {
                Ok(value) => format!("+{}:{:09}", value.as_secs(), value.subsec_nanos()),
                Err(error) => {
                    let value = error.duration();
                    format!("-{}:{:09}", value.as_secs(), value.subsec_nanos())
                }
            };
            #[cfg(unix)]
            use std::os::unix::fs::MetadataExt;
            FileStamp::Present {
                canonical: path.canonicalize().ok(),
                path,
                size: metadata.len(),
                modified,
                is_file: metadata.is_file(),
                #[cfg(unix)]
                device: metadata.dev(),
                #[cfg(unix)]
                inode: metadata.ino(),
            }
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => FileStamp::Missing { path },
        Err(error) => return Err(error.into()),
    };
    let available = !matches!(&stamp, FileStamp::Present { is_file: false, .. });
    Ok((canonical_json(&serde_json::to_value(stamp)?)?, available))
}
