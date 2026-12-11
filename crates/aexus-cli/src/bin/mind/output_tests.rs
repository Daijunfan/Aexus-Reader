use super::OutputTarget;
use aexus_mind::{read_xmind_bytes, read_xmind_file, write_xmind_bytes, Sheet, Workbook};
use anyhow::Result;
use serde_json::json;
use std::fs;

fn workbook(title: &str) -> Workbook {
    let mut book = Workbook::single_sheet(Sheet::blank_mind_map("Output", title));
    book.resources.insert(
        "resources/附件.bin".into(),
        aexus_mind::encode_resource(&[0, 1, 127, 128, 255]),
    );
    book.metadata.insert("vendor".into(), json!({"keep": true}));
    book
}

#[test]
fn streamed_file_matches_byte_codec_with_resources() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("阅读.xmind");
    let book = workbook("Streamed");
    let expected = read_xmind_bytes(&write_xmind_bytes(&book)?)?;

    OutputTarget::prepare(&path, false)?.write_xmind(&path, &book)?;

    assert_eq!(read_xmind_file(&path)?, expected);
    assert_eq!(fs::read_dir(dir.path())?.count(), 1);
    Ok(())
}

#[test]
fn new_output_cannot_clobber_a_file_created_after_preflight() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("race.xmind");
    let target = OutputTarget::prepare(&path, false)?;
    fs::write(&path, b"another writer won")?;

    assert!(target.write_xmind(&path, &workbook("Ours")).is_err());

    assert_eq!(fs::read(&path)?, b"another writer won");
    assert_eq!(fs::read_dir(dir.path())?.count(), 1);
    Ok(())
}

#[test]
fn failed_stream_preserves_replacement_and_removes_partial_file() -> Result<()> {
    let dir = tempfile::tempdir()?;
    // Non-workbook suffixes retain the CLI's ordinary --force replacement policy.
    let path = dir.path().join("export.bin");
    fs::write(&path, b"last saved output")?;
    let target = OutputTarget::prepare(&path, true)?;
    let mut book = workbook("Invalid resource");
    book.resources.insert("resources/broken.bin".into(), "%%%".into());

    let error = target.write_xmind(&path, &book).expect_err("invalid base64 must fail");

    assert!(error.to_string().contains("decode resource resources/broken.bin"));
    assert_eq!(fs::read(&path)?, b"last saved output");
    assert_eq!(fs::read_dir(dir.path())?.count(), 1);
    Ok(())
}

#[test]
fn replacing_a_workbook_still_rejects_a_stale_revision() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("shared.xmind");
    let original = workbook("Original");
    OutputTarget::prepare(&path, false)?.write_xmind(&path, &original)?;
    let stale = OutputTarget::prepare(&path, true)?;
    let (_, revision) = aexus_core::exporters::open_workbook_file(&path)?;
    let mut external = original.clone();
    external.sheets[0].root.title = "External edit".into();
    aexus_core::exporters::save_workbook_file(&path, &external, &revision)?;
    let saved = fs::read(&path)?;

    let error = stale
        .write_xmind(&path, &workbook("Stale edit"))
        .expect_err("a concurrent edit must remain protected");

    assert_eq!(error.to_string(), "revision conflict: 其他窗口或应用已修改此文件");
    assert_eq!(fs::read(&path)?, saved);
    Ok(())
}

#[test]
fn xmind_output_keeps_existing_json_destination_decoding() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("existing.json");
    let book = workbook("JSON destination");
    let saved = aexus_core::exporters::encode_workbook_json(&book)?;
    fs::write(&path, &saved)?;
    let target = OutputTarget::prepare(&path, true)?;

    let error = target
        .write_xmind(&path, &book)
        .expect_err("an XMind archive is not workbook JSON");

    assert_eq!(error.to_string(), "invalid workbook JSON");
    assert!(error.downcast_ref::<serde_json::Error>().is_some());
    assert_eq!(fs::read(&path)?, saved);
    Ok(())
}
