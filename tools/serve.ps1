# Kleiner Testserver: liefert den Ordner .local\ unter http://localhost:8765/ aus.
# Nur für Tests auf diesem PC. Beenden mit Strg+C.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\serve.ps1

param(
    [string]$Root = (Join-Path (Split-Path $PSScriptRoot -Parent) '.local'),
    [int]$Port = 8765
)

$ErrorActionPreference = 'Stop'
$rootFull = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
$types = @{ '.json' = 'application/json; charset=utf-8'; '.ps1' = 'text/plain; charset=utf-8'; '.exe' = 'application/octet-stream'; '.msi' = 'application/octet-stream'; '.zip' = 'application/zip' }

$listener = New-Object Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
Write-Host "  Testserver  http://localhost:$Port/   ($rootFull)   Strg+C beendet" -ForegroundColor DarkGray
try {
    while ($listener.IsListening) {
        $task = $listener.GetContextAsync()
        while (-not $task.Wait(250)) { }
        $ctx = $task.Result
        $rel = [Uri]::UnescapeDataString($ctx.Request.Url.AbsolutePath.TrimStart('/')).Replace('/', '\')
        $path = [IO.Path]::GetFullPath((Join-Path $rootFull $rel))
        $res = $ctx.Response
        if ($path.StartsWith($rootFull, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $path -PathType Leaf)) {
            $ext = [IO.Path]::GetExtension($path).ToLowerInvariant()
            $res.ContentType = if ($types[$ext]) { $types[$ext] } else { 'application/octet-stream' }
            $fs = [IO.File]::OpenRead($path)
            try { $res.ContentLength64 = $fs.Length; $fs.CopyTo($res.OutputStream) } catch { } finally { $fs.Dispose() }
            Write-Host "  200  /$rel" -ForegroundColor DarkGray
        } else {
            $res.StatusCode = 404
            Write-Host "  404  /$rel" -ForegroundColor DarkYellow
        }
        try { $res.Close() } catch { }
    }
} finally {
    $listener.Stop()
}
