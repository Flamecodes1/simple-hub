# Baut den Ordner .local\ für einen Test ganz ohne GitHub:
# gleiche Dateien wie online, aber alle Adressen zeigen auf http://localhost:<Port>/.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\local-test.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\serve.ps1        (zweites Fenster)
#   $env:SIMPLE_HUB_CATALOG = 'http://localhost:8765/catalog.json'
#   irm http://localhost:8765/install.ps1 | iex
#
# Die Installer kommen aus den Build-Ordnern der Apps. Ihre Prüfsumme muss zum Katalog passen –
# sonst ist catalog.json veraltet (dann tools\release.ps1 laufen lassen).

param(
    [int]$Port = 8765,
    [hashtable]$Files = @{
        upload  = 'C:\Users\fritz\Projects\simple-upload\app\src-tauri\target\release\bundle\nsis\Simple Upload_0.1.0_x64-setup.exe'
        browser = 'C:\Users\fritz\Projects\simple-browser\simple\src-tauri\target\release\bundle\nsis\Simple_0.3.11_x64-setup.exe'
        airplay = 'C:\Users\fritz\Projekte\KI-Projekte\Apps und Tools\simple airplay\installer\Output\SimpleAirPlaySetup.exe'
        keys    = 'C:\Users\fritz\Projects\simple-keys\src-tauri\target\release\bundle\nsis\Simple Keys_0.1.0_x64-setup.exe'
        storage = 'C:\Users\fritz\Projects\simple-storage\target\release\bundle\nsis\Simple Storage_0.1.4_x64-setup.exe'
    }
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$out = Join-Path $repo '.local'
$base = "http://localhost:$Port"

if (Test-Path $out) { Remove-Item $out -Recurse -Force }
New-Item -ItemType Directory -Path $out | Out-Null
Copy-Item (Join-Path $repo 'install.ps1') $out
Copy-Item (Join-Path $repo 'simple.ps1') $out

function Get-Sha([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }

$cat = Get-Content (Join-Path $repo 'catalog.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$hubVersion = [regex]::Match((Get-Content (Join-Path $repo 'simple.ps1') -Raw -Encoding UTF8), "\`$HubVersion\s*=\s*'([^']+)'").Groups[1].Value
$cat.hub.version = $hubVersion
$cat.hub.url = "$base/simple.ps1"
$cat.hub.sha256 = Get-Sha (Join-Path $out 'simple.ps1')

function Set-LocalUrls($Apps) {
    foreach ($app in @($Apps)) {
        if (-not $app -or -not $app.installer -or -not $Files.ContainsKey($app.id)) { continue }
        $src = $Files[$app.id]
        if (-not (Test-Path -LiteralPath $src)) { Write-Host "  ! $($app.id): Datei fehlt ($src) - bleibt bei GitHub-Adresse" -ForegroundColor Yellow; continue }
        $leaf = ($app.installer.url -split '/')[-1]
        Copy-Item -LiteralPath $src -Destination (Join-Path $out $leaf)
        $sha = Get-Sha $src
        if ($sha -ne $app.installer.sha256.ToLowerInvariant()) {
            Write-Host "  ! $($app.id): Prüfsumme passt NICHT zum Katalog (Installer neu gebaut? -> tools\release.ps1)" -ForegroundColor Yellow
        }
        $app.installer.url = "$base/$leaf"
        Write-Host "  + $($app.id)  $leaf" -ForegroundColor DarkGray
    }
}

Set-LocalUrls $cat.apps
[IO.File]::WriteAllText((Join-Path $out 'catalog.json'), ($cat | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding $false))
Write-Host "  + catalog.json  (Hub $hubVersion)" -ForegroundColor DarkGray

# Beta-Liste (falls vorhanden) genauso umbiegen
$betaPath = Join-Path $repo 'catalog-beta.json'
if (Test-Path $betaPath) {
    $beta = Get-Content $betaPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Set-LocalUrls $beta.apps
    [IO.File]::WriteAllText((Join-Path $out 'catalog-beta.json'), ($beta | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding $false))
    Write-Host "  + catalog-beta.json  ($(@($beta.apps).Count) Beta)" -ForegroundColor DarkGray
}
Write-Host ''
Write-Host "  Fertig: $out" -ForegroundColor Green
Write-Host "  Server starten:  powershell -NoProfile -ExecutionPolicy Bypass -File tools\serve.ps1 -Port $Port" -ForegroundColor Gray
Write-Host "  Testen:          `$env:SIMPLE_HUB_CATALOG = '$base/catalog.json'; `$env:SIMPLE_HUB_BETA_CATALOG = '$base/catalog-beta.json'; irm $base/install.ps1 | iex" -ForegroundColor Gray
