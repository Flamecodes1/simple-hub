# Simple Hub · der Befehl "simple"
# https://github.com/Flamecodes1/simple-hub
#
# Wird über bin\simple.cmd gestartet. Läuft mit Windows PowerShell 5.1 und PowerShell 7.
# Regeln: nur HTTPS · jede Datei wird vor dem Ausführen per SHA-256 gegen den Katalog geprüft ·
# keine Admin-Rechte · alles liegt im Benutzerordner (%LOCALAPPDATA%\SimpleHub).
#
# Wichtig für Änderungen: Datei als UTF-8 MIT BOM speichern (sonst zeigt PowerShell 5.1 Umlaute falsch).

Set-StrictMode -Version 1
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$HubVersion     = '0.1.8'
$DefaultCatalog = 'https://raw.githubusercontent.com/Flamecodes1/simple-hub/main/catalog.json'
# Betas stehen in einer eigenen Liste – ältere Hubs lesen sie nie (siehe "simple beta").
$DefaultBetaCatalog = 'https://raw.githubusercontent.com/Flamecodes1/simple-hub/main/catalog-beta.json'
$HubHome        = if ($env:SIMPLE_HUB_HOME) { $env:SIMPLE_HUB_HOME } else { Join-Path $env:LOCALAPPDATA 'SimpleHub' }
$Argv           = @($args)
# Gemeinsames Profil aller Simple-Apps: nur der Name, sonst nichts Persönliches.
$ProfilePath    = if ($env:SIMPLE_PROFILE) { $env:SIMPLE_PROFILE } else { Join-Path $env:LOCALAPPDATA 'SimpleApps\profil.json' }

try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
Add-Type -AssemblyName System.Net.Http

$DefaultSilent = @{
    nsis = @('/S')
    inno = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-', '/CURRENTUSER')
    msi  = @('/qn', '/norestart', 'ALLUSERS=2', 'MSIINSTALLPERUSER=1')
}
$DefaultUninstallSilent = @{
    nsis = @('/S')
    inno = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART')
}
$UninstallRoots = @(
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
    'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
)

# ── Darstellung ──────────────────────────────────────────────────────────────
# Wenige Farben: Gray = Text, White = Namen, DarkGray = Nebensache, Cyan = Akzent,
# Green = erledigt, Red = Fehler. Moderne Terminals bekommen feinere Zeichen.

$Fancy       = -not [Console]::IsOutputRedirected
$Interactive = $Fancy -and -not [Console]::IsInputRedirected
$Rich        = [bool]($env:WT_SESSION -or $env:TERM_PROGRAM -or $env:SIMPLE_HUB_UNICODE)

function Chr([int]$Code) { [string][char]$Code }

$Sym = @{
    Ok    = if ($Rich) { Chr 0x2713 } else { Chr 0x221A }
    Fail  = Chr 0x00D7
    On    = Chr 0x25CF
    Off   = Chr 0x25CB
    Soon  = Chr 0x00B7
    Up    = Chr 0x2191
    Down  = Chr 0x2193
    Sel   = Chr 0x203A
    Dot   = Chr 0x00B7
    Arrow = Chr 0x2192
    Fill  = if ($Rich) { Chr 0x2501 } else { Chr 0x2588 }
    Empty = if ($Rich) { Chr 0x2500 } else { Chr 0x2591 }
}
$Spin = if ($Rich) { @(0x280B, 0x2819, 0x2839, 0x2838, 0x283C, 0x2834, 0x2826, 0x2827, 0x2807, 0x280F) | ForEach-Object { Chr $_ } } else { @('|', '/', '-', '\') }

function Get-Width { try { [Math]::Max(40, [Console]::WindowWidth) } catch { 80 } }

function Say([string]$Text = '', [string]$Color = 'Gray') { Write-Host $Text -ForegroundColor $Color }

# Say-Parts 'Text' Farbe 'Text' Farbe ...  (eine Zeile, mehrere Farben)
function Say-Parts {
    for ($i = 0; $i -lt $args.Count; $i += 2) { Write-Host $args[$i] -ForegroundColor $args[$i + 1] -NoNewline }
    Write-Host ''
}

function Step([string]$Mark, [string]$MarkColor, [string]$Label, [string]$Detail = '') {
    Say-Parts '  ' Gray ($Mark + ' ') $MarkColor ($Label.PadRight([Math]::Max(12, $Label.Length + 1))) Gray $Detail DarkGray
}

function Clear-Line { if ($Fancy) { Write-Host ("`r" + (' ' * ((Get-Width) - 1)) + "`r") -NoNewline } }

function Format-Size([long]$Bytes) {
    if ($Bytes -ge 1GB) { '{0:N1} GB' -f ($Bytes / 1GB) }
    elseif ($Bytes -ge 1MB) { '{0:N1} MB' -f ($Bytes / 1MB) }
    else { '{0:N0} KB' -f [Math]::Ceiling($Bytes / 1KB) }
}

function Format-Hash([string]$Hash) { $h = $Hash.ToLowerInvariant(); $h.Substring(0, 8) + (Chr 0x2026) + $h.Substring($h.Length - 8) }

function Fail([string]$Message, [string]$Hint = '') {
    $e = New-Object System.Exception $Message
    $e.Data['hint'] = $Hint
    throw $e
}

# ── Netz (nur HTTPS) ─────────────────────────────────────────────────────────

function Test-SafeUrl([string]$Url) {
    if ($Url -match '^https://') { return $true }
    # http nur für lokale Tests auf diesem PC
    return [bool]($Url -match '^http://(localhost|127\.0\.0\.1|\[::1\])(:\d+)?/')
}

$script:Http = $null
function Get-Http {
    if (-not $script:Http) {
        $handler = New-Object System.Net.Http.HttpClientHandler
        $handler.AllowAutoRedirect = $true
        $script:Http = New-Object System.Net.Http.HttpClient -ArgumentList $handler
        $script:Http.Timeout = [TimeSpan]::FromMinutes(30)
        $script:Http.DefaultRequestHeaders.UserAgent.ParseAdd("SimpleHub/$HubVersion")
    }
    $script:Http
}

function Open-Url([string]$Url, [bool]$Stream) {
    if (-not (Test-SafeUrl $Url)) { Fail "Unsichere Adresse blockiert: $Url" 'Simple Hub lädt nur über HTTPS.' }
    $mode = if ($Stream) { [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead } else { [System.Net.Http.HttpCompletionOption]::ResponseContentRead }
    $resp = (Get-Http).GetAsync($Url, $mode).GetAwaiter().GetResult()
    $final = $resp.RequestMessage.RequestUri.AbsoluteUri
    if (-not (Test-SafeUrl $final)) { $resp.Dispose(); Fail 'Umleitung auf eine unsichere Adresse blockiert.' $final }
    if (-not $resp.IsSuccessStatusCode) {
        $code = [int]$resp.StatusCode; $resp.Dispose()
        Fail "Download fehlgeschlagen (HTTP $code)." $Url
    }
    $resp
}

function Get-Text([string]$Url) {
    $resp = Open-Url $Url $false
    try { $bytes = $resp.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult() } finally { $resp.Dispose() }
    [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
}

function Show-Bar([long]$Done, [long]$Total) {
    $w = 28
    if ($Total -gt 0) {
        $p = [Math]::Min(1.0, $Done / [double]$Total)
        $fill = [int][Math]::Floor($p * $w)
        $info = '{0,3}%  {1} / {2}' -f [int][Math]::Floor($p * 100), (Format-Size $Done), (Format-Size $Total)
    } else {
        $fill = 0
        $info = Format-Size $Done
    }
    Write-Host "`r  " -NoNewline
    Write-Host ($Sym.Down + ' ') -ForegroundColor Cyan -NoNewline
    Write-Host ('Lade'.PadRight(12)) -NoNewline
    Write-Host ($Sym.Fill * $fill) -ForegroundColor Cyan -NoNewline
    Write-Host ($Sym.Empty * ($w - $fill)) -ForegroundColor DarkGray -NoNewline
    Write-Host ("  $info   ") -ForegroundColor DarkGray -NoNewline
}

# Lädt $Url nach $Path, zeigt einen Fortschrittsbalken. Gibt die Anzahl Bytes zurück.
function Save-Download([string]$Url, [string]$Path, [long]$ExpectedSize) {
    $resp = Open-Url $Url $true
    $total = [long]0
    if ($resp.Content.Headers.ContentLength) { $total = [long]$resp.Content.Headers.ContentLength } elseif ($ExpectedSize -gt 0) { $total = $ExpectedSize }
    $in = $resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
    $out = [IO.File]::Create($Path)
    $done = [long]0
    try {
        $buf = New-Object byte[] 131072
        $last = [DateTime]::MinValue
        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
            $out.Write($buf, 0, $n)
            $done += $n
            # Schutz: nie viel mehr laden als im Katalog steht
            if ($ExpectedSize -gt 0 -and $done -gt ($ExpectedSize + 1MB)) { Fail 'Die Datei ist größer als angekündigt – Download abgebrochen.' $Url }
            if ($Fancy -and ([DateTime]::UtcNow - $last).TotalMilliseconds -ge 80) { Show-Bar $done $total; $last = [DateTime]::UtcNow }
        }
        if ($Fancy) { Show-Bar $done $(if ($total -gt 0) { $total } else { $done }) }
    } finally {
        $out.Dispose(); $in.Dispose(); $resp.Dispose()
        Clear-Line
    }
    $done
}

function Test-Sha256([string]$Path, [string]$Expected) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $Expected.ToUpperInvariant()
}

# ── Dateien & Versionen ──────────────────────────────────────────────────────

function Read-Json([string]$Path) {
    if (Test-Path -LiteralPath $Path) { Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json }
}
function Write-Json([string]$Path, $Object) {
    $text = $Object | ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText($Path, $text, (New-Object Text.UTF8Encoding $false))
}

# ── Name (gemeinsam für alle Simple-Apps) ────────────────────────────────────
# %LOCALAPPDATA%\SimpleApps\profil.json = {"name":"Michi"}. Fehlt die Datei: noch nie gefragt.
# Leerer Name: bewusst ohne Namen („Hallo“).

function Get-ProfileName {
    try { $p = Read-Json $ProfilePath } catch { return $null }
    if (-not $p -or -not ($p.PSObject.Properties.Name -contains 'name')) { return $null }
    if ($null -eq $p.name) { return '' }
    Format-ProfileName ([string]$p.name)
}

function Format-ProfileName([string]$Name) {
    $n = (($Name -replace '[\p{C}]', '') -replace '\s+', ' ').Trim()
    if ($n.Length -gt 40) { $n = $n.Substring(0, 40).TrimEnd() }
    $n
}

function Set-ProfileName([string]$Name) {
    $n = Format-ProfileName $Name
    $dir = Split-Path -Parent $ProfilePath
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $obj = $null
    try { $obj = Read-Json $ProfilePath } catch { $obj = $null }
    if (-not ($obj -is [System.Management.Automation.PSCustomObject])) { $obj = [pscustomobject]@{} }
    if ($obj.PSObject.Properties.Name -contains 'name') { $obj.name = $n } else { $obj | Add-Member -NotePropertyName name -NotePropertyValue $n }
    $tmp = $ProfilePath + '.tmp'
    Write-Json $tmp $obj
    Move-Item -LiteralPath $tmp -Destination $ProfilePath -Force
    $n
}

function Read-ProfileName([string]$Current) {
    if ($Current) { Say-Parts '  ' Gray 'Wie heißt du?' White ('  (Enter = ' + $Current + ' behalten, - = ohne Namen)') DarkGray }
    else { Say-Parts '  ' Gray 'Wie heißt du?' White '  (für alle Simple-Apps · Enter = ohne Namen)' DarkGray }
    $in = Read-Host '  Name'
    if ($Current -and -not $in.Trim()) { return $Current }
    if ($in.Trim() -eq '-') { $in = '' }
    Set-ProfileName $in
}

function Get-Greeting([string]$Name) { if ($Name) { 'Hallo, ' + $Name } else { '' } }

# Einmal fragen, wenn es noch keinen Namen gibt (nur im Fenster, nie in Skripten).
function Confirm-ProfileName {
    if (-not $Interactive) { return }
    if ($null -ne (Get-ProfileName)) { return }
    Say ''
    $n = Read-ProfileName ''
    Say ''
    if ($n) { Step $Sym.Ok Green ('Hallo, ' + $n + '!') 'Alle Simple-Apps sprechen dich jetzt so an.' }
    else { Step $Sym.Ok Green 'Alles klar' 'Ohne Namen. Ändern: simple name' }
}

function Invoke-Name([string]$Arg) {
    $cur = Get-ProfileName
    if ($Arg) {
        $n = Set-ProfileName $(if ($Arg.Trim() -eq '-') { '' } else { $Arg })
    } elseif ($Interactive) {
        Say ''
        $n = Read-ProfileName ([string]$cur)
    } else {
        Say ''
        if ($cur) { Step $Sym.On Cyan 'Name' $cur } else { Step $Sym.Off DarkGray 'Name' 'keiner' }
        Say ''
        Say '  Ändern: simple name <Name>   ohne Namen: simple name -' DarkGray
        Say ''
        return
    }
    Say ''
    if ($n) { Step $Sym.Ok Green 'Name' ($n + '  ' + $Sym.Dot + '  gilt für alle Simple-Apps') }
    else { Step $Sym.Ok Green 'Name' 'ohne Namen' }
    Say ''
}

function ConvertTo-Ver([string]$Text) {
    $m = [regex]::Match([string]$Text, '^\s*v?(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:\.(\d+))?')
    if (-not $m.Success) { return $null }
    $p = foreach ($g in 1..4) { if ($m.Groups[$g].Success) { [int]$m.Groups[$g].Value } else { 0 } }
    New-Object Version $p[0], $p[1], $p[2], $p[3]
}

# >0 wenn A neuer ist als B
function Compare-Version([string]$A, [string]$B) {
    $va = ConvertTo-Ver $A; $vb = ConvertTo-Ver $B
    if ($va -and $vb) { return $va.CompareTo($vb) }
    if ($va) { return 1 }
    [string]::Compare($A, $B, $true)
}

# ── Katalog ──────────────────────────────────────────────────────────────────

function Get-CatalogUrl {
    if ($env:SIMPLE_HUB_CATALOG) { return $env:SIMPLE_HUB_CATALOG }
    $cfg = Read-Json (Join-Path $HubHome 'config.json')
    if ($cfg -and $cfg.catalog) { return [string]$cfg.catalog }
    $DefaultCatalog
}

$script:Catalog = $null
function Get-Catalog {
    if ($script:Catalog) { return $script:Catalog }
    $url = Get-CatalogUrl
    try { $text = Get-Text $url }
    catch { Fail 'Der App-Katalog ist gerade nicht erreichbar.' ("Internet prüfen und nochmal versuchen.`n" + $url) }
    try { $cat = $text | ConvertFrom-Json } catch { Fail 'Der App-Katalog ist beschädigt.' $url }
    if ($cat.schema -ne 1) { Fail 'Dieser Katalog ist neuer als dein Simple Hub.' 'Simple Hub neu installieren (siehe README).' }
    $script:Catalog = $cat
    $cat
}

# ── Beta ─────────────────────────────────────────────────────────────────────
# "simple beta" schaltet den Beta-Kanal an (config.json: channel = "beta") und installiert
# alles aus catalog-beta.json. Beta-Apps laufen NEBEN der normalen App (eigene Kennung "<id>-beta").
# Gleiche Regeln wie sonst: nur HTTPS, SHA-256, keine Admin-Rechte.

function Get-HubConfig {
    try { $c = Read-Json (Join-Path $HubHome 'config.json') } catch { $c = $null }
    if ($c -is [System.Management.Automation.PSCustomObject]) { $c } else { $null }
}

function Set-HubConfig([string]$Name, $Value) {
    $path = Join-Path $HubHome 'config.json'
    $obj = Get-HubConfig
    if (-not $obj) { $obj = [pscustomobject]@{} }
    $has = $obj.PSObject.Properties.Name -contains $Name
    if ($null -eq $Value) { if ($has) { $obj.PSObject.Properties.Remove($Name) } }
    elseif ($has) { $obj.$Name = $Value }
    else { $obj | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
    New-Item -ItemType Directory -Force -Path $HubHome | Out-Null
    $tmp = $path + '.tmp'
    Write-Json $tmp $obj
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

function Test-BetaOn { $c = Get-HubConfig; [bool]($c -and $c.channel -eq 'beta') }

function Get-BetaCatalogUrl { if ($env:SIMPLE_HUB_BETA_CATALOG) { $env:SIMPLE_HUB_BETA_CATALOG } else { $DefaultBetaCatalog } }

$script:BetaCatalog = $null
$script:BetaWarned  = $false
# Beta-Liste laden. $Required: Fehler abbrechen lassen; sonst nur ein kurzer Hinweis und weiter ohne Betas.
function Get-BetaCatalog([bool]$Required) {
    if ($script:BetaCatalog) { return $script:BetaCatalog }
    $url = Get-BetaCatalogUrl
    $problem = $null; $tooNew = $false
    try { $cat = (Get-Text $url) | ConvertFrom-Json } catch { $problem = $_.Exception.Message }
    if (-not $problem -and $cat.schema -ne 1) { $problem = 'schema'; $tooNew = $true }
    if ($problem) {
        if ($Required -and $tooNew) { Fail 'Die Beta-Liste ist neuer als dein Simple Hub.' 'Erst simple update ausführen, dann nochmal simple beta.' }
        if ($Required) { Fail 'Die Beta-Liste ist gerade nicht erreichbar.' ("Internet prüfen und nochmal versuchen.`n" + $url) }
        if (-not $script:BetaWarned) { $script:BetaWarned = $true; Say ''; Say '  Beta-Liste gerade nicht erreichbar – zeige nur die normalen Apps.' DarkYellow }
        return $null
    }
    # Nur echte Beta-Einträge: Kennung endet auf "-beta", keine Admin-Installer, keine Doppel zu normalen Apps.
    $stable = @(@((Get-Catalog).apps) | ForEach-Object { [string]$_.id })
    $apps = @(@($cat.apps) | Where-Object { $_ -and ([string]$_.id) -match '^[a-z0-9]+-beta$' -and -not ($_.installer -and $_.installer.admin) -and $stable -notcontains [string]$_.id })
    $script:BetaCatalog = [pscustomobject]@{ apps = $apps }
    $script:BetaCatalog
}

function Test-BetaApp($App) { ([string]$App.id) -match '-beta$' }

# Alle Apps für Liste/Auswahl/Updates: normale Apps, bei Beta an dazu die Betas.
function Get-AllApps {
    $apps = @((Get-Catalog).apps)
    if (Test-BetaOn) { $b = Get-BetaCatalog $false; if ($b) { $apps += @($b.apps) } }
    , $apps
}

function Get-Key([string]$Text) { (($Text -replace '[\s_\-\.]', '').ToLowerInvariant()) -replace '^simple', '' }

function Find-App([string]$Query) {
    if (-not $Query) { Fail 'Welche App?' 'Zum Beispiel: simple install upload' }
    $q = Get-Key $Query
    foreach ($a in @((Get-Catalog).apps)) {
        if ((Get-Key $a.id) -eq $q -or (Get-Key $a.name) -eq $q) { return $a }
    }
    # Betas auch finden, wenn der Kanal aus ist (z. B. "simple info browser-beta")
    if ($q -match 'beta$' -or (Test-BetaOn)) {
        $b = Get-BetaCatalog $false
        if ($b) { foreach ($a in @($b.apps)) { if ((Get-Key $a.id) -eq $q -or (Get-Key $a.name) -eq $q) { return $a } } }
    }
    Fail "Keine App namens '$Query'." 'simple list zeigt alle Apps.'
}

# ── Installiert? ─────────────────────────────────────────────────────────────

function Get-Installed($App) {
    $type = $App.installer.type
    if ($type -eq 'zip') {
        $dir = Join-Path $HubHome ('apps\' + $App.id)
        $meta = Read-Json (Join-Path $dir 'simple-hub.json')
        if ($meta) { return [pscustomobject]@{ Version = [string]$meta.version; Location = $dir; Kind = 'zip'; Key = $null; Uninstall = $null; Quiet = $null; Hive = 'user' } }
        return $null
    }
    # Erkennung: fester Registry-Schlüssel (detect.key) oder exakter Anzeigename (Groß/klein zählt).
    $keyName = if ($App.detect -and $App.detect.key) { [string]$App.detect.key } else { '' }
    $name = if ($App.detect -and $App.detect.displayName) { [string]$App.detect.displayName } else { [string]$App.name }
    foreach ($root in $UninstallRoots) {
        if (-not (Test-Path $root)) { continue }
        foreach ($key in @(Get-ChildItem $root -ErrorAction SilentlyContinue)) {
            if ($keyName -and $key.PSChildName -ne $keyName) { continue }
            $p = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
            if (-not $p -or -not $p.DisplayName) { continue }
            if (-not $keyName -and $p.DisplayName -cne $name) { continue }
            return [pscustomobject]@{
                Version   = [string]$p.DisplayVersion
                Location  = ([string]$p.InstallLocation).Trim('"')
                Kind      = 'registry'
                Key       = $key.PSChildName
                RegPath   = $key.PSPath
                Uninstall = [string]$p.UninstallString
                Quiet     = [string]$p.QuietUninstallString
                Hive      = if ($root -like 'HKCU*') { 'user' } else { 'machine' }
            }
        }
    }
    $null
}

function Get-AppState($App) {
    if ($App.status -ne 'available') { return @{ State = 'soon'; Installed = $null } }
    $inst = Get-Installed $App
    if (-not $inst) { return @{ State = 'missing'; Installed = $null } }
    if ((Compare-Version $App.version $inst.Version) -gt 0) { return @{ State = 'update'; Installed = $inst } }
    @{ State = 'installed'; Installed = $inst }
}

# ── Prozesse ─────────────────────────────────────────────────────────────────

# Wartet auf einen Prozess (oder bis $Until wahr ist) und zeigt dabei einen ruhigen Spinner.
function Wait-Spin($Proc, [string]$Label, [int]$TimeoutSec, [scriptblock]$Until) {
    if ($Proc) { $null = $Proc.Handle }   # PS 5.1: sonst ist ExitCode später leer
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $i = 0
    while ($true) {
        $done = if ($Until) { [bool](& $Until) } else { $Proc.HasExited }
        if ($done) { break }
        if ($sw.Elapsed.TotalSeconds -gt $TimeoutSec) { Clear-Line; Fail "$Label dauert zu lange – abgebrochen." }
        if ($Fancy) {
            Write-Host "`r  " -NoNewline
            Write-Host ($Spin[$i % $Spin.Count] + ' ') -ForegroundColor Cyan -NoNewline
            Write-Host ($Label.PadRight(12)) -NoNewline
            Write-Host ('{0:N0} s ' -f [Math]::Floor($sw.Elapsed.TotalSeconds)) -ForegroundColor DarkGray -NoNewline
        }
        Start-Sleep -Milliseconds 100
        $i++
    }
    Clear-Line
    if ($Proc) { $Proc.WaitForExit(); return $Proc.ExitCode }
}

function Start-Hidden([string]$Exe, [string[]]$ArgList) {
    $list = @($ArgList | Where-Object { $_ })
    if ($list.Count) { Start-Process -FilePath $Exe -ArgumentList $list -PassThru -WindowStyle Hidden }
    else { Start-Process -FilePath $Exe -PassThru -WindowStyle Hidden }
}

function Split-CommandLine([string]$Line) {
    $Line = $Line.Trim()
    if ($Line.StartsWith('"')) {
        $end = $Line.IndexOf('"', 1)
        return , @($Line.Substring(1, $end - 1), $Line.Substring($end + 1).Trim())
    }
    $i = $Line.IndexOf(' ')
    if ($i -lt 0) { return , @($Line, '') }
    , @($Line.Substring(0, $i), $Line.Substring($i + 1).Trim())
}

# ── Installieren ─────────────────────────────────────────────────────────────

function Assert-Installer($App) {
    $I = $App.installer
    if (-not $I -or -not $I.url) { Fail "Im Katalog fehlt der Installer für $($App.name)." }
    if (-not (Test-SafeUrl $I.url)) { Fail "Unsichere Download-Adresse für $($App.name) blockiert." $I.url }
    if ([string]$I.sha256 -notmatch '^[0-9a-fA-F]{64}$') { Fail "Für $($App.name) fehlt die SHA-256-Prüfsumme." 'Ohne Prüfsumme wird nichts installiert.' }
    if (@('nsis', 'inno', 'msi', 'zip') -notcontains $I.type) { Fail "Unbekannte Installer-Art '$($I.type)' bei $($App.name)." }
}

function Install-Zip($App, [string]$File) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $dir = Join-Path $HubHome ('apps\' + $App.id)
    if (Test-Path -LiteralPath $dir) {
        try { Remove-Item -LiteralPath $dir -Recurse -Force } catch { Fail "$($App.name) läuft gerade." 'Bitte die App schließen und nochmal versuchen.' }
    }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    [IO.Compression.ZipFile]::ExtractToDirectory($File, $dir)   # .NET blockt Pfade außerhalb von $dir
    Write-Json (Join-Path $dir 'simple-hub.json') ([pscustomobject]@{ id = $App.id; version = $App.version; launch = $App.launch })
    if ($App.launch) {
        $exe = [IO.Path]::GetFullPath((Join-Path $dir $App.launch))
        if (-not $exe.StartsWith($dir, [StringComparison]::OrdinalIgnoreCase)) { Fail 'Ungültiger Startpfad im Katalog.' }
        $lnk = Join-Path ([Environment]::GetFolderPath('Programs')) ($App.name + '.lnk')
        $sc = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
        $sc.TargetPath = $exe
        $sc.WorkingDirectory = Split-Path $exe
        $sc.Save()
    }
}

function Invoke-Installer($App, [string]$File) {
    $I = $App.installer
    if ($I.type -eq 'zip') { Install-Zip $App $File; return }
    $silent = if ($I.silentArgs) { @($I.silentArgs) } else { $DefaultSilent[$I.type] }
    if ($I.admin) { Step '!' Yellow 'Admin' 'Windows fragt gleich nach Admin-Rechten – bitte mit Ja bestätigen.' }
    try {
        if ($I.type -eq 'msi') { $p = Start-Hidden 'msiexec.exe' (@('/i', "`"$File`"") + $silent) }
        else { $p = Start-Hidden $File $silent }
    } catch {
        if (-not $I.admin) { throw }
        Step $Sym.Fail Red 'Installiere' 'abgebrochen'
        Fail "$($App.name) wurde nicht installiert." 'Die App braucht Admin-Rechte. Nochmal versuchen und bei der Windows-Abfrage auf Ja klicken.'
    }
    $code = Wait-Spin $p 'Installiere' 900 $null
    if ($code -ne 0 -and $code -ne 3010) {
        Step $Sym.Fail Red 'Installiere' "Fehlercode $code"
        Fail "Der Installer von $($App.name) ist mit Fehler $code beendet." 'Nochmal versuchen. Wenn es wieder passiert: Michi Bescheid geben.'
    }
}

function Install-App($App, [bool]$Force = $false) {
    if ($App.status -ne 'available') { Fail "$($App.name) kommt bald." 'Sobald es sie gibt, steht sie in simple list.' }
    $inst = Get-Installed $App
    if ($inst -and -not $Force -and (Compare-Version $App.version $inst.Version) -le 0) {
        Say ''
        Step $Sym.Ok Green $App.name "ist aktuell ($($inst.Version))"
        Say ''
        return
    }
    Assert-Installer $App
    $I = $App.installer

    $ver = if ($inst -and (Compare-Version $App.version $inst.Version) -le 0) { [string]$App.version + '  neu installieren' }
           elseif ($inst) { '{0} {1} {2}' -f $inst.Version, $Sym.Arrow, $App.version }
           else { [string]$App.version }
    Say ''
    Say-Parts '  ' Gray $App.name White ('  ' + $ver) DarkGray
    if ($App.note) { Say ('  ' + $App.note) DarkYellow }
    Say ''

    $cache = Join-Path $HubHome 'cache'
    New-Item -ItemType Directory -Force -Path $cache | Out-Null
    $ext = switch ($I.type) { 'msi' { '.msi' } 'zip' { '.zip' } default { '.exe' } }
    $file = Join-Path $cache ('{0}-{1}{2}' -f $App.id, $App.version, $ext)
    try {
        $bytes = Save-Download $I.url $file ([long]$I.size)
        Step $Sym.Ok Green 'Geladen' (Format-Size $bytes)

        if (-not (Test-Sha256 $file $I.sha256)) {
            $got = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
            Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
            Step $Sym.Fail Red 'Geprüft' 'SHA-256 stimmt nicht'
            Fail 'Die Datei ist nicht die aus dem Katalog. Sie wurde gelöscht und nicht ausgeführt.' ("erwartet  " + $I.sha256.ToLowerInvariant() + "`nerhalten  " + $got)
        }
        Step $Sym.Ok Green 'Geprüft' ('SHA-256 ' + (Format-Hash $I.sha256))

        Invoke-Installer $App $file
        $now = Get-Installed $App
        if ($now) { Step $Sym.Ok Green 'Installiert' $(if ($now.Location) { $now.Location } else { '' }) }
        else { Step '!' Yellow 'Installiert' 'aber nicht in der Programmliste gefunden' }
    } finally {
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
    }
    Say ''
    Say ("  Fertig. {0} findest du im Startmenü." -f $App.name)
    Say ''
}

# ── Entfernen ────────────────────────────────────────────────────────────────

function Uninstall-App($App) {
    $inst = Get-Installed $App
    if (-not $inst) {
        Say ''
        Step $Sym.Off DarkGray $App.name 'ist nicht installiert'
        Say ''
        return
    }
    Say ''
    Say-Parts '  ' Gray $App.name White ('  ' + $inst.Version) DarkGray
    Say ''
    if ($inst.Kind -eq 'zip') {
        $lnk = Join-Path ([Environment]::GetFolderPath('Programs')) ($App.name + '.lnk')
        try { Remove-Item -LiteralPath $inst.Location -Recurse -Force } catch { Fail "$($App.name) läuft gerade." 'Bitte die App schließen und nochmal versuchen.' }
        Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue
    } else {
        $admin = $inst.Hive -ne 'user'
        if ($admin -and -not $App.installer.admin) { Fail "$($App.name) ist für alle Benutzer installiert." 'Entfernen über Einstellungen › Apps (braucht Admin-Rechte).' }
        if ($admin) { Step '!' Yellow 'Admin' 'Windows fragt gleich nach Admin-Rechten – bitte mit Ja bestätigen.' }
        $type = [string]$App.installer.type
        if ($type -eq 'msi' -or $inst.Uninstall -match 'msiexec') {
            $p = Start-Hidden 'msiexec.exe' @('/x', $inst.Key, '/qn', '/norestart')
        } else {
            # Bevorzugt: UninstallString + unsere stillen Argumente; sonst der eingetragene Quiet-Befehl.
            $extra = if ($App.uninstallArgs) { @($App.uninstallArgs) } else { $DefaultUninstallSilent[$type] }
            $useQuiet = $inst.Quiet -and -not $extra
            $line = if ($useQuiet -or -not $inst.Uninstall) { $inst.Quiet } else { $inst.Uninstall }
            if (-not $line) { Fail "Für $($App.name) ist kein Deinstallations-Programm eingetragen." }
            $parts = Split-CommandLine $line
            $argList = @($parts[1])
            if (-not $useQuiet) { $argList += $extra }
            try { $p = Start-Hidden $parts[0] $argList }
            catch {
                if (-not $admin) { throw }
                Fail "$($App.name) wurde nicht entfernt." 'Nochmal versuchen und bei der Windows-Abfrage auf Ja klicken.'
            }
        }
        $code = Wait-Spin $p 'Entferne' 300 $null
        if ($code -ne 0 -and $code -ne 3010) { Fail "Das Entfernen ist mit Fehler $code beendet." }
        # NSIS-Uninstaller kopieren sich nach %TEMP% und laufen dort weiter – also warten,
        # bis die App wirklich aus der Programmliste verschwunden ist.
        $regPath = $inst.RegPath
        $null = Wait-Spin $null 'Entferne' 120 { -not (Test-Path -LiteralPath $regPath) }
    }
    Step $Sym.Ok Green 'Entfernt' ''
    Say ''
}

# ── Simple Hub selbst ────────────────────────────────────────────────────────

function Update-Hub($Cat) {
    $h = $Cat.hub
    if (-not $h -or (Compare-Version $h.version $HubVersion) -le 0) { return $false }
    if (-not (Test-SafeUrl $h.url) -or [string]$h.sha256 -notmatch '^[0-9a-fA-F]{64}$') { Fail 'Der Simple-Hub-Eintrag im Katalog ist ungültig.' }
    Say ''
    Say-Parts '  ' Gray 'Simple Hub' White ('  {0} {1} {2}' -f $HubVersion, $Sym.Arrow, $h.version) DarkGray
    Say ''
    $cache = Join-Path $HubHome 'cache'
    New-Item -ItemType Directory -Force -Path $cache | Out-Null
    $tmp = Join-Path $cache 'simple.ps1.new'
    try {
        $bytes = Save-Download $h.url $tmp 0
        Step $Sym.Ok Green 'Geladen' (Format-Size $bytes)
        if (-not (Test-Sha256 $tmp $h.sha256)) { Step $Sym.Fail Red 'Geprüft' 'SHA-256 stimmt nicht'; Fail 'Update verworfen: Prüfsumme stimmt nicht.' }
        Step $Sym.Ok Green 'Geprüft' ('SHA-256 ' + (Format-Hash $h.sha256))
        Copy-Item -LiteralPath $tmp -Destination (Join-Path $HubHome 'simple.ps1') -Force
        Step $Sym.Ok Green 'Aktualisiert' ''
    } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    Say ''
    $true
}

function Edit-UserPath([string]$Remove) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
    try {
        $old = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
        $keep = @($old -split ';' | Where-Object { $_ -and ($_.TrimEnd('\') -ne $Remove.TrimEnd('\')) })
        if ($keep.Count -ne @($old -split ';' | Where-Object { $_ }).Count) {
            $key.SetValue('Path', ($keep -join ';'), 'ExpandString')
            # Setzt nichts, sagt Windows aber Bescheid, dass sich Umgebungsvariablen geändert haben.
            [Environment]::SetEnvironmentVariable('SIMPLE_HUB_REFRESH', $null, 'User')
        }
    } finally { $key.Close() }
}

function Uninstall-Hub {
    $bin = Join-Path $HubHome 'bin'
    Edit-UserPath $bin
    $apps = Join-Path $HubHome 'apps'
    $keepApps = (Test-Path -LiteralPath $apps) -and @(Get-ChildItem -LiteralPath $apps).Count
    foreach ($item in @(Get-ChildItem -LiteralPath $HubHome -Force)) {
        if ($item.Name -eq 'bin' -or ($keepApps -and $item.Name -eq 'apps')) { continue }
        Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
    # bin\simple.cmd läuft gerade noch – erst löschen, wenn es beendet ist (2 s später, unsichtbar).
    $later = 'ping -n 3 127.0.0.1 >nul & rd /s /q "{0}" & rd "{1}" 2>nul' -f $bin, $HubHome
    Start-Process -FilePath 'cmd.exe' -ArgumentList ('/d /c ' + $later) -WindowStyle Hidden
    Say ''
    Step $Sym.Ok Green 'Entfernt' 'Simple Hub und der Befehl simple'
    Say ''
    Say '  Deine Apps bleiben installiert. Entfernen geht über Einstellungen › Apps.' DarkGray
    if ($keepApps) { Say "  Portable Apps liegen weiter in $apps" DarkGray }
    Say ''
}

# ── Anzeigen ─────────────────────────────────────────────────────────────────

function Write-AppRow($App, $St, [bool]$Picker, [bool]$Selected) {
    $status = ''; $sc = 'DarkGray'
    switch ($St.State) {
        'installed' { $mark = $Sym.On;   $mc = 'Green';    $status = 'installiert' }
        'update'    { $mark = $Sym.Up;   $mc = 'Cyan';     $status = 'Update {0} {1} {2}' -f $St.Installed.Version, $Sym.Arrow, $App.version; $sc = 'Cyan' }
        'missing'   { $mark = $Sym.Off;  $mc = 'DarkGray'; if ($App.note) { $status = [string]$App.note; $sc = 'DarkYellow' } }
        default     { $mark = $Sym.Soon; $mc = 'DarkGray'; $status = 'bald' }
    }
    $nameColor = if ($St.State -eq 'soon') { 'DarkGray' } elseif ($Selected -or -not $Picker) { 'White' } else { 'Gray' }
    $ver = if ($App.version -and $St.State -ne 'soon') { [string]$App.version } else { '' }
    Write-Host '  ' -NoNewline
    if ($Picker) { Write-Host ($(if ($Selected) { $Sym.Sel } else { ' ' }) + ' ') -ForegroundColor Cyan -NoNewline }
    Write-Host ($mark + ' ') -ForegroundColor $mc -NoNewline
    Write-Host (([string]$App.name).PadRight(18)) -ForegroundColor $nameColor -NoNewline
    Write-Host (([string]$App.id).PadRight($script:IdWidth)) -ForegroundColor DarkGray -NoNewline
    Write-Host ($ver.PadRight(9)) -ForegroundColor DarkGray -NoNewline
    Write-Host $status -ForegroundColor $sc -NoNewline
    if (Test-BetaApp $App) { Write-Host '  Beta' -ForegroundColor Magenta -NoNewline }
}

# Breite der Kennungs-Spalte (Betas haben längere Kennungen wie "browser-beta")
$script:IdWidth = 10
function Set-IdWidth($Apps) {
    $m = 0; foreach ($a in @($Apps)) { $m = [Math]::Max($m, ([string]$a.id).Length) }
    $script:IdWidth = [Math]::Max(10, $m + 2)
}

function Show-HubHint($Cat) {
    if ($Cat.hub -and (Compare-Version $Cat.hub.version $HubVersion) -gt 0) {
        Say-Parts '  ' Gray ($Sym.Up + ' ') Cyan "Simple Hub $($Cat.hub.version) ist da" Gray ('  ' + $Sym.Dot + '  simple update') DarkGray
        Say ''
    }
}

function Show-List {
    $cat = Get-Catalog
    $apps = Get-AllApps
    Set-IdWidth $apps
    Say ''
    $beta = if (Test-BetaOn) { '  ' + $Sym.Dot + '  Beta an' } else { '' }
    Say-Parts '  ' Gray 'Simple Hub' White ('  ' + $Sym.Dot + '  ' + @($cat.apps).Count + ' Apps') DarkGray $beta Magenta
    $hi = Get-Greeting (Get-ProfileName)
    if ($hi) { Say ('  ' + $hi) Gray }
    Say ''
    foreach ($a in $apps) { Write-AppRow $a (Get-AppState $a) $false $false; Write-Host '' }
    Say ''
    Show-HubHint $cat
    Say ('  simple install <app>   simple info <app>   simple help') DarkGray
    Say ''
}

function Show-Info($App) {
    $st = Get-AppState $App
    $I = $App.installer
    Say ''
    Say ('  ' + $App.name) White
    if ($App.description) { Say ('  ' + $App.description) }
    Say ''
    $rows = New-Object System.Collections.ArrayList
    if ($st.State -eq 'soon') { [void]$rows.Add(@('Status', 'kommt bald')) }
    else {
        [void]$rows.Add(@('Version', [string]$App.version))
        $installed = if ($st.Installed) { $st.Installed.Version + $(if ($st.Installed.Location) { "  $($Sym.Dot)  " + $st.Installed.Location } else { '' }) } else { 'nein' }
        [void]$rows.Add(@('Installiert', $installed))
        $kind = @{ nsis = 'Setup (NSIS)'; inno = 'Setup (Inno)'; msi = 'MSI-Paket'; zip = 'Portable (ZIP)' }[[string]$I.type]
        $size = if ($I.size) { "  $($Sym.Dot)  " + (Format-Size ([long]$I.size)) } else { '' }
        $rights = if ($I.admin) { 'braucht Admin (Windows fragt nach)' } else { 'ohne Admin' }
        [void]$rows.Add(@('Installer', "$kind$size  $($Sym.Dot)  $rights"))
        if ($I.sha256) { [void]$rows.Add(@('SHA-256', ([string]$I.sha256).ToLowerInvariant())) }
        [void]$rows.Add(@('Quelle', [string]$I.url))
    }
    if (Test-BetaApp $App) { [void]$rows.Add(@('Kanal', ('Beta  ' + $Sym.Dot + '  läuft neben der normalen App, eigene Daten'))) }
    if ($App.note) { [void]$rows.Add(@('Hinweis', [string]$App.note)) }
    if ($App.homepage) { [void]$rows.Add(@('Mehr', [string]$App.homepage)) }
    foreach ($r in $rows) { Say-Parts '  ' Gray ($r[0].PadRight(13)) DarkGray $r[1] Gray }
    Say ''
    $next = if (Test-BetaApp $App) { switch ($st.State) { 'missing' { 'simple beta' } 'update' { 'simple beta' } 'installed' { 'simple beta aus' } default { '' } } }
            else { switch ($st.State) { 'missing' { "simple install $($App.id)" } 'update' { "simple update $($App.id)" } 'installed' { "simple uninstall $($App.id)" } default { '' } } }
    if ($next) { Say ('  ' + $next) DarkGray; Say '' }
}

function Show-Help {
    Say ''
    Say-Parts '  ' Gray 'Simple Hub' White ('  ' + $HubVersion) DarkGray
    Say ''
    $rows = @(
        @('simple', 'Auswahl mit Pfeiltasten'),
        @('simple list', 'alle Apps'),
        @('simple install <app>', 'laden, prüfen, still installieren'),
        @('simple install <app> --force', 'neu installieren (reparieren)'),
        @('simple update [app]', 'Updates holen (ohne App: alle + Simple Hub)'),
        @('simple uninstall <app>', 'App entfernen'),
        @('simple info <app>', 'Details zu einer App'),
        @('simple name [Name]', 'deinen Namen für alle Simple-Apps'),
        @('simple beta', 'Beta an + Beta-Apps installieren/aktualisieren'),
        @('simple beta aus', 'Beta-Apps entfernen, Beta aus (normale Apps bleiben)'),
        @('simple uninstall hub', 'Simple Hub selbst entfernen'),
        @('simple intro', 'Startanimation nochmal zeigen')
    )
    foreach ($r in $rows) { Say-Parts '  ' Gray ($r[0].PadRight(31)) White $r[1] DarkGray }
    Say ''
}

# ── Auswahl mit Pfeiltasten ──────────────────────────────────────────────────

function Get-PickerHint([string]$State) {
    switch ($State) {
        'missing'   { 'Enter installieren   i Info   q Ende' }
        'update'    { 'Enter aktualisieren   Entf entfernen   i Info   q Ende' }
        'installed' { 'Enter Info   Entf entfernen   q Ende' }
        default     { 'kommt bald   q Ende' }
    }
}

function Invoke-Picker([bool]$AfterIntro) {
    $cat = Get-Catalog
    $apps = Get-AllApps
    Set-IdWidth $apps
    $n = $apps.Count
    $states = @{}
    foreach ($a in $apps) { $states[$a.id] = Get-AppState $a }
    $sel = 0
    for ($i = 0; $i -lt $n; $i++) { if ($states[$apps[$i].id].State -ne 'soon') { $sel = $i; break } }

    if (-not $AfterIntro) {
        Say ''
        Say-Parts '  ' Gray 'Simple Hub' White ('  ' + $Sym.Dot + '  ' + $Sym.Up + $Sym.Down + ' wählen') DarkGray
        Say ''
    }
    $hi = Get-Greeting (Get-ProfileName)
    if ($hi) { Say ('  ' + $hi) Gray; Say '' }
    Show-HubHint $cat
    $lines = $n + 2
    for ($i = 0; $i -lt $lines; $i++) { Write-Host '' }
    $top = [Console]::CursorTop - $lines
    $width = (Get-Width) - 1
    $action = $null
    [Console]::CursorVisible = $false
    try {
        while (-not $action) {
            for ($i = 0; $i -lt $n; $i++) {
                [Console]::SetCursorPosition(0, $top + $i); Write-Host (' ' * $width) -NoNewline
                [Console]::SetCursorPosition(0, $top + $i)
                Write-AppRow $apps[$i] $states[$apps[$i].id] $true ($i -eq $sel)
            }
            $cur = $states[$apps[$sel].id].State
            [Console]::SetCursorPosition(0, $top + $n + 1); Write-Host (' ' * $width) -NoNewline
            [Console]::SetCursorPosition(0, $top + $n + 1); Write-Host ('    ' + (Get-PickerHint $cur)) -ForegroundColor DarkGray -NoNewline

            $k = [Console]::ReadKey($true)
            switch ($k.Key) {
                'UpArrow'   { $sel = ($sel - 1 + $n) % $n }
                'K'         { $sel = ($sel - 1 + $n) % $n }
                'DownArrow' { $sel = ($sel + 1) % $n }
                'J'         { $sel = ($sel + 1) % $n }
                'Home'      { $sel = 0 }
                'End'       { $sel = $n - 1 }
                'Enter'     { if ($cur -ne 'soon') { $action = 'enter' } }
                'I'         { if ($cur -ne 'soon') { $action = 'info' } }
                'Delete'    { if ($cur -eq 'installed' -or $cur -eq 'update') { $action = 'uninstall' } }
                'Escape'    { $action = 'quit' }
                'Q'         { $action = 'quit' }
            }
        }
    } finally {
        [Console]::SetCursorPosition(0, $top + $lines)
        [Console]::CursorVisible = $true
    }

    $app = $apps[$sel]
    $cur = $states[$app.id].State
    switch ($action) {
        'enter' { if ($cur -eq 'missing' -or $cur -eq 'update') { Install-App $app } else { Show-Info $app } }
        'info'  { Show-Info $app }
        'uninstall' {
            Say ''
            Say-Parts '  ' Gray "$($app.name) entfernen? " White '[j/N] ' DarkGray
            $answer = [Console]::ReadKey($true)
            if ($answer.KeyChar -eq 'j' -or $answer.KeyChar -eq 'y') { Uninstall-App $app } else { Say '  Abgebrochen.' DarkGray; Say '' }
        }
        default { Say '' }
    }
}

# ── Startanimation: der Punkt schreibt „Simple Hub“ ──────────────────────────
# Gleicher Look wie der Simple Browser: der Pastell-Punkt ist der Hauptdarsteller.
# 1. Der Punkt fällt ins Bild, federt und schreibt „Simple Hub“ in Schreibschrift (ohne i-Punkt).
# 2. Er springt nach unten und teilt sich: ein kleiner Punkt je App aus dem Katalog, mit Namen.
# 3. Alle springen zurück und werden zusammen der i-Punkt, ein Schimmer läuft durch die Schrift.
# Nur in Fenstern mit Farbcodes. Jede Taste überspringt. Aus mit: $env:SIMPLE_HUB_NO_INTRO = '1'
# Gezeichnet wird nur, was sich seit dem letzten Bild geändert hat (sonst zu langsam in PowerShell).
# Maße: x in Zeichen, y in halben Zeilen – so ist eine Einheit in beide Richtungen gleich groß.
# Achtung: PowerShell unterscheidet bei Variablen nicht groß/klein ($S = $s).

$IntroInk = 0xF4F0E9   # warmes Off-White
$IntroBg  = 0x0C0C0C
$IntroPastel = @(0xC3D8F7, 0xCFC3F7, 0xF6C3DC, 0xF9CDB8, 0xF6E2A6, 0xBFE6D5)   # himmel, lavendel, rosé, pfirsich, butter, mint
$IntroLogo = @(0xCFC3F7, 0xF9CDB8, 0xBFE6D5)   # Verlauf des Punkts: lavendel, pfirsich, mint

# Der Schriftzug, vorgerechnet aus Dancing Script (SIL Open Font License), in zwei Größen.
# Cells: je Zelle 6 Zeichen = x, y, Form (4 Viertel), Helligkeit innen, außen, Schreibzeit (Zeichen - 40).
# Pen: Weg des Punkts beim Schreiben, gleichmäßig über die Zeit, x und y mal 4.
$IntroWordBig = @{
    W = 85; H = 11; Base = 16; DotX = 16.35; DotY = 6.49; DotR = 1.44
    Cells = ('+-4.((*-4+((+.)0*().6/()*.611)*/)11))/21,))0**()*0+0))+/,/))+0+1-*,040-*-041+*.040+*/06.,+00+0*+0/0+(+10+-(+1/61+,2///(,2.51.,1.31+,0.*,(,2-,.(,1-50+-' +
              '0-310-/-+1,-0,,,(-.-+/(-/,4/(---*+(-.,41,--,510.,,30*.+,*-(.-+,-(.++21+.,+511.+*00(/,*61//-*)1*/,)0-(/-)41+/.)/0+0.(0)(0/)+/(0/(4+(00)+,(00(4-(01(4-(1' +
              '1)+,(12(,,(13)-.(12)01113*)/(12*/1111*2/*22+//(21+21020+2)(21,**(26,4/(37,,0(35,0*(37-).(36-/1-35-61,34-0,(36.),(45./1-44.60*43/*)(44/31045/50*440*-(5' +
              '50+.(56/4-(560+.(570)+(57/40)58/21/68.0-(69.61-6;.//(6<.)*(7;-5.(7<-6/*7=-+1)7=,0-(8>,4/(8?,4.(8?-)118>-31-8?./118>.61/9=.0+(9?/)0)9>//1/9=/60(9=0+-(9' +
              '>0).(99-2/(::-41/::./11::/)1*;9//11;80+,(;90+-(;@./.(<A.1*(=@-5,(=A-40*=B-41-=C-40*=C./0+>B.61/>B/)11>A/2/(>C/5-(>A0**(>B0+/(?C0+/(?D0)-*?D/4/(?E/21/?' +
              'E.0.(@G./1)BH.)+(BH-.0-BI-+0(CI,0-(CJ,4/(CJ-+-(CK,4/(CL,,,(CK-30(DL-510DM-,,(DL./1-DK.60)DJ.0)(EL/)-(EK//0*EJ/61+EJ0),(EI/4/(EI0+.(EH/4*(EH0+/(FG0+.(F' +
              'F,01*GG,41-GH,,,(GG-)11GF-21-GF.610HG/)-(HF//11HF0-1+IE061.IF1),(IE1/1/ID160(JD2+1/JE2)1*JC2**(JP-/0+LQ-)/(LQ,4/+LR,+/*MR+01+MS+/0(MS*01,NT*-0*NT)-1/N' +
              'S(0-(NT(,-(NS)/1/OR)6/(OQ)0*(OR*/1*OQ*61+OP*0,(PQ+/0)PP+61,PO+0,(PP,/1+PO,61+PN,0*(QO-)11QN-6/(QO.-0*QN.611RM.0-)RM/2-(RN/311RO/5.(RN0+,(RO0+.(RP0+-(S' +
              'P/4-(SQ0))(SQ/6/)SR.60*TT.40+TU../-UV.+1)UW.)-(UV-0/)UW-61.UX-)1)UX,,0(VW,40+VV,40+VU,40(VT,0,(WU-+.(WT-/1-WR-0*(WS-40*WS./11WR/31/XS/50*XR0*-(XS0+0(X' +
              'T/,)(XT0+1(YU0+0(YU/0)(YV0+.(YV/4,(YW0)*(YW/40*YX/+0*ZY/)*(ZX.0-(ZY.,0+Z`,40([a,41-\c,50.\d,40.\e,40.]f,40.]g,60-]i,-.-]j,-+(^`++.(_a+).(__*0,(_`*610_' +
              'a*-0*_`)0/(`a)60+`b)+0*`b(0+(`c(4-(`d(4,(ad)/10ae)))(ac)20+ad*-0)ac*610ab*0-(bd+))(bc+/1-bb+61*bb,)11bb-/0)ca-61/c`-0,)cb.),(ca./1/c`.60)da/-/(d`/611d' +
              '_/0/(d`0//)e_020,ej(4,(gk(,)(gj)/0)gi)6.(gj*),(hi*/10hh*0/(hi+-0*ih+61,ig+0)(ih,/10ig-61/jh--0*jf-0,(jh.),(jg./11jf.60(jf/611kg/-1-ke/0+(ke0*,(kf031.k' +
              'g0-1*kl,,)(ll-/1,lm-)*(lk-60)mj-0)(ml.)-(mj.2/(mk./10mj/21+mk/51.nj0**(nk0+/(nl/4,(nl0+/(nm0)+(nm/6/(nn/31-on.01+op-41,oq-,)(oo-01*op.)1*po.611po/-10p' +
              'n0*,(po0+/(qp/4+(qp0+/(qq0)-(qq/4/(qr/.0,qr.0*(rs.61-rv,,1/sw,+/)sw+01,tx+/0)ty+)*(tx*10+ty*/0)tz)-*(uy)311ux(0+(uy(4+(ux)61/uw)4/)uw*/1.vv*60(vu*0)(v' +
              'v+/1.vu+60)vt+0)(wu,)11wt,6/(wu-//(wt-611ws-00)xu.))(xt./1.xs/311xt/-1-ys0*1*yt0+1-yu0)..yv0+0+zw0)/)zx/+1.zx.21/{y.-.({y-,/({x-50.{w-//,|v-01+|v.21-|' +
              'w.-.(|v/*,(}w/30.}y/.,,}z/+/)}{/),(~z.0+(~{.4/+~')
    Pen = ('15,46 9,55 12,65 22,69 33,67 40,59 39,49 31,41 22,35 17,26 21,16 30,9 41,8 43,18 39,29 59,39 54,49 51,60 60,64 67,56 76,51 84,43 92,43 91,54 86,57 74,' +
              '46 71,57 76,55 95,54 102,46 107,51 106,62 115,62 121,53 99,47 104,46 126,49 134,41 144,41 145,51 139,60 129,65 124,48 125,41 123,52 121,62 118,73 115,' +
              '82 134,53 153,45 164,41 170,32 175,22 177,12 169,18 164,27 159,37 156,48 154,58 161,64 169,57 176,54 186,49 192,40 184,38 176,46 172,56 175,65 186,65 ' +
              '194,58 206,42 227,38 238,36 249,36 260,36 250,23 228,25 229,15 238,8 240,16 237,26 233,37 230,48 227,59 223,69 235,39 249,17 263,7 263,14 260,25 257,3' +
              '5 254,46 252,57 251,67 267,43 271,48 269,59 276,63 284,56 287,50 285,60 292,64 300,56 308,40 317,34 322,25 326,14 320,15 314,25 310,35 306,45 303,56 3' +
              '05,66 315,66 322,57 323,46 315,47 317,57 327,60 334,52')
}
$IntroWordSmall = @{
    W = 71; H = 9; Base = 13; DotX = 13.73; DotY = 5.11; DotR = 1.19
    Cells = ('+,,/((*,4.((),0*((+-))((*-/1.))-21,)).*1*)*.110)*/**(*+.4/(*+/+-(*,.4,(*,/+.(*-.4,(*-/+.(*..4.(+./+,(+//))(+/.60)+0.+0*,1.))(,1---(,/-*.(,0-)11,1,,)(,' +
              '0,40*,/,110-.,+1+-.+4.(--,+.(-,,**(--+41*-,+110.+++0*.**0)(.+*61/.,*-/(/+)00(/,).1./,(0)(0-)+.(0-(4-(0.)))(0.(40(0/(4.*00(40)11(,/(11)-1-10)60(11*)/(2' +
              '0*/102/*2.(2/+.*(20+)-(23+0,(34+40(35+,+(34,//(33,61.32,0.(43-//(42-60+42.+0*43.)1-54./-+55.+0*55-0.(66-61,67-/1-68-)/(78,40+79,//(79+0*(7:+4.(8:,30(8' +
              ';+4.(8;,)118:-61+99-0)(9:.+1,9;.),(99.2,(96,2.(:7,410:7.),(;6.+1-;;-/1-<<-)/(<<,4/*==,6.,=>,41.=?,,.(=?-),(>>-/10>=-2/(>=.*1)>>.)1.>?...,?@.30)?@-01*@' +
              'C,/.(CC+4*(CD,+,(CD+4/(CE+40(CF+4-(CF,)11DE,2.)DG,5,(DF-/1*DE-60(DF.))(ED-0+(EE.+/(ED.+0+EC.6-+EB.4-*FA+00(GB+41+GB,-11GA,21+GB--/)HA-610HA./1.IA/-/(I' +
              '@/61.I?/0,(J@0/0*J?02/(JI,/0-LJ,)0)LJ+1/+MK+//(ML+))(MK*1/*ML*//(ML)31,NM)-.(NL(41)NM(,.(NK(0,(OK).1/OJ)00)OJ*/1.PI*01*PI+/1/PH+00(QH,61.QI-)*(QG-20)R' +
              'H-/10RG.*0(RH.+1.RI.4.+SJ.+.)SJ-0*(SL-/1,TM-+/+TN-+0(UN,0.*UO-),(UO,61+UP,)1*UP+,0(VO+40*VN+40(VM+4,(VM,//(WL,60*WK,0,(WK-61,XK.+0*XL.50*XM.4/(YN.4.)Y' +
              'O.*0+ZP.).(ZP-00*ZQ---)ZV+0+([W+41)[Y+-1/\Z+4/,\[+4/,]\+40,]]+610]^+5/*^_+,+(^V**/(_W*+0+_V)0.(_W)61-_W(0)(`X))0)`X(4.(`Y(4/)`Z(41)a[(,)(aZ)/1+aY)6/(a' +
              'Z*).(aY*/10bX*0/(bX+61-bY,))(cX,/1,cW,20+cX-)0(cW-611dV-0.(dW./0)dV.60*dW/))(eV/+-(e_(,1*g^(0,(g_))/(g^)61+h])0)(h^*/0)h]*20*h],/0*j\,60)j\-611j]---(j' +
              '[-0.(k].))(k\./10k[.21(k[/*+(k\/+.(k`+0)(la+,)(la,)1*l`,61,l_,0+(m_-21*m`-/0,m_.*1)n`.)1.na...+nb.+/(nb-01+oc,01*od,,1.od-)/(pc-611pc.+1.pd.4.+qe.+/*q' +
              'e-0)(qf-6/(ri+50-sj++/)sj*10+tk*//(tk)31-ul)-/(ul(,/(uk(40(uj(0,(uj).1/ui)00)vi*/1/vh*01*vh+610wg+0/(wh,//(wg,61.wf,0*(xh-)+(xg-/10xf.3.(yg.510yg/++(y' +
              'h/+,(yh.4.(yi/)+(yi.40)zj.//)zj-6.({k--1+{k,5/({j,3/,{i,40,|i-30*|k.+.(}l.+,(}l-0-(~m-./+~')
    Pen = ('13,37 8,44 11,53 19,56 28,54 34,48 33,39 26,33 19,28 15,20 18,12 25,6 34,6 36,14 33,23 50,32 45,39 43,48 50,52 57,46 64,42 70,35 77,35 76,44 72,47 62,' +
              '37 59,46 64,44 79,43 85,37 90,41 89,50 96,51 101,43 83,38 87,37 105,40 111,33 120,32 121,41 116,49 108,53 104,39 105,33 103,42 101,50 98,59 96,68 111,' +
              '43 127,36 136,33 141,26 146,18 147,9 141,13 137,21 133,29 130,38 128,47 134,52 140,47 147,44 155,40 160,32 153,31 146,37 143,45 146,53 155,52 162,46 1' +
              '72,33 189,30 198,29 207,29 216,29 208,18 189,19 191,11 198,6 200,12 197,21 193,30 191,39 189,48 185,56 196,29 207,10 219,4 219,11 216,19 214,28 211,37' +
              ' 209,46 209,55 222,34 225,39 224,48 230,51 236,45 239,40 237,49 243,52 250,46 256,32 263,27 268,19 271,11 266,12 261,20 257,28 254,36 252,45 254,54 26' +
              '2,54 267,46 268,37 262,38 264,46 272,48 278,42')
}

function Mix-Rgb([int]$From, [int]$To, [double]$F) {
    if ($F -le 0) { return $From }; if ($F -ge 1) { return $To }
    $cr = ($From -shr 16) -band 255; $cg = ($From -shr 8) -band 255; $cb = $From -band 255
    $cr = [int]($cr + ((($To -shr 16) -band 255) - $cr) * $F)
    $cg = [int]($cg + ((($To -shr 8) -band 255) - $cg) * $F)
    $cb = [int]($cb + (($To -band 255) - $cb) * $F)
    ($cr -shl 16) -bor ($cg -shl 8) -bor $cb
}

# Verlauf des Punkts (0..1)
function Get-LogoColor([double]$F) {
    if ($F -lt 0.5) { Mix-Rgb $IntroLogo[0] $IntroLogo[1] ($F * 2) } else { Mix-Rgb $IntroLogo[1] $IntroLogo[2] ($F * 2 - 1) }
}

function New-Intro([int]$Cols, [string[]]$Names, [bool]$Big) {
    $word = if ($Big) { $IntroWordBig } else { $IntroWordSmall }
    $St = @{}
    $St.Cols = $Cols; $St.WordH = $word.H; $St.Top = 2
    $St.Rows = $St.Top + $word.H + 4
    $ox = [int][Math]::Floor(($Cols - $word.W) / 2); $oy = $St.Top
    $n = $Cols * $St.Rows

    # ── Schrift: Form, Helligkeit und Schreibzeit je Zelle ──
    $St.M = New-Object int[] $n; $St.F = New-Object double[] $n; $St.B = New-Object double[] $n
    $St.At = New-Object double[] $n
    $St.TLand = 0.36; $St.THop = 0.50; $St.TPen = 0.70; $St.TInk = $St.TPen + 1.9
    $txt = $word.Cells; $m = [int]($txt.Length / 6)
    $St.Ink = New-Object int[] $m
    $St.ByCol = New-Object 'System.Collections.Generic.List[int][]' $Cols
    for ($k = 0; $k -lt $m; $k++) {
        $o = $k * 6
        $x = [int]$txt[$o] - 40 + $ox
        $i = ([int]$txt[$o + 1] - 40 + $oy) * $Cols + $x
        $St.Ink[$k] = $i
        $St.M[$i] = [int]$txt[$o + 2] - 40
        $St.F[$i] = ([int]$txt[$o + 3] - 40) / 9.0
        $St.B[$i] = ([int]$txt[$o + 4] - 40) / 9.0
        $St.At[$i] = $St.TPen + ($St.TInk - $St.TPen) * ([int]$txt[$o + 5] - 40) / 86.0
        if ($null -eq $St.ByCol[$x]) { $St.ByCol[$x] = New-Object System.Collections.Generic.List[int] }
        $St.ByCol[$x].Add($i)
    }
    # Farben je Spalte: frische Tinte (Pastell) und getrocknet (fast weiß)
    $St.Hot = New-Object int[] $Cols; $St.Dry = New-Object int[] $Cols
    for ($x = $ox; $x -lt $ox + $word.W; $x++) {
        $St.Hot[$x] = Get-LogoColor (($x - $ox) / [double]$word.W)
        $St.Dry[$x] = Mix-Rgb $St.Hot[$x] $IntroInk 0.72
    }
    $St.Grad = New-Object int[] 33
    for ($k = 0; $k -le 32; $k++) { $St.Grad[$k] = Get-LogoColor ($k / 32.0) }

    # ── Weg des Punkts ──
    $pts = $word.Pen.Split(' ')
    $St.PX = New-Object double[] $pts.Length; $St.PY = New-Object double[] $pts.Length
    for ($k = 0; $k -lt $pts.Length; $k++) {
        $p = $pts[$k].Split(',')
        $St.PX[$k] = [int]$p[0] / 4.0 + $ox; $St.PY[$k] = [int]$p[1] / 4.0 + 2 * $oy
    }
    $St.R = if ($Big) { 3.1 } else { 2.6 }                     # großer Punkt
    $St.RP = if ($Big) { 1.95 } else { 1.7 }                   # als Stift
    $St.FX = $St.PX[0] + 1; $St.FY = $word.Base + 2 * $oy + 0.6 # hier landet er (Unterkante)
    $St.IX = $word.DotX + $ox; $St.IY = $word.DotY + 2 * $oy; $St.IR = $word.DotR + 0.4

    # ── Apps: ein kleiner Punkt je App, darunter der Name ──
    if (-not $Names -or $Names.Count -eq 0) { $Names = @('Simple.', 'Storage', 'Upload', 'AirPlay', 'Keys') }
    $cnt = $Names.Count; $St.N = $cnt
    $slot = [Math]::Min(15.0, ($Cols - 4) / [double]$cnt)
    $maxL = [Math]::Max(3, [int][Math]::Floor($slot) - 2)
    $St.MX = $Cols / 2.0; $St.BY = 2.0 * ($St.Rows - 2) - 2.2; $St.BR = 1.75
    $St.SX = New-Object double[] $cnt; $St.SC = New-Object int[] $cnt; $St.LA = New-Object double[] $cnt
    $St.LC = New-Object char[] $n; $St.LK = New-Object int[] $n; $St.LI = @{}
    for ($k = 0; $k -lt $cnt; $k++) {
        $label = $Names[$k]
        if ($label.Length -gt $maxL) { $label = $label.Split(' ')[0] }         # lange Namen: nur das erste Wort
        if ($label.Length -gt $maxL) { $label = $label.Substring(0, $maxL - 1) + [char]0x2026 }
        $lx = [int][Math]::Round($St.MX + ($k - ($cnt - 1) / 2.0) * $slot - $label.Length / 2.0)
        $lx = [Math]::Max(0, [Math]::Min($Cols - $label.Length, $lx))
        $St.SX[$k] = $lx + $label.Length / 2.0
        $St.SC[$k] = $IntroPastel[$k % $IntroPastel.Count]
        $cells = New-Object int[] $label.Length
        for ($i = 0; $i -lt $label.Length; $i++) { $cells[$i] = ($St.Rows - 1) * $Cols + $lx + $i; $St.LC[$cells[$i]] = $label[$i]; $St.LK[$cells[$i]] = $k }
        $St.LI[$k] = $cells
    }
    $St.TSplit = $St.TInk + 0.42                               # Sprung nach unten
    $St.TBack = $St.TSplit + 1.45                              # Zeit zum Lesen, dann zurück
    $St.Gap = [Math]::Min(0.06, 0.35 / $cnt); $St.Fly = 0.46
    $St.TDone = $St.TBack + $St.Gap * ($cnt - 1) + $St.Fly
    $St.End = $St.TDone + 0.85

    # ── Zeichenfläche: Punkte und Ringe liegen über der Schrift (zwei Pixel je Zelle) ──
    $St.PC = New-Object int[] ($n * 2); $St.PA = New-Object double[] ($n * 2)
    $St.Stamp = New-Object int[] $n; $St.Tick = 0
    $St.Prev = New-Object System.Collections.Generic.List[int]
    $St.Cold = 0; $St.Wave = -1.0
    $St.Quad = [char[]]@(0x20, 0x2598, 0x259D, 0x2580, 0x2596, 0x258C, 0x259E, 0x259B, 0x2597, 0x259A, 0x2590, 0x259C, 0x2584, 0x2599, 0x259F, 0x2588)
    $St
}

# Wo sind Punkte und Ringe zum Zeitpunkt $T? Liste aus: x, y, Breite, Höhe, Farbe (-1 = Verlauf), Deckkraft, Ringdicke (0 = Punkt)
function Get-IntroShapes($St, [double]$T) {
    $out = New-Object System.Collections.Generic.List[object]
    $big = $St.R; $pen = $St.RP; $last = $St.PX.Length - 1
    # Ringe: beim Landen, beim Teilen und wenn der i-Punkt fertig ist
    foreach ($q in @(@($St.TLand, $St.FX, $St.FY, 5.0, 0xCFC3F7), @($St.TSplit, $St.MX, $St.BY, 3.5, 0xF9CDB8), @($St.TDone, $St.IX, $St.IY, 6.0, 0xCFC3F7), @(($St.TDone + 0.14), $St.IX, $St.IY, 7.5, 0xBFE6D5))) {
        $u = ($T - $q[0]) / 0.5
        if ($u -le 0 -or $u -ge 1) { continue }
        $e = 1 - [Math]::Pow(1 - $u, 3)
        $out.Add(@($q[1], $q[2], (2.5 + $q[3] * $e), (2.5 + $q[3] * $e), $q[4], (0.6 * (1 - $u) * (1 - $u)), 1.0))
    }
    if ($T -lt $St.TLand) {
        # fällt, wird dabei länger
        $u = [Math]::Max(0.0, $T / $St.TLand); $v = $u * $u
        $out.Add(@($St.FX, (-3 + ($St.FY - $big + 3) * $v), ($big * (1 - 0.22 * $u)), ($big * (1 + 0.35 * $u)), -1, 1.0, 0))
    } elseif ($T -lt $St.THop) {
        # drückt sich platt und federt
        $u = ($T - $St.TLand) / ($St.THop - $St.TLand); $sq = 0.42 * [Math]::Sin([Math]::PI * [Math]::Sqrt($u))
        $out.Add(@($St.FX, ($St.FY - $big * (1 - $sq)), ($big * (1 + $sq)), ($big * (1 - $sq)), -1, 1.0, 0))
    } elseif ($T -lt $St.TPen) {
        # hüpft an den Anfang vom S und wird zum Stift
        $u = ($T - $St.THop) / ($St.TPen - $St.THop); $r = $big + ($pen - $big) * $u; $y0 = $St.FY - $big
        $out.Add(@(($St.FX + ($St.PX[0] - $St.FX) * $u), ($y0 + ($St.PY[0] - $y0) * $u - 5 * 4 * $u * (1 - $u)), ($r * 0.95), ($r * 1.08), -1, 1.0, 0))
    } elseif ($T -lt $St.TInk) {
        $p = $last * ($T - $St.TPen) / ($St.TInk - $St.TPen); $i = [Math]::Min($last - 1, [int][Math]::Floor($p)); $u = $p - $i
        $out.Add(@(($St.PX[$i] + ($St.PX[$i + 1] - $St.PX[$i]) * $u), ($St.PY[$i] + ($St.PY[$i + 1] - $St.PY[$i]) * $u), $pen, $pen, -1, 1.0, 0))
    } elseif ($T -lt $St.TSplit) {
        # springt in die Mitte unter die Schrift, mit einem kurzen Schweif
        foreach ($g in @(@(0.05, 0.22), @(0.025, 0.45), @(0.0, 1.0))) {
            $u = ($T - $g[0] - $St.TInk) / ($St.TSplit - $St.TInk)
            if ($u -lt 0) { continue }
            $r = $pen + ($big - $pen) * $u; $x0 = $St.PX[$last]; $y0 = $St.PY[$last]
            $e = $u * (0.6 + 0.4 * $u)
            $out.Add(@(($x0 + ($St.MX - $x0) * $e), ($y0 + ($St.BY - $y0) * $u * $u - 9 * 4 * $u * (1 - $u) * (1 - 0.4 * $u)), ($r * 1.08), ($r * 0.95), -1, $g[1], 0))
        }
    } else {
        # teilt sich: ein Punkt je App rollt an seinen Platz
        $s = $T - $St.TSplit
        if ($s -lt 0.16) { $u = $s / 0.16; $out.Add(@($St.MX, ($St.BY + 0.5 * $u), ($big * (1 + 0.9 * $u)), ($big * (1 - 0.6 * $u)), -1, (1 - $u * $u), 0)) }
        $home2 = 0
        for ($k = 0; $k -lt $St.N; $k++) {
            $b = $T - $St.TBack - $St.Gap * $k
            if ($b -lt 0) {
                $u = [Math]::Min(1.0, $s / 0.62); $e = 1 - [Math]::Pow(1 - $u, 4); $w = (1 - $u) * (1 - $u)
                $y = $St.BY - 2.2 * [Math]::Sin([Math]::PI * $e)
                $h = ($s - 0.66 - 0.06 * $k) / 0.32                      # kleine Welle, jeder hüpft einmal
                if ($h -gt 0 -and $h -lt 1) { $y -= 1.5 * 4 * $h * (1 - $h) }
                $c = ($b + 0.1) / 0.1; $sq = if ($c -gt 0) { 0.3 * $c } else { 0 }   # holt Schwung
                $out.Add(@(($St.MX + ($St.SX[$k] - $St.MX) * $e), ($y + $St.BR * $sq), ($St.BR * (1 + 0.5 * $w + $sq)), ($St.BR * (1 - 0.2 * $w - $sq)), $St.SC[$k], 1.0, 0))
            } elseif ($b -lt $St.Fly) {
                foreach ($g in @(@(0.045, 0.3), @(0.0, 1.0))) {
                    $u = ($b - $g[0]) / $St.Fly
                    if ($u -lt 0) { continue }
                    $e = $u * $u * (3 - 2 * $u)
                    $out.Add(@(($St.SX[$k] + ($St.IX - $St.SX[$k]) * $e), ($St.BY + ($St.IY - $St.BY) * $e - 5 * 4 * $u * (1 - $u)), $St.BR, $St.BR, $St.SC[$k], $g[1], 0))
                }
            } else { $home2++; $lastHit = $b - $St.Fly }
        }
        # der i-Punkt wächst mit jedem, der ankommt
        if ($home2 -gt 0) {
            $r = $St.IR * [Math]::Sqrt($home2 / [double]$St.N)
            $amp = if ($home2 -eq $St.N) { 0.7 } else { 0.35 }
            if ($T -lt $St.End - 0.001) { $r = $r * (1 + $amp * [Math]::Exp(-7 * $lastHit) * [Math]::Cos(14 * $lastHit)) }
            $out.Add(@($St.IX, $St.IY, $r, $r, -1, 1.0, 0))
        }
    }
    , $out
}

# Das Bild für Zeitpunkt $T: nur die geänderten Zellen, als Text mit Farbcodes. Der Cursor steht davor und danach oben links.
function Render-Intro($St, [double]$T, [bool]$Full) {
    $cols = $St.Cols; $rows = $St.Rows; $n = $cols * $rows
    $St.Tick++; $tick = $St.Tick; $stamp = $St.Stamp
    $dirty = New-Object System.Collections.Generic.List[int]
    $now = New-Object System.Collections.Generic.List[int]
    $PC = $St.PC; $PA = $St.PA; $touched = New-Object System.Collections.Generic.List[int]
    if ($Full) { for ($i = 0; $i -lt $n; $i++) { $stamp[$i] = $tick; $dirty.Add($i) } }
    foreach ($i in $St.Prev) { if ($stamp[$i] -ne $tick) { $stamp[$i] = $tick; $dirty.Add($i) } }

    # ── Punkte und Ringe in die Pixel über der Schrift ──
    foreach ($sh in (Get-IntroShapes $St $T)) {
        $sx = $sh[0]; $sy = $sh[1]; $rx = [Math]::Max(0.2, $sh[2]); $ry = [Math]::Max(0.2, $sh[3]); $flat = $sh[4]; $al = $sh[5]; $ring = $sh[6]
        $rm = [Math]::Min($rx, $ry); $grad = $St.Grad
        $xa = [Math]::Max(0, [int][Math]::Floor($sx - $rx - 1)); $xb = [Math]::Min($cols - 1, [int][Math]::Ceiling($sx + $rx + 1))
        $ya = [Math]::Max(0, [int][Math]::Floor($sy - $ry - 1)); $yb = [Math]::Min(2 * $rows - 1, [int][Math]::Ceiling($sy + $ry + 1))
        for ($y = $ya; $y -le $yb; $y++) {
            $dy = ($y + 0.5 - $sy) / $ry
            for ($x = $xa; $x -le $xb; $x++) {
                $dx = ($x + 0.5 - $sx) / $rx
                $a = (1 - [Math]::Sqrt($dx * $dx + $dy * $dy)) * $rm
                if ($ring) { $a = $ring - [Math]::Abs($a) } else { $a += 0.5 }
                if ($a -le 0.05) { continue }
                if ($a -gt 1) { $a = 1.0 }
                $a *= $al
                $c = $flat
                if ($c -lt 0) { $q = [int](16 + 11.3 * ($dx + $dy)); if ($q -lt 0) { $q = 0 } elseif ($q -gt 32) { $q = 32 }; $c = $grad[$q] }
                $p = $y * $cols + $x
                $a0 = $PA[$p]
                if ($a0 -gt 0) {
                    $an = $a + $a0 * (1 - $a); $f = $a / $an; $c0 = $PC[$p]
                    $cr = ($c0 -shr 16) -band 255; $cg = ($c0 -shr 8) -band 255; $cb = $c0 -band 255
                    $c = ([int]($cr + ((($c -shr 16) -band 255) - $cr) * $f) -shl 16) -bor ([int]($cg + ((($c -shr 8) -band 255) - $cg) * $f) -shl 8) -bor [int]($cb + (($c -band 255) - $cb) * $f)
                    $a = $an
                } else {
                    $touched.Add($p)
                    $i = ($y -shr 1) * $cols + $x
                    $now.Add($i)
                    if ($stamp[$i] -ne $tick) { $stamp[$i] = $tick; $dirty.Add($i) }
                }
                $PC[$p] = $c; $PA[$p] = $a
            }
        }
    }
    $St.Prev = $now

    # ── Tinte, die gerade erst geschrieben wurde, trocknet noch ──
    $ink = $St.Ink; $At = $St.At; $k = $St.Cold; $open = $true
    while ($k -lt $ink.Length) {
        $i = $ink[$k]; $age = $T - $At[$i]
        if ($age -lt 0) { break }
        if ($stamp[$i] -ne $tick) { $stamp[$i] = $tick; $dirty.Add($i) }
        $k++
        if ($open -and $age -ge 0.55) { $St.Cold = $k } else { $open = $false }
    }
    # ── Schimmer: läuft am Schluss vom i-Punkt nach außen ──
    $wave = -1.0
    if ($T -ge $St.TDone -and $T -lt $St.End - 0.001) { $wave = ($T - $St.TDone) * 125 }
    if ($wave -ge 0 -or $St.Wave -ge 0) {
        $lo = [Math]::Max(0.0, $(if ($St.Wave -ge 0) { $St.Wave } else { $wave }) - 16); $hi = $(if ($wave -ge 0) { $wave } else { $St.Wave }) + 1
        for ($x = [Math]::Max(0, [int]($St.IX - $hi)); $x -lt $cols -and $x -le $St.IX + $hi; $x++) {
            if ($null -eq $St.ByCol[$x] -or [Math]::Abs($x - $St.IX) -lt $lo) { continue }
            foreach ($i in $St.ByCol[$x]) { if ($stamp[$i] -ne $tick) { $stamp[$i] = $tick; $dirty.Add($i) } }
        }
    }
    $St.Wave = $wave
    # ── Namen: blenden ein, wenn ihr Punkt ankommt, und vor dem Rückweg wieder aus ──
    for ($k = 0; $k -lt $St.N; $k++) {
        $a = [Math]::Min(1.0, [Math]::Max(0.0, ($T - $St.TSplit - 0.22 - 0.03 * $k) / 0.25))
        $a = [Math]::Min($a, [Math]::Max(0.0, 1 - ($T - $St.TBack + 0.12 - $St.Gap * $k) / 0.2))
        if ($a -ne $St.LA[$k]) { $St.LA[$k] = $a; foreach ($i in $St.LI[$k]) { if ($stamp[$i] -ne $tick) { $stamp[$i] = $tick; $dirty.Add($i) } } }
    }

    # ── Geänderte Zellen ausgeben ──
    $dirty.Sort()
    $E = [char]27; $sb = New-Object System.Text.StringBuilder 8192
    $M = $St.M; $FL = $St.F; $BL = $St.B; $quad = $St.Quad
    $row = 0; $next = -1; $fgWas = -2; $bgWas = -1
    $kr = ($IntroBg -shr 16) -band 255; $kg = ($IntroBg -shr 8) -band 255; $kb = $IntroBg -band 255
    foreach ($i in $dirty) {
        $x = $i % $cols; $r = ($i - $x) / $cols
        $mask = $M[$i]; $fg = -1; $bg = -1; $chr = ' '
        if ($mask -and $T -lt $At[$i]) { $mask = 0 }
        $p = 2 * $r * $cols + $x; $a1 = $PA[$p]; $a2 = $PA[$p + $cols]
        if ($St.LC[$i] -ne [char]0 -and $St.LA[$St.LK[$i]] -gt 0.02) { $a1 = 0.0; $a2 = 0.0 }   # Namen liegen über den Ringen
        if ($mask) {
            # Farbe der Tinte: erst hell, dann Pastell, dann fast weiß
            $age = $T - $At[$i]; $c = $St.Dry[$x]
            if ($age -lt 0.55) {
                if ($age -lt 0.08) { $c0 = 0xFFFFFF; $c = $St.Hot[$x]; $f = $age / 0.08 } else { $c0 = $St.Hot[$x]; $f = ($age - 0.08) / 0.47; $f = $f * $f }
                $cr = ($c0 -shr 16) -band 255; $cg = ($c0 -shr 8) -band 255; $cb = $c0 -band 255
                $c = ([int]($cr + ((($c -shr 16) -band 255) - $cr) * $f) -shl 16) -bor ([int]($cg + ((($c -shr 8) -band 255) - $cg) * $f) -shl 8) -bor [int]($cb + (($c -band 255) - $cb) * $f)
            } elseif ($wave -ge 0) {
                $d = $wave - [Math]::Abs($x - $St.IX)
                if ($d -gt 0 -and $d -lt 16) {
                    $f = 1 - $d / 16; $c0 = $St.Grad[[int](32 * $d / 16)]
                    $cr = ($c -shr 16) -band 255; $cg = ($c -shr 8) -band 255; $cb = $c -band 255
                    $c = ([int]($cr + ((($c0 -shr 16) -band 255) - $cr) * $f) -shl 16) -bor ([int]($cg + ((($c0 -shr 8) -band 255) - $cg) * $f) -shl 8) -bor [int]($cb + (($c0 -band 255) - $cb) * $f)
                }
            }
            $cr = (($c -shr 16) -band 255) - $kr; $cg = (($c -shr 8) -band 255) - $kg; $cb = ($c -band 255) - $kb
            $f1 = $FL[$i]; $f2 = $BL[$i]
            if ($a1 -gt 0 -or $a2 -gt 0 -or -not $Rich) {
                # nur obere und untere Hälfte: Viertel zusammenfassen
                $h1 = ($(if ($mask -band 1) { $f1 } else { $f2 }) + $(if ($mask -band 2) { $f1 } else { $f2 })) / 2
                $h2 = ($(if ($mask -band 4) { $f1 } else { $f2 }) + $(if ($mask -band 8) { $f1 } else { $f2 })) / 2
            } else {
                $chr = $quad[$mask]
                $fg = ([int]($kr + $cr * $f1) -shl 16) -bor ([int]($kg + $cg * $f1) -shl 8) -bor [int]($kb + $cb * $f1)
                if ($f2 -gt 0) { $bg = ([int]($kr + $cr * $f2) -shl 16) -bor ([int]($kg + $cg * $f2) -shl 8) -bor [int]($kb + $cb * $f2) }
            }
        } else { $h1 = 0.0; $h2 = 0.0; $cr = 0; $cg = 0; $cb = 0 }
        if ($fg -lt 0 -and ($mask -or $a1 -gt 0 -or $a2 -gt 0)) {
            # zwei Pixel übereinander: oben Vordergrund, unten Hintergrund (▀), leere Hälfte bleibt durchsichtig
            $r1 = $kr + $cr * $h1; $g1 = $kg + $cg * $h1; $b1 = $kb + $cb * $h1
            $r2 = $kr + $cr * $h2; $g2 = $kg + $cg * $h2; $b2 = $kb + $cb * $h2
            if ($a1 -gt 0) { $c = $PC[$p]; $r1 += ((($c -shr 16) -band 255) - $r1) * $a1; $g1 += ((($c -shr 8) -band 255) - $g1) * $a1; $b1 += (($c -band 255) - $b1) * $a1 }
            if ($a2 -gt 0) { $c = $PC[$p + $cols]; $r2 += ((($c -shr 16) -band 255) - $r2) * $a2; $g2 += ((($c -shr 8) -band 255) - $g2) * $a2; $b2 += (($c -band 255) - $b2) * $a2 }
            $c1 = ([int]$r1 -shl 16) -bor ([int]$g1 -shl 8) -bor [int]$b1; $c2 = ([int]$r2 -shl 16) -bor ([int]$g2 -shl 8) -bor [int]$b2
            if ($a1 -gt 0 -or $h1 -gt 0) { $chr = [char]0x2580; $fg = $c1; if ($a2 -gt 0 -or $h2 -gt 0) { $bg = $c2 } }
            elseif ($a2 -gt 0 -or $h2 -gt 0) { $chr = [char]0x2584; $fg = $c2 }
        } elseif ($fg -lt 0 -and $St.LC[$i] -ne [char]0) {
            $k = $St.LK[$i]; $f = $St.LA[$k]
            if ($f -gt 0.02) { $chr = $St.LC[$i]; $fg = Mix-Rgb $IntroBg (Mix-Rgb $St.SC[$k] $IntroInk 0.35) $f }
        }
        if ($i -ne $next) {
            if ($r -gt $row) { [void]$sb.Append("$E[$($r - $row)B"); $row = $r }
            [void]$sb.Append("$E[$($x + 1)G")
        }
        $next = if ($x -eq $cols - 1) { -1 } else { $i + 1 }
        if ($bg -ne $bgWas) {
            if ($bg -lt 0) { [void]$sb.Append("$E[49m") } else { [void]$sb.Append("$E[48;2;$(($bg -shr 16) -band 255);$(($bg -shr 8) -band 255);$($bg -band 255)m") }
            $bgWas = $bg
        }
        if ($fg -ge 0 -and $fg -ne $fgWas) { [void]$sb.Append("$E[38;2;$(($fg -shr 16) -band 255);$(($fg -shr 8) -band 255);$($fg -band 255)m"); $fgWas = $fg }
        [void]$sb.Append($chr)
    }
    foreach ($p in $touched) { $PA[$p] = 0.0 }
    [void]$sb.Append("$E[0m`r"); if ($row) { [void]$sb.Append("$E[${row}A") }
    $sb.ToString()
}

function Show-Intro([bool]$Force) {
    # Läuft in jedem Fenster, das Farbcodes kann (Windows Terminal und das klassische Fenster ab Windows 10)
    if (($env:SIMPLE_HUB_NO_INTRO -and -not $Force) -or -not $Interactive) { return $false }
    try { if (-not $Host.UI.SupportsVirtualTerminal) { return $false }; $w = [Console]::WindowWidth; $h = [Console]::WindowHeight } catch { return $false }
    if ($w -lt 74 -or $h -lt 20) { return $false }
    $E = [char]27
    # App-Namen aus dem Katalog (ohne „Simple“ davor); ohne Internet die bekannten Apps
    $names = $null
    try { $names = @(@((Get-Catalog).apps) | ForEach-Object { ([string]$_.name).Trim() -replace '^Simple\s+', '' }) } catch { $names = $null }
    $St = New-Intro ([Math]::Min($w - 1, 120)) $names ($w -ge 92 -and $h -ge 28)
    $rows = $St.Rows
    $end = $St.End
    [void](Render-Intro $St 0 $false)            # unsichtbar aufwärmen: beim ersten Mal ist PowerShell langsam
    Write-Host ("`n" * $rows) -NoNewline
    Write-Host "$E[${rows}A`r$E[?25l" -NoNewline
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        while ($true) {
            $f0 = $sw.Elapsed.TotalMilliseconds
            $t = $f0 / 1000; $full = $false
            if ([Console]::KeyAvailable) { [void][Console]::ReadKey($true); $t = $end; $full = $true }
            if ($t -ge $end) { $t = $end }
            Write-Host (Render-Intro $St $t $full) -NoNewline
            if ($t -ge $end) { break }
            # 60 Bilder pro Sekunde. Start-Sleep wartet mindestens 15 ms und würde ruckeln.
            while ($sw.Elapsed.TotalMilliseconds - $f0 -lt 16) { [Threading.Thread]::Sleep(0) }
        }
        # Endbild: nur den Schriftzug behalten, Rest leeren – darunter kommt die Auswahl
        Write-Host "$E[$($St.Top + $St.WordH)B`r$E[J$E[?25h" -NoNewline
        Write-Host ''
    } finally {
        Write-Host "$E[0m$E[?25h" -NoNewline
    }
    $true
}

# ── Beta-Befehl ──────────────────────────────────────────────────────────────

function Invoke-Beta([string]$Arg) {
    $a = $Arg.Trim().ToLowerInvariant()
    if (@('', 'an', 'ein', 'on') -contains $a) {
        $apps = @(@((Get-BetaCatalog $true).apps) | Where-Object { $_.status -eq 'available' })
        if (-not $apps.Count) {
            Say ''
            Step $Sym.Soon DarkGray 'Beta' 'Noch keine Beta verfügbar – später nochmal versuchen.'
            Say ''
            return
        }
        if (-not (Test-BetaOn)) { Set-HubConfig 'channel' 'beta' }
        Say ''
        Step $Sym.On Magenta 'Beta an' 'Beta-Apps laufen neben deinen normalen Apps, mit eigenen Daten.'
        foreach ($app in $apps) { Install-App $app }
        Say '  Zurück zu nur normal: simple beta aus' DarkGray
        Say ''
        return
    }
    if (@('aus', 'off', 'stop') -contains $a) {
        # Erst alle Betas entfernen; bricht eine ab, bleibt die Beta an (nichts halb erledigt).
        foreach ($app in @((Get-BetaCatalog $true).apps)) { if (Get-Installed $app) { Uninstall-App $app } }
        if (Test-BetaOn) { Set-HubConfig 'channel' $null }
        Say ''
        Step $Sym.Ok Green 'Beta aus' 'Deine normalen Apps bleiben, wie sie sind.'
        Say ''
        return
    }
    Fail "Unbekannt: simple beta $Arg" 'simple beta = Beta an und installieren   simple beta aus = zurück zu nur normal'
}

# ── Start ────────────────────────────────────────────────────────────────────

function Invoke-Main([string[]]$A) {
    $force = @($A | Where-Object { $_ -eq '--force' -or $_ -eq '-f' }).Count -gt 0
    $A = @($A | Where-Object { $_ -ne '--force' -and $_ -ne '-f' })
    $cmd = if ($A.Count) { $A[0].ToLowerInvariant() } else { '' }
    $rest = if ($A.Count -gt 1) { ($A[1..($A.Count - 1)]) -join ' ' } else { '' }
    switch -Regex ($cmd) {
        '^$'                          { if ($Interactive) { $shown = Show-Intro $false; Confirm-ProfileName; Invoke-Picker $shown } else { Show-Help }; break }
        '^welcome$'                   { [void](Show-Intro $false); Confirm-ProfileName; break }   # nach der Installation, still
        '^(name|ich)$'                { Invoke-Name $rest; break }
        '^intro$' {
            if (-not (Show-Intro $true)) { Say ''; Say '  Die Startanimation braucht ein Fenster mit Farben, mind. 74 x 20 Zeichen groß.' DarkGray; Say '' }
            break
        }
        '^(list|ls)$'                 { Show-List; break }
        '^beta$'                      { Invoke-Beta $rest; break }
        '^(install|add|i)$' {
            $app = Find-App $rest
            # Eine Beta direkt installieren schaltet die Beta an, damit Updates mitkommen.
            if ((Test-BetaApp $app) -and -not (Test-BetaOn) -and $app.status -eq 'available') { Set-HubConfig 'channel' 'beta' }
            Install-App $app $force
            break
        }
        '^(update|upgrade|up)$' {
            $cat = Get-Catalog
            if ((Get-Key $rest) -eq 'hub') { if (-not (Update-Hub $cat)) { Say ''; Step $Sym.Ok Green 'Simple Hub' "ist aktuell ($HubVersion)"; Say '' }; break }
            if ($rest) {
                $app = Find-App $rest
                $st = Get-AppState $app
                if ($st.State -eq 'missing') { Fail "$($app.name) ist nicht installiert." "Installieren: simple install $($app.id)" }
                Install-App $app
                break
            }
            $any = Update-Hub $cat
            foreach ($app in (Get-AllApps)) { if ((Get-AppState $app).State -eq 'update') { Install-App $app; $any = $true } }
            if (-not $any) { Say ''; Step $Sym.Ok Green 'Alles aktuell' ''; Say '' }
            break
        }
        '^(uninstall|remove|rm)$' {
            if ((Get-Key $rest) -eq 'hub') { Uninstall-Hub } else { Uninstall-App (Find-App $rest) }
            break
        }
        '^(info|show)$'               { Show-Info (Find-App $rest); break }
        '^(help|-h|--help|-\?|/\?)$'  { Show-Help; break }
        '^(version|-v|--version)$'    { Say "Simple Hub $HubVersion"; break }
        default                       { Fail "Unbekannter Befehl: $cmd" 'simple help zeigt alle Befehle.' }
    }
}

try {
    Invoke-Main $Argv
    exit 0
} catch {
    Clear-Line
    $ex = $_.Exception
    while (($ex -is [System.Management.Automation.MethodInvocationException] -or $ex -is [AggregateException]) -and $ex.InnerException) { $ex = $ex.InnerException }
    $msg = $ex.Message
    $hint = [string]$ex.Data['hint']
    if ($ex -is [System.Net.Http.HttpRequestException] -or $ex -is [System.Threading.Tasks.TaskCanceledException]) {
        $msg = 'Keine Verbindung zum Server.'
        $inner = $ex; while ($inner.InnerException) { $inner = $inner.InnerException }
        $hint = 'Internet prüfen und nochmal versuchen. (' + $inner.Message + ')'
    }
    Say ''
    Say-Parts '  ' Gray ($Sym.Fail + ' ') Red $msg Gray
    if ($hint) { foreach ($l in ($hint -split "`n")) { Say ('    ' + $l.Trim()) DarkGray } }
    Say ''
    exit 1
}
