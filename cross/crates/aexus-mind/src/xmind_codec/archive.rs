//! Bounded ZIP transport shared by the in-memory and seekable file APIs.

use super::legacy::{decode_legacy_xml, read_styles};
use super::modern::{decode_sheet, encode_sheet};
use crate::model::Workbook;
use anyhow::{anyhow, ensure, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::io::{Read, Seek, Write};
use zip::write::SimpleFileOptions;
use zip::{ZipArchive, ZipWriter};

const MAX_ENTRY_BYTES: u64 = 128 * 1024 * 1024;
pub(super) const MAX_WORKBOOK_BYTES: u64 = 512 * 1024 * 1024;
const MAX_ENTRY_COUNT: usize = 16_384;
const RESOURCE_COPY_BUFFER_BYTES: usize = 8 * 1024;
const CONTENT_JSON: &str = "content.json";
const CONTENT_XML: &str = "content.xml";
const METADATA_JSON: &str = "metadata.json";
const MANIFEST_JSON: &str = "manifest.json";

fn validate_name(name: &str) -> Result<()> {
    ensure!(
        !name.is_empty()
            && !name.contains(['\\', '\0'])
            && !name
                .split('/')
                .any(|part| part.is_empty() || matches!(part, "." | ".."))
            && name.as_bytes().get(1) != Some(&b':'),
        "invalid archive entry {name:?}"
    );
    Ok(())
}

fn read_entry(entry: impl Read, total: &mut u64) -> Result<Vec<u8>> {
    let limit = MAX_ENTRY_BYTES.min(MAX_WORKBOOK_BYTES - *total);
    let mut data = Vec::new();
    entry.take(limit + 1).read_to_end(&mut data)?;
    ensure!(
        data.len() as u64 <= limit,
        "expanded XMind archive exceeds size limit"
    );
    *total += data.len() as u64;
    Ok(data)
}

pub(super) fn read<R: Read + Seek>(reader: R) -> Result<Workbook> {
    let mut archive = ZipArchive::new(reader).context("open XMind workbook")?;
    ensure!(
        archive.len() <= MAX_ENTRY_COUNT,
        "too many XMind archive entries"
    );
    let mut names = HashSet::new();
    let mut declared = 0u64;
    for i in 0..archive.len() {
        let entry = archive.by_index(i)?;
        validate_name(entry.name().trim_end_matches('/'))?;
        ensure!(
            names.insert(entry.name().to_owned()),
            "duplicate ZIP entry {}",
            entry.name()
        );
        ensure!(
            entry.size() <= MAX_ENTRY_BYTES,
            "XMind entry {} too large",
            entry.name()
        );
        declared = declared
            .checked_add(entry.size())
            .ok_or_else(|| anyhow!("invalid archive size"))?;
        ensure!(
            declared <= MAX_WORKBOOK_BYTES,
            "expanded XMind archive exceeds size limit"
        );
    }

    let modern = names.contains(CONTENT_JSON);
    let main_name = if modern { CONTENT_JSON } else { CONTENT_XML };
    let mut total = 0u64;
    let content = read_entry(
        archive.by_name(main_name).context("missing XMind content")?,
        &mut total,
    )?;
    let mut book = if modern {
        let sheets: Vec<Value> =
            serde_json::from_slice(&content).context("invalid content.json")?;
        ensure!(!sheets.is_empty(), "XMind workbook contains no sheets");
        Workbook::new(sheets.iter().map(decode_sheet).collect::<Result<_>>()?)
    } else {
        let styles = if names.contains("styles.xml") {
            let data = read_entry(archive.by_name("styles.xml")?, &mut total)?;
            let definitions = read_styles(&data);
            Some((data, definitions))
        } else {
            None
        };
        let empty = HashMap::new();
        let table = styles.as_ref().map(|(_, defs)| defs).unwrap_or(&empty);
        let mut book = decode_legacy_xml(
            std::str::from_utf8(&content).context("content.xml encoding")?,
            table,
        )?;
        if let Some((data, _)) = styles {
            book.resources.insert("styles.xml".into(), STANDARD.encode(data));
        }
        let mut name = "aexus-legacy/content.xml".to_owned();
        while names.contains(&name) {
            name = format!("aexus-legacy/{name}");
        }
        book.resources.insert(name, STANDARD.encode(&content));
        book
    };
    drop(content);

    // Encode attachments one at a time; never retain a second expanded package.
    for i in 0..archive.len() {
        let entry = archive.by_index(i)?;
        if entry.is_dir()
            || entry.name() == main_name
            || (!modern && entry.name() == "styles.xml")
        {
            continue;
        }
        let name = entry.name().to_owned();
        let data = read_entry(entry, &mut total)?;
        match name.as_str() {
            METADATA_JSON => book.metadata = serde_json::from_slice(&data)?,
            MANIFEST_JSON => book.manifest = serde_json::from_slice(&data)?,
            _ => {
                book.resources.insert(name, STANDARD.encode(data));
            }
        }
    }
    Ok(book)
}

pub(super) fn write<W: Write + Seek>(workbook: &Workbook, output: W) -> Result<W> {
    ensure!(!workbook.sheets.is_empty(), "workbook contains no sheets");
    let sheets = workbook.sheets.iter().map(encode_sheet).collect::<Result<Vec<_>>>()?;
    let mut metadata = json!(workbook.metadata);
    let ids: Vec<_> = workbook
        .sheets
        .iter()
        .map(|sheet| sheet.foreign_id.as_deref().unwrap_or(&sheet.id))
        .collect();
    if !metadata["activeSheetId"]
        .as_str()
        .is_some_and(|id| ids.contains(&id))
    {
        metadata["activeSheetId"] = json!(ids[0]);
    }
    if metadata.get("creator").is_none() {
        metadata["creator"] = json!({"name": "Aexus Reader"});
    }
    let mut manifest = json!(workbook.manifest);
    if !manifest["file-entries"].is_object() {
        manifest["file-entries"] = json!({});
    }

    for (name, encoded) in &workbook.resources {
        ensure!(
            !matches!(name.as_str(), CONTENT_JSON | METADATA_JSON | MANIFEST_JSON),
            "reserved archive entry {name}"
        );
        validate_name(name)?;
        ensure!(
            encoded.len() as u64 <= MAX_ENTRY_BYTES.div_ceil(3) * 4,
            "resource {name} too large"
        );
    }

    let mut entries = BTreeMap::new();
    entries.insert(CONTENT_JSON.to_owned(), serde_json::to_vec(&sheets)?);
    entries.insert(METADATA_JSON.to_owned(), serde_json::to_vec(&metadata)?);
    for name in entries.keys().chain(workbook.resources.keys()) {
        if manifest["file-entries"].get(name).is_none() {
            manifest["file-entries"][name] = json!({});
        }
    }
    entries.insert(MANIFEST_JSON.to_owned(), serde_json::to_vec(&manifest)?);
    ensure!(
        entries.len() + workbook.resources.len() <= MAX_ENTRY_COUNT,
        "too many XMind archive entries"
    );

    let mut zip = ZipWriter::new(output);
    let options = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
    let mut total = 0u64;
    for (name, data) in entries {
        ensure!(
            data.len() as u64 <= MAX_ENTRY_BYTES,
            "XMind entry {name} too large"
        );
        total += data.len() as u64;
        ensure!(
            total <= MAX_WORKBOOK_BYTES,
            "expanded XMind archive exceeds size limit"
        );
        zip.start_file(name, options).map_err(output_error)?;
        zip.write_all(&data)?;
    }

    let mut resources: Vec<_> = workbook.resources.iter().collect();
    resources.sort_unstable_by_key(|(name, _)| *name);
    for (name, encoded) in resources {
        zip.start_file(name.as_str(), options).map_err(output_error)?;
        let limit = MAX_ENTRY_BYTES.min(MAX_WORKBOOK_BYTES - total);
        let size = write_resource(&mut zip, name, encoded, limit)?;
        ensure!(size <= limit, "expanded XMind archive exceeds size limit");
        total += size;
    }
    zip.finish().map_err(output_error)
}

/// Keep actual output I/O failures as io::Error so callers retain their existing
/// error classification even when ZIP header/finalization code encounters them.
fn output_error(error: zip::result::ZipError) -> anyhow::Error {
    match error {
        zip::result::ZipError::Io(error) => error.into(),
        error => error.into(),
    }
}

fn write_resource(
    output: &mut impl Write,
    name: &str,
    encoded: &str,
    limit: u64,
) -> Result<u64> {
    let mut reader = base64::read::DecoderReader::new(encoded.as_bytes(), &STANDARD)
        .take(limit + 1);
    let mut buffer = [0; RESOURCE_COPY_BUFFER_BYTES];
    let mut size = 0u64;
    loop {
        // Separate decoding from writing: disk errors must not be reported as
        // corrupt attachment data.
        let count = reader
            .read(&mut buffer)
            .with_context(|| format!("decode resource {name}"))?;
        if count == 0 {
            return Ok(size);
        }
        output.write_all(&buffer[..count])?;
        size += count as u64;
    }
}
