# Bereitet einen Release vor. LÄDT NICHTS HOCH – zeigt am Ende nur die Befehle dafür.
#
# Neue App-Version:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\release.ps1 -App upload -Version 0.1.0 -File "...\Simple Upload_0.1.0_x64-setup.exe"
# Neue Beta-Version (steht in catalog-beta.json, Kennung endet auf -beta):
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\release.ps1 -Beta -App browser-beta -Version 0.4.0 -File "...\Simple Beta_0.4.0_x64-setup.exe"
# Neue Version von Simple Hub selbst (Version steht oben in simple.ps1):
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\release.ps1 -Hub
#
# Was passiert: Datei nach dist\ kopieren (mit sauberem Namen), SHA-256 + Größe berechnen,
# catalog.json (bzw. catalog-beta.json) aktualisieren. Online geht es erst mit den angezeigten gh-Befehlen + git push.

param(
    [string]$App,
    [string]$Version,
    [string]$File,
    [switch]$Hub,
    [switch]$Beta,
    [string]$Repo = 'Flamecodes1/simple-hub'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
if ($Beta -and $Hub) { throw '-Beta und -Hub gehen nicht zusammen (der Hub hat keine Beta).' }
if ($Beta -and $App -notmatch '^[a-z0-9]+-beta$') { throw 'Beta-Kennungen enden auf -beta, z. B. browser-beta.' }
$catalogName = if ($Beta) { 'catalog-beta.json' } else { 'catalog.json' }
$catalogPath = Join-Path $root $catalogName
$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $dist | Out-Null

# JSON hübsch einrücken (PowerShell 5.1 formatiert sonst sehr unruhig)
function Format-Json([string]$Json) {
    $sb = New-Object Text.StringBuilder
    $level = 0; $inString = $false; $escape = $false
    foreach ($ch in $Json.ToCharArray()) {
        if ($inString) {
            [void]$sb.Append($ch)
            if ($escape) { $escape = $false } elseif ($ch -eq [char]'\') { $escape = $true } elseif ($ch -eq [char]'"') { $inString = $false }
            continue
        }
        if ([char]::IsWhiteSpace($ch)) { continue }
        if ($ch -eq [char]'"') { $inString = $true; [void]$sb.Append($ch) }
        elseif ($ch -eq [char]'{' -or $ch -eq [char]'[') { $level++; [void]$sb.Append($ch).Append("`n").Append('  ' * $level) }
        elseif ($ch -eq [char]'}' -or $ch -eq [char]']') { $level--; [void]$sb.Append("`n").Append('  ' * $level).Append($ch) }
        elseif ($ch -eq [char]',') { [void]$sb.Append(",`n").Append('  ' * $level) }
        elseif ($ch -eq [char]':') { [void]$sb.Append(': ') }
        else { [void]$sb.Append($ch) }
    }
    $text = $sb.ToString() -replace '\{\s+\}', '{}' -replace '\[\s+\]', '[]'
    # PowerShell 5.1 schreibt ' & < > als \u-Codes - zurückverwandeln
    foreach ($c in 0x27, 0x26, 0x3C, 0x3E) { $text = $text.Replace(('\' + ('u{0:x4}' -f $c)), [string][char]$c) }
    $text + "`n"
}

function Get-Sha([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }

$cat = Get-Content $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json
$commands = @()

if ($Hub) {
    $script = Join-Path $root 'simple.ps1'
    $bytes = [IO.File]::ReadAllBytes($script)
    if (-not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) { throw 'simple.ps1 muss als UTF-8 MIT BOM gespeichert sein (sonst falsche Umlaute in PowerShell 5.1).' }
    $v = [regex]::Match([Text.Encoding]::UTF8.GetString($bytes), "\`$HubVersion\s*=\s*'([^']+)'").Groups[1].Value
    if (-not $v) { throw 'Konnte $HubVersion in simple.ps1 nicht finden.' }
    $tag = "hub-v$v"
    $cat.hub.version = $v
    $cat.hub.url = "https://github.com/$Repo/releases/download/$tag/simple.ps1"
    $cat.hub.sha256 = Get-Sha $script
    Copy-Item $script (Join-Path $dist 'simple.ps1') -Force
    $commands += "gh release create $tag `"dist\simple.ps1`" --repo $Repo --title `"Simple Hub $v`" --notes `"Simple Hub $v`""
    Write-Host "  + Simple Hub $v  sha256 $($cat.hub.sha256)" -ForegroundColor DarkGray
} else {
    if (-not $App -or -not $Version -or -not $File) { throw 'Bitte -App, -Version und -File angeben (oder -Hub).' }
    $entry = @($cat.apps | Where-Object { $_.id -eq $App })[0]
    if (-not $entry) { throw "App '$App' steht nicht in $catalogName." }
    if (-not $entry.installer) { throw "'$App' hat noch keinen installer-Block in $catalogName (Art: nsis/inno/msi/zip) – bitte zuerst eintragen." }
    if ($Beta -and $entry.installer.admin) { throw 'Betas dürfen keine Admin-Rechte brauchen.' }
    $ext = [IO.Path]::GetExtension($File).ToLowerInvariant()
    $asset = if ($ext -eq '.zip') { "simple-$App-$Version.zip" } else { "simple-$App-$Version-setup$ext" }
    $target = Join-Path $dist $asset
    Copy-Item -LiteralPath $File -Destination $target -Force
    $tag = "$App-v$Version"
    $entry.status = 'available'
    $entry.version = $Version
    $entry.installer.url = "https://github.com/$Repo/releases/download/$tag/$asset"
    $entry.installer.sha256 = Get-Sha $target
    $entry.installer.size = (Get-Item $target).Length
    $commands += "gh release create $tag `"dist\$asset`" --repo $Repo --title `"$($entry.name) $Version`" --notes `"$($entry.name) $Version`""
    Write-Host "  + $($entry.name) $Version  $asset  sha256 $($entry.installer.sha256)" -ForegroundColor DarkGray
}

[IO.File]::WriteAllText($catalogPath, (Format-Json ($cat | ConvertTo-Json -Depth 8)), (New-Object Text.UTF8Encoding $false))
Write-Host "  + $catalogName aktualisiert" -ForegroundColor DarkGray
Write-Host ''
Write-Host '  Online stellen (erst nach OK!):' -ForegroundColor Yellow
foreach ($c in $commands) { Write-Host "    $c" -ForegroundColor Gray }
Write-Host "    git add $catalogName && git commit -m `"catalog: ...`" && git push" -ForegroundColor Gray
Write-Host ''
Write-Host "  Reihenfolge: zuerst den Release hochladen, DANN $catalogName pushen." -ForegroundColor DarkGray
