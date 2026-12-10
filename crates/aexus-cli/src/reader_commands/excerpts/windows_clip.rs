use anyhow::{Context, Result};
use std::fs;
use std::io;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

pub(super) const CREATE_NO_WINDOW: u32 = 0x0800_0000;
const REMUXER: &[u8] = include_bytes!("mov-remux/ffmpeg-mov.exe");

pub(super) fn export(
    source: &Path,
    output: &Path,
    format: &str,
    start_ms: i64,
    end_ms: i64,
) -> Result<(&'static str, io::Result<Output>)> {
    let powershell = PathBuf::from(
        std::env::var_os("SystemRoot").context("missing Windows system directory")?,
    )
    .join("System32/WindowsPowerShell/v1.0/powershell.exe");
    let source = source.canonicalize()?;
    let transcode = |destination: &Path, format: &str| -> io::Result<Output> {
        Command::new(&powershell)
            .creation_flags(CREATE_NO_WINDOW)
            .args([
                "-NoLogo",
                "-NoProfile",
                "-NonInteractive",
                "-Command",
                include_str!("windows_transcode.ps1"),
            ])
            .env("AEXUS_CLIP_SOURCE", &source)
            .env("AEXUS_CLIP_OUTPUT", destination.canonicalize()?)
            .env("AEXUS_CLIP_FORMAT", format)
            .env("AEXUS_CLIP_START_MS", start_ms.to_string())
            .env("AEXUS_CLIP_STOP_MS", end_ms.to_string())
            .output()
    };
    let encoder = "Windows Media Transcoder";
    if format != "mov" {
        return Ok((encoder, transcode(output, format)));
    }

    // WinRT writes an MPEG-4 container even when given a .mov extension.
    let private = tempfile::Builder::new().prefix("aexus-mov-").tempdir()?;
    let mp4 = private.path().join("clip.mp4");
    fs::File::create(&mp4)?;
    let encoded = transcode(&mp4, "mp4");
    if !encoded.as_ref().is_ok_and(|result| result.status.success()) {
        return Ok((encoder, encoded));
    }

    let remuxer = private.path().join("ffmpeg-mov.exe");
    fs::write(&remuxer, REMUXER)?;
    let remuxed = Command::new(remuxer)
        .creation_flags(CREATE_NO_WINDOW)
        .args(["-nostdin", "-hide_banner", "-v", "error", "-i"])
        .arg(mp4)
        .args(["-map", "0", "-c", "copy", "-f", "mov", "-y"])
        .arg(output)
        .output();
    Ok(("MOV remuxer", remuxed))
}
