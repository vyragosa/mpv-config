# Install a snapshot into standalone mpv. No elevation, registry or PATH changes.
param(
    [string]$ConfigDir = (Join-Path $env:APPDATA 'mpv'),
    [string]$PlayerDir,
    [switch]$WithSubtitleSync,
    [switch]$WithOpenSubtitles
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

function Install-SubtitleTools($Url, $ArchiveHash, $Members, $Folder = 'tools') {
    $missing = foreach ($member in $Members.Keys) {
        $dest = Join-Path $ConfigDir (Join-Path $Folder (Split-Path -Leaf $member))
        if (!(Test-Path -LiteralPath $dest -PathType Leaf) -or
            (Get-FileHash -LiteralPath $dest).Hash -ne $Members[$member]) { $member }
    }
    if (!$missing) { return }
    $temp = Join-Path ([IO.Path]::GetTempPath()) ('mpv-' + [guid]::NewGuid())
    [IO.Directory]::CreateDirectory($temp) | Out-Null
    $archive = Join-Path $temp 'download'
    try {
        & "$env:SystemRoot\System32\curl.exe" --disable -fsSL --retry 2 --max-time 300 -o $archive $Url
        if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $archive).Hash -ne $ArchiveHash) {
            throw "Download or checksum failed for $Url"
        }
        foreach ($member in $missing) {
            $name = Split-Path -Leaf $member
            $file = Join-Path $temp $name
            $skip = $member.Split('/').Length - 1
            & "$env:SystemRoot\System32\tar.exe" -xf $archive -C $temp --strip-components $skip $member
            if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $file).Hash -ne $Members[$member]) {
                throw "Extraction or checksum failed for $name"
            }
            Copy-MpvFile $file (Join-Path $Folder $name)
        }
    } finally {
        foreach ($file in (Get-ChildItem -LiteralPath $temp -File)) { Remove-Item -LiteralPath $file.FullName }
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

if ($WithOpenSubtitles) {
    # Keep uosc's original application settings and Windows helper together, outside the snapshot.
    Install-SubtitleTools -Url 'https://github.com/tomasklaen/uosc/releases/download/5.13.0/uosc.zip' `
        -ArchiveHash '4be9da3289285300fa374496c3f1bfd7bb20ac08e890d25bd5a06b28eebe4882' `
        -Folder 'tools\uosc' -Members @{
            'scripts/uosc/main.lua' = 'bf97dcde4f1b8bd74a5e1c672a436a5584b5db2dc9413ab5585745afd9e1dd8d'
            'scripts/uosc/bin/ziggy-windows.exe' = 'ab76a5a059ef0aef0f54dc317e31eae25cc5b7e3840f81cbf98b1ab07a96f636'
        }
    Write-Output 'OpenSubtitles search ready.'
}

if ($WithSubtitleSync) {
    [IO.Directory]::CreateDirectory((Join-Path $ConfigDir 'retimed-subtitles')) | Out-Null
    $ffmpeg = Join-Path $ConfigDir 'tools\ffmpeg.exe'
    if (!(Test-Path -LiteralPath $ffmpeg) -or (Get-Item -LiteralPath $ffmpeg).LastWriteTimeUtc.ToString('yyyyMMdd') -le '20261210') {
        Install-SubtitleTools -Url 'https://github.com/shinchiro/mpv-winbuild-cmake/releases/download/20261210/ffmpeg-x86_64-git-a08586ab6.7z' `
            -ArchiveHash '88538a10a86184e29afbeae821af0939fef3bcbd4e704c018876a3c2d24a8cee' `
            -Members @{'ffmpeg.exe' = 'deb13419085b6467d2dc8893313acb50b4dcbad79b1528ae53c9ae9f811d9e51'}
    }
    Install-SubtitleTools -Url 'https://github.com/smacke/ffsubsync/releases/download/0.5.1/windows-x86_64.zip' `
        -ArchiveHash 'fa97d6923bb3444e61fb2d01ff649089f733798e01939bd5fa4c25a409323683' `
        -Members @{'ffsubsync.exe' = '91b2ab217e0269b2418e56679c7f4cb2bd33bd563cd304ff998c25e7218c857e'}
    Write-Output 'Subtitle tools ready.'
}
if (Test-Path -LiteralPath $backup) { Write-Output "Previous files: $backup" }
