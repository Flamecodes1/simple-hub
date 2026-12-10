# Simple Hub - Installer
#
#   irm https://flamecodes1.github.io | iex
#   (lang: irm https://raw.githubusercontent.com/Flamecodes1/simple-hub/main/install.ps1 | iex)
#
# Installiert den Befehl "simple" fuer DICH (nicht fuer alle Benutzer). Keine Admin-Rechte.
# Was dieses Skript tut - und sonst nichts:
#   1. den App-Katalog laden (catalog.json, nur HTTPS)
#   2. simple.ps1 laden und per SHA-256 gegen den Katalog pruefen
#   3. nach %LOCALAPPDATA%\SimpleHub kopieren und "bin" in deinen Benutzer-PATH eintragen
# Wieder entfernen: simple uninstall hub

& {
    $ErrorActionPreference = 'Stop'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072  # TLS 1.2

    $catalogUrl = if ($env:SIMPLE_HUB_CATALOG) { $env:SIMPLE_HUB_CATALOG } else { 'https://raw.githubusercontent.com/Flamecodes1/simple-hub/main/catalog.json' }
    $hubHome = if ($env:SIMPLE_HUB_HOME) { $env:SIMPLE_HUB_HOME } else { Join-Path $env:LOCALAPPDATA 'SimpleHub' }
    $bin = Join-Path $hubHome 'bin'
    $ok = if ($env:WT_SESSION -or $env:TERM_PROGRAM) { [char]0x2713 } else { [char]0x221A }

    function Test-Safe([string]$url) {
        # nur HTTPS; http nur fuer lokale Tests auf diesem PC
        ($url -match '^https://') -or ($url -match '^http://(localhost|127\.0\.0\.1)(:\d+)?/')
    }
    function Get-Bytes([string]$url) {
        if (-not (Test-Safe $url)) { throw "Unsichere Adresse blockiert: $url" }
        $res = [Net.WebRequest]::Create($url).GetResponse()
        try {
            if (-not (Test-Safe $res.ResponseUri.AbsoluteUri)) { throw 'Umleitung auf eine unsichere Adresse blockiert.' }
            $mem = New-Object IO.MemoryStream
            $res.GetResponseStream().CopyTo($mem)
            , $mem.ToArray()
        } finally { $res.Close() }
    }

    try {
        Write-Host ''
        Write-Host '  Simple Hub' -ForegroundColor White
        Write-Host ''

        # 1. Katalog
        $catalog = [Text.Encoding]::UTF8.GetString((Get-Bytes $catalogUrl)).TrimStart([char]0xFEFF) | ConvertFrom-Json
        $hub = $catalog.hub

        # 2. simple.ps1 laden und pruefen
        $data = Get-Bytes $hub.url
        $sha = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($data)) -replace '-', ''
        if ($sha -ne ([string]$hub.sha256).ToUpper()) { throw 'Pruefsumme von simple.ps1 stimmt nicht. Nichts installiert.' }
        Write-Host "  $ok " -ForegroundColor Green -NoNewline
        Write-Host "Geprueft     SHA-256 von simple.ps1 $($hub.version)" -ForegroundColor Gray

        # 3. Ablegen
        New-Item -ItemType Directory -Force -Path $bin | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $hubHome 'simple.ps1'), $data)
        $cmd = '@powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\simple.ps1" %* & exit /b'
        [IO.File]::WriteAllText((Join-Path $bin 'simple.cmd'), $cmd + "`r`n")
        if ($env:SIMPLE_HUB_CATALOG) {
            # eigener Katalog (z. B. lokaler Test) wird gemerkt
            [IO.File]::WriteAllText((Join-Path $hubHome 'config.json'), (@{ catalog = $catalogUrl } | ConvertTo-Json))
        }

        # PATH nur fuer diesen Benutzer. Direkt in der Registry, damit Eintraege wie %USERPROFILE% erhalten bleiben.
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
        $path = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
        if (($path -split ';') -notcontains $bin) {
            $key.SetValue('Path', ((@($path.TrimEnd(';'), $bin) | Where-Object { $_ }) -join ';'), 'ExpandString')
            [Environment]::SetEnvironmentVariable('SIMPLE_HUB_REFRESH', $null, 'User')  # sagt Windows: PATH hat sich geaendert
        }
        $key.Close()
        if (($env:Path -split ';') -notcontains $bin) { $env:Path = "$env:Path;$bin" }

        Write-Host "  $ok " -ForegroundColor Green -NoNewline
        Write-Host "Installiert  $hubHome" -ForegroundColor Gray
        Write-Host ''
        & (Join-Path $bin 'simple.cmd') welcome   # kurze Begruessung (Startanimation), nur im echten Fenster
        Write-Host '  Fertig. Tippe jetzt:  ' -ForegroundColor Gray -NoNewline
        Write-Host 'simple' -ForegroundColor Cyan
        Write-Host ''
    } catch {
        Write-Host ''
        Write-Host '  x ' -ForegroundColor Red -NoNewline
        Write-Host $_.Exception.Message
        Write-Host ''
    }
}
