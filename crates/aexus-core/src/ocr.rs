use anyhow::{ensure, Context, Result};
use serde::{Deserialize, Serialize};
use std::path::Path;
#[cfg(any(target_os = "macos", target_os = "windows"))]
use std::process::{Command, Output};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OcrResult {
    pub text: String,
    pub engine: String,
    /// Mean confidence of recognized lines. -1 when the platform exposes no confidence scores.
    pub confidence: f64,
}

pub fn run_offline_ocr(image_path: &Path) -> Result<OcrResult> {
    run_offline_ocr_with_languages(image_path, &[])
}

pub fn run_offline_ocr_with_languages(
    image_path: &Path,
    languages: &[String],
) -> Result<OcrResult> {
    let mut tags = Vec::new();
    for value in languages {
        let tag = value.trim().replace('_', "-");
        let mut parts = tag.split('-');
        ensure!(
            parts.next().is_some_and(
                |p| (2..=8).contains(&p.len()) && p.bytes().all(|b| b.is_ascii_alphabetic())
            ) && parts.all(|p| !p.is_empty()
                && p.len() <= 8
                && p.bytes().all(|b| b.is_ascii_alphanumeric())),
            "invalid OCR language tag: {value}"
        );
        if !tags.iter().any(|v: &String| v.eq_ignore_ascii_case(&tag)) {
            tags.push(tag);
        }
    }
    ensure!(
        image_path.is_file(),
        "OCR input is missing: {}",
        image_path.display()
    );
    #[cfg(target_os = "macos")]
    {
        macos(image_path, &tags)
    }
    #[cfg(target_os = "windows")]
    {
        windows(image_path, &tags)
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        anyhow::bail!("Offline OCR requires Apple Vision or Windows OCR")
    }
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
fn parse_response(output: Output, engine: &str) -> Result<OcrResult> {
    ensure!(
        output.status.success(),
        "{engine}: {}",
        String::from_utf8_lossy(&output.stderr).trim()
    );
    let response = std::str::from_utf8(&output.stdout)?
        .trim()
        .trim_start_matches('\u{feff}');
    serde_json::from_str(response).with_context(|| format!("invalid {engine} OCR response"))
}

#[cfg(target_os = "macos")]
fn macos(path: &Path, languages: &[String]) -> Result<OcrResult> {
    // The system JavaScript for Automation bridge loads Vision directly. No Swift compiler
    // or command-line developer tools are required in an installed application.
    const SCRIPT: &str = r#"
ObjC.import('Foundation');
ObjC.import('Vision');
function run(argv) {
    const url = $.NSURL.fileURLWithPath($(argv[0]));
    const handler = $.VNImageRequestHandler.alloc.initWithURLOptions(url, $.NSDictionary.dictionary);
    const request = $.VNRecognizeTextRequest.alloc.init;
    request.recognitionLevel = 0;
    request.usesLanguageCorrection = true;
    const requested = JSON.parse(argv[1]);
    const status = Ref();
    const modern = request.respondsToSelector($.NSSelectorFromString('supportedRecognitionLanguagesAndReturnError:'));
    const raw = modern ? request.supportedRecognitionLanguagesAndReturnError(status) :
        $.VNRecognizeTextRequest.supportedRecognitionLanguagesForTextRecognitionLevelRevisionError(request.recognitionLevel,request.revision,status);
    if (!raw) throw Error(status[0] ? ObjC.unwrap(status[0].localizedDescription) : 'Vision language discovery failed');
    const available = ObjC.deepUnwrap(raw);
    function lookup(tag) {
        const key = tag.toLowerCase();
        const aliases = {'zh-cn':'zh-hans','zh-sg':'zh-hans','zh-tw':'zh-hant','zh-mo':'zh-hant','zh-hk':'zh-hant'};
        const candidate = aliases[key] || key;
        return available.find(s => s.toLowerCase() === key) ||
            available.find(s => s.toLowerCase() === candidate) ||
            available.find(s => (!candidate.includes('-') || candidate === 'zh-hans' || candidate === 'zh-hant') &&
                s.toLowerCase().startsWith(candidate+'-'));
    }
    let chosen = [];
    if (requested.length) {
        for (const tag of requested) {
            const match = lookup(tag);
            if (!match) throw Error('Apple Vision does not support '+tag+'. Available: '+available.join(', '));
            if (!chosen.includes(match)) chosen.push(match);
        }
    } else {
        chosen = ['zh-Hans','zh-Hant','en-US'].map(lookup).filter(Boolean);
    }
    if (chosen.length) request.recognitionLanguages = $(chosen);
    const error = Ref();
    if (!handler.performRequestsError($([request]), error)) {
        throw Error(error[0] ? ObjC.unwrap(error[0].localizedDescription) : 'Vision failed to recognize this image');
    }
    const observations = request.results, lines = [];
    let sum = 0;
    for (let i = 0; i < observations.count; i++) {
        const candidates = observations.objectAtIndex(i).topCandidates(1);
        if (candidates.count > 0) {
            const candidate = candidates.objectAtIndex(0);
            lines.push(ObjC.unwrap(candidate.string));
            sum += Number(candidate.confidence);
        }
    }
    return JSON.stringify({text:lines.join('\n'),engine:'Apple Vision',confidence:lines.length ? sum/lines.length : 0});
}
"#;
    let out = Command::new("/usr/bin/osascript")
        .args(["-l", "JavaScript", "-e", SCRIPT])
        .arg(path)
        .arg(serde_json::to_string(languages)?)
        .output()
        .context("start Apple Vision")?;
    parse_response(out, "Apple Vision")
}

#[cfg(target_os = "windows")]
fn windows(path: &Path, languages: &[String]) -> Result<OcrResult> {
    use base64::Engine as _;
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x08000000;
    const SCRIPT: &str = r#"
$ErrorActionPreference='Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1
function AwaitResult($op, [Type]$type) {
    $task = $asTask.MakeGenericMethod($type).Invoke($null,@($op))
    $task.GetAwaiter().GetResult()
}
$null=[Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
$null=[Windows.Storage.Streams.IRandomAccessStream,Windows.Storage.Streams,ContentType=WindowsRuntime]
$null=[Windows.Graphics.Imaging.BitmapDecoder,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
$null=[Windows.Graphics.Imaging.SoftwareBitmap,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
$null=[Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
$path = $env:AEXUS_OCR_INPUT
if ($path.StartsWith('\\?\UNC\')) { $path = '\\' + $path.Substring(8) }
elseif ($path.StartsWith('\\?\')) { $path = $path.Substring(4) }
$file = AwaitResult ([Windows.Storage.StorageFile]::GetFileFromPathAsync($path)) ([Windows.Storage.StorageFile])
$stream = AwaitResult ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
try {
    $decoder = AwaitResult ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $bitmap = AwaitResult ($decoder.GetSoftwareBitmapAsync([Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8, [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied)) ([Windows.Graphics.Imaging.SoftwareBitmap])
    try {
        # Windows PowerShell emits JSON arrays as one pipeline object.
        $requested=ConvertFrom-Json -InputObject $env:AEXUS_OCR_LANGUAGES
        $engines=@()
        $seen=@{}
        if ($requested.Count -eq 0) {
            $engine=[Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
            if ($null -eq $engine) { throw 'No OCR language is installed. Install a language with optical character recognition in Windows Settings.' }
            $engines+=@($engine)
        } else {
            $null=[Windows.Globalization.Language,Windows.Foundation,ContentType=WindowsRuntime]
            $available=@([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)
            foreach ($tag in $requested) {
                $exact=@($available | Where-Object { $_.LanguageTag -eq $tag })
                if ($exact.Count -eq 0) {
                    $lang=[Windows.Globalization.Language]::new($tag)
                    $base=($tag -split '-')[0]
                    $exact=@($available | Where-Object { ($_.LanguageTag -split '-')[0] -eq $base -and
                        (($tag -notmatch '-') -or ($base -eq 'zh' -and $_.Script -eq $lang.Script)) })
                }
                if ($exact.Count -eq 0) { throw ("Windows OCR language {0} is unavailable. Installed: {1}" -f $tag,(($available|ForEach-Object LanguageTag) -join ', ')) }
                $selected=$exact[0]
                if (!$seen.ContainsKey($selected.LanguageTag)) {
                    $engine=[Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($selected)
                    if ($null -eq $engine) { throw "Windows could not initialize OCR language $tag" }
                    $engines+=@($engine);$seen[$selected.LanguageTag]=$true
                }
            }
        }
        if ($bitmap.PixelWidth -gt [Windows.Media.Ocr.OcrEngine]::MaxImageDimension -or $bitmap.PixelHeight -gt [Windows.Media.Ocr.OcrEngine]::MaxImageDimension) {
            throw 'Image region exceeds Windows OCR maximum dimensions.'
        }
        # WinRT exposes one recognizer per language and no confidence. Keep the first
        # chosen engine's layout, allowing another script to fill a region it missed.
        $kept=New-Object System.Collections.ArrayList
        foreach ($engine in $engines) {
            $result=AwaitResult ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
            $scriptName=$engine.RecognizerLanguage.Script
            $scriptPattern=switch ($scriptName) {
                'Hans' {'[\u3400-\u9FFF]'} 'Hant' {'[\u3400-\u9FFF]'}
                'Jpan' {'[\u3040-\u30FF\u3400-\u9FFF]'} 'Kore' {'[\uAC00-\uD7AF]'}
                'Cyrl' {'[\u0400-\u052F]'} 'Arab' {'[\u0600-\u06FF]'}
                'Grek' {'[\u0370-\u03FF]'} 'Hebr' {'[\u0590-\u05FF]'}
                default {''}
            }
            foreach ($line in $result.Lines) {
                $words=@($line.Words)
                if (!$words.Count -or [string]::IsNullOrWhiteSpace($line.Text)) { continue }
                $x=[double]::PositiveInfinity;$y=$x;$right=0.0;$bottom=0.0
                foreach ($word in $words) {
                    $b=$word.BoundingRect
                    $x=[Math]::Min($x,[double]$b.X);$y=[Math]::Min($y,[double]$b.Y)
                    $right=[Math]::Max($right,[double]($b.X+$b.Width));$bottom=[Math]::Max($bottom,[double]($b.Y+$b.Height))
                }
                $area=[Math]::Max(1.0,($right-$x)*($bottom-$y))
                $score=0.0
                if ($scriptPattern) { $score=[regex]::Matches($line.Text,$scriptPattern).Count/[Math]::Max(1,$line.Text.Length) }
                $row=[pscustomobject]@{x=$x;y=$y;r=$right;b=$bottom;area=$area;score=$score;text=$line.Text}
                $oldIndex=-1
                for ($n=0;$n -lt $kept.Count;$n++) {
                    $old=$kept[$n]
                    $w=[Math]::Max(0.0,[Math]::Min($old.r,$right)-[Math]::Max($old.x,$x))
                    $h=[Math]::Max(0.0,[Math]::Min($old.b,$bottom)-[Math]::Max($old.y,$y))
                    if ($w*$h/[Math]::Min($old.area,$area) -gt 0.65) { $oldIndex=$n;break }
                }
                if ($oldIndex -lt 0) { [void]$kept.Add($row) }
                elseif ($score -gt $kept[$oldIndex].score) { $kept[$oldIndex]=$row }
            }
        }
        if ($engines.Count -eq 1) { $lines=@($result.Lines | ForEach-Object { $_.Text }) }
        else { $lines=@($kept | Sort-Object y,x | ForEach-Object { $_.text }) }
        @{text=($lines -join [Environment]::NewLine); engine='Windows OCR'; confidence=-1.0} | ConvertTo-Json -Compress
    } finally { if ($bitmap) { $bitmap.Dispose() } }
} finally { if ($stream) { $stream.Dispose() } }
"#;
    let path = path.canonicalize().context("resolve OCR input path")?;
    let script: Vec<u8> = SCRIPT.encode_utf16().flat_map(u16::to_le_bytes).collect();
    let encoded = base64::engine::general_purpose::STANDARD.encode(script);
    let out = Command::new("powershell.exe")
        .args([
            "-NoLogo",
            "-NoProfile",
            "-NonInteractive",
            "-EncodedCommand",
            &encoded,
        ])
        .env("AEXUS_OCR_INPUT", path)
        .env("AEXUS_OCR_LANGUAGES", serde_json::to_string(languages)?)
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .context("start native Windows OCR")?;
    parse_response(out, "Windows OCR")
}
