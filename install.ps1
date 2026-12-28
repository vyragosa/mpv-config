# Install a snapshot into standalone mpv. No elevation, registry or PATH changes.
param(
    [string]$ConfigDir = (Join-Path $env:APPDATA 'mpv'),
    [switch]$WithSubtitleSync
)

$ErrorActionPreference = 'Stop'
$ConfigDir = [IO.Path]::GetFullPath($ConfigDir)
if ($ConfigDir.TrimEnd('\') -eq $PSScriptRoot) { throw 'Choose a separate mpv configuration directory.' }
$manifest = Get-Content -Raw -Encoding UTF8 -LiteralPath "$PSScriptRoot\managed-files.json" | ConvertFrom-Json
$backup = Join-Path $PSScriptRoot ('.sync-backups\install-' + (Get-Date -Format 'yyyyMMdd-HHmmss-ffff'))

function Copy-MpvFile([string]$Source, [string]$RelativePath) {
    $dest = Join-Path $ConfigDir $RelativePath
    if (Test-Path -LiteralPath $dest -PathType Leaf) {
        if ((Get-FileHash -LiteralPath $Source).Hash -eq (Get-FileHash -LiteralPath $dest).Hash) { return }
        $old = Join-Path $backup $RelativePath
        [IO.Directory]::CreateDirectory((Split-Path -Parent $old)) | Out-Null
        Copy-Item -LiteralPath $dest -Destination $old
    }
    [IO.Directory]::CreateDirectory((Split-Path -Parent $dest)) | Out-Null
    Copy-Item -LiteralPath $Source -Destination $dest -Force
}

function Install-SubtitleTool($Url, $Member, $ArchiveHash, $FileHash) {
    $exe = Split-Path -Leaf $Member
    $dest = Join-Path $ConfigDir "tools\$exe"
    if ((Test-Path -LiteralPath $dest -PathType Leaf) -and
        (Get-FileHash -LiteralPath $dest).Hash -eq $FileHash) { return }
    $temp = Join-Path ([IO.Path]::GetTempPath()) ('mpv-' + [guid]::NewGuid())
    [IO.Directory]::CreateDirectory($temp) | Out-Null
    try {
        $archive = Join-Path $temp 'download'
        $file = Join-Path $temp $exe
        & "$env:SystemRoot\System32\curl.exe" --disable -fsSL --retry 2 --max-time 300 -o $archive $Url
        if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $archive).Hash -ne $ArchiveHash) {
            throw "Download or checksum failed for $exe"
        }
        $skip = ($Member.Split('/').Length - 1)
        & "$env:SystemRoot\System32\tar.exe" -xf $archive -C $temp --strip-components $skip $Member
        if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $file).Hash -ne $FileHash) {
            throw "Extraction or checksum failed for $exe"
        }
        Copy-MpvFile $file "tools\$exe"
    } finally {
        foreach ($path in @($archive, $file)) {
            if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
        }
        [IO.Directory]::Delete($temp)
    }
}

foreach ($name in $manifest.snapshot_files) {
    if ($name -match '(^|/)\.\.?(/|$)|[\\:]|^/' -or
        $name -notmatch '^(scripts/|script-opts/|fonts/|shaders/|[^/]+\.conf$)' -or
        !(Test-Path -LiteralPath (Join-Path $PSScriptRoot $name) -PathType Leaf)) {
        throw "Invalid or missing file in snapshot: $name"
    }
}
foreach ($name in $manifest.snapshot_files) {
    Copy-MpvFile (Join-Path $PSScriptRoot $name) $name
}
foreach ($license in (Get-ChildItem -LiteralPath "$PSScriptRoot\licenses" -File -Filter '*.txt')) {
    Copy-MpvFile $license.FullName "licenses\$($license.Name)"
}
Write-Output "mpv configuration: $ConfigDir"
if (Test-Path -LiteralPath $backup) { Write-Output "Previous files: $backup" }

if ($WithSubtitleSync) {
    [IO.Directory]::CreateDirectory((Join-Path $ConfigDir 'retimed-subtitles')) | Out-Null
    Install-SubtitleTool -Url 'https://github.com/GyanD/codexffmpeg/releases/download/9.1/ffmpeg-9.1-essentials_build.7z' `
        -Member 'ffmpeg-9.1-essentials_build/bin/ffmpeg.exe' `
        -ArchiveHash '835b9a733445ba7a56a37a26cf7bde84e2f3ce7da2a8ec984276bb2abb1b922c' `
        -FileHash 'ed8f66cb877087a96f5bbb40a2944f0e764f2ad8870d5cb647360d912e62bc07'
    Install-SubtitleTool -Url 'https://github.com/smacke/ffsubsync/releases/download/0.5.1/windows-x86_64.zip' `
        -Member 'ffsubsync.exe' `
        -ArchiveHash 'fa97d6923bb3444e61fb2d01ff649089f733798e01939bd5fa4c25a409323683' `
        -FileHash '91b2ab217e0269b2418e56679c7f4cb2bd33bd563cd304ff998c25e7218c857e'
    Write-Output 'Subtitle tools ready.'
}
