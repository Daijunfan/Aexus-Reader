$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $methods = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 1
    }
    $asResult = $methods | Where-Object {
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1
    $asProgress = $methods | Where-Object {
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncActionWithProgress`1'
    } | Select-Object -First 1

    function Wait-Result($operation, [Type]$type) {
        $task = $asResult.MakeGenericMethod($type).Invoke($null, @($operation))
        $task.GetAwaiter().GetResult()
    }

    function Open-StorageFile([string]$path) {
        if ($path.StartsWith('\\?\UNC\')) { $path = '\\' + $path.Substring(8) }
        elseif ($path.StartsWith('\\?\')) { $path = $path.Substring(4) }
        Wait-Result ([Windows.Storage.StorageFile]::GetFileFromPathAsync($path)) ([Windows.Storage.StorageFile])
    }

    $null = [Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
    $null = [Windows.Media.Transcoding.MediaTranscoder,Windows.Media,ContentType=WindowsRuntime]
    $null = [Windows.Media.Transcoding.PrepareTranscodeResult,Windows.Media,ContentType=WindowsRuntime]
    $null = [Windows.Media.MediaProperties.MediaEncodingProfile,Windows.Media,ContentType=WindowsRuntime]
    $null = [Windows.Media.MediaProperties.AudioEncodingQuality,Windows.Media,ContentType=WindowsRuntime]
    $null = [Windows.Media.MediaProperties.VideoEncodingQuality,Windows.Media,ContentType=WindowsRuntime]

    $source = Open-StorageFile $env:AEXUS_CLIP_SOURCE
    $destination = Open-StorageFile $env:AEXUS_CLIP_OUTPUT
    if ($env:AEXUS_CLIP_FORMAT -eq 'm4a') {
        $profile = [Windows.Media.MediaProperties.MediaEncodingProfile]::CreateM4a([Windows.Media.MediaProperties.AudioEncodingQuality]::High)
    } else {
        $sourceProfile = Wait-Result ([Windows.Media.MediaProperties.MediaEncodingProfile]::CreateFromFileAsync($source)) ([Windows.Media.MediaProperties.MediaEncodingProfile])
        $video = $sourceProfile.Video
        if ($null -eq $video) { throw 'The source has no video track.' }
        $profile = [Windows.Media.MediaProperties.MediaEncodingProfile]::CreateMp4([Windows.Media.MediaProperties.VideoEncodingQuality]::Vga)
        $profile.Video.Width = $video.Width
        $profile.Video.Height = $video.Height
        if ($video.FrameRate.Numerator -gt 0 -and $video.FrameRate.Denominator -gt 0) {
            $profile.Video.FrameRate.Numerator = $video.FrameRate.Numerator
            $profile.Video.FrameRate.Denominator = $video.FrameRate.Denominator
        }
        if ($video.Bitrate -gt 0) { $profile.Video.Bitrate = $video.Bitrate }
    }

    $transcoder = [Windows.Media.Transcoding.MediaTranscoder]::new()
    $transcoder.TrimStartTime = [TimeSpan]::FromMilliseconds([double]$env:AEXUS_CLIP_START_MS)
    $transcoder.TrimStopTime = [TimeSpan]::FromMilliseconds([double]$env:AEXUS_CLIP_STOP_MS)
    $transcoder.AlwaysReencode = $true
    $prepared = Wait-Result ($transcoder.PrepareFileTranscodeAsync($source, $destination, $profile)) ([Windows.Media.Transcoding.PrepareTranscodeResult])
    if (!$prepared.CanTranscode) { throw ('Cannot transcode this clip: ' + $prepared.FailureReason) }
    $task = $asProgress.MakeGenericMethod([double]).Invoke($null, @($prepared.TranscodeAsync()))
    [void]$task.GetAwaiter().GetResult()
} catch {
    [Console]::Error.WriteLine($_.Exception.GetBaseException().Message)
    exit 1
}
