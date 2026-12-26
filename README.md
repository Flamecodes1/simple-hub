# Simple Hub

Alle Simple-Apps mit **einem** Befehl installieren – auf jedem Windows-PC, ohne Admin-Rechte.

```powershell
irm https://flamecodes1.github.io | iex
```

Das in PowerShell eintippen (Windows 10/11, PowerShell 5.1 oder 7). Danach gibt es den Befehl `simple`.

Die kurze Adresse lädt nur das Installationsskript aus diesem Repo (siehe
[flamecodes1.github.io](https://github.com/Flamecodes1/Flamecodes1.github.io)). Ausführlich geht auch:
`irm https://raw.githubusercontent.com/Flamecodes1/simple-hub/main/install.ps1 | iex`

Wer vorher sehen will, was das Skript tut: `irm …/install.ps1` ohne `| iex` zeigt es nur an.
Es ist kurz und hat Kommentare.

## Benutzen

Danach gibt es im Terminal den Befehl `simple`:

| Befehl | Was passiert |
|---|---|
| `simple` | öffnet den Hub: alle Apps in einer Liste, Auswahl mit Pfeiltasten. Enter installiert, aktualisiert oder öffnet, `u` aktualisiert alles, Entf entfernt, `i` zeigt Infos, `q` beendet. Der Hub bleibt offen, bis du ihn schließt |
| `simple start upload` | App starten |
| `simple intro` | Startanimation nochmal ansehen |
| `simple list` | alle Apps, mit ● installiert / ○ nicht installiert / · kommt bald |
| `simple install upload` | Simple Upload laden, prüfen und still installieren |
| `simple install upload --force` | neu installieren (reparieren) |
| `simple update` | alle installierten Apps + Simple Hub selbst aktualisieren |
| `simple update browser` | nur eine App aktualisieren |
| `simple uninstall browser` | App entfernen |
| `simple info upload` | Version, Größe, Prüfsumme, Quelle |
| `simple name` | deinen Namen ändern – gilt für alle Simple-Apps (`simple name Max`, ohne Namen: `simple name -`) |
| `simple beta` | Beta an: installiert bzw. aktualisiert „Simple. Beta“ – läuft **neben** dem normalen Browser, mit eigenen Daten |
| `simple beta aus` | Beta-Apps entfernen und Beta aus – deine normalen Apps bleiben unberührt |
| `simple uninstall hub` | Simple Hub selbst entfernen (Apps bleiben) |

App-Namen: `upload`, `browser`, `airplay`, später `keys`. „Simple Upload“ geht auch.

Die Startanimation (der Pastell-Punkt schreibt „Simple Hub“) kommt direkt nach der Installation und bei
jedem `simple`. Einmal am Tag und nach einem Hub-Update läuft sie ganz (rund 6 Sekunden), sonst kurz
(rund 1 Sekunde). Sie läuft in Windows Terminal und im klassischen PowerShell-Fenster (dort etwas gröber);
jede Taste überspringt sie. Ganz ausschalten: `$env:SIMPLE_HUB_NO_INTRO = '1'`
(dauerhaft: als Benutzer-Umgebungsvariable setzen).

Beim ersten Start fragt der Hub einmal nach deinem Namen. Er landet in
`%LOCALAPPDATA%\SimpleApps\profil.json` (nur der Name, nichts anderes), und jede Simple-App
begrüßt dich damit. Enter ohne Eingabe heißt: ohne Namen.

## Ist das sicher?

- **Nur HTTPS.** Andere Adressen werden blockiert, auch bei Umleitungen.
- **Jede Datei wird geprüft**, bevor sie startet: Ihr SHA-256-Fingerabdruck muss genau zu dem im
  Katalog passen. Passt er nicht, wird die Datei gelöscht und nichts ausgeführt.
- **Keine Admin-Rechte.** Alles landet in deinem Benutzerordner (`%LOCALAPPDATA%`), der Befehl
  `simple` wird nur in *deinen* PATH eingetragen. Ausnahmen sind Simple Storage und
  „Tweaks zurücksetzen“: Beide brauchen Admin-Rechte. Der Hub sagt das vorher, und Windows fragt einmal nach.
- Keine Passwörter oder Tokens im Code.

## Wo liegt was?

| Was | Wo |
|---|---|
| der Befehl | `%LOCALAPPDATA%\SimpleHub\bin\simple.cmd` (startet `simple.ps1`) |
| das Programm | `%LOCALAPPDATA%\SimpleHub\simple.ps1` |
| die Apps | jeweils eigener Ordner unter `%LOCALAPPDATA%` (z. B. `Simple Upload`) |
| dein Name (für alle Apps) | `%LOCALAPPDATA%\SimpleApps\profil.json` |
| der Katalog | `catalog.json` hier im Repo (online über GitHub) |
| die Beta-Liste | `catalog-beta.json` hier im Repo – liest nur der Hub ab 0.1.8, und nur bei `simple beta` |
| Beta an/aus | `%LOCALAPPDATA%\SimpleHub\config.json` (`"channel": "beta"`) |
| die Installer | GitHub Releases in diesem Repo |

## Für Michi: neue App-Version online stellen

1. App wie gewohnt bauen (z. B. `npm run tauri build`).
2. Hier im Ordner:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File tools\release.ps1 -App upload -Version 0.2.0 -File "C:\…\Simple Upload_0.2.0_x64-setup.exe"
   ```
   Das kopiert den Installer nach `dist\`, berechnet die Prüfsumme und trägt alles in
   `catalog.json` ein. Es lädt **nichts** hoch, sondern zeigt die Befehle dafür.
3. Die angezeigten Befehle ausführen: erst `gh release create …`, dann `catalog.json` committen
   und pushen. Ab dann bekommt jeder mit `simple update` die neue Version.

Neue Version von Simple Hub selbst: oben in `simple.ps1` `$HubVersion` erhöhen, dann
`tools\release.ps1 -Hub`.

## Lokal testen (ohne GitHub)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\local-test.ps1   # baut .local\
powershell -NoProfile -ExecutionPolicy Bypass -File tools\serve.ps1        # Testserver, Fenster offen lassen
```
In einem zweiten Fenster:
```powershell
$env:SIMPLE_HUB_CATALOG = 'http://localhost:8765/catalog.json'; irm http://localhost:8765/install.ps1 | iex
```
Danach zeigt `simple` auf den Testserver. Zurück: `simple uninstall hub` und normal neu installieren.
