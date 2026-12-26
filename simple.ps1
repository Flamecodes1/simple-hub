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

$HubVersion     = '0.2.0'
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
    @('CurrentUser',  'Software\Microsoft\Windows\CurrentVersion\Uninstall'),
    @('LocalMachine', 'Software\Microsoft\Windows\CurrentVersion\Uninstall'),
    @('LocalMachine', 'Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
)

# ── Darstellung ──────────────────────────────────────────────────────────────
# Wenige Farben: Gray = Text, White = Namen, DarkGray = Nebensache, Cyan = Akzent,
# Green = erledigt, Red = Fehler. Moderne Terminals bekommen feinere Zeichen.

$Fancy       = -not [Console]::IsOutputRedirected
$Interactive = $Fancy -and -not [Console]::IsInputRedirected
$Rich        = [bool]($env:WT_SESSION -or $env:TERM_PROGRAM -or $env:SIMPLE_HUB_UNICODE)

$Vt          = $false
try { $Vt = $Fancy -and [bool]$Host.UI.SupportsVirtualTerminal } catch { }   # Farbcodes (ab Windows 10)
$Esc         = [string][char]27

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

# Langer Text: bricht im Fenster zwischen den Wörtern um und rückt die nächste Zeile ein. In Dateien bleibt er ganz.
function Say-Wrap([string]$Text, [string]$Color = 'Gray', [int]$Indent = 2) {
    $lines = if ($Fancy) { Split-Text $Text ((Get-Width) - 1 - $Indent) 20 } else { @($Text) }
    foreach ($l in @($lines)) { Say ((' ' * $Indent) + $l) $Color }
}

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

function Open-Url([string]$Url, [bool]$Stream, $Task) {
    if (-not (Test-SafeUrl $Url)) { Fail "Unsichere Adresse blockiert: $Url" 'Simple Hub lädt nur über HTTPS.' }
    $mode = if ($Stream) { [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead } else { [System.Net.Http.HttpCompletionOption]::ResponseContentRead }
    if (-not $Task) { $Task = (Get-Http).GetAsync($Url, $mode) }   # $Task: läuft schon (siehe Start-Catalog)
    $resp = $Task.GetAwaiter().GetResult()
    $final = $resp.RequestMessage.RequestUri.AbsoluteUri
    if (-not (Test-SafeUrl $final)) { $resp.Dispose(); Fail 'Umleitung auf eine unsichere Adresse blockiert.' $final }
    if (-not $resp.IsSuccessStatusCode) {
        $code = [int]$resp.StatusCode; $resp.Dispose()
        Fail "Download fehlgeschlagen (HTTP $code)." $Url
    }
    $resp
}

function Get-Text([string]$Url, $Task) {
    $resp = Open-Url $Url $false $Task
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
$script:CatalogTask = $null
# Lädt den Katalog schon mal im Hintergrund, während die Startanimation läuft. Geprüft wird er in Get-Catalog.
function Start-Catalog {
    $url = Get-CatalogUrl
    if (-not $script:Catalog -and (Test-SafeUrl $url)) { try { $script:CatalogTask = (Get-Http).GetAsync($url) } catch { $script:CatalogTask = $null } }
}

function Get-Catalog {
    if ($script:Catalog) { return $script:Catalog }
    $url = Get-CatalogUrl
    $task = $script:CatalogTask; $script:CatalogTask = $null
    try { $text = Get-Text $url $task }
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

# Alle Einträge aus der Programmliste von Windows. Direkt über .NET: rund 25 ms für alles zusammen,
# mit Get-ChildItem/Get-ItemProperty waren es über 400 ms für jede App.
function Read-Uninstall {
    foreach ($r in $UninstallRoots) {
        $root = $null
        $hive = if ($r[0] -eq 'CurrentUser') { [Microsoft.Win32.Registry]::CurrentUser } else { [Microsoft.Win32.Registry]::LocalMachine }
        try { $root = $hive.OpenSubKey($r[1]) } catch { }
        if (-not $root) { continue }
        try {
            foreach ($id in $root.GetSubKeyNames()) {
                $k = $null
                try { $k = $root.OpenSubKey($id) } catch { }        # manche Einträge darf man nicht lesen
                if (-not $k) { continue }
                try {
                    $name = [string]$k.GetValue('DisplayName')
                    if (-not $name) { continue }
                    [pscustomobject]@{
                        Name      = $name
                        Version   = [string]$k.GetValue('DisplayVersion')
                        Location  = ([string]$k.GetValue('InstallLocation')).Trim('"')
                        Icon      = [string]$k.GetValue('DisplayIcon')
                        Kind      = 'registry'
                        Key       = $id
                        RegPath   = 'Registry::' + $k.Name
                        Uninstall = [string]$k.GetValue('UninstallString')
                        Quiet     = [string]$k.GetValue('QuietUninstallString')
                        Hive      = if ($r[0] -eq 'CurrentUser') { 'user' } else { 'machine' }
                    }
                } finally { $k.Close() }
            }
        } finally { $root.Close() }
    }
}

# $Entries: Ergebnis von Read-Uninstall, wenn mehrere Apps auf einmal geprüft werden. Ohne wird frisch gelesen.
function Get-Installed($App, $Entries) {
    if ($App.installer.type -eq 'zip') {
        $dir = Join-Path $HubHome ('apps\' + $App.id)
        $meta = Read-Json (Join-Path $dir 'simple-hub.json')
        if ($meta) { return [pscustomobject]@{ Name = [string]$App.name; Version = [string]$meta.version; Location = $dir; Icon = ''; Kind = 'zip'; Key = $null; Uninstall = $null; Quiet = $null; Hive = 'user' } }
        return $null
    }
    # Erkennung: fester Registry-Schlüssel (detect.key) oder exakter Anzeigename (Groß/klein zählt).
    $keyName = if ($App.detect -and $App.detect.key) { [string]$App.detect.key } else { '' }
    $name = if ($App.detect -and $App.detect.displayName) { [string]$App.detect.displayName } else { [string]$App.name }
    if ($null -eq $Entries) { $Entries = @(Read-Uninstall) }
    foreach ($e in $Entries) {
        if ($keyName) { if ($e.Key -ne $keyName) { continue } } elseif ($e.Name -cne $name) { continue }
        return $e
    }
    $null
}

function Get-AppState($App, $Entries) {
    if ($App.status -ne 'available') { return @{ State = 'soon'; Installed = $null } }
    $inst = Get-Installed $App $Entries
    if (-not $inst) { return @{ State = 'missing'; Installed = $null } }
    if ((Compare-Version $App.version $inst.Version) -gt 0) { return @{ State = 'update'; Installed = $inst } }
    @{ State = 'installed'; Installed = $inst }
}

# ── Starten ──────────────────────────────────────────────────────────────────

# Womit startet die App? Portable: Startpfad aus dem Katalog. Sonst das Programm, dessen Symbol in der
# Programmliste steht, und wenn das nicht passt, die Verknüpfung im Startmenü.
function Get-LaunchPath($App, $Inst) {
    $in = if ($Inst.Location) { try { [IO.Path]::GetFullPath($Inst.Location).TrimEnd('\') + '\' } catch { '' } } else { '' }
    $try = if ($Inst.Kind -eq 'zip') { @(if ($App.launch) { $in + $App.launch }) } else { @((([string]$Inst.Icon) -replace ',\s*-?\d+\s*$', '').Trim().Trim('"')) }
    foreach ($p in $try) {
        if ($p -notmatch '^[a-zA-Z]:\\.+\.exe$' -or $p -match '\\unins[^\\]*$') { continue }
        try { $p = [IO.Path]::GetFullPath($p) } catch { continue }
        if ($in -and -not $p.StartsWith($in, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    if ($Inst.Kind -eq 'zip') { return $null }
    foreach ($menu in 'Programs', 'CommonPrograms') {
        $dir = [Environment]::GetFolderPath($menu)
        if (-not $dir) { continue }
        foreach ($name in @(([string]$App.name).Trim(), $Inst.Name)) {
            foreach ($p in @((Join-Path $dir ($name + '.lnk')), (Join-Path $dir "$name\$name.lnk"))) { if (Test-Path -LiteralPath $p -PathType Leaf) { return $p } }
        }
    }
    $null
}

function Start-App($App) {
    $name = ([string]$App.name).Trim()
    $inst = Get-Installed $App
    if (-not $inst) { Fail "$name ist nicht installiert." "Installieren: simple install $($App.id)" }
    $path = Get-LaunchPath $App $inst
    if (-not $path) { Fail "Die Startdatei von $name fehlt." "Neu installieren: simple install $($App.id) --force" }
    try { Start-Process -FilePath $path -WorkingDirectory (Split-Path $path) }
    catch { Fail "$name wurde nicht gestartet." 'Nochmal versuchen. Braucht die App Admin-Rechte, fragt Windows vorher nach.' }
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

# Eine Zeile für "simple list". In einem Fenster wird sie auf die Breite gekürzt, in Dateien nie.
function Write-AppRow($App, $St, [int]$Index) {
    $status = ''; $sc = 'DarkGray'
    switch ($St.State) {
        'installed' { $mc = 'Green';    $status = 'installiert' }
        'update'    { $mc = 'Cyan';     $status = 'Update {0} {1} {2}' -f $St.Installed.Version, $Sym.Arrow, $App.version; $sc = 'Cyan' }
        'missing'   { $mc = 'DarkGray'; if ($App.note) { $status = [string]$App.note; $sc = 'DarkYellow' } }
        default     { $mc = 'DarkGray'; $status = 'bald' }
    }
    $mark = Get-AppMark $St.State
    $nameColor = if ($St.State -eq 'soon') { 'DarkGray' } else { 'White' }
    $ver = if ($App.version -and $St.State -ne 'soon') { [string]$App.version } else { '' }
    $beta = if (Test-BetaApp $App) { '  Beta' } else { '' }
    $name = ([string]$App.name).Trim().PadRight($script:NameWidth)
    $id = ([string]$App.id).PadRight($script:IdWidth); $ver = $ver.PadRight(9)
    if ($Fancy) { $status = Format-Cut $status ((Get-Width) - 5 - $name.Length - $id.Length - $ver.Length - $beta.Length) }
    Write-Host '  ' -NoNewline
    if ($Vt) { Write-Host ((Get-Fg (Get-AppColor $Index)) + $mark + "$Esc[0m ") -NoNewline } else { Write-Host ($mark + ' ') -ForegroundColor $mc -NoNewline }
    Write-Host $name -ForegroundColor $nameColor -NoNewline
    Write-Host ($id + $ver) -ForegroundColor DarkGray -NoNewline
    Write-Host $status -ForegroundColor $sc -NoNewline
    if ($beta) { Write-Host $beta -ForegroundColor Magenta -NoNewline }
    Write-Host ''
}

# Breite der Spalten für Namen und Kennungen (Betas haben längere Kennungen wie "browser-beta")
$script:IdWidth = 10; $script:NameWidth = 18
function Set-ListWidth($Apps) {
    $m = 0; $n = 0
    foreach ($a in @($Apps)) { $m = [Math]::Max($m, ([string]$a.id).Length); $n = [Math]::Max($n, ([string]$a.name).Trim().Length) }
    $script:IdWidth = [Math]::Max(10, $m + 2); $script:NameWidth = [Math]::Max(18, $n + 2)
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
    Set-ListWidth $apps
    Say ''
    $beta = if (Test-BetaOn) { '  ' + $Sym.Dot + '  Beta an' } else { '' }
    Say-Parts '  ' Gray 'Simple Hub' White ('  ' + $Sym.Dot + '  ' + @($cat.apps).Count + ' Apps') DarkGray $beta Magenta
    $hi = Get-Greeting (Get-ProfileName)
    if ($hi) { Say ('  ' + $hi) Gray }
    Say ''
    $entries = @(Read-Uninstall); $i = 0
    foreach ($a in $apps) { Write-AppRow $a (Get-AppState $a $entries) $i; $i++ }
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
    if ($App.description) { Say-Wrap $App.description }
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
            else { switch ($st.State) { 'missing' { "simple install $($App.id)" } 'update' { "simple update $($App.id)" } 'installed' { "simple start $($App.id)   simple uninstall $($App.id)" } default { '' } } }
    if ($next) { Say ('  ' + $next) DarkGray; Say '' }
}

function Show-Help {
    Say ''
    Say-Parts '  ' Gray 'Simple Hub' White ('  ' + $HubVersion) DarkGray
    Say ''
    $rows = @(
        @('simple', 'Hub öffnen: Apps starten, installieren, aktualisieren'),
        @('simple list', 'alle Apps'),
        @('simple start <app>', 'App starten'),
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

# ── Oberfläche ───────────────────────────────────────────────────────────────
# "simple" allein öffnet den Hub als eigene Seite im Fenster (zweiter Bildschirmpuffer): oben der Schriftzug
# aus der Startanimation, darunter die Apps. Er bleibt offen, bis man ihn mit q schließt.
# Jede App behält ihre Farbe aus der Animation. Gezeichnet wird mit Farbcodes und festen Zeilen.

$UiText = 0xCCCCCC; $UiDim = 0x8A857C; $UiWarn = 0xE6BC72; $UiGood = 0xA6DDBF; $UiBad = 0xF29C94

function Get-Fg([int]$Rgb) { "$Esc[38;2;$(($Rgb -shr 16) -band 255);$(($Rgb -shr 8) -band 255);$($Rgb -band 255)m" }
function Get-Bg([int]$Rgb) { "$Esc[48;2;$(($Rgb -shr 16) -band 255);$(($Rgb -shr 8) -band 255);$($Rgb -band 255)m" }

function Format-Cut([string]$Text, [int]$Max) {
    if ($Max -le 0) { return '' }
    if ($Text.Length -le $Max) { return $Text }
    $Text.Substring(0, $Max - 1).TrimEnd() + (Chr 0x2026)
}

# Text in höchstens $Max Zeilen umbrechen, der Rest wird mit … gekürzt
function Split-Text([string]$Text, [int]$Width, [int]$Max) {
    $out = New-Object System.Collections.Generic.List[string]
    if ($Max -gt 0 -and $Width -gt 0) {
        $line = ''
        foreach ($word in @($Text.Trim() -split '\s+')) {
            if (-not $line) { $line = $word; continue }
            if ($out.Count -eq $Max - 1 -or $line.Length + 1 + $word.Length -le $Width) { $line += ' ' + $word } else { $out.Add((Format-Cut $line $Width)); $line = $word }
        }
        if ($line) { $out.Add((Format-Cut $line $Width)) }
    }
    $out.ToArray()
}

function Get-AppColor([int]$Index) { $IntroPastel[$Index % $IntroPastel.Count] }

# Der erste Halbsatz der Beschreibung reicht für die Liste ("Dateien mit der Clique teilen")
function Get-ShortText($App) { (([string]$App.description) -split '[.,;:](?:\s|$)|\s[\u2013\-]\s')[0].Trim() }

function Get-AppMark([string]$State) { switch ($State) { 'installed' { $Sym.On } 'update' { $Sym.Up } 'missing' { $Sym.Off } default { $Sym.Soon } } }

# Wartet auf eine Taste. Nicht mit ReadKey allein: das hielte Strg+C fest.
function Wait-Key {
    while (-not [Console]::KeyAvailable) { Start-Sleep -Milliseconds 25 }
    [Console]::ReadKey($true)
}
function Clear-Keys { while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) } }

function Set-HubRow($Ui, [int]$I, $Entries) {
    $app = $Ui.Apps[$I]; $st = Get-AppState $app $Entries
    $row = @{ App = $app; State = $st.State; Rgb = Get-AppColor $I; Name = ([string]$app.name).Trim(); Short = Get-ShortText $app; Mark = Get-AppMark $st.State }
    $row.Ver = if ($st.State -eq 'soon') { '' } elseif ($st.State -eq 'update') { '{0} {1} {2}' -f $st.Installed.Version, $Sym.Arrow, $app.version } else { [string]$app.version }
    $row.Status = switch ($st.State) { 'installed' { 'installiert' } 'update' { 'Update' } 'missing' { if ((Test-BetaApp $app) -or ([string]$app.note) -match '^Beta') { 'Beta' } else { '' } } default { 'bald' } }
    $Ui.Rows[$I] = $row
}

function Set-HubTotals($Ui) {
    $Ui.NameW = 4; $Ui.VerW = 5; $Ui.StatW = 0; $Ui.Updates = 0
    foreach ($r in $Ui.Rows) {
        $Ui.NameW = [Math]::Max($Ui.NameW, $r.Name.Length); $Ui.VerW = [Math]::Max($Ui.VerW, $r.Ver.Length); $Ui.StatW = [Math]::Max($Ui.StatW, $r.Status.Length)
        if ($r.State -eq 'update') { $Ui.Updates++ }
    }
    $Ui.HubNew = [bool]($Ui.Cat.hub -and (Compare-Version $Ui.Cat.hub.version $HubVersion) -gt 0)
    if ($Ui.HubNew) { $Ui.Updates++ }
}

# Verteilt die Zeilen. Reicht der Platz nicht: erst Abstände weg, dann der Schriftzug, zuletzt rollt die Liste.
function Set-HubLayout($Ui) {
    try { $w = [Console]::WindowWidth; $h = [Console]::WindowHeight } catch { $w = 80; $h = 24 }
    $Ui.W = $w; $Ui.H = $h
    $n = $Ui.Apps.Count; $St = $Ui.St
    $need = $n + 5                                           # Begrüßung, Apps, Lücke, Beschreibung, Meldung, Tasten
    $Ui.Word = [bool]($St -and $w -gt $St.Cols -and $St.Top + $St.WordH + $need -le $h)
    if ($Ui.Word) { $Ui.X = $St.OX; $Ui.BW = $St.WordW; $y = $St.Top + $St.WordH }
    else { $Ui.X = [Math]::Min(2, [Math]::Max(0, $w - 40)); $Ui.BW = [Math]::Max(12, [Math]::Min(104, $w - 1 - 2 * $Ui.X)); $y = 0 }
    $Ui.Y0 = $y
    $spare = $h - $y - $need
    $gapTop = 0; $gapHead = 0; $desc = 1; $gapList = 1; $msg = 1; $vis = $n
    if ($spare -gt 0) { $gapHead = 1; $spare-- }
    if ($spare -gt 0) { $gapTop = 1; $spare-- }
    if ($spare -gt 0) { $desc++; $spare-- }
    if ($spare -gt 0) { $desc++; $spare-- }
    if ($spare -lt 0) { $msg = 0; $spare++ }                 # Meldungen stehen dann auf der Tastenzeile
    if ($spare -lt 0) { $gapList = 0; $spare++ }
    if ($spare -lt 0) { $desc = 0; $spare++ }
    if ($spare -lt 0) { $vis = [Math]::Max(1, $n + $spare) }
    $Ui.Vis = $vis; $Ui.Desc = $desc
    $Ui.YHead = $y + $gapTop
    $Ui.YList = $Ui.YHead + 1 + $gapHead
    $Ui.YDesc = $Ui.YList + $vis + $gapList
    $Ui.YMsg = if ($msg) { $Ui.YDesc + $desc } else { -1 }
    $Ui.YHint = $Ui.YDesc + $desc + $msg
    Set-HubScroll $Ui
}

# Neue Fenstergröße: Schriftzug neu berechnen, damit er wieder passt und in der Mitte sitzt.
function Set-HubWord($Ui) {
    if ($env:SIMPLE_HUB_NO_INTRO) { return }
    $size = Get-IntroSize $Ui.W $Ui.H $Ui.Apps.Count; $cols = [Math]::Min($Ui.W - 1, 120)
    if ($size -lt 0) { $Ui.St = $null }
    elseif (-not $Ui.St -or $Ui.St.Size -ne $size -or $Ui.St.Cols -ne $cols) { $Ui.St = New-Intro $cols $null $size $Ui.Level $true }
    $Ui.WordText = $null
}

function Set-HubScroll($Ui) {
    $o = $Ui.Off
    if ($Ui.Sel -lt $o) { $o = $Ui.Sel }
    if ($Ui.Sel -ge $o + $Ui.Vis) { $o = $Ui.Sel - $Ui.Vis + 1 }
    $o = [Math]::Max(0, [Math]::Min($o, $Ui.Apps.Count - $Ui.Vis))
    $moved = $o -ne $Ui.Off; $Ui.Off = $o
    $moved
}

function Get-At([int]$Y, [int]$X) { "$Esc[$($Y + 1);$($X + 1)H" }

function Get-HubHead($Ui) {
    if ($Ui.YHead -ge $Ui.H) { return '' }
    $max = $Ui.BW - 2
    $right = if ($Ui.Updates) { '{0} {1} {2}' -f $Sym.Up, $Ui.Updates, $(if ($Ui.Updates -eq 1) { 'Update' } else { 'Updates' }) } else { '' }
    $ver = if ($Ui.Word) { 'Simple Hub ' + $HubVersion } else { $HubVersion }
    $left = $Ui.Hello; $title = ''
    if (-not $Ui.Word) { $title = 'Simple Hub'; if ($left) { $left = '  ' + $Sym.Dot + '  ' + $left } }
    $room = $max - $title.Length - $(if ($title) { 2 } else { 0 })
    if ($right.Length + $ver.Length + 5 + $left.Length -gt $room) { $ver = '' }
    if ($right.Length + 2 + $left.Length -gt $room) { $left = Format-Cut $left ($room - $right.Length - 2) }
    $sb = (Get-At $Ui.YHead 0) + "$Esc[0m$Esc[2K" + (Get-At $Ui.YHead ($Ui.X + 1))
    if ($title) {
        # ohne Schriftzug: kleiner Titel mit dem Verlauf des Punkts
        $sb += (Get-Fg $IntroLogo[1]) + $Sym.On + ' '
        for ($i = 0; $i -lt $title.Length; $i++) { $sb += (Get-Fg (Mix-Rgb (Get-LogoColor ($i / ($title.Length - 1.0))) $IntroInk 0.35)) + $title[$i] }
    }
    $sb += "$Esc[39m" + $left
    $gap = '  ' + $Sym.Dot + '  '
    $tail = $right.Length + $ver.Length + $(if ($right -and $ver) { $gap.Length } else { 0 })
    $sb += Get-At $Ui.YHead ($Ui.X + 1 + $max - $tail)
    if ($right) { $sb += (Get-Fg $IntroPastel[3]) + $right }
    if ($ver) { $sb += (Get-Fg $UiDim) + $(if ($right) { $gap } else { '' }) + $ver }
    $sb + "$Esc[0m"
}

function Get-HubRow($Ui, [int]$I) {
    $r = $Ui.Rows[$I]; $y = $Ui.YList + $I - $Ui.Off
    if ($I -lt $Ui.Off -or $I -ge $Ui.Off + $Ui.Vis -or $y -ge $Ui.H) { return '' }
    $v = $Ui.In[$I]; $h = $Ui.Hl[$I] * $v
    if ($v -le 0) { return (Get-At $y 0) + "$Esc[0m$Esc[2K" }
    $w = $Ui.BW - 2                                          # ohne die beiden Enden der Markierung
    $name = $r.Name.PadRight($Ui.NameW); $stat = $r.Status; $ver = $r.Ver.PadLeft($Ui.VerW)
    # Platz: links Punkt und Name, rechts Stand und Version, dazwischen worum es geht
    $free = $w - 4 - $Ui.NameW - 1 - $Ui.VerW - 2 - $Ui.StatW
    if ($free -lt 2) { $ver = $r.Ver; $free = $w - 5 - $Ui.NameW - $ver.Length - 2 - $stat.Length }
    if ($free -lt 2) { if ($stat) { $ver = '' } ; $free = $w - 5 - $Ui.NameW - $ver.Length - $stat.Length }
    if ($free -lt 2) { $ver = ''; if ($r.State -ne 'update') { $stat = '' }; $free = $w - 5 - $Ui.NameW - $stat.Length }
    if ($free -lt 1) { $name = (Format-Cut $r.Name ($w - 6 - $stat.Length)); $free = $w - 5 - $name.Length - $stat.Length }
    $tail = $stat.Length + $ver.Length + $(if ($stat -and $ver) { 2 } else { 0 })
    $mid = $w - 5 - $name.Length - $tail
    $short = ''
    if ($free -ge 24) { $short = '   ' + (Format-Cut $r.Short ($free - 6)) }
    $dim = Mix-Rgb $IntroBg (Mix-Rgb $UiDim $UiText (0.5 * $h)) $v
    $sb = (Get-At $y 0) + "$Esc[0m$Esc[2K" + (Get-At $y $Ui.X)
    if ($h -gt 0.01) {
        $back = Mix-Rgb $IntroBg $r.Rgb (0.26 * $h)
        $sb += (Get-Fg $back) + (Chr 0x2590) + (Get-Bg $back)
    } else { $sb += ' ' }
    $sb += ' ' + (Get-Fg (Mix-Rgb $IntroBg $r.Rgb $v)) + $r.Mark + '  '
    $sb += if ($r.State -eq 'soon') { Get-Fg $dim } elseif ($v -ge 1 -and $h -le 0.01) { "$Esc[39m" } else { Get-Fg (Mix-Rgb $IntroBg (Mix-Rgb $UiText 0xFFFFFF $h) $v) }
    $sb += $name + (Get-Fg $dim) + $short.PadRight([Math]::Max(0, $mid))
    if ($stat) { $sb += (Get-Fg $(if ($r.State -eq 'update') { Mix-Rgb $IntroBg $r.Rgb $v } else { $dim })) + $stat + $(if ($ver) { '  ' } else { '' }) }
    if ($ver) { $sb += (Get-Fg $dim) + $ver }
    $sb += ' '
    if ($h -gt 0.01) { $sb += "$Esc[49m" + (Get-Fg $back) + (Chr 0x258C) }
    $sb + "$Esc[0m"
}

# Unter der Liste: was die gewählte App kann, ein Hinweis dazu und die Meldung der letzten Aktion
function Get-HubPanel($Ui) {
    $r = $Ui.Rows[$Ui.Sel]; $w = $Ui.BW - 4; $x = $Ui.X + 2; $sb = ''
    $text = [string]$r.App.description; $note = [string]$r.App.note
    $n = $Ui.Desc
    $lines = @()
    if ($n -gt 0) {
        $noteLines = @(if ($note) { Split-Text $note $w $(if ($n -gt 2) { 1 } else { $n - 1 }) })
        $lines = @(@(Split-Text $text $w ($n - $noteLines.Count)) | ForEach-Object { , @($_, $UiDim) })
        foreach ($l in $noteLines) { $lines += , @($l, $UiWarn) }
    }
    for ($i = 0; $i -lt $n; $i++) {
        if ($Ui.YDesc + $i -ge $Ui.H) { break }
        $sb += (Get-At ($Ui.YDesc + $i) 0) + "$Esc[0m$Esc[2K"
        if ($i -lt $lines.Count) { $sb += (Get-At ($Ui.YDesc + $i) $x) + (Get-Fg (Mix-Rgb $IntroBg $lines[$i][1] $Ui.Pa)) + $lines[$i][0] }
    }
    $sb + "$Esc[0m"
}

function Get-HubHints($Ui) {
    if ($Ui.Ask) { return , @(@('j', 'ja, entfernen', 0), @('n', 'nein', 0)) }
    $s = $Ui.Rows[$Ui.Sel].State
    $k = @()
    switch ($s) {
        'missing'   { $k += , @('Enter', 'installieren', 0) }
        'update'    { $k += , @('Enter', 'aktualisieren', 0); $k += , @('o', "$(Chr 0xF6)ffnen", 5) }
        'installed' { $k += , @('Enter', "$(Chr 0xF6)ffnen", 0) }
    }
    if ($Ui.Updates) { $k += , @('u', 'alles aktualisieren', 2) }
    if ($s -eq 'installed' -or $s -eq 'update') { $k += , @('Entf', 'entfernen', 3) }
    if ($s -ne 'soon') { $k += , @('i', 'Info', 4) }
    $k += , @('q', 'Ende', 1)
    , $k
}

function Get-HubFoot($Ui) {
    $sb = ''; $x = $Ui.X + 2; $w = $Ui.BW - 4
    $msg = $Ui.Msg
    if ($Ui.Ask) { $msg = @('?', $UiWarn, ($Ui.Rows[$Ui.Sel].Name + ' wirklich entfernen?')) }
    $y = $Ui.YMsg
    if ($y -lt 0 -and $msg -and -not $Ui.Ask) { $y = $Ui.YHint }
    if ($y -ge 0 -and $y -lt $Ui.H) {
        $sb += (Get-At $y 0) + "$Esc[0m$Esc[2K"
        if ($msg) { $sb += (Get-At $y $x) + (Get-Fg $msg[1]) + $msg[0] + "$Esc[39m " + (Format-Cut $msg[2] ($w - 2)) }
    }
    if ($y -ne $Ui.YHint -and $Ui.YHint -lt $Ui.H) {
        # was nicht passt, fällt weg: das Unwichtigste zuerst
        $k = Get-HubHints $Ui
        while ($true) {
            $len = 3 * ($k.Count - 1); $worst = 0
            foreach ($q in $k) { $len += $q[0].Length + 1 + $q[1].Length; $worst = [Math]::Max($worst, $q[2]) }
            if ($len -le $w -or -not $worst) { break }
            $k = @($k | Where-Object { $_[2] -ne $worst })
        }
        $line = ''; $left = $w
        foreach ($q in $k) {
            if ($q[0].Length + 1 -ge $left) { break }
            $t = Format-Cut $q[1] ($left - $q[0].Length - 1); $left -= $q[0].Length + 1 + $t.Length + 3
            $line += "$Esc[39m" + $q[0] + ' ' + (Get-Fg $UiDim) + $t + '   '
        }
        $sb += (Get-At $Ui.YHint 0) + "$Esc[0m$Esc[2K" + (Get-At $Ui.YHint $x) + $line.TrimEnd()
    }
    $sb + "$Esc[0m"
}

function Get-HubMore($Ui) {
    # rollt die Liste, steht rechts neben ihr, dass es weitergeht
    if ($Ui.Vis -ge $Ui.Apps.Count) { return '' }
    $x = [Math]::Min($Ui.W - 2, $Ui.X + $Ui.BW); $sb = ''
    if ($Ui.Off -gt 0) { $sb += (Get-At $Ui.YList $x) + (Get-Fg $UiDim) + $Sym.Up }
    if ($Ui.Off + $Ui.Vis -lt $Ui.Apps.Count) { $sb += (Get-At ($Ui.YList + $Ui.Vis - 1) $x) + (Get-Fg $UiDim) + $Sym.Down }
    $sb + "$Esc[0m"
}

function Show-HubPage($Ui, [bool]$All) {
    $sb = New-Object Text.StringBuilder 16384
    if ($All) {
        [void]$sb.Append("$Esc[0m$Esc[2J$Esc[H")
        if ($Ui.Word) {
            if (-not $Ui.WordText) { $Ui.WordText = Render-Intro $Ui.St $Ui.St.End $true }
            [void]$sb.Append($Ui.WordText)
        }
    }
    [void]$sb.Append((Get-HubHead $Ui))
    for ($i = $Ui.Off; $i -lt $Ui.Off + $Ui.Vis; $i++) { [void]$sb.Append((Get-HubRow $Ui $i)) }
    [void]$sb.Append((Get-HubMore $Ui)).Append((Get-HubPanel $Ui)).Append((Get-HubFoot $Ui))
    Write-Host $sb.ToString() -NoNewline
}

# Führt etwas aus, dessen Ausgabe unter dem Schriftzug steht. Danach kommt die Liste zurück.
function Invoke-HubStep($Ui, [bool]$Pause, [scriptblock]$Do) {
    # Info ist lang: passt es nicht unter den Schriftzug, nimmt es die ganze Seite
    $y = if ($Pause -and $Ui.H - $Ui.Y0 -lt 19) { 0 } else { $Ui.Y0 }
    Write-Host "$Esc[0m$(Get-At $y 0)$Esc[J" -NoNewline
    $ok = $true
    try { & $Do | Out-Null }
    catch { $ok = $false; Clear-Line; $Ui.Bad = Write-Problem $_ }
    if ($Pause -or -not $ok) { Clear-Keys; Say '  Weiter mit einer Taste' DarkGray; [void](Wait-Key) }
    else { Start-Sleep -Milliseconds 700 }                  # kurz stehen lassen, damit man das Häkchen sieht
    Clear-Keys
    $ok
}

function Update-HubRows($Ui) {
    $entries = @(Read-Uninstall)
    for ($i = 0; $i -lt $Ui.Apps.Count; $i++) { Set-HubRow $Ui $i $entries }
    Set-HubTotals $Ui
}

function Invoke-HubUpdateAll($Ui) {
    if (-not $Ui.Updates) { $Ui.Msg = @($Sym.Ok, $UiGood, 'Alles ist aktuell.'); return }
    $done = New-Object System.Collections.Generic.List[string]; $bad = New-Object System.Collections.Generic.List[string]
    $null = Invoke-HubStep $Ui $false {
        foreach ($r in $Ui.Rows) {
            if ($r.State -ne 'update') { continue }
            # klappt eine App nicht, kommen die anderen trotzdem dran
            try { Install-App $r.App; $done.Add($r.Name + ' ' + $r.App.version) } catch { Clear-Line; $null = Write-Problem $_; $bad.Add($r.Name) }
        }
        if ($Ui.HubNew) { try { if (Update-Hub $Ui.Cat) { $Ui.Restart = $true; $done.Add('Simple Hub ' + $Ui.Cat.hub.version) } } catch { Clear-Line; $null = Write-Problem $_; $bad.Add('Simple Hub') } }
        if ($bad.Count) { Clear-Keys; Say '  Weiter mit einer Taste' DarkGray; [void](Wait-Key) }
    }
    foreach ($d in $done) { $Ui.Log.Add(@($Sym.Ok, 'Green', ($d + ' aktualisiert'))) }
    foreach ($d in $bad) { $Ui.Log.Add(@($Sym.Fail, 'Red', ($d + ' nicht aktualisiert'))) }
    if ($bad.Count) { $Ui.Msg = @($Sym.Fail, $UiBad, ('Nicht geklappt: ' + ($bad -join ', '))) }
    else { $Ui.Msg = @($Sym.Ok, $UiGood, $(if ($done.Count -eq 1) { $done[0] + ' ist da.' } else { "$($done.Count) Updates fertig." })) }
}

function Invoke-HubAction($Ui, [string]$Action) {
    $row = $Ui.Rows[$Ui.Sel]; $app = $row.App; $name = $row.Name
    switch ($Action) {
        'install' {
            if (Invoke-HubStep $Ui $false { Install-App $app }) {
                $Ui.Log.Add(@($Sym.Ok, 'Green', "$name $($app.version) $(if ($row.State -eq 'update') { 'aktualisiert' } else { 'installiert' })"))
                $Ui.Msg = @($Sym.Ok, $UiGood, "$name ist $(if ($row.State -eq 'update') { 'aktualisiert' } else { 'installiert' }). Enter $(Chr 0xF6)ffnet die App.")
            } else { $Ui.Log.Add(@($Sym.Fail, 'Red', "${name}: $($Ui.Bad)")); $Ui.Msg = @($Sym.Fail, $UiBad, $Ui.Bad) }
        }
        'uninstall' {
            if (Invoke-HubStep $Ui $false { Uninstall-App $app }) {
                $Ui.Log.Add(@($Sym.Ok, 'Green', "$name entfernt")); $Ui.Msg = @($Sym.Ok, $UiGood, "$name ist entfernt.")
            } else { $Ui.Log.Add(@($Sym.Fail, 'Red', "${name}: $($Ui.Bad)")); $Ui.Msg = @($Sym.Fail, $UiBad, $Ui.Bad) }
        }
        'info'   { $null = Invoke-HubStep $Ui $true { Show-Info $app } }
        'update' { Invoke-HubUpdateAll $Ui }
    }
    if ($Action -ne 'info') { Update-HubRows $Ui }
    Set-HubLayout $Ui | Out-Null
    $Ui.Pa = 1.0
    Show-HubPage $Ui $true
}

# Die Seite selbst. Gibt $Ui zurück (Log = was passiert ist, Restart = der Hub hat sich selbst aktualisiert).
function Invoke-Picker($St, [int]$Level) {
    $apps = Get-AllApps; $n = $apps.Count
    $Ui = @{ St = $St; Level = $Level; Cat = Get-Catalog; Apps = $apps; Rows = New-Object object[] $n; Hl = New-Object double[] $n; In = New-Object double[] $n; Sel = 0; Off = 0; Pa = 0.0
             Msg = $null; Ask = $false; Bad = ''; WordText = $null; Restart = $false; Log = New-Object System.Collections.Generic.List[object]; Hello = Get-Greeting (Get-ProfileName) }
    if (-not $n) { Fail 'Im Katalog steht gerade keine App.' }
    Update-HubRows $Ui
    for ($i = 0; $i -lt $n; $i++) { if ($Ui.Rows[$i].State -ne 'soon') { $Ui.Sel = $i; break } }
    Set-HubLayout $Ui | Out-Null
    $Ui.Hl[$Ui.Sel] = 1.0
    Write-Host "$Esc[?25l" -NoNewline
    Show-HubPage $Ui (-not $Ui.Word)                         # der Schriftzug steht nach der Animation schon da
    $sw = [Diagnostics.Stopwatch]::StartNew(); $was = 0.0; $start = $true; $sized = -1.0
    while ($true) {
        $t = $sw.Elapsed.TotalSeconds; $dt = [Math]::Min(0.05, $t - $was); $was = $t
        try { $new = [Console]::WindowWidth -ne $Ui.W -or [Console]::WindowHeight -ne $Ui.H } catch { $new = $false }
        if ($new) { Set-HubLayout $Ui | Out-Null; Show-HubPage $Ui $true; $sized = $t }
        elseif ($sized -ge 0 -and $t - $sized -gt 0.2) { $sized = -1.0; Set-HubWord $Ui; Set-HubLayout $Ui | Out-Null; Show-HubPage $Ui $true }   # erst wenn das Ziehen vorbei ist

        if ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true); $go = ''; $old = $Ui.Sel; $foot = $false
            $state = $Ui.Rows[$Ui.Sel].State; $has = $state -eq 'installed' -or $state -eq 'update'
            if ($Ui.Ask) {
                $Ui.Ask = $false; $foot = $true
                if ($k.KeyChar -eq 'j' -or $k.KeyChar -eq 'y') { $go = 'uninstall' }
            } else {
                if ($Ui.Msg) { $Ui.Msg = $null; $foot = $true }
                switch ($k.Key) {
                    'UpArrow'   { $Ui.Sel = ($Ui.Sel - 1 + $n) % $n }
                    'K'         { $Ui.Sel = ($Ui.Sel - 1 + $n) % $n }
                    'DownArrow' { $Ui.Sel = ($Ui.Sel + 1) % $n }
                    'J'         { $Ui.Sel = ($Ui.Sel + 1) % $n }
                    'Home'      { $Ui.Sel = 0 }
                    'End'       { $Ui.Sel = $n - 1 }
                    'Enter'     { if ($state -eq 'installed') { $go = 'open' } elseif ($state -ne 'soon') { $go = 'install' } }
                    'O'         { if ($has) { $go = 'open' } }
                    'I'         { if ($state -ne 'soon') { $go = 'info' } }
                    'U'         { $go = 'update' }
                    'Delete'    { if ($has) { $Ui.Ask = $true; $foot = $true } }
                    'Escape'    { return $Ui }
                    'Q'         { return $Ui }
                }
            }
            if ($go) {
                for ($i = 0; $i -lt $n; $i++) { $Ui.In[$i] = 1.0 }; $start = $false
                if ($go -eq 'open' -or ($go -eq 'update' -and -not $Ui.Updates)) {
                    # bleibt auf der Seite: nur die Meldung ändert sich
                    if ($go -eq 'update') { $Ui.Msg = @($Sym.Ok, $UiGood, 'Alles ist aktuell.') }
                    else {
                        $name = $Ui.Rows[$Ui.Sel].Name
                        try { Start-App $Ui.Rows[$Ui.Sel].App; $Ui.Msg = @($Sym.Ok, $UiGood, "$name startet.") }
                        catch { $Ui.Msg = @($Sym.Fail, $UiBad, (Get-Problem $_)[0]) }
                    }
                    Clear-Keys; $foot = $true
                } else {
                    Invoke-HubAction $Ui $go
                    if ($Ui.Restart) { return $Ui }
                    $was = $sw.Elapsed.TotalSeconds; continue
                }
            }
            if ($Ui.Sel -ne $old) {
                $Ui.Pa = 0.0; $foot = $true
                if (Set-HubScroll $Ui) { Show-HubPage $Ui $false }
            }
            if ($foot) { Write-Host (Get-HubFoot $Ui) -NoNewline }
        }

        # ── Bewegung: die Zeilen erscheinen nacheinander, die Markierung blendet zur nächsten App über ──
        $sb = ''; $busy = $false
        for ($i = 0; $i -lt $n; $i++) {
            $goal = if ($i -eq $Ui.Sel) { 1.0 } else { 0.0 }; $h = $Ui.Hl[$i]; $v = $Ui.In[$i]
            if ($h -ne $goal) { $h = if ($goal) { [Math]::Min(1.0, $h + $dt / 0.09) } else { [Math]::Max(0.0, $h - $dt / 0.16) } }
            if ($start -and $v -lt 1) { $v = [Math]::Max(0.0, [Math]::Min(1.0, ($t - 0.04 * ($i - $Ui.Off)) / 0.2)) }
            if ($h -ne $Ui.Hl[$i] -or $v -ne $Ui.In[$i]) { $Ui.Hl[$i] = $h; $Ui.In[$i] = $v; $sb += Get-HubRow $Ui $i }
            if ($h -ne $goal -or $v -lt 1) { $busy = $true }
        }
        if ($Ui.Pa -lt 1) { $Ui.Pa = [Math]::Min(1.0, $Ui.Pa + $dt / 0.14); $sb += Get-HubPanel $Ui; $busy = $true }
        if ($sb) { Write-Host $sb -NoNewline }
        if ($busy) { while (($sw.Elapsed.TotalSeconds - $t) -lt 0.016) { [Threading.Thread]::Sleep(0) } } else { $start = $false; Start-Sleep -Milliseconds 20 }
    }
}

function Invoke-Hub {
    if (-not $Vt) { Confirm-ProfileName; Show-List; return }   # Fenster ohne Farbcodes: einfache Liste
    $level = Get-IntroLevel                                    # vor dem Wechsel, der zweite Puffer sieht immer modern aus
    Start-Catalog
    $Ui = $null
    Write-Host "$Esc[?1049h$Esc[2J$Esc[H$Esc[?25l" -NoNewline
    try {
        $St = Show-Intro $false $level (Get-IntroMemory)
        if ($null -eq (Get-ProfileName)) {
            Write-Host "$Esc[?25h" -NoNewline
            Confirm-ProfileName
            Start-Sleep -Milliseconds 900
            Write-Host "$Esc[2J$Esc[H" -NoNewline
            if ($St) { Write-Host (Render-Intro $St $St.End $true) -NoNewline }
        }
        $Ui = Invoke-Picker $St $level
    } finally {
        Write-Host "$Esc[0m$Esc[?25h$Esc[?1049l" -NoNewline
    }
    if ($Ui.Log.Count) {
        Say ''
        foreach ($l in $Ui.Log) { Say-Parts '  ' Gray ($l[0] + ' ') $l[1] $l[2] Gray }
        Say ''
    }
    if ($Ui.Restart) { & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $HubHome 'simple.ps1') }
}

# ── Startanimation: der Punkt schreibt „Simple Hub“ ──────────────────────────
# Gleicher Look wie der Simple Browser: der Pastell-Punkt ist der Hauptdarsteller.
# 1. Der Punkt fällt ins Bild, federt und schreibt „Simple Hub“ in Schreibschrift (ohne i-Punkt).
# 2. Er springt nach unten und teilt sich: ein kleiner Punkt je App aus dem Katalog, mit Namen.
# 3. Alle springen zurück und werden zusammen der i-Punkt, ein Schimmer läuft durch die Schrift.
# Einmal am Tag und nach einem Hub-Update läuft sie ganz (rund 6 s), sonst kurz (rund 1 s): Der Punkt
# schreibt den Namen schnell und springt direkt auf das i.
# Nur in Fenstern mit Farbcodes. Jede Taste überspringt. Aus mit: $env:SIMPLE_HUB_NO_INTRO = '1'
# Gezeichnet wird nur, was sich seit dem letzten Bild geändert hat (sonst zu langsam in PowerShell).
# Maße: x in Zeichen, y in halben Zeilen – so ist eine Einheit in beide Richtungen gleich groß.
# Achtung: PowerShell unterscheidet bei Variablen nicht groß/klein ($S = $s).

$IntroInk = 0xF4F0E9   # warmes Off-White
$IntroBg  = 0x0C0C0C
$IntroPastel = @(0xC3D8F7, 0xCFC3F7, 0xF6C3DC, 0xF9CDB8, 0xF6E2A6, 0xBFE6D5)   # himmel, lavendel, rosé, pfirsich, butter, mint
$IntroLogo = @(0xCFC3F7, 0xF9CDB8, 0xBFE6D5)   # Verlauf des Punkts: lavendel, pfirsich, mint

# Der Schriftzug, vorgerechnet aus Dancing Script (SIL Open Font License), in drei Größen.
# Cells: je Zelle 7 Zeichen (Wert = Zeichen - 256): x, y, Schreibzeit, gefüllte Sechstel, dann die Form
# für Stufe 2, 1 und 0 (siehe Get-IntroLevel). Nur harte Kanten: halbhelle Ränder sehen unscharf aus.
# IntroEdge: Rand eines runden Punkts, je Stufe das passende Zeichen für 32 Richtungen x 17 Abstände.
# Pen: Weg des Punkts beim Schreiben, gleichmäßig über die Zeit, x und y mal 4.
$IntroWordBig = @{
    W = 104; H = 13; K = 1.22; Base = 18.25; DotX = 19.96; DotY = 6.65
    Cells = ('ĄĆĀĜĻėčăĆāĸŧąąĂĆāĠũĘĀăćāĿƀĊĉĂćĂĿĉĉĉāćĂĠŪĀĀāĈĂĂƅĞĀĂĈĂĿĉĉĉăĈăĿůĊĉĂĉăĂƆĞāĄĈăĀŝĀĀăĉăįŴĝĉĄĉĄĽŭĈĉąĉĄĴŲąąąĊąĂƄĀĀĆĉąİĄĄąĆĊąăƣĞāćĉąİŎĄąćĊąăƣĞĀĈĉĆİĄĄą' +
              'ĈĊĆāŹĀĀĉĉĆļŧĆąĊĉćĞĽĈĉċĉććŽāāČĉĈĀŸĀĀċĈĈĺŘđđČĈĈğžĉĉčĈĉĀŸĀĀČćĉĿĉĉĉčćĉĕĎĎčċćĉĪƩđđČĆĊĽŰĚąċĆĊĿĉĉĉĊĆċďŶĝāċąċĐŞăĀĊąċļŲĆąĉĆċăƆĞāĉąČĽŮĈĉĈąČĿųĉĉćąčďįĝā' +
              'ĈĄčĐŞăĀĆąčăƆāāćĄčĴŲąąĆĄĎĿŭĉĉąĄĎįųĉĉĄĄĎĂƅĞĀĄăďĪƪđđąăďĿĉĉĉĆăďĐšďĀĄĂĐĠŪĘĀąĂĐĿŢĉĉĆĂĐėƁĜčąāĐĠŨĘĀĆāđļťĠąćāđğƁĜāćĀĒĠŨĀĀĈāĒāŹęĀĈĀĒİĄĄąĉĀēļĆĆąĊĀēČĬĆą' +
              'ċĀĔČĬćđČĀĔĬŊĆąčĀĕĐŠėąČāĕĪđđđčāĕĿĉĉĉčĂĖğƂĜĉČĂĖĿĉĉĉċĂėĠŪĘĀčăėāŸĀĀČăėğžĉĉċăėľŦĠĉċĄĘĂƄĞĀČĄĘāŸĀĀĒąęğƀĜĉđąęľţĈĉĒĆĚĀŸĀĀĐąĚĠūĘąđĆĚğƁĜāĐĆěĿĉĉĉďĆěĨŬĘĀ' +
              'ĐćĜğƀĜĉďćĜľŤĉĉĎĈĜĀƨĀĀďĈĝĿĉĉĉĐĈĝĵœččďĉĝăƆĞāĐĉĝăāāāđĉĞăāāāĒĉĞăƣęāĒĈğĠũăĀēĈğĸŧąąĔĈĠĿĉĉĉĔćĠĠŪĘĀĕćġĿŢĉĉĖćġĿĉĉĉėćĢćŽāāėĆĢĵœĚčĘĆģĞĽğĉęĆģăŻęāęąģİūĄą' +
              'ĚąĤļććąěąĤĿĉĉĉĜąĥĿŭĈĉĝąĥĔšėĀěĆĦĺƫđđĜĆĦĿĉĉĉěćħĿĉĉĉĚćħĠŪĘĀĜĈħāŻęĀěĈħĿžĉĉĚĈĨľŦĠĉęĉĨĀƃĀĀĚĉĨăƤāāěĉĨāġęĀĕąĪĀŨĀĀĖąĪİŎĄąėąĪĐİėĀĖĆĪĿĉĉĉĕĆĪĪđđđĖĈĬąŻęā' +
              'ĕĈĬĿĉĉĉĔĉĭăƤāāĕĉĭāŻęāĝćįćŽāāĝĆİĵńĎčĞĆİĞĽğąğĆıďāāāğąıĀŨĀĀĠąıİăăĀġąıĀŝĀĀĠĆĲĿĉĉĉġĆĲĿŭĉĉġćĳğƂĜčĠćĳĿĉĉĉğćĳĠŪĘĀğĈĴĪđđđĠĈĴĿĉĉĉġĈĴāďďčğĉĴĂƃĀĀĠĉĴċƈāā' +
              'ġĉĵďāāāĢĉĵăƤāāĢĈĶĠŨĀĀģĈĶĸťĠąĤćķĸūĘđĜćĺĿĉĉĉħĆĽćƁĜāĨĆľāŸĀĀĨąľĸŧąąĩąĿĎĮĜāĪąĿďƥāāīąŀĿųĉĉĬąŀĽŰćąĭąŀĐŝĀĀĭĆŁĕĎĎčīĆŁĪƩđđĬĆŁĿĉĉĉĭćŁĀŸĀĀĬćłğƀĜĉīćłľŤĠĉ' +
              'ĬĈłĀŸĀĀĪćŃĀŨĀĀīĈŃćƁāāĪĈŃľŢĈĉĩĈńĸŧĄąĪĉńĀŸĀĀĩĉńăģāāĨĈńĠŨĀĀĨĉńăāāāħĉŅăāāāĦĉŅăĞĞāĦĆŇĿĉĉĉĥĄňĠĘĘĀĦĄňİĄĄąħĄňĀŝĀĀĦąňĿĉĉĉħąňążďčĥąňĺƪđđĥĆŉĿŢĉĉĦćŊėĶčč' +
              'ĥćŊĿĉĉĉĦĈŋĀŸĀĀĤĈŋĿųĉĉĥĈŋĿžĉĉĥĉŌĕčččĤĉŌĿĉĉĉģĉŌĠŪĘĀĤĊōğƀĊĉģĊōľŤĠĉĤċŎążęčģċŎĿĉĉĉĢċŏĪđđđĢČŏċƆĞāģČŏćŻāāİĆœğſĜĉıĆœăŻęāıąŔġūěąĲąŔĞƁĜāĳąŕāŸĀĀĲĄŕĠŨĀĀ' +
              'ĳĄŕĞŤĠĉĴĄŖāźęĀĳăŖĀŸĀĀĴăŗľťĠĉĵăŗāźęĀĵĂŘľŤĠĉĶĂŘāźĀĀĵāřįĝĝāĶāřĕČČčĵĀřļŚĆąĶĀřĔėėčĴĀŚĠūĘąĴāŚĿžĉĉĳāŚĸťĠąĴĂśāŸĀĀĳĂśğƀĜĉĲĂśľŤĠĉıĂŜĀŨĀĀĲăŜğƀĜĉıăŝľŤĠĉ' +
              'İăŝĀŨĀĀıĄŝğƀĜĉİĄŞľŤĠĉİąŞĿžĉĉįąşĺťĠđįĆŠĿĉĉĉĮĆŠĨŬĘđĮćšľŦĠĉįćšĿĉĉĉĮĈŢĿƬĉĉįĈŢĿĊĊĉĮĉŢĂĢĞĀįĉŢċāāāİĈţĀŝĀĀİĉţďāāāıĉţăƤāāıĈŤĀŨĀĀĲĉŤĀŸĀĀĲĈŤĸŧąąĳĈťįōĝĉ' +
              'ĳćťĨŬĘđĴćŦĿĉĉĉĵćŦĽĚĚĉĶćŧČĬćąķćŧďƥāāĸćŨăƤāāĸĆŨİūĄąĹćŨĀŸĀĀĹĆũľŜĠĉĺĆũćŽāāĺąŪĿĉĉĉĻąŪĄďďčĺĄŪĐŞăĀĹĄūİŎăąĹąūăƣĀĀĸĄūĠũăĀĸąūăƤāāķąŬğſĜĉĶąŬļťĆąĵąŭĠũĘĀ' +
              'ĶĆŭćħāāĵĆŭĿĉĉĉĴĆŮĸūĘąĴĈŰĿĉĉĉĵĈŰĐšďĀĴĉŰċƈāāĵĉűďįāāĶĉűČĬćčķĉŲČĬćāĸĉŲćŽāāĹĉųăƣęāĹĈųĠũăĀĺĈųĜťĆąĻĈŴćŻęāĻćŴĠŪĘĀļćŵĔĴččńąŷĂĞĞĀŅąŷăƤāāŅĄŸİăăĀņĄŸĸŧąą' +
              'ňĄŹĽĚĚĉňąŹăƣĞāŉĄźļąąąŉąźăƣĞĀŊĄźļąąąŊąźăƣĞĀŋĄźĴąąąŋąźăƣĀĀŌĄŻİąąąŌąŻăƣĀĀōĄżĸŧąąŏĄżĵœĚčŏążāŹĀĀŐĄŽİŎĄąŅăƀăƤāāńăƀĂĢĞĀńĂƀĪƪđđŅĂƀĿžĉĉńāƁĀŨĀĀņĂƁĀŸĀĀ' +
              'ŅāƁļťĆąņāƂğƁĜĉņĀƂĠŨĀĀŇāƂāŸĀĀŇĀƃĸŧąąňĀƃČĬĆąŉĀƄļŚćąŊĀƄĐşėĀŊāƄążęčŉāƅĿĉĉĉňāƅĨŬĘđŉĂƅėƂĜčňĂƆĿŢĉĉŇĂƆĠŨĀĀŉăƆāŸĀĀňăƆĿžĉĉŇăƇĺŦĠđŇĄƈĿĉĉĉŇąƈğƀĜĉņąƉĿĉĉĉ' +
              'ŇĆƉāźęĀņĆƉĿĉĉĉŅĆƊĺŦĠđņćƊėĶččŅćƋĿĉĉĉńćƋĠŬĘĀņĈƋĀŸĀĀŅĈƌğƀĊĉńĈƌľŦĠĉŅĉƌążęčńĉƍĿĉĉĉŃĉƍĨŬĘđŃĊƍĂƃĀĀńĊƍĀŸĀĀőĀƓĔĴėčŐĀƓĠūĘąőāƓĀŸĀĀŐāƔĿžĉĉŏāƔĨŬĘĀŐĂƕążĎč' +
              'ŏĂƕľŤĉĉŎĂƕĀŨĀĀŏăƖğƀĜĉŎăƖĺŘđđŎĄƗĿĉĉĉŎąƘğƂĜĉōąƘĿƬĉĉŎĆƙążĎčōĆƙĿĉĉĉŌĆƙĨŬĘđōćƚĿžĊĉŌćƚĿŤĉĉŌĈƛĿĉĉĉōĈƛĕČČčŋĈƛĨŬĘđŋĉƜĊƇđđŌĉƜĿĉĉĉōĉƜĕĎĎčŌĊƜĂƄĀĀōĊƜāŸĀĀ' +
              'œąƟļąąąŔąƟĐşĀĀŒąƟĠŪĘĀœĆƟėƁĜčŒĆƟĿŢĉĉőĆƠĠŨĀĀœćƠĀŸĀĀŒćƠĿžĉĉőćơĺŦđđőĈơįŷĝĉŒĈƢĿůĊĉőĉƢĂƃĀĀŒĉƢċƈāāœĈƣĀŝĀĀœĉƣćāāāŔĉƣāŹęāŔĈƣİūĄąŕĈƤĞƁĜāŕćƤĠŨĀĀŗąƦĀŨĀĀ' +
              'ŘąƦĐŞăĀřĆƦĀŸĀĀŘĆƦğžĉĉŗĆƦľŤĠĉŖĆƧĀŨĀĀŘćƧāźęĀŗćƧĿĉĉĉŖćƧľŤĠĉŖĈƨĿĉĉĉŗĈƨĕČČčŖĉƩăƆĞāŗĉƩďāāāŘĉƩćāāāřĉƪăģęāřĈƪĠũăĀŚĈƫĸŧĆąśĈƫįĝĝāśćƬĠŬĘđŞąƭğžĉĉşąƮćŽāā' +
              'ŠĄƯľťĠąšĄƯćŻęāšăưĸŖĠąŢăưćƁĜāŢĂƱĺťđđţĂƱąŻččţāƲĿĉĉĉŢĀƳĸŧąąţĀƳĴŲĆąšĀƳĀŨĀĀŢāƳğƁĜĉšāƴľŢĉĉŠāƴĠūĘĀšĂƴćħāāŠĂƵĿĉĉĉşĂƵĨūĘąŠăƶąŻęčşăƶĿĉĉĉŞăƶĨūĘđşĄƷĥńčč' +
              'ŞĄƷĿĉĉĉŝĄƷĨŬĘđŝąƸĿŢĉĉŜąƹĠŪĘĀŞĆƹāźĀĀŝĆƹĿĉĉĉŜĆƹľŦĠđŝćƺĕČČčŜćƺĿĉĉĉŜĈƻĿĉĉĉŝĈƻĕčččśĉƼĂƃĀĀŜĉƼįŴĝĉŝĉƼĽŭĉĉŞĉƽļąąąşĉƽļĆĆąŠĉƾďƁāāšĉƾāŹęĀšĈƿĿĉĉĉšćǀĀŨĀĀ' +
              'ŢćǀĿĉĉĉţćǀĀŸĀĀţĆǁĀďďĀŢĆǁĿĉĉĉŢąǂĐŞăĀšąǂİĄĄąšĆǂăƆĞāŠąǂĠũăĀŠĆǃėƂĜčşĆǃĨŇđđşćǄĊƇĞđŠćǄĵűĚčŠĈǅĂƆĞđŢĈǆčĭČčţĈǆČĬĆĀŤĈǇĆŽāāťĈǇāŹęĀťćǈĸŖĠąŦćǈĀźĀĀ')
    Pen = ('19,51 11,61 13,73 24,79 36,78 46,72 50,60 44,49 33,43 24,35 22,23 27,13 37,5 49,5 52,16 48,28 66,35 67,51 63,62 67,73 78,69 85,59 96,55 105,46 113,50 ' +
              '111,62 105,66 90,50 87,62 86,68 112,62 120,54 131,51 130,63 133,74 143,68 144,55 117,55 129,50 154,55 162,46 173,43 177,54 173,65 163,73 153,64 155,50' +
              ' 152,50 150,62 147,74 143,86 142,92 163,60 184,50 198,47 206,37 211,26 216,15 210,11 203,21 198,32 193,44 189,55 188,68 197,73 206,65 214,61 225,57 23' +
              '3,48 229,40 218,46 211,56 209,68 218,75 230,72 239,63 255,43 277,41 289,39 302,39 314,39 314,28 287,21 277,18 284,8 294,7 292,19 288,31 283,43 280,55 ' +
              '276,67 272,78 284,47 300,20 316,5 323,7 319,19 315,31 312,43 309,55 307,67 310,71 328,46 330,54 328,66 335,73 344,64 352,52 348,63 351,74 362,69 369,5' +
              '9 380,43 388,34 394,23 398,11 390,14 384,24 378,36 374,47 371,59 370,71 379,78 389,71 394,59 391,48 384,55 388,66 400,67 408,58')
}
$IntroWordMid = @{
    W = 85; H = 10; K = 1.00; Base = 14.50; DotX = 16.60; DotY = 4.99
    Cells = ('ĄąĀĀŸĀĀăąāėƁĜčĂąāľţćąāąāĠŨĀĀāĆĂĪƩđđĂĆĂĿĉĉĉăĆĂĕĎĎčĂćăċƈāāăćăĿųĉĉĄćĄĴŲąąĄĈĄĀƃĀĀąćąİĄĄąąĈąăƄĀĀĆćąİŎĄąĆĈąāŹĀĀćĈĆĀŸĀĀććĆİĄĄąĈććļĆĆąĉććďƁāāĊćĈāŹęĀ' +
              'ĉĆĈĠŬĘđĊĆĉĿžĉĉċĆĉĀŸĀĀċąĉĀŝĀĀĊąĊĿŭĉĉĉąĊīŶĝāĊĄĊĐŝĀĀĈąċĂƃĀĀĉĄċĴŲĆąĈĄċĿŭĈĉćĄČįŴĝĉćăČĐŞăĀĆĄčċƈāāąĄčĂƄĀĀĆăčĴŲąąąăĎĿŭĉĉĄăĎįŶĝāăĂďĀƨĀĀĄĂďĿĉĉĉąĂďĕďďč' +
              'ĄāĐĸŖąąąāđğƀĜĉąĀđĠũăĀĆāđāŸęĀĆĀĒĸŧĆąćĀĒĎĮĜāĈĀēăƤāāĉĀĔăƤāāĊĀĔīĝĝđċĀĕĔĴėčċāĖĕČČčĊāĖľŤĠĉĉāėĀŨĀĀċĂėāŸĀĀĊĂėğžĉĉĉĂėĪđđđĉăĘĂƄĞĀĊăĘāŸĀĀĎăęĀŨĀĀďăęĐŞăĀ' +
              'ďĄęćƁĜāĎĄĚĿŢĉĉčĄĚĨūĘąĎąěćŻęččąěĿĉĉĉČąĜĠŪĘĀčĆĜĿĊĊĉČĆĜĪƪđđČćĝĂƃĞĀčćĝċāāāĎćĞďāāāďćĞăƤāāďĆğĀŨĀĀĐĆğĸŧąąđąġĨŬđđēĆġĀŸĀĀēąĢğžĜĉĔąĢāŻęāĔĄģİūĘąĕĄĤĞĽćĉ' +
              'ĖĄĤįōĝĉĖăĤĀŨĀĀėăĥĀŝĀĀėĄĥĿĉĉĉĘĄĥĔšďĀėąĦĿĉĉĉĖąĦĪđđđĖĆħĿĉĉĉĕĆĨĠŪĘĀĕćĨĂĞĞāĖćĨćŽāāĒĄĪļĆĆąēĄĪĔėėčđĄĪĀŨĀĀĒąīĿĉĉĉĒĆĬğƁĜĉđĆĬĿĉĉĉĐćĭĂƆĞĀđćĭďāāāėĆįćƁĜā' +
              'ĘąİĞĽğĉęąİāŹęāęĄıĠũăĀĚĄıİąąąěĄıİĄĄąĜąĲĀŸĀĀĚąĲĪƪđđěąĲĿĉĉĉěĆĳėĶČčĚĆĴĿŢĉĉĚćĴċƈāāěćĵďƥāāĜćĵćŽāāĝĆĶĸŖąąĞąĸĺđđđğąļĿžĉĉĠąĽāŻęāĠĄĽĵĚĚčġĄľĞĽğāĢĄĿăƤāā' +
              'ĢăĿĀũĀĀģăĿİăăĀģĄŀċƈāāĤăŀĀŝĀĀĤĄŀĿĉĉĉĥĄŀĔšėčĥąŁążĎčĤąŁĿĉĉĉģąłĠŪĘĀĤĆłćŻęāģĆŃľŢĉĉĢĆŃİūĄąģćŃĀŸĀĀĢćńăģāāġćńćāāāĠćŅĎāāāğćŅĀĞĞĀğăňļąąąĠăňĐşėĀĞĄŉĨŬĘđ' +
              'ğĄŉĿĉĉĉğĆŋĕčččĞĆŋĿĉĉĉĞćŌĿžĉĉĝćŌĩňđđĞĈōąĥĎčĝĈōĿŢĉĉĜĈŎĠŨĀĀĝĉŏğƂĜĉĜĉŏĪƪđđĨąœāŸĀĀĨĄŔĽĚĚąĩĄŔćŽāāĩăŕġŀěĀĪăŕĞĽğĉīăŖāŸĀĀīĂŗĞĽğĉĬĂŗāŸĀĀĬāŘğƂĜĉĬĀřĽŭĉĉ' +
              'īĀŚľţĠĉĪĀŚĠŪĘĀīāŚġŻęāĪāśĿžĉĉĩāśĨūĘąĪĂŜāźęĀĩĂŜğžĉĉĨĂŝĸūĘđĨăŞĿžĉĉħăŞĨūĘđħĄşĿĉĉĉĦĄşĠŪĘĀħąŠğƂĜĉĦąŠľŦĠĉĦĆšĿĉĉĉħĆšĕčččĦćŢăƆĞāħćţďƥāāĨćţćŽāāĩćŤāŹęĀ' +
              'ĩĆŤĠũĘĀĪĆťľŤĠĉĪąŦĠŪĘĀĬĆŧăŹĀĀĭĆŧĀŸĀĀĭąŧĸŧĄąĮąŨĞĽćĉįąũćŽāāİąũĀŸĀĀįĄũĺūđđİĄŪğƂċčİăŪĐŞăĀįăūİĄĄąĮăūİŎĄąĭăŬĀŨĀĀĮĄŬāŹęĀĭĄŬďƁĜāĬĄŭļťĆąīĄŭĠŨĘĀĬąŮĵƋČč' +
              'īąŮĿŢĉĉīĆůĿĊĊĉĪćŰĂƃĞĀīćŰďƥāāĬćűčĭćčĭćűČĬĆąĮćŲĎĮāāįćųăŻęāįĆųĠŨĀĀİĆŴĘķĆąıĆŴāŻęāıąŵĠĿĘĀĸĄŷĂƄĞĀĸăŷĠŨĀĀĹăŸİĄĄąĻăŹĿůĉĉĻĄŹāŹĀĀļăźļĆĆąĽăźļĆĆąľăŻļąąą' +
              'ĿăŻļąąąŁăŽĵœĚąłăŽĐİėĀĹĂƀąĥęčĸĂƀċƆĞāĸāƁĺťĠđĹāƁğƀĜĉĹĀƂİūĘąĺĀƂĜĻćąĻĀƃăƤāāļĀƄĿĉĉĉĽĀƄĄƍďĀļāƅğƀĜĉĻāƅĺŘđđļĂƆāżęĀĻĂƆĿĉĉĉĺĂƇĠŬĘĀĺăƈľŤĠĉĹĄƉĻƉđđĺĄƉĿžĉĉ' +
              'ĺąƊążęčĹąƊĿĉĉĉĸąƋĠŪĘĀĹĆƋėƂĜčĸĆƋľŦĠđĹćƌāźęĀĸćƍĿžĉĉķćƍĠŬĘđķĈƍĀƃĀĀĸĈƍĀŸĀĀŃĀƓĀŸĀĀłĀƓĞţĈĉŁĀƔĠŨĀĀłāƔążęčŁāƕľŦĠĉŁĂƖğƂĜĉŀĂƖĨŇđđŀăƗĿŢĉĉŀĄƘėƂċčĿĄƘĺŦĠđ' +
              'ŀąƙążďčĿąƚĿĉĉĉľąƚĠŪĘĀĿĆƛĿžĉĉľĆƛĺŦđđľćƜįŷĝĉĿćƜėċċčĿĈƜĀŹĀĀŅĄƟĄĤďĀńĄƟļććąŃĄƟĠŪĘĀńąƠėĶččŃąƠľŤĠĉłĆơĈƨĞĀŃĆơĿĉĉĉńĆơĀďďĀŃćƢċƈāāńćƢďƥāāŅćƣăŻęāŅĆƣĠũĘĀ' +
              'ņĆƤľŤĠĉňĄƦİąąąŉĄƦĐşėĀŉąƦĀŸĀĀňąƦğƀĜĉŇąƧľťĠĉňĆƧāźďĀŇĆƨĿĉĉĉņćƨĀƃĀĀŇćƩċƈāāňćƩčƥāāŉćƪăƤāāŊćƪāŸĀĀŊĆƫĸūĄąŋĆƫĿŢĉĉŋąƬĨŬĘđŎĄƮģŻęāŏăƯĞĽğĉŐăƯāźęĀŐĂưĺťĠđ' +
              'őĂƱāźęĀőāƲľŤĠĉŒāƲĀŸĀĀŒĀƳĔšďĀőĀƳĿĈĈĉŐĀƳĸťĆąŏĀƴĀŨĀĀŐāƴćƁāāŏāƴľŤĠĉŎāƵĠŪĘĀŏĂƵćŻęāŎĂƶĿŢĉĉōĂƶĠŪĘĀŎăƷķƋĚčōăƷľŢĉĉŌăƸĠŨĀĀōĄƸğƀĜĉŌĄƹľŦĠĉōąƹāźęĀŌąƺĿĉĉĉ' +
              'ŌĆƻĿĊĊĉŋćƼĊĪĞđŌćƼĿųĉĉōćƽĴŲąąŎćƽĸŧąąŏćƾĎƁāāŐćƿāŸĀĀŐĆƿľŤĠĉŐąǁĪđđđőąǁĕČČčőĄǁĐşėĀŐĄǂļĆĆąŏĄǃĸŧąąŎąǃĪđđđŏąǃĕĎĎčŎĆǄĀƃĀĀŏĆǅĭŶĝāőĆǆıŏĄąŒĆǇĘķąąœĆǇćŻęā' +
              'œąǈĠĿĘĀ')
    Pen = ('16,40 10,48 12,58 20,63 31,62 39,57 42,47 37,39 28,33 20,27 19,17 23,9 32,3 41,2 44,11 40,21 55,27 56,40 53,49 56,58 65,55 71,47 79,43 87,36 93,39 92,' +
              '49 87,52 75,39 72,49 71,54 92,49 100,42 108,40 107,50 110,59 118,54 119,44 97,43 107,39 127,43 134,36 143,33 146,42 143,52 135,58 126,51 128,39 126,39' +
              ' 124,49 121,59 118,68 117,74 135,47 152,39 164,37 169,29 174,20 178,10 173,7 168,16 163,25 159,34 156,44 155,54 162,58 169,51 176,48 185,44 192,37 188' +
              ',31 180,36 174,44 173,54 180,60 189,57 197,50 210,34 228,32 238,30 248,30 259,30 258,21 236,15 228,13 234,5 242,4 240,13 237,23 233,33 231,43 228,53 2' +
              '24,62 234,37 247,14 260,3 266,4 262,14 260,24 257,33 254,43 252,53 255,56 270,36 272,42 270,52 276,58 283,51 290,41 286,50 289,59 298,55 303,46 312,33' +
              ' 319,26 324,17 327,7 321,9 315,18 311,27 308,37 305,47 305,57 312,62 320,56 324,47 322,37 316,43 319,52 329,53 335,46')
}
$IntroWordSmall = @{
    W = 71; H = 9; K = 0.83; Base = 12.00; DotX = 13.98; DotY = 4.11
    Cells = ('ăĄĀąŻęčĂĄāļťćąāĄāĠŪĘĀāąĂĊƩđđĂąĂĿĉĉĉăąăĐŝĀĀĂĆăăƆĞāăĆĄďƥāāĄĆąČĬćčąĆąČĬĆąĆĆĆČĬćāćĆććŽāāĈĆĈāŹęĀĈąĈĺŦĠđĉąĉążęčĉĄĊĔĴėčĈĄĊįųĉĉćĄċăƆĞāĈăċĐŞăĀćăċĴŲąą' +
              'ĆăČĽŮĈĉąăčďįāāąĂčĐŞăĀĄăĎăƆĞāĄĂĎĽůĚĉăĂďĪđđđăāĐĨŬĘđĄāĐğƀĜĉąāđāŸĀĀĄĀđĠũĘĀąĀđĸŧĆąĆĀĒĆŽāāćĀēăģāāĈĀĔăģāāĉĀĕĽŮĚĉĉāĖğƀĜĉĈāĖĺťđđĉĂėāŸĀĀĈĂĘďįāāčăęĄƍďĀ' +
              'ČăęľţćĉċăĚĠŪĘĀČĄĚāŻęāċĄěĿŢĉĉĊĄĜĠŪĘĀĊąĜĪđđđċąĜĵűċĉċĆĝăƣĞĀČĆĞăƣĀĀČąĞĠũăĀčąğĸūĄąĎĄġĠŪĘĀĐĄĢĝļĜĉđĄģāŹęĀđăģĠũĘąĒăĤļŚĆąēăĥļććĉĔăĥĔšėčēĄĦĿĉĉĉĒĄħĠŨĀĀ' +
              'ēąħėƁĜāĒąĨĺŦĠđĒĆĨĂƄĀĀďăĪİŎĄąĐăĪĐİėĀďĄĪĿĉĉĉďąĬėƁĜāĎąĬĿŢĉĉĎĆĭăƣĞĀĔąįĀŸĀĀĔĄİĝļČčĕĄıăŻęāĕăıĠŨĀĀĖăıİăăąėăıĐŝĀĀĖĄĲĻƉĉĉėĄĲĕČČčĖąĴĿĉĉĉĕąĴĀƨĀĀĖĆĴăƣĞĀ' +
              'ėąĵĀŸăĀėĆĵăƣęāĘąĶĸŧąąĚĄļğƀĜĉěĄĽāŹęĀěăľĠūĘąĜăĿČĬğđĝăĿďƥāāĞăŀļŰćąğăŀĐŝĀĀĞĄŁĿĉĉĉğĄŁążďĀĝĄłĀŨĀĀĞąłąŻęāĝąŃĞĽĠĉĜąńİūĄąĜĆńāŹĀĀěąŅĀŨĀĀěĆŅăƣĞāĚĆŅĂƄĞĀ' +
              'ĚĂňĀŞĀĀĚăňĿĉĉĉęăňĠŬĘĀęĄŊĪđđđĚąŋążďčęąŋĿĉĉĉęĆŌğƂĜĉĘĆōĨŬĘđęćŎāźęĀĘćŎĿŢĉĉėćŏĠŨĀĀėĈŏĀƃĀĀĘĈŏāġęāġĄœćŻāāĢăŔĘķğđģăŕāźęĀģĂŖĸūĘąĤĂŖąŻęāĤāŗĺūđđĥāŘāźęĀ' +
              'ĥĀřĕčččĤĀŚľŢĈĉģĀŚĠūĘąģāśėƁĜāĢāŜĸŖąąĢĂŝėƁĜčġĂŝĸŖđđġăŞĿƀĉĉĠăşĨŬĘđĠĄŠĿŢĉĉğąšĊƨĞđĠąŢĿĉĉĉĠĆŢĂƄĞĀġąţĀŝăĀġĆţăƣęāĢĆţĀŸĀĀĢąŤİūăąģĄŦĠŪĘĀĥąŧĀŸĀĀĥĄŧıŏěč' +
              'ĦĄŨĘŧĆąħĄũćŽāāĨĄũāŸĀĀĨăŪĝċċčħăūģłĝāĦăŬćŽāāĥăŭĸŧĆąĤăŭĠŨĀĀĤĄŮĿŢĉĉģąůĮŌĝđĤąůķƋċčĤĆűăģĞāĥĆűăƤāāĦĆŲăģāāħĆųĀŸĀĀħąųİũăąĨąŴĎğğđĩąŴāŸĀĀĩĄŵĐƐăĀįăŷĆāāā' +
              'ıăŹćŽāāĲĂźĀũăĀĲăźăƤāāĳĂźĀŞăĀĳăźăƤāāĴĂŻĀŞăĀĴăŻģłāāĶăżăģāāķăŽĀŸĀĀįĂƀĀƄĀĀįāƀĿĉĉĉİāƁāŸĀĀįĀƁĠũĘĀİĀƂĜĻĆąıĀƃăƤāāĲĀƄĿĉĉĉĲāƅĕčččıāƆĺŦĠđıĂƇĿĉĉĉİĂƇĨŬĘđ' +
              'İăƉĿĉĉĉİĄƊėƂĜčįĄƊĺŘđđİąƋĀŸĀĀįąƌĿžĉĉĮąƌĠŪĘĀįĆƍąŻęāĮĆƍĊĪđđķĀƓĖƂĜčĶĀƔĠŪĘĀķāƔāźĀĀĶāƕľŤĠĉĶĂƖĕčččĵĂƗĺŘđđĵăƘĿžĉĉĵĄƙĕČČčĴĄƚĺŦĠđĵąƛāżďĀĴąƛĿĉĉĉĳąƛĀŪĀĀ' +
              'ĳĆƜĂƅĀĀĴĆƜďƦĝāĹăƟĐėėąĸăƟĠĿĘĀĹĄƟāźęĀĸĄƠĿŢĉĉķĄƠĠŨĀĀķąơĪƩđđĸąƢĿűċĉĸĆƢăƣĞāĹĆƣāŹęĀĹąƣĠũăĀĺąƤĞĽğđļăƦİăăąļĄƦėƂĜčĻĄƧĺťĠđĻąƨĿĉĉĉļąƨĀŸĀĀĻĆƩĂƄĞĀļĆƩăƣāā' +
              'ĽĆƪĀŸĀĀĽąƪİūăąľąƫĮŌĠđľĄƬĀŨĀĀŀăƭĿžĉĉŁăƮćŽāāłĂƯĚťĠđŃĂưāźęĀŃāƱĺťĠđńāƲāźęĀńĀƳĕčččŃĀƳľţĈĉłĀƴĸūĘąłāƴėƁĜāŁāƵĸťĠąŁĂƶėƁĜĉŀĂƷĺťĠđĿăƸĨŬĘđŀĄƹążęčĿĄƺĿŢĉĉ' +
              'ĿąƻĿĉĉĉĿĆƼċƈāāŀĆƽčĭāāŁĆƾĆŽāāłĆƾāŹęĀŃĄǁĿĊĊĉŃăǂĐŞėĀłăǂİĄĄąłĄǃāŸďĀŁĄǃĪƪđđŁąǄĂƅĞĀłąǅĽŮĈĉŃąǆąĥěčńąǆČĬĀĀŅąǇāŻęāŅĄǈĠĿĘĀ')
    Pen = ('14,33 9,40 11,48 18,52 26,52 33,47 35,39 31,32 24,27 18,22 16,14 20,7 27,2 35,2 37,9 34,17 47,22 47,33 45,41 47,48 55,46 59,39 67,36 73,30 78,32 77,40' +
              ' 73,43 63,33 61,41 60,45 78,40 84,35 91,33 90,41 92,48 99,45 100,36 81,36 89,32 106,36 112,30 120,28 122,35 119,43 113,48 106,42 107,32 105,32 103,40 ' +
              '101,49 99,57 98,61 112,39 127,32 137,30 141,24 145,16 148,8 144,6 140,13 136,20 133,28 130,36 130,44 135,48 141,43 147,40 155,37 160,31 157,25 150,30 ' +
              '145,37 144,45 150,50 158,47 164,41 175,28 190,26 198,25 207,25 215,25 215,18 197,13 190,11 195,4 202,3 200,11 197,19 194,28 192,36 190,44 187,52 195,3' +
              '1 206,12 217,2 221,3 219,11 216,20 214,28 212,36 210,44 212,47 224,30 226,35 224,43 229,48 235,42 241,34 238,41 240,49 248,45 253,38 260,28 266,21 270' +
              ',14 272,6 267,8 262,15 259,23 256,30 254,39 253,47 259,51 266,47 269,39 268,31 263,36 266,43 274,44 279,38')
}
$IntroEdge = @(
   ('ĉĉĉĉĉĉččččĀĀĀĀĀĀĀĉĉĉĉĉĉččččĀĀĀĀĀĀĀĉĉĉĉĉĉĉčččĀĀĀĀĀĀĀĉĉĉĉĉĉāāāāĀĀĀĀĀĀĀĉĉĉĉĉĉāāāāĀĀĀĀĀĀĀĉĉĉĉĉāāāāāāĀĀĀĀĀĀĉĉĉĉĉāāāāāāĀĀĀĀĀĀĉĉĉĉĉāāāāāāāĀĀĀĀĀ' +
    'ĉĉĉĉĉāāāāāāāĀĀĀĀĀĉĉĉĉĉāāāāāāāĀĀĀĀĀĉĉĉĉĉāāāāāāĀĀĀĀĀĀĉĉĉĉĉāāāāāāĀĀĀĀĀĀĉĉĉĉĉĉāāāāĀĀĀĀĀĀĀĉĉĉĉĉĉāāāāĀĀĀĀĀĀĀĉĉĉĉĉĉĉđđđĀĀĀĀĀĀĀĉĉĉĉĉĉđđđđĀĀĀĀĀĀĀ' +
    'ĉĉĉĉĉĉđđđđĀĀĀĀĀĀĀĉĉĉĉĉĉđđđđĀĀĀĀĀĀĀĉĉĉĉĉĉĉđđđĀĀĀĀĀĀĀĉĉĉĉĉĉąąąąĀĀĀĀĀĀĀĉĉĉĉĉĉąąąąĀĀĀĀĀĀĀĉĉĉĉĉąąąąąąĀĀĀĀĀĀĉĉĉĉĉąąąąąąĀĀĀĀĀĀĉĉĉĉĉąąąąąąąĀĀĀĀĀ' +
    'ĉĉĉĉĉąąąąąąąĀĀĀĀĀĉĉĉĉĉąąąąąąąĀĀĀĀĀĉĉĉĉĉąąąąąąĀĀĀĀĀĀĉĉĉĉĉąąąąąąĀĀĀĀĀĀĉĉĉĉĉĉąąąąĀĀĀĀĀĀĀĉĉĉĉĉĉąąąąĀĀĀĀĀĀĀĉĉĉĉĉĉĉčččĀĀĀĀĀĀĀĉĉĉĉĉĉččččĀĀĀĀĀĀĀ'),
   ('ĉĉĉĉĉĉččččĀĀĀĀĀĀĀĉĉĉĉĉĉĜččęĀĀĀĀĀĀĀĉĉĉĉĉĜĜĜęęęĀĀĀĀĀĀĉĉĉĉĉĜĜĜęęęĀĀĀĀĀĀĉĉĉĉĉĜĜāāęęęĀĀĀĀĀĉĉĉĉĉĜāāāāęęĀĀĀĀĀĉĉĉĉĉĜāāāāāęĀĀĀĀĀĉĉĉĉĉāāāāāāęĀĀĀĀĀ' +
    'ĉĉĉĉĉāāāāāāāĀĀĀĀĀĉĉĉĉĉāāāāāāĞĀĀĀĀĀĉĉĉĉĉĝāāāāāĞĀĀĀĀĀĉĉĉĉĉĝāāāāĞĞĀĀĀĀĀĉĉĉĉĉĝĝāāĞĞĞĀĀĀĀĀĉĉĉĉĉĝĝĝĞĞĞĀĀĀĀĀĀĉĉĉĉĉĝĝĝĞĞĞĀĀĀĀĀĀĉĉĉĉĉĉĝđđĞĀĀĀĀĀĀĀ' +
    'ĉĉĉĉĉĉđđđđĀĀĀĀĀĀĀĉĉĉĉĉĉĠđđĘĀĀĀĀĀĀĀĉĉĉĉĉĠĠĠĘĘĘĀĀĀĀĀĀĉĉĉĉĉĠĠĠĘĘĘĀĀĀĀĀĀĉĉĉĉĉĠĠąąĘĘĘĀĀĀĀĀĉĉĉĉĉĠąąąąĘĘĀĀĀĀĀĉĉĉĉĉĠąąąąąĘĀĀĀĀĀĉĉĉĉĉąąąąąąĘĀĀĀĀĀ' +
    'ĉĉĉĉĉąąąąąąąĀĀĀĀĀĉĉĉĉĉąąąąąąėĀĀĀĀĀĉĉĉĉĉĚąąąąąėĀĀĀĀĀĉĉĉĉĉĚąąąąėėĀĀĀĀĀĉĉĉĉĉĚĚąąėėėĀĀĀĀĀĉĉĉĉĉĚĚĚėėėĀĀĀĀĀĀĉĉĉĉĉĚĚĚėėėĀĀĀĀĀĀĉĉĉĉĉĉĚččėĀĀĀĀĀĀĀ'),
   ('ĉĉĉĉĉĊċČčƍƍĀĀĀĀĀĀĉĉĉĉĉžƂČĥżźĀĀĀĀĀĀĉĉĉĉžƀƂƁĥżźŸĀĀĀĀĀĉĉĉžžſƁƁŻŻźŸŸĀĀĀĀĉĉĉžſſƁŽŽŻŻġŸĀĀĀĀĉĉĉžſƦįŽŽŻŻŹŸŸĀĀĀĉĉĉƧſƦįƥŽƤģŹŹŸĀĀĀĉĉĉƧƦƦįƥāƤģƣŹŹĀĀĀ' +
    'ĉĉƧƧƦƦƥƥāƤģƣƣĀĀĀĀĉĉĉƧƦƦįƥāƤģƣƄƄĀĀĀĉĉĉƧŴƦįƥƈƤģƄƄƃĀĀĀĉĉĉųŴƦįƈƈƆƆƄƃƃĀĀĀĉĉĉųŴŴŶƈƈƆƆĢƃĀĀĀĀĉĉĉųųŴŶŶƆƆƅƃƃĀĀĀĀĉĉĉĉųŵŷŶĪƇƅƃĀĀĀĀĀĉĉĉĉĉųŷƪĪƇƅĀĀĀĀĀĀ' +
    'ĉĉĉĉĉƬƫƪđƏƏĀĀĀĀĀĀĉĉĉĉĉŢŦƪŇŬŪĀĀĀĀĀĀĉĉĉĉŢŤŦťŇŬŪŨĀĀĀĀĀĉĉĉŢŢţťťūūŪŨŨĀĀĀĀĉĉĉŢţţťŧŧūūĿŨĀĀĀĀĉĉĉŢţćŚŧŧūūũŨŨĀĀĀĉĉĉĈţćŚĆŧĄŎũũŨĀĀĀĉĉĉĈććŚĆąĄŎăũũĀĀĀ' +
    'ĉĉĈĈććĆĆąĄŎăăĀĀĀĀĉĉĉĈććŚĆąĄŎăŞŞĀĀĀĉĉĉĈŮćŚĆŲĄŎŞŞŝĀĀĀĉĉĉŭŮćŚŲŲŠŠŞŝŝĀĀĀĉĉĉŭŮŮŰŲŲŠŠİŝĀĀĀĀĉĉĉŭŭŮŰŰŠŠşŝŝĀĀĀĀĉĉĉĉŭůűŰĴšşŝĀĀĀĀĀĉĉĉĉĉŭűČĴšşĀĀĀĀĀĀ')
)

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

# Wie feine Zeichen kann das Fenster? 2 = Sechstel und schräge Kanten (Windows Terminal ab 1.25 zeichnet sie
# selbst, egal mit welcher Schrift), 1 = Viertel (jedes moderne Terminal), 0 = Hälften (klassisches Fenster)
function Get-IntroLevel {
    if ($env:SIMPLE_HUB_INTRO_LEVEL -match '^[012]$') { return [int]$env:SIMPLE_HUB_INTRO_LEVEL }   # zum Testen
    # WT_SESSION fehlt, wenn Windows das Terminal von selbst öffnet. Moderne Terminals haben aber nie einen
    # Puffer, der höher ist als das Fenster, das klassische Fenster schon.
    if (-not $Rich) { try { if ([Console]::BufferHeight -ne [Console]::WindowHeight) { return 0 } } catch { return 0 } }
    if ($env:TERM_PROGRAM) { return 1 }
    $level = 1
    foreach ($q in @(Get-Process WindowsTerminal -ErrorAction SilentlyContinue)) {
        $v = $null; try { if ([string]$q.Path -match '_(\d+\.\d+)\.') { $v = [version]$Matches[1] } } catch { }
        if (-not $v -or $v -lt [version]'1.25') { return 1 }
        $level = 2
    }
    $level
}

function New-Intro([int]$Cols, [string[]]$Names, [int]$Size, [int]$Level, [bool]$Short) {
    $word = @($IntroWordSmall, $IntroWordMid, $IntroWordBig)[$Size]
    $St = @{}
    $St.Cols = $Cols; $St.Size = $Size; $St.WordH = $word.H; $St.Top = 2
    $St.Rows = $St.Top + $word.H + 4
    $ox = [int][Math]::Floor(($Cols - $word.W) / 2); $oy = $St.Top
    $St.OX = $ox; $St.WordW = $word.W; $St.Short = $Short
    $n = $Cols * $St.Rows

    # ── Schrift: Form, Schreibzeit und gefüllte Teile je Zelle ──
    $St.G = New-Object string[] $n; $St.Wet = New-Object bool[] $n; $St.At = New-Object double[] $n
    $St.TLand = 0.36; $St.THop = 0.50; $St.TPen = 0.70; $St.TInk = $St.TPen + 1.9
    if ($Short) { $St.TLand = 0.0; $St.THop = 0.0; $St.TPen = 0.0; $St.TInk = 0.55 }
    # Raster für Ringe: Teile je Zelle (breit x hoch) und das passende Zeichen für jede Kombination
    $St.NX = @(1, 2, 2)[$Level]; $St.NY = @(2, 2, 3)[$Level]
    if ($Level -eq 2) {
        $St.Sub = @(for ($b = 0; $b -lt 64; $b++) { switch ($b) { 0 { ' ' } 21 { [string][char]0x258C } 42 { [string][char]0x2590 } 63 { [string][char]0x2588 } default { [char]::ConvertFromUtf32(0x1FB00 + $b - 1 - [int]($b -gt 21) - [int]($b -gt 42)) } } })
    } elseif ($Level -eq 1) {
        $St.Sub = @(foreach ($b in 0x20, 0x2598, 0x259D, 0x2580, 0x2596, 0x258C, 0x259E, 0x259B, 0x2597, 0x259A, 0x2590, 0x259C, 0x2584, 0x2599, 0x259F, 0x2588) { [string][char]$b })
    } else { $St.Sub = @(foreach ($b in 0x20, 0x2580, 0x2584, 0x2588) { [string][char]$b }) }
    $shape = @{ 0 = ' ' }
    for ($g = 1; $g -le 172; $g++) { $shape[$g] = if ($g -le 32) { [string][char](0x257F + $g) } else { [char]::ConvertFromUtf32(0x1FB00 + $g - 33) } }
    $St.Edge = New-Object string[] 544
    for ($k = 0; $k -lt 544; $k++) { $St.Edge[$k] = $shape[[int]$IntroEdge[$Level][$k] - 256] }
    $txt = $word.Cells; $m = [int]($txt.Length / 7)
    $list = New-Object System.Collections.Generic.List[int]
    $St.ByCol = New-Object 'System.Collections.Generic.List[int][]' $Cols
    for ($k = 0; $k -lt $m; $k++) {
        $o = $k * 7
        $g = [int]$txt[$o + 6 - $Level] - 256
        if (-not $g) { continue }
        $x = [int]$txt[$o] - 256 + $ox
        $i = ([int]$txt[$o + 1] - 256 + $oy) * $Cols + $x
        $list.Add($i); $St.G[$i] = $shape[$g]
        $St.At[$i] = $St.TPen + ($St.TInk - $St.TPen) * ([int]$txt[$o + 2] - 256) / 200.0
        $b = [int]$txt[$o + 3] - 256; $q = 0                     # ist die Zelle überwiegend Tinte?
        while ($b) { $q += $b -band 1; $b = $b -shr 1 }
        $St.Wet[$i] = $q -ge 4
        if ($null -eq $St.ByCol[$x]) { $St.ByCol[$x] = New-Object System.Collections.Generic.List[int] }
        $St.ByCol[$x].Add($i)
    }
    $St.Ink = $list.ToArray()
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
    $z = $word.K                                               # Größe der Schrift (1 = mittel)
    $St.R = 3.0 * $z; $St.RP = 1.95 * $z                        # großer Punkt, und als Stift
    $St.FX = $St.PX[0] + 1; $St.FY = $word.Base + 2 * $oy + 0.6 # hier landet er (Unterkante)
    # ruhende Punkte sitzen genau in der Mitte einer Zelle, so werden sie gleichmäßig rund
    $St.IX = [Math]::Floor($word.DotX) + 0.5 + $ox; $St.IY = 2 * [Math]::Floor($word.DotY / 2) + 1 + 2 * $oy
    $St.IR = if ($z -gt 1.1) { 2.3 } elseif ($Level -eq 2) { 1.75 } else { 2.1 }      # bei diesen Größen sind die Zeichen am rundesten

    # ── Apps: ein kleiner Punkt je App, darunter der Name ──
    if ($Short) { $Names = @() } elseif (-not $Names -or $Names.Count -eq 0) { $Names = @('Simple.', 'Storage', 'Upload', 'AirPlay', 'Keys') }
    $cnt = $Names.Count; $St.N = $cnt
    $slot = [Math]::Min(15.0, ($Cols - 4) / [Math]::Max(1.0, $cnt))
    $maxL = [Math]::Max(3, [int][Math]::Floor($slot) - 2)
    $St.MX = $Cols / 2.0; $St.BY = 2.0 * ($St.Rows - 3) + 1; $St.BR = $St.IR
    $St.SX = New-Object double[] $cnt; $St.SC = New-Object int[] $cnt; $St.LA = New-Object double[] $cnt
    $St.LC = New-Object char[] $n; $St.LK = New-Object int[] $n; $St.LI = @{}
    for ($k = 0; $k -lt $cnt; $k++) {
        $label = $Names[$k]
        if ($label.Length -gt $maxL) { $label = $label.Split(' ')[0] }         # lange Namen: nur das erste Wort
        if ($label.Length -gt $maxL) { $label = $label.Substring(0, $maxL - 1) + [char]0x2026 }
        $lx = [int][Math]::Round($St.MX + ($k - ($cnt - 1) / 2.0) * $slot - $label.Length / 2.0)
        $lx = [Math]::Max(0, [Math]::Min($Cols - $label.Length, $lx))
        $St.SX[$k] = $lx + [Math]::Floor($label.Length / 2.0) + 0.5
        $St.SC[$k] = $IntroPastel[$k % $IntroPastel.Count]
        $cells = New-Object int[] $label.Length
        for ($i = 0; $i -lt $label.Length; $i++) { $cells[$i] = ($St.Rows - 1) * $Cols + $lx + $i; $St.LC[$cells[$i]] = $label[$i]; $St.LK[$cells[$i]] = $k }
        $St.LI[$k] = $cells
    }
    $St.TSplit = $St.TInk + 0.42                               # Sprung nach unten
    $St.TBack = $St.TSplit + 1.45                              # Zeit zum Lesen, dann zurück
    $St.Gap = [Math]::Min(0.06, 0.35 / [Math]::Max(1.0, $cnt)); $St.Fly = 0.46
    $St.TDone = $St.TBack + $St.Gap * ($cnt - 1) + $St.Fly
    $St.End = $St.TDone + 0.85
    # Wohin springt der Punkt nach dem Schreiben, wie hoch und wie groß? Und wie schnell läuft der Schimmer?
    $St.JX = $St.MX; $St.JY = $St.BY; $St.JR = $St.R; $St.JH = 9.0; $St.Speed = 125.0
    if ($Short) {
        $St.JX = $St.IX; $St.JY = $St.IY; $St.JR = $St.IR; $St.JH = 5.0; $St.Speed = 300.0
        $St.TSplit = $St.TInk + 0.26; $St.TBack = $St.TSplit; $St.TDone = $St.TSplit; $St.End = $St.TDone + 0.42
    }

    # ── Punkte und Ringe liegen über der Schrift: Zeichen und Farben je Zelle ──
    $St.OG = New-Object string[] $n; $St.OF = New-Object int[] $n; $St.OB = New-Object int[] $n
    $St.Stamp = New-Object int[] $n; $St.Over = New-Object int[] $n; $St.Tick = 0
    $St.Prev = New-Object System.Collections.Generic.List[int]
    $St.Cold = 0; $St.Wave = -1.0
    $St
}

# Wo sind Punkte und Ringe zum Zeitpunkt $T? Liste aus: x, y, Breite, Höhe, Farbe (-1 = Verlauf), Helligkeit, Ringdicke (0 = Punkt)
function Get-IntroShapes($St, [double]$T) {
    $out = New-Object System.Collections.Generic.List[object]
    $big = $St.R; $pen = $St.RP; $last = $St.PX.Length - 1
    # Ringe: beim Landen, beim Teilen und wenn der i-Punkt fertig ist
    foreach ($q in @(@($St.TLand, $St.FX, $St.FY, 5.0, 0xCFC3F7), @($St.TSplit, $St.MX, $St.BY, 3.5, 0xF9CDB8), @($St.TDone, $St.IX, $St.IY, 6.0, 0xCFC3F7), @(($St.TDone + 0.14), $St.IX, $St.IY, 7.5, 0xBFE6D5))) {
        if ($St.Short -and $q[1] -ne $St.IX) { continue }         # kurz gibt es nur die Ringe um den i-Punkt
        $u = ($T - $q[0]) / $(if ($St.Short) { 0.27 } else { 0.5 })   # müssen vor dem Endbild weg sein
        if ($u -le 0 -or $u -ge 1) { continue }
        $e = 1 - [Math]::Pow(1 - $u, 3)
        $out.Add(@($q[1], $q[2], (3.6 + $q[3] * $e), (3.6 + $q[3] * $e), $q[4], (0.7 * (1 - $u)), (0.9 * (1 - 0.5 * $u))))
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
        foreach ($g in @(@(0.05, 0.2), @(0.025, 0.4), @(0.0, 1.0))) {
            $u = ($T - $g[0] - $St.TInk) / ($St.TSplit - $St.TInk)
            if ($u -lt 0) { continue }
            $r = $pen + ($St.JR - $pen) * $u; $x0 = $St.PX[$last]; $y0 = $St.PY[$last]
            $e = $u * (0.6 + 0.4 * $u)
            $out.Add(@(($x0 + ($St.JX - $x0) * $e), ($y0 + ($St.JY - $y0) * $u * $u - $St.JH * 4 * $u * (1 - $u) * (1 - 0.4 * $u)), ($r * (0.6 + 0.48 * $g[1])), ($r * (0.55 + 0.4 * $g[1])), $(if ($g[0]) { 0xF9CDB8 } else { -1 }), $g[1], 0))
        }
    } else {
        # teilt sich: ein Punkt je App rollt an seinen Platz
        $s = $T - $St.TSplit
        if ($s -lt 0.16 -and -not $St.Short) { $u = $s / 0.16; $out.Add(@($St.MX, $St.BY, ($big * (1 + 0.9 * $u)), ($big * (1 - 0.7 * $u)), -1, 1.0, 0)) }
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
                    $out.Add(@(($St.SX[$k] + ($St.IX - $St.SX[$k]) * $e), ($St.BY + ($St.IY - $St.BY) * $e - 5 * 4 * $u * (1 - $u)), ($St.BR * (0.6 + 0.4 * $g[1])), ($St.BR * (0.6 + 0.4 * $g[1])), $St.SC[$k], $g[1], 0))
                }
            } else { $home2++; $lastHit = $b - $St.Fly }
        }
        # der i-Punkt wächst mit jedem, der ankommt
        if ($St.Short) { $home2 = 1; $lastHit = $s }
        if ($home2 -gt 0) {
            $r = $St.IR * [Math]::Sqrt($home2 / [Math]::Max(1.0, $St.N))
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
    $OG = $St.OG; $OF = $St.OF; $OB = $St.OB; $edge = $St.Edge; $sub = $St.Sub; $over = $St.Over; $LC = $St.LC; $At = $St.At; $G = $St.G
    $nx = $St.NX; $ny = $St.NY
    if ($Full) { for ($i = 0; $i -lt $n; $i++) { $stamp[$i] = $tick; $dirty.Add($i) } }
    foreach ($i in $St.Prev) { if ($stamp[$i] -ne $tick) { $stamp[$i] = $tick; $dirty.Add($i) } }

    # ── Punkte und Ringe: volle Farbe bis zur Kante, keine halbhellen Ränder ──
    foreach ($sh in (Get-IntroShapes $St $T)) {
        $sx = $sh[0]; $sy = $sh[1]; $rx = [Math]::Max(0.2, $sh[2]); $ry = [Math]::Max(0.2, $sh[3] * 0.96); $flat = $sh[4]; $ring = $sh[6]
        $behind = $sh[5] -lt 1                               # Ringe und Schweif liegen hinter der Schrift
        if ($behind) { $flat = Mix-Rgb $IntroBg $flat $sh[5] }
        $rm = [Math]::Min($rx, $ry); $grad = $St.Grad; $half = $ring / 2; $upper = [string][char]0x2580
        $xa = [Math]::Max(0, [int][Math]::Floor($sx - $rx - $half)); $xb = [Math]::Min($cols - 1, [int][Math]::Floor($sx + $rx + $half))
        $ya = [Math]::Max(0, [int][Math]::Floor(($sy - $ry - $half) / 2)); $yb = [Math]::Min($rows - 1, [int][Math]::Floor(($sy + $ry + $half) / 2))
        for ($y = $ya; $y -le $yb; $y++) {
            $cy = (2 * $y + 1 - $sy) / $ry
            for ($x = $xa; $x -le $xb; $x++) {
                $cx = ($x + 0.5 - $sx) / $rx
                # Abstand der Zellmitte vom Rand, auch bei länglichen Punkten
                $m = [Math]::Sqrt($cx * $cx + $cy * $cy); $gx = $cx / $rx; $gy = $cy / $ry
                $d = if ($m -lt 0.01) { -$rm } else { ($m - 1) * $m / [Math]::Sqrt($gx * $gx + $gy * $gy) }
                if ($d -gt 1.3 + $half) { continue }
                if ($ring -and $d -lt -1.3 - $half) { continue }
                $i = $y * $cols + $x
                if ($behind -and (($G[$i] -and $T -ge $At[$i]) -or ($LC[$i] -ne [char]0 -and $St.LA[$St.LK[$i]] -gt 0.02))) { continue }
                $c = $flat; $c2 = $flat; $back = -1
                if ($ring) {
                    $bits = 0
                    for ($v = 0; $v -lt $ny; $v++) {
                        $dy = (2 * $y + 2 * ($v + 0.5) / $ny - $sy) / $ry
                        for ($h = 0; $h -lt $nx; $h++) {
                            $dx = ($x + ($h + 0.5) / $nx - $sx) / $rx
                            if ([Math]::Abs([Math]::Sqrt($dx * $dx + $dy * $dy) - 1) * $rm -le $half) { $bits = $bits -bor (1 -shl ($v * $nx + $h)) }
                        }
                    }
                    if (-not $bits) { continue }
                    $chr = $sub[$bits]
                } else {
                    if ($c -lt 0) {
                        # Verlauf: Farbe der oberen und der unteren Hälfte
                        $q = 16 + 11.3 * ($cx + $cy); $e = if ($d -lt -1.2) { 5.6 / $ry } else { 0 }
                        $c = $grad[[int][Math]::Max(0, [Math]::Min(32, $q - $e))]; $c2 = $grad[[int][Math]::Max(0, [Math]::Min(32, $q + $e))]
                    }
                    if ($d -lt -1.2) { if ($c -eq $c2) { $chr = $sub[$sub.Count - 1] } else { $chr = $upper; $back = $c2 } }
                    else {
                        $a = [int][Math]::Round([Math]::Atan2($gy, $gx) * 5.09296)
                        $chr = $edge[($a -band 31) * 17 + [int][Math]::Min(16, [Math]::Round(($d + 1.2) / 0.15))]
                        if ($chr -eq ' ') { continue }
                        # ein Zeichen kann zwei Farben: die zweite ist, was dahinter liegt
                        if ($over[$i] -eq $tick) { $back = $OF[$i] } elseif ($St.Wet[$i] -and $T -ge $At[$i]) { $back = -2 }
                    }
                }
                $OG[$i] = $chr; $OF[$i] = $c; $OB[$i] = $back
                if ($over[$i] -ne $tick) {
                    $over[$i] = $tick; $now.Add($i)
                    if ($stamp[$i] -ne $tick) { $stamp[$i] = $tick; $dirty.Add($i) }
                }
            }
        }
    }
    $St.Prev = $now

    # ── Tinte, die gerade erst geschrieben wurde, trocknet noch ──
    $ink = $St.Ink; $k = $St.Cold; $open = $true
    while ($k -lt $ink.Length) {
        $i = $ink[$k]; $age = $T - $At[$i]
        if ($age -lt 0) { break }
        if ($stamp[$i] -ne $tick) { $stamp[$i] = $tick; $dirty.Add($i) }
        $k++
        if ($open -and $age -ge 0.55) { $St.Cold = $k } else { $open = $false }
    }
    # ── Schimmer: läuft am Schluss vom i-Punkt nach außen ──
    $wave = -1.0
    if ($T -ge $St.TDone -and $T -lt $St.End - 0.001) { $wave = ($T - $St.TDone) * $St.Speed }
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
    $E2 = [char]27; $sb = New-Object System.Text.StringBuilder 8192
    $row = 0; $next = -1; $fgWas = -2; $bgWas = -1
    foreach ($i in $dirty) {
        $x = $i % $cols; $r = ($i - $x) / $cols
        $fg = -1; $bg = -1; $chr = ' '
        $inkC = -1
        if ($G[$i] -and $T -ge $At[$i]) {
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
            $inkC = $c; $fg = $c; $chr = $G[$i]
        }
        if ($over[$i] -eq $tick) {
            $chr = $OG[$i]; $fg = $OF[$i]; $bg = $OB[$i]; if ($bg -eq -2) { $bg = $inkC }
        } elseif ($fg -lt 0 -and $LC[$i] -ne [char]0) {
            $k = $St.LK[$i]; $f = $St.LA[$k]
            if ($f -gt 0.02) { $chr = [string]$LC[$i]; $fg = Mix-Rgb $IntroBg (Mix-Rgb $St.SC[$k] $IntroInk 0.35) $f }
        }
        if ($i -ne $next) {
            if ($r -gt $row) { [void]$sb.Append("$E2[$($r - $row)B"); $row = $r }
            [void]$sb.Append("$E2[$($x + 1)G")
        }
        $next = if ($x -eq $cols - 1) { -1 } else { $i + 1 }
        if ($bg -ne $bgWas) {
            if ($bg -lt 0) { [void]$sb.Append("$E2[49m") } else { [void]$sb.Append("$E2[48;2;$(($bg -shr 16) -band 255);$(($bg -shr 8) -band 255);$($bg -band 255)m") }
            $bgWas = $bg
        }
        if ($fg -ge 0 -and $fg -ne $fgWas) { [void]$sb.Append("$E2[38;2;$(($fg -shr 16) -band 255);$(($fg -shr 8) -band 255);$($fg -band 255)m"); $fgWas = $fg }
        [void]$sb.Append($chr)
    }
    [void]$sb.Append("$E2[0m`r"); if ($row) { [void]$sb.Append("$E2[${row}A") }
    $sb.ToString()
}

# Was war beim letzten Mal? In config.json steht "intro": "Tag|Hub-Version|Anzahl Apps".
function Get-IntroMemory {
    $c = Get-HubConfig; $p = @(([string]$(if ($c) { $c.intro } else { '' })) -split '\|')
    if ($p.Count -ne 3 -or $p[2] -notmatch '^\d{1,3}$') { return $null }
    @{ Short = ($p[0] -eq (Get-Date -Format 'yyyy-MM-dd') -and $p[1] -eq $HubVersion); N = [int]$p[2] }
}

# So groß wie möglich, aber darunter soll die Liste noch Platz haben (Zeilen: siehe Set-HubLayout). -1 = passt nicht.
function Get-IntroSize([int]$W, [int]$H, [int]$Count) {
    $big = -1
    foreach ($q in @(@(2, 108, 30, 15), @(1, 92, 27, 12), @(0, 74, 20, 11))) {      # Größe, Breite, Höhe, Zeilen für die Schrift
        if ($W -lt $q[1] -or $H -lt $q[2]) { continue }
        if ($big -lt 0) { $big = $q[0] }
        if ($q[3] + $Count + 5 -le $H) { return $q[0] }
    }
    $big
}

# $Force: auch wenn sie abgeschaltet ist. $Level: siehe Get-IntroLevel, -1 = selbst nachsehen. $Memory: siehe
# Get-IntroMemory, ohne läuft sie ganz. Gibt den Zustand zurück (für Render-Intro) oder nichts, wenn sie nicht lief.
function Show-Intro([bool]$Force, [int]$Level = -1, $Memory = $null) {
    # Läuft in jedem Fenster, das Farbcodes kann (Windows Terminal und das klassische Fenster ab Windows 10)
    if (($env:SIMPLE_HUB_NO_INTRO -and -not $Force) -or -not $Interactive -or -not $Vt) { return $null }
    try { $w = [Console]::WindowWidth; $h = [Console]::WindowHeight } catch { return $null }
    if ($w -lt 74 -or $h -lt 20) { return $null }
    if ($Level -lt 0) { $Level = Get-IntroLevel }
    $E = [char]27
    $short = [bool]($Memory -and $Memory.Short)
    # App-Namen aus dem Katalog (ohne „Simple“ davor); ohne Internet die bekannten Apps
    $names = $null
    if (-not $short) { try { $names = @(@((Get-Catalog).apps) | ForEach-Object { ([string]$_.name).Trim() -replace '^Simple\s+', '' }) } catch { $names = $null } }
    $count = if ($short) { $Memory.N } elseif ($names) { $names.Count } else { 6 }
    $size = Get-IntroSize $w $h $count
    $St = New-Intro ([Math]::Min($w - 1, 120)) $names $size $Level $short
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
    try { $mark = (Get-Date -Format 'yyyy-MM-dd') + '|' + $HubVersion + '|' + $count; if (-not $short) { Set-HubConfig 'intro' $mark } } catch { }
    $St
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
        '^$'                          { if ($Interactive) { Invoke-Hub } else { Show-Help }; break }
        '^welcome$'                   { [void](Show-Intro $false); Confirm-ProfileName; break }   # nach der Installation, still
        '^(name|ich)$'                { Invoke-Name $rest; break }
        '^intro$' {
            if (-not (Show-Intro $true)) { Say ''; Say '  Die Startanimation braucht ein Fenster mit Farben, mind. 74 x 20 Zeichen groß.' DarkGray; Say '' }
            break
        }
        '^(list|ls)$'                 { Show-List; break }
        '^(start|open|run)$'          { $app = Find-App $rest; Start-App $app; Say ''; Step $Sym.Ok Green (([string]$app.name).Trim()) 'startet'; Say ''; break }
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
            $entries = @(Read-Uninstall)
            foreach ($app in (Get-AllApps)) { if ((Get-AppState $app $entries).State -eq 'update') { Install-App $app; $any = $true } }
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

# Was ist schiefgegangen? Meldung und Hinweis in einfachen Worten.
function Get-Problem($Err) {
    $ex = $Err.Exception
    while (($ex -is [System.Management.Automation.MethodInvocationException] -or $ex -is [AggregateException]) -and $ex.InnerException) { $ex = $ex.InnerException }
    $msg = $ex.Message
    $hint = [string]$ex.Data['hint']
    if ($ex -is [System.Net.Http.HttpRequestException] -or $ex -is [System.Threading.Tasks.TaskCanceledException]) {
        $msg = 'Keine Verbindung zum Server.'
        $inner = $ex; while ($inner.InnerException) { $inner = $inner.InnerException }
        $hint = 'Internet prüfen und nochmal versuchen. (' + $inner.Message + ')'
    }
    @($msg, $hint)
}

function Write-Problem($Err) {
    $p = Get-Problem $Err
    Say ''
    $lines = @(if ($Fancy) { Split-Text $p[0] ((Get-Width) - 5) 20 } else { $p[0] })
    Say-Parts '  ' Gray ($Sym.Fail + ' ') Red ([string]$lines[0]) Gray
    for ($i = 1; $i -lt $lines.Count; $i++) { Say ('    ' + $lines[$i]) }
    if ($p[1]) { foreach ($l in ($p[1] -split "`n")) { Say ('    ' + $l.Trim()) DarkGray } }
    Say ''
    $p[0]
}

try {
    Invoke-Main $Argv
    exit 0
} catch {
    Clear-Line
    [void](Write-Problem $_)
    exit 1
}
