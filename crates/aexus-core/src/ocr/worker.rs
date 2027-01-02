use super::{normalize_language_tags, sort_and_join_ocr_lines, OcrOptions, OcrResult, OcrTextLine};
use anyhow::{anyhow, ensure, Context, Result};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

#[cfg(any(target_os = "macos", target_os = "windows"))]
use serde::Deserialize;
#[cfg(any(target_os = "macos", target_os = "windows"))]
use std::io::{BufRead, BufReader, Read, Write};
#[cfg(any(target_os = "macos", target_os = "windows"))]
use std::process::{Child, ChildStderr, ChildStdin, ChildStdout, Command, Stdio};
#[cfg(any(target_os = "macos", target_os = "windows"))]
use std::sync::Mutex;

#[cfg(any(target_os = "macos", target_os = "windows"))]
// macOS JXA forbids manual NSAutoreleasePool retain; recycling the worker process every 20 pages
// deterministically reclaims autoreleased ObjC objects and Vision/CoreML buffers.
const MAX_PAGES_PER_WORKER: usize = 20;
#[cfg(any(target_os = "macos", target_os = "windows"))]
const MAX_WORKER_STDERR_BYTES: usize = 4096;

#[derive(Clone, Default)]
pub struct OcrCancelHandle {
    cancelled: Arc<AtomicBool>,
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    active_child: Arc<Mutex<Option<Arc<Mutex<Child>>>>>,
}

impl OcrCancelHandle {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Release);
        #[cfg(any(target_os = "macos", target_os = "windows"))]
        {
            let child = self
                .active_child
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clone();
            if let Some(child) = child {
                let _ = child.lock().unwrap_or_else(|e| e.into_inner()).kill();
            }
        }
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::Acquire)
    }

    #[cfg(any(target_os = "macos", target_os = "windows"))]
    fn set_active_child(&self, child: Arc<Mutex<Child>>) {
        *self.active_child.lock().unwrap_or_else(|e| e.into_inner()) = Some(child);
    }

    #[cfg(any(target_os = "macos", target_os = "windows"))]
    fn clear_active_child(&self, child: &Arc<Mutex<Child>>) {
        let mut guard = self.active_child.lock().unwrap_or_else(|e| e.into_inner());
        if guard.as_ref().is_some_and(|c| Arc::ptr_eq(c, child)) {
            *guard = None;
        }
    }
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct WorkerResponse {
    #[serde(default)]
    ok: bool,
    #[serde(default)]
    error: Option<String>,
    #[serde(default)]
    engine: String,
    #[serde(default)]
    lines: Vec<OcrTextLine>,
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
struct LiveWorker {
    child: Arc<Mutex<Child>>,
    stdin: ChildStdin,
    stdout: BufReader<ChildStdout>,
    stderr_buf: Arc<Mutex<Vec<u8>>>,
    cancel: OcrCancelHandle,
    pages_processed: usize,
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
impl LiveWorker {
    fn captured_stderr(&self) -> String {
        let guard = self.stderr_buf.lock().unwrap_or_else(|e| e.into_inner());
        String::from_utf8_lossy(&guard).trim().to_owned()
    }
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
fn spawn_stderr_drain(mut stderr: ChildStderr) -> Arc<Mutex<Vec<u8>>> {
    let buf = Arc::new(Mutex::new(Vec::new()));
    let writer = Arc::clone(&buf);
    let _ = std::thread::Builder::new()
        .name("aexus-ocr-stderr".into())
        .spawn(move || {
            let mut chunk = [0u8; 1024];
            while let Ok(n) = stderr.read(&mut chunk) {
                if n == 0 {
                    break;
                }
                let mut guard = writer.lock().unwrap_or_else(|e| e.into_inner());
                let remaining = MAX_WORKER_STDERR_BYTES.saturating_sub(guard.len());
                if remaining > 0 {
                    guard.extend_from_slice(&chunk[..n.min(remaining)]);
                }
            }
        });
    buf
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
impl Drop for LiveWorker {
    fn drop(&mut self) {
        self.cancel.clear_active_child(&self.child);
        let mut child = self.child.lock().unwrap_or_else(|e| e.into_inner());
        let _ = child.kill();
        let _ = child.wait();
    }
}

pub struct OcrSession {
    options: OcrOptions,
    cancel: OcrCancelHandle,
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    worker: Option<LiveWorker>,
}

impl OcrSession {
    pub fn new(options: OcrOptions) -> Result<Self> {
        Self::with_cancel_handle(options, OcrCancelHandle::new())
    }

    pub fn with_cancel_handle(options: OcrOptions, cancel: OcrCancelHandle) -> Result<Self> {
        let normalized = OcrOptions {
            languages: normalize_language_tags(&options.languages)?,
            mode: options.mode,
            join_paragraphs: options.join_paragraphs,
        };
        Ok(Self {
            options: normalized,
            cancel,
            #[cfg(any(target_os = "macos", target_os = "windows"))]
            worker: None,
        })
    }

    pub fn recognize(&mut self, image_path: &Path) -> Result<OcrResult> {
        ensure!(!self.cancel.is_cancelled(), "OCR cancelled");
        ensure!(
            image_path.is_file(),
            "OCR input is missing: {}",
            image_path.display()
        );
        #[cfg(any(target_os = "macos", target_os = "windows"))]
        {
            let mode = match self.options.mode {
                super::OcrRecognitionMode::Accurate => "accurate",
                super::OcrRecognitionMode::Fast => "fast",
            };
            let canonical = crate::portable_path::canonicalize_portable(image_path)
                .unwrap_or_else(|_| image_path.to_path_buf());
            let request = serde_json::json!({
                "path": canonical.to_string_lossy(),
                "languages": self.options.languages,
                "mode": mode,
            });
            let line = serde_json::to_string(&request)?;
            let resp = match self.send_request(&line) {
                Ok(resp) => resp,
                Err(_) => {
                    self.worker = None;
                    ensure!(!self.cancel.is_cancelled(), "OCR cancelled");
                    self.send_request(&line)?
                }
            };
            if !resp.ok {
                return Err(anyhow!(
                    "{}",
                    resp.error.unwrap_or_else(|| "OCR worker failed".into())
                ));
            }
            let (text, lines) = sort_and_join_ocr_lines(resp.lines, self.options.join_paragraphs);
            let confidence = mean_confidence(&lines);
            Ok(OcrResult {
                text,
                engine: resp.engine,
                confidence,
                lines,
            })
        }
        #[cfg(not(any(target_os = "macos", target_os = "windows")))]
        {
            let _ = (&self.options, image_path);
            anyhow::bail!("Offline OCR requires Apple Vision or Windows OCR")
        }
    }

    #[cfg(any(target_os = "macos", target_os = "windows"))]
    fn send_request(&mut self, request_line: &str) -> Result<WorkerResponse> {
        ensure!(!self.cancel.is_cancelled(), "OCR cancelled");
        if self
            .worker
            .as_ref()
            .is_some_and(|w| w.pages_processed >= MAX_PAGES_PER_WORKER)
        {
            self.worker = None;
        }
        if self.worker.is_none() {
            ensure!(!self.cancel.is_cancelled(), "OCR cancelled");
            let spawned = spawn_worker(self.cancel.clone())?;
            if self.cancel.is_cancelled() {
                drop(spawned);
                anyhow::bail!("OCR cancelled");
            }
            self.worker = Some(spawned);
        }
        ensure!(!self.cancel.is_cancelled(), "OCR cancelled");
        let worker = self.worker.as_mut().context("missing OCR worker")?;
        if let Err(err) = writeln!(worker.stdin, "{request_line}")
            .and_then(|()| worker.stdin.flush())
            .context("write OCR worker request")
        {
            if self.cancel.is_cancelled() {
                anyhow::bail!("OCR cancelled");
            }
            return Err(err);
        }
        let mut response_line = String::new();
        let bytes = match worker
            .stdout
            .read_line(&mut response_line)
            .context("read OCR worker response")
        {
            Ok(bytes) => bytes,
            Err(err) => {
                if self.cancel.is_cancelled() {
                    anyhow::bail!("OCR cancelled");
                }
                return Err(err);
            }
        };
        if self.cancel.is_cancelled() {
            anyhow::bail!("OCR cancelled");
        }
        if bytes == 0 {
            let stderr = worker.captured_stderr();
            if stderr.is_empty() {
                anyhow::bail!("OCR worker exited unexpectedly");
            }
            anyhow::bail!("OCR worker exited unexpectedly: {stderr}");
        }
        worker.pages_processed += 1;
        let trimmed = response_line.trim().trim_start_matches('\u{feff}');
        serde_json::from_str::<WorkerResponse>(trimmed)
            .with_context(|| format!("invalid OCR worker JSON response: {trimmed}"))
    }
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
fn mean_confidence(lines: &[OcrTextLine]) -> f64 {
    if lines.is_empty() {
        return 0.0;
    }
    let mut sum = 0.0;
    let mut count = 0usize;
    for line in lines {
        if line.confidence >= 0.0 {
            sum += line.confidence;
            count += 1;
        }
    }
    if count == 0 {
        -1.0
    } else {
        sum / count as f64
    }
}

#[cfg(target_os = "macos")]
fn spawn_worker(cancel: OcrCancelHandle) -> Result<LiveWorker> {
    const WORKER_SCRIPT: &str = r#"
ObjC.import('Foundation');
ObjC.import('Vision');

function writeLine(obj) {
    const str = $(JSON.stringify(obj) + '\n');
    const data = str.dataUsingEncoding($.NSUTF8StringEncoding);
    $.NSFileHandle.fileHandleWithStandardOutput.writeData(data);
}

function getAvailableLanguages(request) {
    const status = Ref();
    const modern = request.respondsToSelector($.NSSelectorFromString('supportedRecognitionLanguagesAndReturnError:'));
    const raw = modern
        ? request.supportedRecognitionLanguagesAndReturnError(status)
        : $.VNRecognizeTextRequest.supportedRecognitionLanguagesForTextRecognitionLevelRevisionError(
            request.recognitionLevel, request.revision, status
        );
    if (!raw) {
        throw Error(status[0] ? ObjC.unwrap(status[0].localizedDescription) : 'Vision language discovery failed');
    }
    return ObjC.deepUnwrap(raw);
}

function resolveLanguages(available, requested) {
    const aliases = {'zh-cn':'zh-hans','zh-sg':'zh-hans','zh-tw':'zh-hant','zh-mo':'zh-hant','zh-hk':'zh-hant'};
    function lookup(tag) {
        const key = tag.toLowerCase();
        const candidate = aliases[key] || key;
        return available.find(s => s.toLowerCase() === key) ||
            available.find(s => s.toLowerCase() === candidate) ||
            available.find(s => (!candidate.includes('-') || candidate === 'zh-hans' || candidate === 'zh-hant') &&
                s.toLowerCase().startsWith(candidate + '-'));
    }
    const chosen = [];
    if (requested.length) {
        for (const tag of requested) {
            const match = lookup(tag);
            if (!match) throw Error('Apple Vision does not support ' + tag + '. Available: ' + available.join(', '));
            if (!chosen.includes(match)) chosen.push(match);
        }
    } else {
        for (const fallback of ['zh-Hans', 'zh-Hant', 'en-US']) {
            const match = lookup(fallback);
            if (match && !chosen.includes(match)) chosen.push(match);
        }
    }
    return chosen;
}

function recognizeOne(req) {
    const url = $.NSURL.fileURLWithPath($(req.path));
    const handler = $.VNImageRequestHandler.alloc.initWithURLOptions(url, $.NSDictionary.dictionary);
    const request = $.VNRecognizeTextRequest.alloc.init;
    request.recognitionLevel = (req.mode === 'fast') ? 1 : 0;
    request.usesLanguageCorrection = true;
    if (request.respondsToSelector($.NSSelectorFromString('setMinimumTextHeight:'))) {
        request.minimumTextHeight = 0.0;
    }
    const available = getAvailableLanguages(request);
    const requested = Array.isArray(req.languages) ? req.languages : [];
    const hasAuto = request.respondsToSelector($.NSSelectorFromString('setAutomaticallyDetectsLanguage:'));
    if (requested.length === 0) {
        if (hasAuto) request.automaticallyDetectsLanguage = true;
        const chosen = resolveLanguages(available, []);
        if (chosen.length) request.recognitionLanguages = $(chosen);
    } else {
        if (hasAuto) request.automaticallyDetectsLanguage = false;
        const chosen = resolveLanguages(available, requested);
        if (chosen.length) request.recognitionLanguages = $(chosen);
    }
    const error = Ref();
    if (!handler.performRequestsError($([request]), error)) {
        throw Error(error[0] ? ObjC.unwrap(error[0].localizedDescription) : 'Vision failed to recognize this image');
    }
    const observations = request.results;
    const count = observations ? observations.count : 0;
    const lines = [];
    for (let i = 0; i < count; i++) {
        const obs = observations.objectAtIndex(i);
        const candidates = obs.topCandidates(1);
        if (candidates.count > 0) {
            const candidate = candidates.objectAtIndex(0);
            const box = obs.boundingBox;
            const yTop = Math.max(0, Math.min(1, 1.0 - Number(box.origin.y) - Number(box.size.height)));
            lines.push({
                text: ObjC.unwrap(candidate.string),
                x: Number(box.origin.x),
                y: yTop,
                width: Number(box.size.width),
                height: Number(box.size.height),
                confidence: Number(candidate.confidence)
            });
        }
    }
    return { ok: true, engine: 'Apple Vision', lines: lines };
}

function processLineData(lineData) {
    if (!lineData || lineData.length === 0) return;
    const nsStr = $.NSString.alloc.initWithDataEncoding(lineData, $.NSUTF8StringEncoding);
    if (!nsStr) return;
    const rawLine = ObjC.unwrap(nsStr).trim();
    if (rawLine.length === 0) return;
    try {
        const req = JSON.parse(rawLine);
        writeLine(recognizeOne(req));
    } catch (e) {
        writeLine({ ok: false, engine: 'Apple Vision', error: String(e), lines: [] });
    }
}

function run() {
    const stdin = $.NSFileHandle.fileHandleWithStandardInput;
    const newline = $('\n').dataUsingEncoding($.NSUTF8StringEncoding);
    let buffer = $.NSMutableData.alloc.init;
    while (true) {
        const chunk = stdin.availableData;
        if (!chunk || chunk.length === 0) break;
        buffer.appendData(chunk);
        while (buffer.length > 0) {
            const range = buffer.rangeOfDataOptionsRange(newline, 0, $.NSMakeRange(0, buffer.length));
            if (range.length === 0 || range.location === $.NSNotFound) break;
            const lineData = buffer.subdataWithRange($.NSMakeRange(0, range.location));
            const tailStart = range.location + range.length;
            const tailLen = buffer.length - tailStart;
            const tail = tailLen > 0
                ? buffer.subdataWithRange($.NSMakeRange(tailStart, tailLen))
                : $.NSData.data;
            buffer = $.NSMutableData.dataWithData(tail);
            processLineData(lineData);
        }
    }
    if (buffer.length > 0) {
        processLineData(buffer);
    }
    return '';
}
"#;
    let mut child = Command::new("/usr/bin/osascript")
        .args(["-l", "JavaScript", "-e", WORKER_SCRIPT])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .context("start Apple Vision worker")?;
    let stdin = child.stdin.take().context("missing Apple Vision stdin")?;
    let stdout = child.stdout.take().context("missing Apple Vision stdout")?;
    let stderr_buf = child
        .stderr
        .take()
        .map(spawn_stderr_drain)
        .unwrap_or_else(|| Arc::new(Mutex::new(Vec::new())));
    let child = Arc::new(Mutex::new(child));
    cancel.set_active_child(Arc::clone(&child));
    Ok(LiveWorker {
        child,
        stdin,
        stdout: BufReader::new(stdout),
        stderr_buf,
        cancel,
        pages_processed: 0,
    })
}

#[cfg(target_os = "windows")]
fn spawn_worker(cancel: OcrCancelHandle) -> Result<LiveWorker> {
    use base64::Engine as _;
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x08000000;
    const WORKER_SCRIPT: &str = r#"
$ErrorActionPreference='Stop'
[Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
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
$null=[Windows.Globalization.Language,Windows.Foundation,ContentType=WindowsRuntime]
$available=@([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)

while ($null -ne ($rawLine = [Console]::In.ReadLine())) {
    if ([string]::IsNullOrWhiteSpace($rawLine)) { continue }
    try {
        $req = ConvertFrom-Json -InputObject $rawLine
        $path = [string]$req.path
        if ($path.StartsWith('\\?\UNC\')) { $path = '\\' + $path.Substring(8) }
        elseif ($path.StartsWith('\\?\')) { $path = $path.Substring(4) }
        $requested = @($req.languages | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace($_) })
        $engines = @()
        $seen = @{}
        if ($requested.Count -eq 0) {
            $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
            if ($null -eq $engine) { throw 'No OCR language is installed. Install a language with optical character recognition in Windows Settings.' }
            $engines += @($engine)
        } else {
            foreach ($tag in $requested) {
                $exact = @($available | Where-Object { $_.LanguageTag -eq $tag })
                if ($exact.Count -eq 0) {
                    $lang = [Windows.Globalization.Language]::new($tag)
                    $base = ($tag -split '-')[0]
                    $exact = @($available | Where-Object { ($_.LanguageTag -split '-')[0] -eq $base -and
                        (($tag -notmatch '-') -or ($base -eq 'zh' -and $_.Script -eq $lang.Script)) })
                }
                if ($exact.Count -eq 0) { throw ("Windows OCR language {0} is unavailable. Installed: {1}" -f $tag,(($available|ForEach-Object LanguageTag) -join ', ')) }
                $selected = $exact[0]
                if (!$seen.ContainsKey($selected.LanguageTag)) {
                    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($selected)
                    if ($null -eq $engine) { throw "Windows could not initialize OCR language $tag" }
                    $engines += @($engine); $seen[$selected.LanguageTag] = $true
                }
            }
        }
        $file = AwaitResult ([Windows.Storage.StorageFile]::GetFileFromPathAsync($path)) ([Windows.Storage.StorageFile])
        $stream = AwaitResult ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
        try {
            $decoder = AwaitResult ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
            $bitmap = AwaitResult ($decoder.GetSoftwareBitmapAsync([Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8, [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied)) ([Windows.Graphics.Imaging.SoftwareBitmap])
            try {
                if ($bitmap.PixelWidth -gt [Windows.Media.Ocr.OcrEngine]::MaxImageDimension -or $bitmap.PixelHeight -gt [Windows.Media.Ocr.OcrEngine]::MaxImageDimension) {
                    throw 'Image region exceeds Windows OCR maximum dimensions.'
                }
                $pw = [Math]::Max(1.0, [double]$bitmap.PixelWidth)
                $ph = [Math]::Max(1.0, [double]$bitmap.PixelHeight)
                $kept = New-Object System.Collections.ArrayList
                foreach ($engine in $engines) {
                    $result = AwaitResult ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
                    $scriptName = $engine.RecognizerLanguage.Script
                    $scriptPattern = switch ($scriptName) {
                        'Hans' {'[\u3400-\u9FFF]'} 'Hant' {'[\u3400-\u9FFF]'}
                        'Jpan' {'[\u3040-\u30FF\u3400-\u9FFF]'} 'Kore' {'[\uAC00-\uD7AF]'}
                        'Cyrl' {'[\u0400-\u052F]'} 'Arab' {'[\u0600-\u06FF]'}
                        'Grek' {'[\u0370-\u03FF]'} 'Hebr' {'[\u0590-\u05FF]'}
                        default {''}
                    }
                    foreach ($line in $result.Lines) {
                        $words = @($line.Words)
                        if (!$words.Count -or [string]::IsNullOrWhiteSpace($line.Text)) { continue }
                        $x = [double]::PositiveInfinity; $y = $x; $right = 0.0; $bottom = 0.0
                        foreach ($word in $words) {
                            $b = $word.BoundingRect
                            $x = [Math]::Min($x, [double]$b.X); $y = [Math]::Min($y, [double]$b.Y)
                            $right = [Math]::Max($right, [double]($b.X + $b.Width)); $bottom = [Math]::Max($bottom, [double]($b.Y + $b.Height))
                        }
                        $area = [Math]::Max(1.0, ($right - $x) * ($bottom - $y))
                        $score = 0.0
                        if ($scriptPattern) { $score = [regex]::Matches($line.Text, $scriptPattern).Count / [Math]::Max(1, $line.Text.Length) }
                        $row = [pscustomobject]@{x=$x;y=$y;r=$right;b=$bottom;area=$area;score=$score;text=$line.Text}
                        $oldIndex = -1
                        for ($n = 0; $n -lt $kept.Count; $n++) {
                            $old = $kept[$n]
                            $w = [Math]::Max(0.0, [Math]::Min($old.r, $right) - [Math]::Max($old.x, $x))
                            $h = [Math]::Max(0.0, [Math]::Min($old.b, $bottom) - [Math]::Max($old.y, $y))
                            if ($w * $h / [Math]::Min($old.area, $area) -gt 0.65) { $oldIndex = $n; break }
                        }
                        if ($oldIndex -lt 0) { [void]$kept.Add($row) }
                        elseif ($score -gt $kept[$oldIndex].score) { $kept[$oldIndex] = $row }
                    }
                }
                $outLines = @()
                foreach ($row in $kept) {
                    $outLines += @{
                        text = $row.text
                        x = $row.x / $pw
                        y = $row.y / $ph
                        width = [Math]::Max(0.0, ($row.r - $row.x) / $pw)
                        height = [Math]::Max(0.0, ($row.b - $row.y) / $ph)
                        confidence = -1.0
                    }
                }
                $resp = @{ok=$true; engine='Windows OCR'; lines=$outLines} | ConvertTo-Json -Compress -Depth 5
                [Console]::Out.WriteLine($resp)
                [Console]::Out.Flush()
            } finally { if ($bitmap) { $bitmap.Dispose() } }
        } finally { if ($stream) { $stream.Dispose() } }
    } catch {
        $errResp = @{ok=$false; engine='Windows OCR'; error=$_.Exception.Message; lines=@()} | ConvertTo-Json -Compress
        [Console]::Out.WriteLine($errResp)
        [Console]::Out.Flush()
    }
}
"#;
    let script: Vec<u8> = WORKER_SCRIPT
        .encode_utf16()
        .flat_map(u16::to_le_bytes)
        .collect();
    let encoded = base64::engine::general_purpose::STANDARD.encode(script);
    let mut child = Command::new("powershell.exe")
        .args([
            "-NoLogo",
            "-NoProfile",
            "-NonInteractive",
            "-EncodedCommand",
            &encoded,
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .creation_flags(CREATE_NO_WINDOW)
        .spawn()
        .context("start Windows OCR worker")?;
    let stdin = child.stdin.take().context("missing Windows OCR stdin")?;
    let stdout = child.stdout.take().context("missing Windows OCR stdout")?;
    let stderr_buf = child
        .stderr
        .take()
        .map(spawn_stderr_drain)
        .unwrap_or_else(|| Arc::new(Mutex::new(Vec::new())));
    let child = Arc::new(Mutex::new(child));
    cancel.set_active_child(Arc::clone(&child));
    Ok(LiveWorker {
        child,
        stdin,
        stdout: BufReader::new(stdout),
        stderr_buf,
        cancel,
        pages_processed: 0,
    })
}

pub(super) fn discover_platform_languages() -> Vec<String> {
    #[cfg(target_os = "macos")]
    {
        const SCRIPT: &str = r#"
ObjC.import('Foundation');
ObjC.import('Vision');
function run() {
    const request = $.VNRecognizeTextRequest.alloc.init;
    const status = Ref();
    const modern = request.respondsToSelector($.NSSelectorFromString('supportedRecognitionLanguagesAndReturnError:'));
    const raw = modern
        ? request.supportedRecognitionLanguagesAndReturnError(status)
        : $.VNRecognizeTextRequest.supportedRecognitionLanguagesForTextRecognitionLevelRevisionError(request.recognitionLevel, request.revision, status);
    return raw ? JSON.stringify(ObjC.deepUnwrap(raw)) : '[]';
}
"#;
        Command::new("/usr/bin/osascript")
            .args(["-l", "JavaScript", "-e", SCRIPT])
            .output()
            .ok()
            .filter(|out| out.status.success())
            .and_then(|out| serde_json::from_slice::<Vec<String>>(&out.stdout).ok())
            .unwrap_or_default()
    }
    #[cfg(target_os = "windows")]
    {
        use base64::Engine as _;
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        const SCRIPT: &str = r#"
$ErrorActionPreference='Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$null=[Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
$tags=@([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages | ForEach-Object { $_.LanguageTag })
ConvertTo-Json -InputObject $tags -Compress
"#;
        let bytes: Vec<u8> = SCRIPT.encode_utf16().flat_map(u16::to_le_bytes).collect();
        let encoded = base64::engine::general_purpose::STANDARD.encode(bytes);
        Command::new("powershell.exe")
            .args([
                "-NoLogo",
                "-NoProfile",
                "-NonInteractive",
                "-EncodedCommand",
                &encoded,
            ])
            .creation_flags(CREATE_NO_WINDOW)
            .output()
            .ok()
            .filter(|out| out.status.success())
            .and_then(|out| {
                let text = std::str::from_utf8(&out.stdout).ok()?.trim().trim_start_matches('\u{feff}');
                serde_json::from_str::<Vec<String>>(text).ok()
            })
            .unwrap_or_default()
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        Vec::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ocr_cancel_handle_cancels_before_session_recognize() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let img = dir.path().join("blank.png");
        let blank = image::ImageBuffer::from_pixel(64, 32, image::Rgba([255u8, 255, 255, 255]));
        blank.save(&img)?;

        let handle = OcrCancelHandle::new();
        assert!(!handle.is_cancelled());
        handle.cancel();
        assert!(handle.is_cancelled());

        let mut session = OcrSession::with_cancel_handle(OcrOptions::default(), handle)?;
        let err = session.recognize(&img).unwrap_err();
        assert!(err.to_string().contains("OCR cancelled"));
        Ok(())
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn persistent_macos_ocr_session_handles_multiple_images_and_invalid_path() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let img1 = dir.path().join("blank1.png");
        let img2 = dir.path().join("blank2.png");
        let blank = image::ImageBuffer::from_pixel(128, 64, image::Rgba([255u8, 255, 255, 255]));
        blank.save(&img1)?;
        blank.save(&img2)?;

        let mut session = OcrSession::new(OcrOptions::default())?;
        let r1 = session.recognize(&img1)?;
        assert_eq!(r1.engine, "Apple Vision");
        let r2 = session.recognize(&img2)?;
        assert_eq!(r2.engine, "Apple Vision");
        assert!(session.recognize(&dir.path().join("missing.png")).is_err());
        Ok(())
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_ocr_session_handles_cjk_utf8_paths() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let sub = dir.path().join("中文目录_日本語");
        std::fs::create_dir_all(&sub)?;
        let img = sub.join("测试图像_한국어.png");
        let blank = image::ImageBuffer::from_pixel(128, 64, image::Rgba([255u8, 255, 255, 255]));
        blank.save(&img)?;

        let mut session = OcrSession::new(OcrOptions::default())?;
        let res = session.recognize(&img)?;
        assert_eq!(res.engine, "Apple Vision");
        Ok(())
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_ocr_session_cancel_handle_kills_active_worker_without_respawn() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let img = dir.path().join("page.png");
        let blank = image::ImageBuffer::from_pixel(128, 64, image::Rgba([255u8, 255, 255, 255]));
        blank.save(&img)?;

        let handle = OcrCancelHandle::new();
        let mut session = OcrSession::with_cancel_handle(OcrOptions::default(), handle.clone())?;
        let res = session.recognize(&img)?;
        assert_eq!(res.engine, "Apple Vision");
        assert!(session.worker.is_some());

        handle.cancel();
        assert!(handle.is_cancelled());
        let err = session.recognize(&img).unwrap_err();
        assert!(err.to_string().contains("OCR cancelled"));
        Ok(())
    }
}
