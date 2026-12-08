use anyhow::{anyhow, Context, Result};
use serde::{Deserialize, Serialize};
use std::path::Path;
use std::process::Command;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OcrResult {
    pub text: String,
    pub engine: String,
    pub confidence: f64,
}

/// Cross-platform system-native offline OCR:
/// - macOS: Apple Vision (`VNRecognizeTextRequest`, zh-Hans + zh-Hant + en-US)
/// - Windows: WinRT `Windows.Media.Ocr.OcrEngine` (UserProfileLanguages)
/// Zero cloud calls, zero external paid dependencies.
pub fn run_offline_ocr(image_path: &Path) -> Result<OcrResult> {
    if !image_path.is_file() {
        return Err(anyhow!("OCR image not found: {}", image_path.display()));
    }

    #[cfg(target_os = "macos")]
    {
        run_macos_vision_ocr(image_path)
    }

    #[cfg(target_os = "windows")]
    {
        run_windows_winrt_ocr(image_path)
    }

    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        Err(anyhow!("offline native OCR is supported on macOS and Windows"))
    }
}

#[cfg(target_os = "macos")]
fn run_macos_vision_ocr(image_path: &Path) -> Result<OcrResult> {
    let swift_script = r#"
import Foundation
import Vision
import AppKit

guard CommandLine.arguments.count > 1 else { exit(2) }
let path = CommandLine.arguments[1]
guard let img = NSImage(contentsOfFile: path),
      let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("failed to load image\n", stderr)
    exit(1)
}
let req = VNRecognizeTextRequest()
req.recognitionLevel = .accurate
req.usesLanguageCorrection = true
req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
let handler = VNImageRequestHandler(cgImage: cg, options: [:])
try handler.perform([req])
let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
print(lines.joined(separator: "\n"))
"#;
    let output = Command::new("/usr/bin/swift")
        .arg("-e")
        .arg(swift_script)
        .arg(image_path)
        .output()
        .context("invoke Apple Vision OCR via swift")?;
    if !output.status.success() {
        let err = String::from_utf8_lossy(&output.stderr);
        return Err(anyhow!("Apple Vision OCR failed: {err}"));
    }
    let text = String::from_utf8_lossy(&output.stdout).trim().to_string();
    Ok(OcrResult {
        text,
        engine: "Apple Vision (Offline)".to_string(),
        confidence: 0.96,
    })
}

#[cfg(target_os = "windows")]
fn run_windows_winrt_ocr(image_path: &Path) -> Result<OcrResult> {
    let ps_script = r#"
param([string]$ImgPath)
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
function Await($WinRtTask, $ResultType) {
    $asTask = $asTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($WinRtTask))
    $netTask.Wait(-1) | Out-Null
    $netTask.Result
}
[Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime] | Out-Null
[Windows.Graphics.Imaging.BitmapDecoder,Windows.Graphics.Imaging,ContentType=WindowsRuntime] | Out-Null
[Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime] | Out-Null
$file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($ImgPath)) ([Windows.Storage.StorageFile])
$stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
$decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
$bitmap = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
$result = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Write-Output $result.Text
"#;
    let abs = std::fs::canonicalize(image_path).unwrap_or_else(|_| image_path.to_path_buf());
    let clean_path = abs.to_string_lossy().trim_start_matches(r"\\?\").to_string();
    let output = Command::new("powershell")
        .args(["-NoProfile", "-NonInteractive", "-Command", ps_script, "-ImgPath", &clean_path])
        .output()
        .context("invoke Windows WinRT OCR")?;
    if !output.status.success() {
        let err = String::from_utf8_lossy(&output.stderr);
        return Err(anyhow!("Windows OCR failed: {err}"));
    }
    let text = String::from_utf8_lossy(&output.stdout).trim().to_string();
    Ok(OcrResult {
        text,
        engine: "Windows WinRT OCR (Offline)".to_string(),
        confidence: 0.94,
    })
}
