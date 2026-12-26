# Simple Hub – Kontext für Claude

Launcher für Michis „Simple“-Apps: `irm https://flamecodes1.github.io | iex` installiert den Befehl `simple`.
Die kurze Adresse ist das Repo `Flamecodes1/Flamecodes1.github.io` (lokal `C:\Users\fritz\Projects\flamecodes1.github.io`):
seine `index.html` ist ein PowerShell-Einzeiler, der `install.ps1` von hier lädt – keine HTML-Tags hineinschreiben.
Details: [SPEC.md](SPEC.md). Bedienung + Release-Ablauf: [README.md](README.md).

Michi hat keine Programmiererfahrung: auf Deutsch antworten, einfach erklären.

## Harte Regeln

- **Vor jedem Push, Repo-Anlegen oder Release-Upload Michi ausdrücklich fragen und warten.**
  Ziel-Repo: `Flamecodes1/simple-hub` (öffentlich), Hosting über GitHub Releases.
- Kein Token, Passwort oder Schlüssel in Code, Katalog oder Commits.
- Jede heruntergeladene Datei wird vor dem Ausführen per SHA-256 geprüft. Nie lockern.
- Nur HTTPS (http nur localhost zum Testen). Keine Admin-Rechte, keine Apps mit Admin-Installer.
- Release-Reihenfolge: erst Release-Asset hochladen, dann `catalog.json` pushen.

## Fallen

- `simple.ps1` muss **UTF-8 mit BOM** bleiben (PowerShell 5.1 liest sonst Umlaute falsch).
  `tools/release.ps1 -Hub` prüft das. Nach jeder Änderung an `simple.ps1` ändert sich der Hash →
  vor einem Hub-Release `tools/release.ps1 -Hub` laufen lassen.
- `install.ps1` bleibt reines ASCII (kommt über `irm | iex`, Kodierung unsicher), nie `exit` darin
  (würde das Fenster des Nutzers schließen), alles in `& { }` damit nichts in die Sitzung leckt.
- PS 5.1: nach `Start-Process -PassThru` sofort `$p.Handle` anfassen, sonst ist `ExitCode` leer.
- PATH nie mit `[Environment]::SetEnvironmentVariable('Path', …)` schreiben (macht aus REG_EXPAND_SZ
  ein REG_SZ und zerstört `%USERPROFILE%`-Einträge) – über die Registry, siehe `install.ps1`.
- NSIS-Uninstaller (Tauri) laufen aus %TEMP% weiter → auf Verschwinden des Registry-Eintrags warten.
- Simple Browser heißt in der Registry nur `Simple` (productName in tauri.conf.json).
- Inno im Pro-Benutzer-Modus hängt „(Aktueller Benutzer)“ an den Anzeigenamen → für Inno-Apps
  `detect.key` = `{AppId}_is1` nehmen. Auf Michis PC gibt es denselben Schlüssel zusätzlich in HKLM
  (alte Admin-Installation 1.0.0); der Hub sucht zuerst in HKCU und wartet beim Entfernen auf genau
  den Schlüssel, den er entfernt.
- `simple.ps1` läuft mit `Set-StrictMode`: jede Variable vor dem ersten Lesen setzen (auch im Intro).
- Startanimation: in Schleifen pro Zeichen keine eigenen Funktionen aufrufen (PS 5.1: ~20–50 µs pro
  Aufruf) – Farben direkt im Code mischen. Ziel ≤ 16 ms pro Bild. Variablen-Namen beachten: `$b` und
  `$B` sind dieselbe Variable.
- `read_terminal` zeigt bei Animationen alte Bilder übereinander (es protokolliert, statt den
  Bildschirm nachzubauen). Echtes Endbild prüfen: Ausgabe in eine Datei schreiben und mit `pyte`
  nachspielen.
- Tests aus Claude Desktop: Bash-Prozesse laufen virtualisiert (%LOCALAPPDATA%/HKCU sind dort eine
  Privatkopie). Echte Installations-Tests über ein Terminal-Tab (`run_in_terminal`) machen.
  Für schnelle Tests ohne echte Installation: `SIMPLE_HUB_HOME` auf einen Temp-Ordner setzen und
  `powershell -File simple.ps1 list` direkt aufrufen.

## Testen

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\local-test.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tools\serve.ps1
$env:SIMPLE_HUB_CATALOG = 'http://localhost:8765/catalog.json'; irm http://localhost:8765/install.ps1 | iex
simple list; simple install upload --force; simple install browser; simple uninstall browser; simple uninstall hub
```

## App-Quellen auf Michis PC

- Simple Upload: `C:\Users\fritz\Projects\simple-upload` → `app\src-tauri\target\release\bundle\nsis\`
- Simple Browser: `C:\Users\fritz\Downloads\simple-browser\simple` → `src-tauri\target\release\bundle\nsis\`
- Simple AirPlay: `C:\Users\fritz\Projekte\KI-Projekte\Apps und Tools\simple airplay` → `build\publish.ps1`, dann
  `iscc installer\SimpleAirPlay.iss` → `installer\Output\SimpleAirPlaySetup.exe` (Inno, pro Benutzer).
  In der Registry heißt sie `Simple AirPlay`; auf Michis PC liegen zusätzlich alte Admin-Installationen (HKLM).
- Simple Keys: `C:\Users\fritz\Projects\simple-keys` → `src-tauri\target\release\bundle\nsis\` (Tauri, im Katalog verfügbar).
- Simple Audio: weggelassen.
