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

$HubVersion     = '0.1.1'
$DefaultCatalog = 'https://raw.githubusercontent.com/Flamecodes1/simple-hub/main/catalog.json'
$HubHome        = if ($env:SIMPLE_HUB_HOME) { $env:SIMPLE_HUB_HOME } else { Join-Path $env:LOCALAPPDATA 'SimpleHub' }
$Argv           = @($args)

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

function Get-Key([string]$Text) { (($Text -replace '[\s_\-]', '').ToLowerInvariant()) -replace '^simple', '' }

function Find-App([string]$Query) {
    if (-not $Query) { Fail 'Welche App?' 'Zum Beispiel: simple install upload' }
    $q = Get-Key $Query
    foreach ($a in @((Get-Catalog).apps)) {
        if ($a.id -eq $q -or (Get-Key $a.name) -eq $q) { return $a }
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
    if ($I.type -eq 'msi') { $p = Start-Hidden 'msiexec.exe' (@('/i', "`"$File`"") + $silent) }
    else { $p = Start-Hidden $File $silent }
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
        if ($inst.Hive -ne 'user') { Fail "$($App.name) ist für alle Benutzer installiert." 'Entfernen über Einstellungen › Apps (braucht Admin-Rechte).' }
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
            $p = Start-Hidden $parts[0] $argList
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
    Write-Host (([string]$App.id).PadRight(10)) -ForegroundColor DarkGray -NoNewline
    Write-Host ($ver.PadRight(9)) -ForegroundColor DarkGray -NoNewline
    Write-Host $status -ForegroundColor $sc -NoNewline
}

function Show-HubHint($Cat) {
    if ($Cat.hub -and (Compare-Version $Cat.hub.version $HubVersion) -gt 0) {
        Say-Parts '  ' Gray ($Sym.Up + ' ') Cyan "Simple Hub $($Cat.hub.version) ist da" Gray ('  ' + $Sym.Dot + '  simple update') DarkGray
        Say ''
    }
}

function Show-List {
    $cat = Get-Catalog
    $apps = @($cat.apps)
    Say ''
    Say-Parts '  ' Gray 'Simple Hub' White ('  ' + $Sym.Dot + '  ' + $apps.Count + ' Apps') DarkGray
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
        [void]$rows.Add(@('Installer', "$kind$size  $($Sym.Dot)  ohne Admin"))
        if ($I.sha256) { [void]$rows.Add(@('SHA-256', ([string]$I.sha256).ToLowerInvariant())) }
        [void]$rows.Add(@('Quelle', [string]$I.url))
    }
    if ($App.note) { [void]$rows.Add(@('Hinweis', [string]$App.note)) }
    if ($App.homepage) { [void]$rows.Add(@('Mehr', [string]$App.homepage)) }
    foreach ($r in $rows) { Say-Parts '  ' Gray ($r[0].PadRight(13)) DarkGray $r[1] Gray }
    Say ''
    $next = switch ($st.State) { 'missing' { "simple install $($App.id)" } 'update' { "simple update $($App.id)" } 'installed' { "simple uninstall $($App.id)" } default { '' } }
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
    $apps = @($cat.apps)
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

# ── Startanimation: Blüte → Partikel → „Simple Hub“ ─────────────────────────
# Nur in modernen Terminals (Windows Terminal, VS Code). Jede Taste überspringt.
# Aus mit: $env:SIMPLE_HUB_NO_INTRO = '1'

function New-Intro([int]$Cols) {
    $St = @{}
    $St.Cols = $Cols; $St.Rows = 16
    # Schrift: 9 Pixel hoch, 2 Pixel übereinander = 1 Terminalzeile (▀ ▄ █)
    $glyphs = @(
        '.#####.|##...##|##.....|.#####.|.....##|##...##|.#####.|.......|.......',  # S
        '##|..|##|##|##|##|##|..|..',                                                  # i
        '..........|..........|########..|##..##.##.|##..##..##|##..##..##|##..##..##|..........|..........', # m
        '.......|.......|######.|##...##|##...##|##...##|######.|##.....|##.....',     # p
        '##|##|##|##|##|##|##|..|..',                                         # l
        '.......|.......|.#####.|##...##|#######|##.....|.#####.|.......|.......',     # e
        ' ',
        '##...##|##...##|##...##|#######|##...##|##...##|##...##|.......|.......',     # H
        '.......|.......|##...##|##...##|##...##|##...##|.######|.......|.......',     # u
        '##.....|##.....|######.|##...##|##...##|##...##|######.|.......|.......'      # b
    )
    $tx = New-Object System.Collections.Generic.List[int]
    $ty = New-Object System.Collections.Generic.List[int]
    $x = 0
    foreach ($g in $glyphs) {
        if ($g -eq ' ') { $x += 2; continue }
        $lines = $g.Split('|')
        for ($r = 0; $r -lt 9; $r++) { for ($c = 0; $c -lt $lines[$r].Length; $c++) { if ($lines[$r][$c] -eq '#') { $tx.Add($x + $c); $ty.Add($r) } } }
        $x += $lines[0].Length + 1
    }
    $St.TextW = $x - 1
    $St.TextX = 2
    $St.TX = $tx.ToArray(); $St.TY = $ty.ToArray()
    # Farbverlauf über den Schriftzug: rose → lavendel → himmelblau (Simple-Palette, etwas kräftiger)
    $n = $St.TX.Length
    $St.TC = New-Object int[] $n
    for ($k = 0; $k -lt $n; $k++) {
        $f = $St.TX[$k] / [double]$St.TextW
        if ($f -lt 0.5) { $St.TC[$k] = Mix-Rgb 0xFF9EC4 0xBAA0FF ($f * 2) } else { $St.TC[$k] = Mix-Rgb 0xBAA0FF 0x80C8FF (($f - 0.5) * 2) }
    }
    $St.CX = $St.TextX + $St.TextW / 2.0; $St.CY = 15.5; $St.R = 15.0
    $St.Particles = $null
    $St
}

# Zwei Farben (0xRRGGBB) mischen. Achtung: PowerShell unterscheidet bei Variablen nicht groß/klein.
function Mix-Rgb([int]$From, [int]$To, [double]$F) {
    if ($F -le 0) { return $From }; if ($F -ge 1) { return $To }
    $cr = ($From -shr 16) -band 255; $cg = ($From -shr 8) -band 255; $cb = $From -band 255
    $cr = [int]($cr + ((($To -shr 16) -band 255) - $cr) * $F)
    $cg = [int]($cg + ((($To -shr 8) -band 255) - $cg) * $F)
    $cb = [int]($cb + (($To -band 255) - $cb) * $F)
    ($cr -shl 16) -bor ($cg -shl 8) -bor $cb
}

# Blüte für Zeitpunkt $T in die Zeichen-Ebene malen; gibt Liste der Zellen zurück, wenn $Collect
function Draw-Blossom($St, [double]$T, [char[]]$Ch, [int[]]$Co, [bool]$Collect) {
    $u = [Math]::Min(1.0, $T / 1.1)
    $s = 1 - [Math]::Pow(1 - $u, 3)
    if ($T -gt 1.1) { $s = 1 + 0.025 * [Math]::Sin(($T - 1.1) * 9) }
    $scale = [Math]::Max(0.02, $s) * $St.R
    $rot = 0.9 * (1 - $s) + 0.12 * $T
    $ramp = '.:-=+*#%@'
    $cols = $St.Cols
    $out = if ($Collect) { New-Object System.Collections.Generic.List[object] } else { $null }
    $x0 = [int][Math]::Max(0, $St.CX - $St.R - 2); $x1 = [int][Math]::Min($cols - 1, $St.CX + $St.R + 2)
    $y0 = [int][Math]::Max(0, [Math]::Floor(($St.CY - $St.R - 2) / 2)); $y1 = [int][Math]::Min($St.Rows - 1, [Math]::Ceiling(($St.CY + $St.R + 2) / 2))
    for ($row = $y0; $row -le $y1; $row++) {
        $dy = (2 * $row + 1) - $St.CY
        for ($col = $x0; $col -le $x1; $col++) {
            $dx = $col + 0.5 - $St.CX
            $r = [Math]::Sqrt($dx * $dx + $dy * $dy) / $scale
            if ($r -ge 1.0) { continue }
            $th = [Math]::Atan2($dy, $dx) + $rot
            # drei Kränze aus je 5 Blütenblättern, jeweils versetzt; dunkle Falten dazwischen
            $l1 = [Math]::Abs([Math]::Cos(2.5 * $th))
            $R1 = 0.3 + 0.7 * [Math]::Pow($l1, 1.3)
            if ($r -ge $R1) { continue }
            $light = 0.8 + 0.2 * [Math]::Cos($th - $rot - 3.93)
            if ($r -lt 0.13) {
                $cA = 0xE8902C; $cB = 0xFFE08A; $cf = 1 - $r / 0.13; $chr = if ($r -lt 0.07) { '@' } else { '*' }
            } else {
                $l2 = [Math]::Abs([Math]::Cos(2.5 * $th + 1.5708))
                $R2 = 0.7 * (0.3 + 0.7 * [Math]::Pow($l2, 1.3))
                $l3 = [Math]::Abs([Math]::Cos(2.5 * $th + 0.6))
                $R3 = 0.42 * (0.35 + 0.65 * [Math]::Pow($l3, 1.3))
                if ($r -lt $R3) {
                    $in = (0.15 + 0.85 * [Math]::Pow($l3, 0.7) * (0.45 + 0.55 * $r / $R3)) * $light
                    $cA = 0xA0124E; $cB = 0xFF9CC4; $cf = $in
                } elseif ($r -lt $R2) {
                    $in = (0.12 + 0.88 * [Math]::Pow($l2, 0.7) * (0.4 + 0.6 * $r / $R2)) * $light
                    $cA = 0x8A2458; $cB = 0xFFB4D2; $cf = $in
                } else {
                    $in = (0.1 + 0.9 * [Math]::Pow($l1, 0.7) * (0.35 + 0.65 * $r / $R1)) * $light
                    $cA = 0x7A2A55; $cB = 0xFFDCEA; $cf = $in
                }
                $chr = $ramp[[int][Math]::Min(8, [Math]::Max(0, $in * 9))]
            }
            # Farbe mischen (direkt hier statt Mix: Funktionsaufrufe sind in PowerShell teuer)
            if ($cf -lt 0) { $cf = 0 } elseif ($cf -gt 1) { $cf = 1 }
            $ar = ($cA -shr 16) -band 255; $ag = ($cA -shr 8) -band 255; $ab = $cA -band 255
            $c = ([int]($ar + ((($cB -shr 16) -band 255) - $ar) * $cf) -shl 16) -bor ([int]($ag + ((($cB -shr 8) -band 255) - $ag) * $cf) -shl 8) -bor [int]($ab + (($cB -band 255) - $ab) * $cf)
            $idx = $row * $cols + $col
            $Ch[$idx] = $chr; $Co[$idx] = $c
            if ($Collect) { $out.Add(@($col, $row, $chr, $c, [Math]::Atan2($dy, $dx))) }
        }
    }
    $out
}

function Start-Particles($St, $Cells) {
    $n = $Cells.Count; $m = $St.TX.Length
    $sorted = @($Cells | Sort-Object { $_[4] })
    $order = @(0..($m - 1) | Sort-Object { $St.TX[$_] * 100 + $St.TY[$_] })
    $rnd = New-Object System.Random 7
    $used = New-Object bool[] $n
    $P = New-Object System.Collections.Generic.List[object]
    for ($k = 0; $k -lt $m; $k++) {
        $si = [int][Math]::Floor($k * $n / $m); $used[$si] = $true
        $src = $sorted[$si]; $ti = $order[$k]
        # Partikel: x, y, Ziel-x, Ziel-y, Zeichen, Startfarbe, Zielfarbe, Verzögerung, Dauer, Bogen
        $rec = @([double]$src[0], [double](2 * $src[1] + 1), [double]($St.TextX + $St.TX[$ti]), [double]$St.TY[$ti], $src[2], $src[3], $St.TC[$ti], (0.45 * $St.TX[$ti] / $St.TextW + 0.12 * $rnd.NextDouble()), (0.7 + 0.15 * $rnd.NextDouble()), (($rnd.NextDouble() * 2 - 1) * 7), $ti)
        $P.Add($rec)
    }
    $W = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $n; $i++) {
        if ($used[$i]) { continue }
        $src = $sorted[$i]
        $rec = @([double]$src[0], [double](2 * $src[1] + 1), $src[2], $src[3], (0.35 * $rnd.NextDouble()), (25 + 30 * $rnd.NextDouble()), (-4 - 8 * $rnd.NextDouble()))
        $W.Add($rec)
    }
    $St.Particles = $P; $St.Wind = $W
}

# Ein Bild für Zeitpunkt $T als Text mit Farbcodes
function Render-Intro($St, [double]$T) {
    $cols = $St.Cols; $rows = $St.Rows; $prow = $rows * 2
    $Ch = New-Object char[] ($cols * $rows); $Co = New-Object int[] ($cols * $rows)
    $Px = New-Object int[] ($cols * $prow); for ($i = 0; $i -lt $Px.Length; $i++) { $Px[$i] = -1 }
    $td = 1.45
    $off = 12.0
    if ($T -ge 3.25) { $v = [Math]::Min(1.0, ($T - 3.25) / 0.35); $off = 12 * (1 - ($v * $v * (3 - 2 * $v))) }
    $offI = [int][Math]::Round($off)

    if ($T -lt $td) {
        $null = Draw-Blossom $St $T $Ch $Co $false
    } else {
        if (-not $St.Particles) { $cells = Draw-Blossom $St $td (New-Object char[] ($cols * $rows)) (New-Object int[] ($cols * $rows)) $true; Start-Particles $St $cells }
        $tt = $T - $td
        # Partikel auf dem Weg zum Schriftzug
        $shine = -100.0
        if ($T -ge 2.75) { $shine = -12 + ($St.TextW + 24) * [Math]::Min(1.0, ($T - 2.75) / 0.55) }
        foreach ($p in $St.Particles) {
            $u = ($tt - $p[7]) / $p[8]
            if ($u -ge 1) {
                $x = [int]$p[2]; $y = [int]$p[3] + $offI
                $c = $p[6]
                $d = [Math]::Abs(($p[2] - $St.TextX) - $shine)
                if ($d -lt 7) { $c = Mix-Rgb $c 0xFFFFFF (0.65 * (1 - $d / 7)) }
                if ($y -ge 0 -and $y -lt $prow) { $Px[$y * $cols + $x] = $c }
                continue
            }
            if ($u -le 0) { $idx = [int][Math]::Floor($p[1] / 2) * $cols + [int]$p[0]; $Ch[$idx] = $p[4]; $Co[$idx] = $p[5]; continue }
            $e = if ($u -lt 0.5) { 4 * $u * $u * $u } else { 1 - [Math]::Pow(-2 * $u + 2, 3) / 2 }
            $ddx = $p[2] - $p[0]; $ddy = ($p[3] + $offI) - $p[1]
            $len = [Math]::Sqrt($ddx * $ddx + $ddy * $ddy) + 0.001
            $arc = [Math]::Sin([Math]::PI * $e) * $p[9]
            $x = $p[0] + $ddx * $e - $ddy / $len * $arc
            $y = $p[1] + $ddy * $e + $ddx / $len * $arc
            $cx = [int][Math]::Round($x); $cy = [int][Math]::Floor($y / 2)
            if ($cx -lt 0 -or $cx -ge $cols -or $cy -lt 0 -or $cy -ge $rows) { continue }
            $idx = $cy * $cols + $cx
            $Ch[$idx] = if ($e -lt 0.85) { [char]0x2022 } else { [char]0x00B7 }
            $cA = $p[5]; $cB = $p[6]; $ar = ($cA -shr 16) -band 255; $ag = ($cA -shr 8) -band 255; $ab = $cA -band 255; $Co[$idx] = ([int]($ar + ((($cB -shr 16) -band 255) - $ar) * $e) -shl 16) -bor ([int]($ag + ((($cB -shr 8) -band 255) - $ag) * $e) -shl 8) -bor [int]($ab + (($cB -band 255) - $ab) * $e)
        }
        # Verwehende Reste
        foreach ($w in $St.Wind) {
            $a = $tt - $w[4]
            if ($a -le 0) { $idx = [int][Math]::Floor($w[1] / 2) * $cols + [int]$w[0]; $Ch[$idx] = $w[2]; $Co[$idx] = $w[3]; continue }
            if ($a -gt 0.9) { continue }
            $x = $w[0] + $w[5] * $a * $a + 3 * $a; $y = $w[1] + $w[6] * $a
            $cx = [int][Math]::Round($x); $cy = [int][Math]::Floor($y / 2)
            if ($cx -lt 0 -or $cx -ge $cols -or $cy -lt 0 -or $cy -ge $rows) { continue }
            $idx = $cy * $cols + $cx
            $Ch[$idx] = if ($a -lt 0.45) { [char]0x2022 } else { [char]0x00B7 }
            $cA = $w[3]; $cf = $a / 0.9; $ar = ($cA -shr 16) -band 255; $ag = ($cA -shr 8) -band 255; $ab = $cA -band 255; $Co[$idx] = ([int]($ar + (((0x101010 -shr 16) -band 255) - $ar) * $cf) -shl 16) -bor ([int]($ag + (((0x101010 -shr 8) -band 255) - $ag) * $cf) -shl 8) -bor [int]($ab + ((0x101010 -band 255) - $ab) * $cf)
        }
    }
    # Unterzeile
    $tag = $null; $tagRow = -1; $tagC = 0
    if ($T -ge 3.25) {
        $tag = 'alle Simple-Apps ' + [char]0x00B7 + ' ein Befehl'
        $tagRow = [int][Math]::Floor((9 + $offI) / 2) + 1
        $tagC = Mix-Rgb 0x0C0C0C 0x8A8794 ([Math]::Min(1.0, ($T - 3.25) / 0.35))
    }
    Format-Canvas $St $Ch $Co $Px $tag $tagRow $tagC
}

function Format-Canvas($St, [char[]]$Ch, [int[]]$Co, [int[]]$Px, $Tag, $TagRow, $TagC) {
    $E = [char]27; $cols = $St.Cols; $rows = $St.Rows
    $sb = New-Object System.Text.StringBuilder (($cols * $rows) * 8)
    for ($row = 0; $row -lt $rows; $row++) {
        $lastF = -2; $lastB = -2
        if ($Tag -and $row -eq $TagRow) {
            $sp = ' ' * $St.TextX
            [void]$sb.Append($sp).Append("$E[38;2;$(($TagC -shr 16) -band 255);$(($TagC -shr 8) -band 255);$($TagC -band 255)m").Append($Tag).Append("$E[0m$E[K")
            if ($row -lt $rows - 1) { [void]$sb.Append("`n") }
            continue
        }
        for ($col = 0; $col -lt $cols; $col++) {
            $top = $Px[(2 * $row) * $cols + $col]; $bot = $Px[(2 * $row + 1) * $cols + $col]
            $fg = -1; $bg = -1; $chr = ' '
            if ($top -ge 0 -or $bot -ge 0) {
                if ($top -ge 0 -and $bot -ge 0) { if ($top -eq $bot) { $chr = [char]0x2588; $fg = $top } else { $chr = [char]0x2580; $fg = $top; $bg = $bot } }
                elseif ($top -ge 0) { $chr = [char]0x2580; $fg = $top }
                else { $chr = [char]0x2584; $fg = $bot }
            } else {
                $i = $row * $cols + $col
                if ($Ch[$i] -ne [char]0) { $chr = $Ch[$i]; $fg = $Co[$i] }
            }
            if ($bg -ne $lastB) { if ($bg -lt 0) { [void]$sb.Append("$E[49m") } else { [void]$sb.Append("$E[48;2;$(($bg -shr 16) -band 255);$(($bg -shr 8) -band 255);$($bg -band 255)m") }; $lastB = $bg }
            if ($fg -ge 0 -and $fg -ne $lastF) { [void]$sb.Append("$E[38;2;$(($fg -shr 16) -band 255);$(($fg -shr 8) -band 255);$($fg -band 255)m"); $lastF = $fg }
            [void]$sb.Append($chr)
        }
        [void]$sb.Append("$E[0m$E[K")
        if ($row -lt $rows - 1) { [void]$sb.Append("`n") }
    }
    $sb.ToString()
}

function Show-Intro([bool]$Force) {
    if (($env:SIMPLE_HUB_NO_INTRO -and -not $Force) -or -not $Interactive -or -not $Rich) { return $false }
    try { if (-not $Host.UI.SupportsVirtualTerminal) { return $false }; $w = [Console]::WindowWidth; $h = [Console]::WindowHeight } catch { return $false }
    if ($w -lt 74 -or $h -lt 20) { return $false }
    $E = [char]27
    $St = New-Intro ([Math]::Min($w - 1, 80))
    $n = $St.Cols * $St.Rows
    Start-Particles $St (Draw-Blossom $St 1.45 (New-Object char[] $n) (New-Object int[] $n) $true)
    $rows = $St.Rows
    $end = 3.65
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
        # Endbild: nur Schriftzug + Unterzeile behalten, Rest leeren
        Write-Host "$E[6B`r$E[J$E[?25h" -NoNewline
        Write-Host ''
    } finally {
        Write-Host "$E[0m$E[?25h" -NoNewline
    }
    $true
}

# ── Start ────────────────────────────────────────────────────────────────────

function Invoke-Main([string[]]$A) {
    $force = @($A | Where-Object { $_ -eq '--force' -or $_ -eq '-f' }).Count -gt 0
    $A = @($A | Where-Object { $_ -ne '--force' -and $_ -ne '-f' })
    $cmd = if ($A.Count) { $A[0].ToLowerInvariant() } else { '' }
    $rest = if ($A.Count -gt 1) { ($A[1..($A.Count - 1)]) -join ' ' } else { '' }
    switch -Regex ($cmd) {
        '^$'                          { if ($Interactive) { Invoke-Picker (Show-Intro $false) } else { Show-Help }; break }
        '^intro$' {
            if (-not (Show-Intro $true)) { Say ''; Say '  Die Startanimation läuft nur in Windows Terminal (mind. 74 Zeichen breit).' DarkGray; Say '' }
            break
        }
        '^(list|ls)$'                 { Show-List; break }
        '^(install|add|i)$'           { Install-App (Find-App $rest) $force; break }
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
            foreach ($app in @($cat.apps)) { if ((Get-AppState $app).State -eq 'update') { Install-App $app; $any = $true } }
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
