# Install a snapshot into standalone mpv. No elevation, registry or PATH changes.
param(
    [string]$ConfigDir = (Join-Path $env:APPDATA 'mpv'),
    [string]$PlayerDir,
    [switch]$WithSubtitleSync
)

$ErrorActionPreference = 'Stop'
$ConfigDir = [IO.Path]::GetFullPath($ConfigDir)
if ($ConfigDir.TrimEnd('\') -eq $PSScriptRoot) { throw 'Choose a separate mpv configuration directory.' }
if ($PlayerDir) {
    $PlayerDir = [IO.Path]::GetFullPath($PlayerDir)
    if (!(Test-Path -LiteralPath "$PlayerDir\mpv.exe" -PathType Leaf)) {
        throw 'PlayerDir must contain an installed mpv.exe.'
    }
}
$manifest = Get-Content -Raw -Encoding UTF8 -LiteralPath "$PSScriptRoot\managed-files.json" | ConvertFrom-Json
$backup = Join-Path $PSScriptRoot ('.sync-backups\install-' + (Get-Date -Format 'yyyyMMdd-HHmmss-ffff'))

function Copy-MpvFile([string]$Source, [string]$RelativePath, [switch]$Player) {
    $dest = if ($Player) { Join-Path $PlayerDir $RelativePath } else { Join-Path $ConfigDir $RelativePath }
    if (Test-Path -LiteralPath $dest -PathType Leaf) {
        if ((Get-FileHash -LiteralPath $Source).Hash -eq (Get-FileHash -LiteralPath $dest).Hash) { return }
        $old = if ($Player) { Join-Path "$backup\executable" $RelativePath } else { Join-Path $backup $RelativePath }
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
if ($PlayerDir) {
    foreach ($name in 'update-mpv.ps1', 'updater.bat', 'settings.xml') {
        if ($name -eq 'settings.xml' -and (Test-Path -LiteralPath "$PlayerDir\$name")) { continue }
        Copy-MpvFile "$PSScriptRoot\windows\$name" $name -Player
    }
    Write-Output "Update support: $PlayerDir"
}

if ($WithSubtitleSync) {
    [IO.Directory]::CreateDirectory((Join-Path $ConfigDir 'retimed-subtitles')) | Out-Null
    $ffmpeg = Join-Path $ConfigDir 'tools\ffmpeg.exe'
    if (!(Test-Path -LiteralPath $ffmpeg) -or (Get-Item -LiteralPath $ffmpeg).LastWriteTimeUtc.ToString('yyyyMMdd') -le '20261210') {
        Install-SubtitleTool -Url 'https://github.com/shinchiro/mpv-winbuild-cmake/releases/download/20261210/ffmpeg-x86_64-git-a08586ab6.7z' `
            -Member 'ffmpeg.exe' `
            -ArchiveHash '88538a10a86184e29afbeae821af0939fef3bcbd4e704c018876a3c2d24a8cee' `
            -FileHash 'deb13419085b6467d2dc8893313acb50b4dcbad79b1528ae53c9ae9f811d9e51'
    }
    Install-SubtitleTool -Url 'https://github.com/smacke/ffsubsync/releases/download/0.5.1/windows-x86_64.zip' `
        -Member 'ffsubsync.exe' `
        -ArchiveHash 'fa97d6923bb3444e61fb2d01ff649089f733798e01939bd5fa4c25a409323683' `
        -FileHash '91b2ab217e0269b2418e56679c7f4cb2bd33bd563cd304ff998c25e7218c857e'
    Write-Output 'Subtitle tools ready.'
}
if (Test-Path -LiteralPath $backup) { Write-Output "Previous files: $backup" }
