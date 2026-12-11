param(
  [Parameter(Mandatory)][string]$install,
  [Parameter(Mandatory)][string]$database,
  [Parameter(Mandatory)][string]$studyID,
  [Parameter(Mandatory)][string]$nodePath,
  [string]$matrixOut
)
$ErrorActionPreference = 'Stop'
if (-not (whoami /groups | Select-String -SimpleMatch 'S-1-16-8192')) {
  throw 'Installed reader must run with standard-user (medium) integrity'
}
$reader = Join-Path $install 'aexus-reader.exe'
$env:AEXUS_READER_DB = $database
Remove-Item Env:AEXUS_PDFIUM_PATH -ErrorAction SilentlyContinue
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
$debugPort = $listener.LocalEndpoint.Port
$listener.Stop()
$env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--remote-debugging-port=$debugPort --remote-debugging-address=127.0.0.1"
$env:WEBVIEW2_USER_DATA_FOLDER = Join-Path (Split-Path -Parent $database) 'webview-profile'
$start = [System.Diagnostics.ProcessStartInfo]::new((Join-Path $install 'aexus-reader-app.exe'))
$start.UseShellExecute = $false
$start.ArgumentList.Add('--smoke-test-hidden')
$start.WorkingDirectory = Split-Path -Parent $database
$desktop = [System.Diagnostics.Process]::Start($start)
try {
  $ready = $false
  for ($attempt = 0; $attempt -lt 15; $attempt++) {
    if ($desktop.HasExited) { throw "Installed desktop exited with $($desktop.ExitCode)" }
    $reply = & (Join-Path $install 'aexus-reader.exe') app ping --json 2>$null
    if ($LASTEXITCODE -eq 0) {
      $state = ($reply -join [Environment]::NewLine) | ConvertFrom-Json
      if ($state.activeRoute.kind -eq 'library') { $ready = $true; break }
    }
    Start-Sleep -Seconds 2
  }
  if (!$ready) { throw 'Installed WebView2 did not acknowledge the library route' }
  $opened = (& $reader app open --studyset $studyID --json | Out-String) | ConvertFrom-Json
  if ($LASTEXITCODE -ne 0 -or $opened.activeStudySetID -ne $studyID) { throw 'Installed WebView2 failed to open the selected study' }
  $rendered = $false
  for ($attempt = 0; $attempt -lt 12; $attempt++) {
    $reply = & $reader reader viewport --json 2>$null
    if ($LASTEXITCODE -eq 0) {
      $view = (($reply -join [Environment]::NewLine) | ConvertFrom-Json).viewport
      if ($view.source -eq 'renderer' -and $view.format -eq 'pdf' -and $view.pageCount -gt 1 -and $view.viewportWidth -gt 0) { $rendered = $true; break }
    }
    Start-Sleep -Seconds 1
  }
  if (!$rendered) { throw 'The installed WebView2 did not display a page rendered by the bundled PDFium DLL' }
  $endpoint = "http://127.0.0.1:$debugPort"
  $version = $null
  for ($attempt = 0; $attempt -lt 30; $attempt++) {
    if ($desktop.HasExited) { throw "Desktop stopped before WebView2 was ready: $($desktop.ExitCode)" }
    try {
      $version = Invoke-RestMethod -Uri "$endpoint/json/version" -TimeoutSec 2 -NoProxy
      if ($version.webSocketDebuggerUrl) { break }
    } catch { Start-Sleep -Milliseconds 500 }
  }
  if (!$version.webSocketDebuggerUrl) { throw "Installed WebView2 did not open its test endpoint in the standard-user process" }
  Write-Host "Installed WebView2 $($version.Browser) acknowledged the test endpoint"
  $driver = Join-Path $PSScriptRoot 'verify-live-code.mjs'
  & $nodePath $driver $endpoint $database $studyID
  if ($LASTEXITCODE -ne 0) { throw 'Installed WebView2 failed the editor input and SQLite round-trip check' }
} finally {
  if (!$desktop.HasExited) { Stop-Process -Id $desktop.Id -Force; $desktop.WaitForExit() }
}

if ($matrixOut) {
  # The previous host and its DevTools session are already closed.
  Remove-Item Env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS -ErrorAction SilentlyContinue
  Remove-Item Env:WEBVIEW2_USER_DATA_FOLDER -ErrorAction SilentlyContinue
  $matrix = Join-Path $PSScriptRoot 'capture-ui-matrix.mjs'
  $catalog = Join-Path $PSScriptRoot '../Docs/audits/2026-12-10-v4-ui/reproduce/scenes.json'
  & $nodePath $matrix --reader $reader --host (Join-Path $install 'aexus-reader-app.exe') --out $matrixOut --catalog $catalog
  if ($LASTEXITCODE -ne 0) { throw 'Installed medium-integrity UI matrix verification failed' }
}
