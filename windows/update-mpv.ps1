# The script lives next to mpv.exe. It never launches or terminates a player's session.
[CmdletBinding()]
param(
    [switch]$CheckOnly,
    [switch]$AfterExit,
    [string]$ToolsDir = (Join-Path $env:APPDATA 'mpv\tools')
)

$ErrorActionPreference = 'Stop'
$player = Join-Path $PSScriptRoot 'mpv.exe'
$status = Join-Path $PSScriptRoot '.mpv-update-status'
$origin = 'https://github.com/shinchiro/mpv-winbuild-cmake/releases'
$curl = Join-Path $env:SystemRoot 'System32\curl.exe'
$tar = Join-Path $env:SystemRoot 'System32\tar.exe'
$transfer = @('--disable','--proto','=https','--proto-redir','=https','-fsSL',
              '--retry','2','--connect-timeout','12','--max-time','180')
$settings = ([xml](Get-Content -LiteralPath "$PSScriptRoot\settings.xml" -Raw)).settings
if ($settings.arch -ne 'x86_64' -or $settings.channel -notin 'weekly','daily') {
    throw 'Expected an x86_64 build and a weekly or daily update interval.'
}
if (!(Test-Path -LiteralPath $player -PathType Leaf)) { throw 'Install next to mpv.exe.' }
$interval = if ($settings.channel -eq 'weekly') { 7 } else { 1 }

function Write-MpvStatus([string]$Message, [int]$Days) {
    Write-Output $Message
    if (!$CheckOnly) {
        $next = [DateTimeOffset]::UtcNow.AddDays($Days).ToUnixTimeSeconds()
        Set-Content -LiteralPath $status -Value @($next, $Message) -Encoding ASCII
    }
}

function Get-MpvBuild([string]$File) {
    if (!(Test-Path -LiteralPath $File -PathType Leaf)) { return '00000000' }
    return (Get-Item -LiteralPath $File).LastWriteTimeUtc.ToString('yyyyMMdd')
}

function Test-MpvBusy {
    $inUse = Get-Process -Name mpv,ffmpeg,ffsubsync -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -in $player, "$ToolsDir\ffmpeg.exe", "$ToolsDir\ffsubsync.exe" }
    return [bool]$inUse
}

function Get-MpvRelease {
    # Release pages include the SHA-256 of each asset, even without API credentials.
    $url = & $curl @transfer -o NUL -w '%{url_effective}' "$origin/latest"
    if ($LASTEXITCODE -or $url -notmatch ('^' + [regex]::Escape($origin) + '/tag/(\d{8})$')) {
        throw 'Cannot determine the latest shinchiro release.'
    }
    $tag = $Matches[1]
    $date = [datetime]::ParseExact($tag, 'yyyyMMdd', [cultureinfo]::InvariantCulture)
    if ($date -gt [datetime]::UtcNow.Date.AddDays(1)) { throw 'Unexpected future release date.' }
    $html = (& $curl @transfer "$origin/expanded_assets/$tag") -join [Environment]::NewLine
    if ($LASTEXITCODE) { throw 'Cannot read release metadata.' }
    $assets = @{}
    foreach ($item in [regex]::Matches($html, '<clipboard-copy\b[^>]*>')) {
        $element = $item.Value
        if ($element -notmatch 'value="sha256:([a-f0-9]{64})"') { continue }
        $hash = $Matches[1]
        if ($element -match 'aria-label="Copy to clipboard digest for ([\w.-]+)"') {
            $name = $Matches[1]
            if ($name -match "^mpv-x86_64-$tag-git-[a-f0-9]{7,40}\.7z$") {
                $assets.mpv = @{Name=$name; Hash=$hash}
            } elseif ($name -match '^ffmpeg-x86_64-git-[a-f0-9]{7,40}\.7z$') {
                $assets.ffmpeg = @{Name=$name; Hash=$hash}
            }
        }
    }
    if (!$assets.mpv -or ($settings.getffmpeg -eq 'true' -and !$assets.ffmpeg)) {
        throw 'Verified x86_64 assets not available. No files changed.'
    }
    return @{Tag=$tag; Assets=$assets}
}

function Expand-MpvAsset($Asset, [string[]]$Members) {
    $archive = Join-Path $stage $Asset.Name
    & $curl @transfer -o $archive "$origin/download/$($release.Tag)/$($Asset.Name)"
    if ($LASTEXITCODE -or (Get-FileHash -Algorithm SHA256 -LiteralPath $archive).Hash -ne $Asset.Hash) {
        throw "SHA-256 verification failed for $($Asset.Name)"
    }
    & $tar -xf $archive -C $stage @Members
    if ($LASTEXITCODE) { throw "Cannot extract $($Asset.Name)" }
    if ($settings.autodelete -ne 'true') {
        Copy-Item -LiteralPath $archive -Destination (Join-Path $PSScriptRoot $Asset.Name)
    }
}

function Install-MpvFile([string]$Source, [string]$Target) {
    if (Test-Path -LiteralPath $Target) {
        if ((Get-Item -LiteralPath $Target -Force).LinkType) { throw "Unexpected link $Target" }
        if ((Get-FileHash -LiteralPath $Target).Hash -eq (Get-FileHash -LiteralPath $Source).Hash) { return }
    }
    $new = "$Target.$id.new"
    $old = "$Target.$id.old"
    # Copy to the destination volume first. Replace is atomic on that volume.
    try {
        [IO.File]::Copy($Source, $new)
        if (Test-Path -LiteralPath $Target) {
            [IO.File]::Replace($new, $Target, $old)
        } else {
            [IO.File]::Move($new, $Target)
            $old = $null
        }
        $changes.Add(@{Path=$Target; Old=$old})
    } finally {
        if (Test-Path -LiteralPath $new) { Remove-Item -LiteralPath $new }
    }
}

$id = [guid]::NewGuid().ToString('N')
$stage = Join-Path ([IO.Path]::GetTempPath()) "mpv-build-$id"
$changes = New-Object 'System.Collections.Generic.List[object]'
$lock = [IO.FileStream]::new("$PSScriptRoot\.mpv-update-lock", [IO.FileMode]::OpenOrCreate,
    [IO.FileAccess]::ReadWrite, [IO.FileShare]::None, 4096, [IO.FileOptions]::DeleteOnClose)
try {
    if ($AfterExit) {
        for ($i = 0; $i -lt 20 -and (Test-MpvBusy); $i++) { Start-Sleep -Milliseconds 400 }
    }
    if (!$CheckOnly -and (Test-MpvBusy)) { Write-Output 'Player busy. Skipping update.'; return }
    $release = Get-MpvRelease
    $installed = Get-MpvBuild $player
    $ffmpeg = Join-Path $ToolsDir 'ffmpeg.exe'
    $refreshPlayer = $release.Tag -gt $installed
    $refreshFfmpeg = $settings.getffmpeg -eq 'true' -and $release.Tag -gt (Get-MpvBuild $ffmpeg)
    if ($CheckOnly -or !($refreshPlayer -or $refreshFfmpeg)) {
        Write-MpvStatus "Installed $installed. Available $($release.Tag). mpv=$refreshPlayer ffmpeg=$refreshFfmpeg" $interval
        return
    }
    [IO.Directory]::CreateDirectory($stage) | Out-Null
    if ($refreshPlayer) {
        $members = @('mpv.com', 'd3dcompiler_43.dll', 'doc/manual.pdf', 'doc/mpbindings.png', 'mpv.exe')
        Expand-MpvAsset $release.Assets.mpv $members
        $version = & "$stage\mpv.com" --no-config --version
        if ($LASTEXITCODE -or $version[0] -notmatch '^mpv v' -or
            (Get-MpvBuild "$stage\mpv.exe") -ne $release.Tag) { throw 'Invalid mpv build.' }
    }
    if ($refreshFfmpeg) {
        Expand-MpvAsset $release.Assets.ffmpeg @('ffmpeg.exe')
        $version = & "$stage\ffmpeg.exe" -version
        if ($LASTEXITCODE -or $version[0] -notmatch '^ffmpeg version') { throw 'Invalid FFmpeg build.' }
    }
    if (Test-MpvBusy) { Write-Output 'Player reopened. Skipping update.'; return }
    if ($refreshFfmpeg) {
        [IO.Directory]::CreateDirectory($ToolsDir) | Out-Null
        Install-MpvFile "$stage\ffmpeg.exe" $ffmpeg
    }
    if ($refreshPlayer) {
        [IO.Directory]::CreateDirectory("$PSScriptRoot\doc") | Out-Null
        foreach ($member in $members) {
            Install-MpvFile (Join-Path $stage $member) (Join-Path $PSScriptRoot $member)
        }
    }
    Write-MpvStatus "Updated to $($release.Tag). mpv=$refreshPlayer ffmpeg=$refreshFfmpeg" $interval
} catch {
    foreach ($change in $changes) {
        if ($change.Old) { [IO.File]::Replace($change.Old, $change.Path, [NullString]::Value) }
        else { Remove-Item -LiteralPath $change.Path }
    }
    Write-MpvStatus 'Update failed. Retry after one day.' 1
    throw
} finally {
    $lock.Dispose()
    if (Test-Path -LiteralPath $stage) {
        # This run creates only files and a single doc subdirectory.
        foreach ($dir in @("$stage\doc", $stage)) {
            if (Test-Path -LiteralPath $dir) {
                Get-ChildItem -LiteralPath $dir -File | Remove-Item
                [IO.Directory]::Delete($dir)
            }
        }
    }
}
foreach ($change in $changes) {
    if ($change.Old) { Remove-Item -LiteralPath $change.Old }
}
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\mpv'
if ($refreshPlayer -and (Test-Path -LiteralPath $key) -and
    (Get-ItemProperty -LiteralPath $key).InstallLocation -eq $PSScriptRoot) {
    Set-ItemProperty -LiteralPath $key -Name DisplayVersion -Value (Get-Item -LiteralPath $player).VersionInfo.ProductVersion
}
