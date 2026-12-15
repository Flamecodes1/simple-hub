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

# ── Startanimation: Blumen → „Simple Hub“ mit Ästen zu den Apps ───────────────
# 1. Ein Garten aus verschiedenen Blumen wächst, blüht auf und verblasst wieder.
# 2. „Simple Hub“ setzt sich aus flackernden Code-Zeichen zusammen.
# 3. Darunter wachsen Äste zu jeder App aus dem Katalog (neue Apps kommen automatisch dazu)
#    und ziehen sich wieder zurück. Übrig bleibt „Simple Hub“, darunter die Auswahl.
# Farben wie Simple Upload (Wispr-Stil). Nur in Fenstern mit Farbcodes. Jede Taste überspringt.
# Aus mit: $env:SIMPLE_HUB_NO_INTRO = '1'
# Achtung: PowerShell unterscheidet bei Variablen nicht groß/klein ($S = $s).

$IntroInk  = 0xF4F0E9   # warmes Off-White
$IntroDim  = 0x6B665E   # gedämpftes Grau-Braun
$IntroDark = 0x2A2723
$IntroBg   = 0x0C0C0C
$IntroPastel = @(0xF6C3DC, 0xF9CDB8, 0xF6E2A6, 0xBFE6D5, 0xC3D8F7, 0xCFC3F7)   # rosé, pfirsich, butter, mint, himmel, lavendel
$IntroCode = '01{}[]<>/\=+-*:;$#%&@!?~^'

function Mix-Rgb([int]$From, [int]$To, [double]$F) {
    if ($F -le 0) { return $From }; if ($F -ge 1) { return $To }
    $cr = ($From -shr 16) -band 255; $cg = ($From -shr 8) -band 255; $cb = $From -band 255
    $cr = [int]($cr + ((($To -shr 16) -band 255) - $cr) * $F)
    $cg = [int]($cg + ((($To -shr 8) -band 255) - $cg) * $F)
    $cb = [int]($cb + (($To -band 255) - $cb) * $F)
    ($cr -shl 16) -bor ($cg -shl 8) -bor $cb
}

# Pastell-Verlauf über die Breite (0..1)
function Get-Pastel([double]$F) {
    $n = $IntroPastel.Count - 1
    $p = [Math]::Min($n - 0.0001, [Math]::Max(0, $F * $n))
    $i = [int][Math]::Floor($p)
    Mix-Rgb $IntroPastel[$i] $IntroPastel[$i + 1] ($p - $i)
}

function New-Intro([int]$Cols, [string[]]$Names) {
    $St = @{}
    $St.Cols = $Cols; $St.Rows = 15
    $rnd = New-Object System.Random 5

    # ── 1. Garten über die ganze Breite ──
    $St.FadeA = 1.45; $St.FadeB = 1.85          # in dieser Zeit verblasst der Garten
    $kinds = @(
        @{ H = 2.5; A = 0.25; P = 1.4; O = 0xF6C3DC; I = 0xE98DB8 },   # Kirschblüte, rosé
        @{ H = 4.0; A = 0.18; P = 2.2; O = 0xF4F0E9; I = 0xF6E2A6 },   # Margerite, weiß und butter
        @{ H = 3.0; A = 0.15; P = 2.0; O = 0xCFC3F7; I = 0xA996EE },   # Stern, lavendel
        @{ H = 5.0; A = 0.35; P = 1.5; O = 0xF9CDB8; I = 0xF2A48A },   # Dahlie, pfirsich
        @{ H = 2.0; A = 0.35; P = 1.0; O = 0xBFE6D5; I = 0xC3D8F7 },   # Klee, mint
        @{ H = 2.5; A = 0.55; P = 0.8; O = 0xC3D8F7; I = 0xCFC3F7 }    # Glockenblume, himmelblau
    )
    $stemC = Mix-Rgb 0xBFE6D5 $IntroBg 0.45; $leafC = Mix-Rgb 0xBFE6D5 $IntroBg 0.15
    $St.Flowers = New-Object System.Collections.Generic.List[object]
    $St.Ground = New-Object System.Collections.Generic.List[object]
    $gx = 2; $gw = $Cols - 3
    $nF = [Math]::Max(1, [Math]::Min(6, [int][Math]::Floor($gw / 19)))
    $slot = $gw / [double]$nF
    $list = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $nF; $i++) {
        $ts = 0.05 + 0.1 * (($i * 3) % $nF)
        $list.Add(@(($gx + $slot * ($i + 0.5) + ($rnd.NextDouble() - 0.5)), (4.6 + 1.4 * ($i % 2) + 0.4 * $rnd.NextDouble()), [Math]::Min(9.0, $slot / 2 - 1.2), $ts, ($i % 4)))
    }
    for ($i = 0; $i -lt $nF - 1; $i++) {          # kleine Knospen dazwischen, weiter unten
        $list.Add(@(($gx + $slot * ($i + 1)), (11.6 + 0.4 * $rnd.NextDouble()), 3.6, (0.25 + 0.08 * $i), (4 + $i % 2)))
    }
    $fi = 0
    foreach ($d in $list) {
        $cx = $d[0]; $cy = $d[1]; $rad = $d[2]; $kd = $kinds[$d[4]]
        # Zellen der Blüte vorrechnen: Index, Abstand (0..1), Winkel
        $ix = New-Object System.Collections.Generic.List[int]
        $q0 = New-Object System.Collections.Generic.List[double]
        $a0 = New-Object System.Collections.Generic.List[double]
        $y0 = [int][Math]::Floor($cy - $rad / 2 - 1); $y1 = [int][Math]::Ceiling($cy + $rad / 2 + 1)
        $x0 = [int][Math]::Floor($cx - $rad - 1); $x1 = [int][Math]::Ceiling($cx + $rad + 1)
        for ($yy = $y0; $yy -le $y1; $yy++) {
            if ($yy -lt 0 -or $yy -ge $St.Rows - 1) { continue }
            for ($xx = $x0; $xx -le $x1; $xx++) {
                if ($xx -lt 0 -or $xx -ge $Cols) { continue }
                $dx = $xx + 0.5 - $cx; $dy = 2 * ($yy + 0.5 - $cy)
                $q = [Math]::Sqrt($dx * $dx + $dy * $dy) / $rad
                if ($q -ge 1.12) { continue }
                $ix.Add($yy * $Cols + $xx); $q0.Add($q); $a0.Add([Math]::Atan2($dy, $dx))
            }
        }
        # Stiel von unten bis zur Blüte, leicht geschwungen, mit Blättern
        $top = [int][Math]::Floor($cy); $bot = $St.Rows - 2
        $stem = New-Object System.Collections.Generic.List[object]
        $sx = @{}
        for ($yy = $top; $yy -le $bot + 1; $yy++) { $sx[$yy] = [int][Math]::Round($cx - 0.5 + 0.9 * ([Math]::Sin($yy * 0.55 + $fi) - [Math]::Sin($top * 0.55 + $fi))) }
        for ($yy = $bot; $yy -ge $top; $yy--) {
            $xs = $sx[$yy]; $xb = $sx[$yy + 1]
            $chs = if ($xs -gt $xb) { '/' } elseif ($xs -lt $xb) { '\' } else { '|' }
            $stem.Add(@($xs, $yy, $chs, $stemC))
            $fromBot = $bot - $yy
            if ($rad -gt 4 -and ($fromBot -eq 2 -or $fromBot -eq 5) -and $yy -gt $top + 1) {
                $side = if ((($fromBot + $fi) % 2) -eq 0) { -1 } else { 1 }
                $stem.Add(@(($xs + $side), $yy, $(if ($side -lt 0) { '<' } else { '>' }), $leafC))
            }
        }
        $St.Flowers.Add(@{
            Idx = $ix.ToArray(); Q0 = $q0.ToArray(); A0 = $a0.ToArray(); Stem = $stem
            H = $kd.H; A = $kd.A; P = $kd.P; TS = $d[3]; TB = $d[3] + 0.3; CX = $cx; CY = $cy; Rad = $rad
            Od = (Mix-Rgb $kd.O $IntroBg 0.72); Ol = (Mix-Rgb $kd.O 0xFFFFFF 0.25)
            Id = (Mix-Rgb $kd.I $IntroBg 0.65); Il = $kd.I; Col = $kd.O
            Dir = $(if ($fi % 2 -eq 0) { 1 } else { -1 }); Ph = 6.28 * $rnd.NextDouble()
        })
        $fi++
    }
    $gch = '_.,_`._'
    for ($xx = 0; $xx -lt $Cols; $xx++) {
        $St.Ground.Add(@($xx, $gch[$rnd.Next($gch.Length)], (0.6 * $xx / [double]$Cols), (Mix-Rgb 0xBFE6D5 $IntroBg (0.55 + 0.2 * $rnd.NextDouble()))))
    }

    # ── 2. Schriftzug „Simple Hub“ (8 Zeilen hoch, eine Zelle = ein Zeichen) ──
    $St.TOff = 1.95                              # ab hier eigene Zeit T' = T - TOff
    $glyphs = @(
        '.#######.|##.....##|##.......|.#######.|.......##|##.....##|.#######.|.........',  # S
        '##|..|##|##|##|##|##|..',                                                          # i
        '..........|..........|########..|##..##.##.|##..##..##|##..##..##|##..##..##|..........', # m
        '.........|.........|########.|##.....##|##.....##|##.....##|########.|##.......',  # p
        '##|##|##|##|##|##|##|..',                                                          # l
        '.........|.........|.#######.|##.....##|#########|##.......|.#######.|.........'   # e
    )
    if ($Cols -ge 78) {                           # schmale Fenster: nur „Simple“
        $glyphs += @(
            ' ',
            '##....##|##....##|##....##|########|##....##|##....##|##....##|........',     # H
            '........|........|##....##|##....##|##....##|##....##|.#######|........',     # u
            '##......|##......|#######.|##....##|##....##|##....##|#######.|........'      # b
        )
    }
    $face = '#####@&8'
    $cells = New-Object System.Collections.Generic.List[object]
    $x = 0
    foreach ($g in $glyphs) {
        if ($g -eq ' ') { $x += 2; continue }
        $lines = $g.Split('|')
        for ($r = 0; $r -lt 8; $r++) { for ($c = 0; $c -lt $lines[$r].Length; $c++) { if ($lines[$r][$c] -eq '#') { $cells.Add(@(($x + $c), $r)) } } }
        $x += $lines[0].Length + 1
    }
    $St.TextW = $x - 1
    $St.TextX = [Math]::Max(1, [int][Math]::Floor(($Cols - $St.TextW - 1) / 2))
    $filled = @{}
    foreach ($cl in $cells) { $cl[0] += $St.TextX; $filled["$($cl[0]),$($cl[1])"] = $true }
    # Schriftzug-Zellen: x, y, Endzeichen, Farbe, Einrast-Zeit
    $n = $cells.Count
    $St.CX = New-Object int[] $n; $St.CY = New-Object int[] $n; $St.CCh = New-Object char[] $n
    $St.CC = New-Object int[] $n; $St.CLock = New-Object double[] $n
    for ($k = 0; $k -lt $n; $k++) {
        $cx = $cells[$k][0]; $cy = $cells[$k][1]
        $f = ($cx - $St.TextX) / [double]$St.TextW
        $St.CX[$k] = $cx; $St.CY[$k] = $cy
        $St.CCh[$k] = $face[$rnd.Next($face.Length)]
        $St.CC[$k] = Mix-Rgb (Get-Pastel $f) $IntroInk (0.15 + 0.1 * ($cy / 7.0))
        $St.CLock[$k] = 0.1 + 0.55 * $f + 0.1 * $rnd.NextDouble()
    }
    # Schatten unten rechts
    $sh = New-Object System.Collections.Generic.List[object]
    foreach ($cl in $cells) { $key = "$($cl[0] + 1),$($cl[1] + 1)"; if (-not $filled.ContainsKey($key)) { $sh.Add(@(($cl[0] + 1), ($cl[1] + 1))); $filled[$key] = $true } }
    $St.Shadow = $sh

    # ── 3. Äste: von der Unterkante zu jeder App, danach wieder zurück ──
    if (-not $Names -or $Names.Count -eq 0) { $Names = @('Upload', 'Browser', 'AirPlay', 'Keys') }
    $appCount = $Names.Count
    # Viele Apps: enger zusammen, Namen kürzer (mit „…“), schnellere Folge – passt immer ins Fenster
    $span = [Math]::Min($Cols - 3 - $St.TextX, [Math]::Max($St.TextW, $appCount * 12))
    $maxL = [Math]::Max(3, [Math]::Min(10, [int][Math]::Floor($span / $appCount) - 3))
    $gap = [Math]::Min(0.15, 0.8 / $appCount)
    $St.Apps = New-Object System.Collections.Generic.List[object]
    $longest = 0
    for ($k = 0; $k -lt $appCount; $k++) {
        $label = $Names[$k]; if ($label.Length -gt $maxL) { $label = $label.Substring(0, $maxL - 1) + [char]0x2026 }
        $longest = [Math]::Max($longest, $label.Length)
        $xa = $St.TextX + [int][Math]::Round(($k + 0.5) * $St.TextW / $appCount)
        $xn = $St.TextX + [int][Math]::Round($k * $span / $appCount) + 1
        if ($xn + $label.Length + 2 -gt $Cols - 1) { $xn = $Cols - 3 - $label.Length }
        $rn = 11 + 2 * ($k % 2)
        $mid = 9 + ($k % 2)
        # Weg als Zellenliste: runter, Ecke, quer, Ecke, runter
        $path = New-Object System.Collections.Generic.List[object]
        for ($y = 8; $y -lt $mid; $y++) { $path.Add(@($xa, $y, [char]0x2502)) }
        if ($xn -eq $xa) {
            for ($y = $mid; $y -lt $rn; $y++) { $path.Add(@($xa, $y, [char]0x2502)) }
        } else {
            $left = $xn -lt $xa
            $path.Add(@($xa, $mid, $(if ($left) { [char]0x256F } else { [char]0x2570 })))   # ╯ oder ╰
            $step = if ($left) { -1 } else { 1 }
            for ($xx = $xa + $step; $xx -ne $xn; $xx += $step) { $path.Add(@($xx, $mid, [char]0x2500)) }
            $path.Add(@($xn, $mid, $(if ($left) { [char]0x256D } else { [char]0x256E })))     # ╭ oder ╮
            for ($y = $mid + 1; $y -lt $rn; $y++) { $path.Add(@($xn, $y, [char]0x2502)) }
        }
        $t0 = 0.75 + $gap * $k
        $color = $IntroPastel[(4 + $k) % $IntroPastel.Count]   # himmel, lavendel, rosé, ...
        $St.Apps.Add(@{ Path = $path; X = $xn; Y = $rn; Label = $label; T0 = $t0; T1 = $t0 + 0.4; Color = $color; XA = $xa })
    }
    $treeEnd = 0.75 + $gap * ($appCount - 1) + 0.4 + 0.08 + 0.025 * $longest
    $ret = $treeEnd + 0.35                       # kurz stehen lassen, dann zurückziehen
    $rgap = [Math]::Min(0.06, 0.4 / $appCount)
    for ($k = 0; $k -lt $appCount; $k++) {
        $ap = $St.Apps[$k]
        $ap.R0 = $ret + $rgap * ($appCount - 1 - $k)   # Name wird gelöscht
        $ap.RN = $ap.R0 + 0.15                          # Knoten weg, Ast zieht sich zurück
        $ap.RE = $ap.RN + 0.4
    }
    $St.Shine = $ret + $rgap * ($appCount - 1) + 0.45  # Lichtschimmer, wenn alles zurück ist
    $St.End = $St.TOff + $St.Shine + 0.5

    # Feine Code-Zeichen im Hintergrund
    $bgc = New-Object System.Collections.Generic.List[object]
    for ($k = 0; $k -lt [int](55 * $Cols / 80); $k++) {
        $bx = $rnd.Next(0, $Cols); $by = $rnd.Next(0, $St.Rows)
        if ($filled.ContainsKey("$bx,$by")) { continue }
        $bgc.Add(@($bx, $by, $rnd.Next(1000), (0.05 + 0.6 * $rnd.NextDouble())))
    }
    $St.Bg = $bgc
    $St
}

# Ein Bild für Zeitpunkt $T als Text mit Farbcodes
function Render-Intro($St, [double]$T) {
    $cols = $St.Cols; $rows = $St.Rows
    $Ch = New-Object char[] ($cols * $rows); $Co = New-Object int[] ($cols * $rows)
    $code = $IntroCode; $cl = $code.Length
    $fr = [int][Math]::Floor($T * 24)                     # Flacker-Takt: 24 mal pro Sekunde
    $fade = 0.0                                           # am Ende verblasst der Hintergrund-Code
    if ($T -ge $St.End - 0.001) { $fade = 1.0 } elseif ($T -gt $St.End - 0.3) { $fade = ($T - ($St.End - 0.3)) / 0.3 }

    # Hintergrund-Code
    if ($T -gt 0.05 -and $fade -lt 1) {
        foreach ($b in $St.Bg) {
            if ($T -lt $b[3]) { continue }
            $idx = $b[1] * $cols + $b[0]
            $Ch[$idx] = $code[($b[2] + [int][Math]::Floor($T * 3 + $b[2])) % $cl]
            $Co[$idx] = Mix-Rgb $IntroDark $IntroBg $fade
        }
    }

    # ── 1. Garten: Stiele wachsen, Blüten gehen auf und drehen sich, dann verblasst alles ──
    $fg = 0.0
    if ($T -ge $St.FadeB) { $fg = 1.0 } elseif ($T -gt $St.FadeA) { $fg = ($T - $St.FadeA) / ($St.FadeB - $St.FadeA) }
    if ($fg -lt 1) {
        foreach ($g2 in $St.Ground) { if ($T -ge $g2[2]) { $idx = ($rows - 1) * $cols + $g2[0]; $Ch[$idx] = $g2[1]; $Co[$idx] = Mix-Rgb $g2[3] $IntroBg $fg } }
        $edgeCh = '*%#@'; $fillCh = '.:-=+'
        foreach ($fl in $St.Flowers) {
            if ($T -lt $fl.TS) { continue }
            $stem = $fl.Stem; $ns = $stem.Count
            $show = [int][Math]::Ceiling([Math]::Min(1.0, ($T - $fl.TS) / 0.35) * $ns)
            for ($i = 0; $i -lt $show; $i++) { $sc = $stem[$i]; $idx = $sc[1] * $cols + $sc[0]; $Ch[$idx] = $sc[2]; $Co[$idx] = Mix-Rgb $sc[3] $IntroBg $fg }
            if ($T -lt $fl.TB) { continue }
            $u = [Math]::Min(1.0, ($T - $fl.TB) / 0.6)
            $v = $u - 1
            $sz = 1 + 2.3 * $v * $v * $v + 1.3 * $v * $v
            if ($u -ge 1) { $sz = 1 + 0.03 * [Math]::Sin(($T - $fl.TB) * 5 + $fl.Ph) }
            $sz = $sz * (1 - 0.3 * $fg)
            if ($sz -lt 0.06) { $sz = 0.06 }
            $rot = $fl.Dir * (1.2 * (1 - $u) + 0.12 * $T)
            $fh = $fl.H; $fa = $fl.A; $fp = $fl.P
            $cOd = $fl.Od; $cOl = $fl.Ol; $cId = $fl.Id; $cIl = $fl.Il; $cCa = 0xB8782C; $cCb = 0xFFF0B8
            if ($fg -gt 0) { $cOd = Mix-Rgb $cOd $IntroBg $fg; $cOl = Mix-Rgb $cOl $IntroBg $fg; $cId = Mix-Rgb $cId $IntroBg $fg; $cIl = Mix-Rgb $cIl $IntroBg $fg; $cCa = Mix-Rgb $cCa $IntroBg $fg; $cCb = Mix-Rgb $cCb $IntroBg $fg }
            $ix = $fl.Idx; $q0 = $fl.Q0; $a0 = $fl.A0; $m = $ix.Length
            for ($j = 0; $j -lt $m; $j++) {
                $q = $q0[$j] / $sz
                if ($q -ge 1) { continue }
                if ($q -lt 0.17) {
                    $cA = $cCa; $cB = $cCb; $cf = 1 - $q / 0.17
                    $chr = if ($q -lt 0.09) { '@' } else { '*' }
                } else {
                    $th = $a0[$j] + $rot
                    $l1 = [Math]::Abs([Math]::Cos($fh * $th))
                    $rr1 = $fa + (1 - $fa) * [Math]::Pow($l1, $fp)
                    if ($q -ge $rr1) { continue }
                    $l2 = [Math]::Abs([Math]::Cos($fh * $th + 1.5708))
                    $rr2 = 0.6 * ($fa + (1 - $fa) * [Math]::Pow($l2, $fp))
                    $lt = 0.8 + 0.2 * [Math]::Cos($a0[$j] - 3.93)
                    # Blütenblätter mit hellem Rand und feiner Füllung, innen ein zweiter Kranz
                    if ($q -lt $rr2) { $ll = $l2; $edge = ($rr2 - $q) / $rr2; $cA = $cId; $cB = $cIl }
                    else { $ll = $l1; $edge = ($rr1 - $q) / $rr1; $cA = $cOd; $cB = $cOl }
                    if ($edge -lt 0.2) { $cf = (0.75 + 0.25 * $ll) * $lt; $chr = $edgeCh[[int][Math]::Min(3, $ll * 4)] }
                    else { $cf = (0.3 + 0.45 * $ll) * $lt; $chr = $fillCh[[int][Math]::Min(4, $ll * 3 + (1 - $edge) * 2)] }
                    if ($cf -lt 0) { $cf = 0 } elseif ($cf -gt 1) { $cf = 1 }
                }
                # Farbe direkt mischen (Funktionsaufrufe sind in PowerShell teuer)
                $ar = ($cA -shr 16) -band 255; $ag = ($cA -shr 8) -band 255; $ab = $cA -band 255
                $Co[$ix[$j]] = ([int]($ar + ((($cB -shr 16) -band 255) - $ar) * $cf) -shl 16) -bor ([int]($ag + ((($cB -shr 8) -band 255) - $ag) * $cf) -shl 8) -bor [int]($ab + (($cB -band 255) - $ab) * $cf)
                $Ch[$ix[$j]] = $chr
            }
            # wehende Blütenblätter
            if ($fg -eq 0 -and $u -ge 1 -and $fl.Rad -gt 4) {
                for ($w = 0; $w -lt 2; $w++) {
                    $age = ($T - $fl.TB - 0.6) - 0.4 * $w
                    if ($age -lt 0) { continue }
                    $px = [int][Math]::Round($fl.CX - 1 - $age * 9); $py = [int][Math]::Floor($fl.CY + 1 + $age * 3.5 + 0.6 * [Math]::Sin($age * 7 + $fl.Ph))
                    if ($px -lt 0 -or $px -ge $cols -or $py -lt 0 -or $py -ge $rows - 1) { continue }
                    $idx = $py * $cols + $px
                    $Ch[$idx] = if ($age -lt 0.4) { [char]0x2022 } else { [char]0x00B7 }
                    $Co[$idx] = Mix-Rgb $fl.Col $IntroBg ($age / 1.2)
                }
            }
        }
    }

    # ── 2. Schriftzug (eigene Zeit T') ──
    $Tp = $T - $St.TOff
    if ($Tp -lt -0.3) { return (Format-Cells $St $Ch $Co) }
    # Schatten (erscheint, wenn der Schriftzug eingerastet ist)
    $shadowA = [Math]::Min(1.0, [Math]::Max(0.0, ($Tp - 0.65) / 0.35))
    if ($shadowA -gt 0) {
        $scol = Mix-Rgb $IntroBg 0x34302B $shadowA
        foreach ($s2 in $St.Shadow) { if ($s2[1] -lt $rows) { $idx = $s2[1] * $cols + $s2[0]; $Ch[$idx] = '.'; $Co[$idx] = $scol } }
    }
    # erst flackernder Code, dann einrasten, kurzer weißer Blitz; Lichtschimmer am Schluss
    $shine = -100.0
    if ($Tp -ge $St.Shine -and $Tp -lt $St.Shine + 0.5) { $shine = -6 + ($St.TextW + 12) * (($Tp - $St.Shine) / 0.5) }
    $n = $St.CX.Length
    for ($k = 0; $k -lt $n; $k++) {
        $lock = $St.CLock[$k]
        $appear = $lock - 0.3
        if ($Tp -lt $appear) { continue }
        $cx = $St.CX[$k]; $cy = $St.CY[$k]
        $idx = $cy * $cols + $cx
        if ($Tp -lt $lock) {
            $Ch[$idx] = $code[($k * 7 + $fr * 13 + (($k * $fr) % 11)) % $cl]
            $Co[$idx] = Mix-Rgb $IntroDim $St.CC[$k] (0.6 * ($Tp - $appear) / 0.3)
            continue
        }
        $chr = $St.CCh[$k]; $c = $St.CC[$k]
        $since = $Tp - $lock
        if ($since -lt 0.12) { $c = Mix-Rgb $c 0xFFFFFF (1 - $since / 0.12) }
        elseif ($fade -eq 0 -and (($k * 31 + $fr * 7) % 173) -eq 0) { $chr = $code[($k + $fr) % $cl] }        # kleiner Glitch
        $d = [Math]::Abs(($cx - $St.TextX) - $shine + 0.5 * $cy)
        if ($d -lt 3) { $c = Mix-Rgb $c 0xFFFFFF (0.55 * (1 - $d / 3)) }
        $Ch[$idx] = $chr; $Co[$idx] = $c
    }

    # ── 3. Äste wachsen, Knoten leuchten auf, Namen tippen sich ein – dann alles zurück ──
    foreach ($ap in $St.Apps) {
        if ($Tp -lt $ap.T0 -or $Tp -ge $ap.RE) { continue }
        $path = $ap.Path; $len = $path.Count
        $g = [Math]::Min(1.0, ($Tp - $ap.T0) / ($ap.T1 - $ap.T0))
        $g = 1 - (1 - $g) * (1 - $g)
        $moving = $g -lt 1
        if ($Tp -ge $ap.RN) { $rg = ($Tp - $ap.RN) / ($ap.RE - $ap.RN); $g = 1 - $rg * $rg; $moving = $true }
        $shown = [int][Math]::Ceiling($g * $len)
        $lineC = Mix-Rgb $ap.Color $IntroBg 0.45
        $pulse = -1
        if ($fade -eq 0 -and $Tp -gt $ap.T1 + 0.2 -and $Tp -lt $ap.R0) { $pulse = [int][Math]::Floor(((($Tp - $ap.T1 - 0.2) / 0.6) % 1.0) * ($len + 3)) }
        for ($i = 0; $i -lt $shown; $i++) {
            $pc = $path[$i]
            $idx = $pc[1] * $cols + $pc[0]
            $Ch[$idx] = $pc[2]
            $c = $lineC
            if ($moving -and $i -ge $shown - 2) { $c = 0xFFFFFF }                             # leuchtende Spitze
            elseif ($pulse -ge 0) { $dp = $pulse - $i; if ($dp -ge 0 -and $dp -lt 3) { $c = Mix-Rgb $ap.Color 0xFFFFFF (0.5 - 0.15 * $dp) } }
            $Co[$idx] = $c
        }
        if ($Tp -lt $ap.T1 -or $Tp -ge $ap.RN) { continue }
        # Knoten
        $na = $Tp - $ap.T1
        $idx = $ap.Y * $cols + $ap.X
        $Ch[$idx] = if ($na -lt 0.05) { [char]0x00B7 } elseif ($na -lt 0.1) { 'o' } else { [char]0x25CF }
        $Co[$idx] = if ($na -lt 0.15) { 0xFFFFFF } else { $ap.Color }
        # Name tippt sich ein (und wird am Ende wieder gelöscht)
        $lab = $ap.Label
        $typed = [int][Math]::Floor(($na - 0.08) / 0.025)
        if ($Tp -ge $ap.R0) { $typed = [int][Math]::Floor($lab.Length * (1 - ($Tp - $ap.R0) / 0.15)) }
        if ($typed -lt 0) { continue }
        $vis = [Math]::Min($lab.Length, $typed)
        $labC = Mix-Rgb $ap.Color $IntroInk 0.25
        for ($i = 0; $i -lt $vis; $i++) {
            $idx = $ap.Y * $cols + $ap.X + 2 + $i
            if ($ap.X + 2 + $i -ge $cols) { break }
            $Ch[$idx] = $lab[$i]; $Co[$idx] = $labC
        }
        $busy = ($typed -le $lab.Length + 4) -or ($Tp -ge $ap.R0)
        if ($fade -eq 0 -and $busy -and (($fr % 4) -lt 3) -and $ap.X + 2 + $vis -lt $cols) {
            $idx = $ap.Y * $cols + $ap.X + 2 + $vis; $Ch[$idx] = [char]0x258C; $Co[$idx] = $IntroInk   # Cursor
        }
    }
    Format-Cells $St $Ch $Co
}

function Format-Cells($St, [char[]]$Ch, [int[]]$Co) {
    $E = [char]27; $cols = $St.Cols; $rows = $St.Rows
    $sb = New-Object System.Text.StringBuilder (($cols * $rows) * 6)
    for ($row = 0; $row -lt $rows; $row++) {
        $lastF = -2
        for ($col = 0; $col -lt $cols; $col++) {
            $i = $row * $cols + $col
            $chr = $Ch[$i]
            if ($chr -eq [char]0) { [void]$sb.Append(' '); continue }
            $fg = $Co[$i]
            if ($fg -ne $lastF) { [void]$sb.Append("$E[38;2;$(($fg -shr 16) -band 255);$(($fg -shr 8) -band 255);$($fg -band 255)m"); $lastF = $fg }
            [void]$sb.Append($chr)
        }
        [void]$sb.Append("$E[0m$E[K")
        if ($row -lt $rows - 1) { [void]$sb.Append("`n") }
    }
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
    try { $names = @(@((Get-Catalog).apps) | ForEach-Object { ([string]$_.name) -replace '^Simple\s+', '' }) } catch { $names = $null }
    $St = New-Intro ([Math]::Min($w - 1, 120)) $names
    $rows = $St.Rows
    $end = $St.End
    Write-Host ("`n" * $rows) -NoNewline
    Write-Host "$E[${rows}A`r$E[?25l" -NoNewline
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        while ($true) {
            $t = $sw.Elapsed.TotalSeconds
            if ([Console]::KeyAvailable) { [void][Console]::ReadKey($true); $t = $end }
            if ($t -ge $end) { $t = $end }
            $f0 = $sw.ElapsedMilliseconds
            Write-Host ((Render-Intro $St $t) + "`r$E[$($rows - 1)A") -NoNewline
            if ($t -ge $end) { break }
            $spent = $sw.ElapsedMilliseconds - $f0
            if ($spent -lt 16) { Start-Sleep -Milliseconds (16 - $spent) }
        }
        # Endbild: nur „Simple Hub“ mit Schatten behalten, Rest leeren – darunter kommt die Auswahl
        Write-Host "$E[9B`r$E[J$E[?25h" -NoNewline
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
