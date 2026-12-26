# Simple Hub – Spezifikation

## Ziel

Ein Launcher, mit dem man alle „Simple“-Apps von Michi auf jedem Windows-PC mit einem
PowerShell-Einzeiler installiert, aktualisiert und entfernt. Kein Admin, kein Konto, kostenlos.

## Nicht-Ziele

- Keine grafische Oberfläche (nur Terminal, mit einer Seite zum Auswählen).
- Grundsatz: keine Apps für alle Benutzer / Program Files. Ausnahme (seit Hub 0.1.6): Apps mit
  `installer.admin: true` (z. B. Simple Storage, braucht einen Admin-Helfer). Der Hub warnt vorher,
  Windows fragt per UAC nach; auch `simple uninstall` geht dann über die UAC-Abfrage.
- Kein eigener Server: Hosting nur über GitHub (Repo + Releases).
- Kein Code-Signing (die Apps sind unsigniert; Schutz kommt über HTTPS + SHA-256).

## Bausteine

| Datei | Aufgabe |
|---|---|
| `install.ps1` | Einstieg für `irm https://flamecodes1.github.io \| iex` (die Seite lädt nur diese Datei). Kurz, nur ASCII. Lädt Katalog, lädt `simple.ps1`, prüft SHA-256, legt Dateien ab, trägt `bin` in den Benutzer-PATH ein. |
| `simple.ps1` | Der eigentliche Befehl. UTF-8 **mit BOM**. Läuft in PowerShell 5.1 und 7. |
| `catalog.json` | Liste der Apps + Version/URL/SHA-256 von `simple.ps1` selbst. Liegt im Repo (`main`), wird über `raw.githubusercontent.com` geladen. |
| `tools/release.ps1` | Trägt neue Versionen in den Katalog ein, zeigt `gh`-Befehle. Lädt nichts hoch. |
| `tools/local-test.ps1`, `tools/serve.ps1` | Kompletter Test ohne GitHub über `http://localhost:8765`. |

## Ablauf Installation (install.ps1)

1. Katalog laden (`SIMPLE_HUB_CATALOG` oder Standard-URL).
2. `hub.url` laden, SHA-256 mit `hub.sha256` vergleichen. Abweichung → Abbruch, nichts geschrieben.
3. `%LOCALAPPDATA%\SimpleHub\simple.ps1` + `bin\simple.cmd` schreiben.
4. Benutzer-PATH (`HKCU\Environment\Path`, Typ `REG_EXPAND_SZ` bleibt erhalten) um `bin` ergänzen,
   Windows per `WM_SETTINGCHANGE` benachrichtigen, aktuelle Sitzung sofort ergänzen.
5. Bei eigenem Katalog (`SIMPLE_HUB_CATALOG`) wird die URL in `config.json` gemerkt.

`simple.cmd`: `@powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\simple.ps1" %* & exit /b`
(`simple uninstall hub` löscht `bin` erst 2 s nach dem Ende, weil cmd die laufende .cmd sonst vermisst).

## Katalog (schema 1)

```json
{
  "schema": 1,
  "hub": { "version": "0.1.0", "url": "https://…/simple.ps1", "sha256": "…" },
  "apps": [
    {
      "id": "upload",                       // kurzer Name für die Befehle
      "name": "Simple Upload",
      "description": "…",
      "status": "available",                // oder "soon" (sichtbar, nicht installierbar)
      "version": "0.1.0",
      "note": "Beta – …",                   // optional, gelb in Liste/Info/Install
      "installer": {
        "type": "nsis",                     // nsis | inno | msi | zip
        "url": "https://github.com/Flamecodes1/simple-hub/releases/download/upload-v0.1.0/simple-upload-0.1.0-setup.exe",
        "sha256": "…",                      // Pflicht, 64 Hex-Zeichen
        "size": 2863803,                    // Bytes; Download bricht ab, wenn deutlich größer
        "silentArgs": ["/S"],               // optional, sonst Standard je Art
        "admin": true                       // optional: Installer braucht Admin (UAC-Hinweis, Info zeigt es)
      },
      "detect": { "displayName": "Simple Upload" },  // exakter Name unter …\Uninstall, oder { "key": "{AppId}_is1" }
      "uninstallArgs": ["/S"],              // optional
      "launch": "SimpleAirPlay.exe"         // nur bei zip: Startmenü-Verknüpfung
    }
  ]
}
```

Standard-Argumente: nsis `/S` · inno `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /CURRENTUSER` ·
msi `msiexec /i … /qn /norestart ALLUSERS=2 MSIINSTALLPERUSER=1` · zip: Entpacken nach
`%LOCALAPPDATA%\SimpleHub\apps\<id>` + Startmenü-Verknüpfung.

Release-Tags: `hub-v<version>`, `<id>-v<version>` (z. B. `upload-v0.1.0`). Asset-Namen ohne
Leerzeichen (`simple-upload-0.1.0-setup.exe`), weil GitHub Leerzeichen umbenennt.

## Befehle

`simple` (öffnet die Hub-Seite, nur wenn ein echtes Terminal da ist, sonst Hilfe) · `list` · `start <app>` ·
`install <app> [--force]` · `update [app|hub]` · `uninstall <app|hub>` · `info <app>` · `name [Name|-]` · `beta [aus]` · `help` · `version` · `intro`.

Hub-Seite (ab 0.2.0, `Invoke-Hub` und `Invoke-Picker`): eigene Seite im zweiten Bildschirmpuffer (`?1049`), bleibt
offen bis `q`, Esc oder Strg+C. Oben der Schriftzug, darunter Begrüßung, Apps, Beschreibung, Meldung, Tasten.
- Enter: fehlt → installieren, Update → aktualisieren, installiert → öffnen. `o` öffnen, `u` alles aktualisieren
  (Apps und Hub, eine fehlgeschlagene App hält die anderen nicht auf), Entf entfernen (fragt mit j/n), `i` Info.
- Aktualisiert sich der Hub selbst, startet er danach neu. Nach dem Schließen steht im Fenster, was passiert ist.
- Jede App behält ihre Farbe aus der Animation (`Get-AppColor`). `Set-HubLayout` verteilt die Zeilen: Wird es eng,
  fallen erst Abstände weg, dann der Schriftzug, zuletzt rollt die Liste (geprüft bis 34×7). Nach dem Ziehen am
  Fenster rechnet `Set-HubWord` den Schriftzug neu.
- Starten (`Get-LaunchPath`): bei zip `launch` aus dem Katalog, sonst das Programm aus `DisplayIcon` (nur `.exe` im
  Installationsordner, nie ein Uninstaller), sonst die Verknüpfung im Startmenü.
- Ohne Farbcodes gibt es nur die einfache Liste (`Show-List`).

Beta-Kanal (ab 0.1.8): eigene Liste `catalog-beta.json` (gleiches schema 1, nur `apps`), Standard
`https://raw.githubusercontent.com/Flamecodes1/simple-hub/main/catalog-beta.json`, Test: `SIMPLE_HUB_BETA_CATALOG`.
Ältere Hubs lesen sie nie – die normale Liste bleibt unberührt. Angenommen werden nur Einträge mit Kennung
`<name>-beta`, ohne `installer.admin` und ohne Doppel zu normalen Kennungen. Beta-Apps laufen NEBEN der
normalen App (eigener UNINSTKEY, eigener Ordner, eigene Daten), z. B. `browser-beta` = „Simple. Beta“
(`detect.key "Simple Beta"`). `simple beta` schreibt `"channel": "beta"` in `config.json` (andere Felder bleiben)
und installiert/aktualisiert alle verfügbaren Betas; ohne verfügbare Beta: „Noch keine Beta verfügbar“, nichts
wird umgeschaltet. `simple beta aus` entfernt alle installierten Betas und löscht `channel` erst danach (bricht
eine Deinstallation ab, bleibt die Beta an). Bei Beta an zeigen `list`/Auswahl/`update` die Betas mit
(Markierung „Beta“), sonst nicht; ist die Beta-Liste dann nicht erreichbar, nur ein Hinweis. `install <id>-beta`
schaltet die Beta ebenfalls an. Releases: `tools\release.ps1 -Beta -App browser-beta …`, Tag
`browser-beta-v<Version>`, Versionen rein numerisch. Der Hub selbst hat keine Beta.

Gemeinsamer Name (ab 0.1.7): `%LOCALAPPDATA%\SimpleApps\profil.json` = `{"name":"Michi"}` (UTF-8,
getrimmt, max. 40 Zeichen, sonst nichts Persönliches; andere Felder bleiben beim Schreiben erhalten).
Fehlt die Datei, fragt der Hub einmal – nur interaktiv, nach der Startanimation bei `simple` und bei
`simple welcome`. Leerer Name = bewusst ohne Namen (nicht erneut fragen). `simple name` fragt neu
(Enter behält, `-` = ohne), `simple name Max` setzt direkt, ohne Terminal zeigt es nur den Namen.
`simple list` und die Auswahl zeigen „Hallo, <Name>“. Test-Umleitung: `SIMPLE_PROFILE`. Die Apps lesen
dieselbe Datei und schreiben Änderungen zurück. `simple uninstall hub` lässt die Datei stehen.

Startanimation (neu seit Hub 0.1.9, Look wie der Simple Browser): vor der Auswahl, wenn `simple` allein
eingegeben wird. Ablauf:
1. Der Pastell-Punkt (Verlauf lavendel, pfirsich, mint) fällt ins Bild, federt und schreibt „Simple Hub“ in
   Schreibschrift. Frische Tinte leuchtet pastell und trocknet zu fast weiß. Der i-Punkt fehlt noch.
2. Er springt unter die Schrift und teilt sich: ein kleiner Punkt je App, darunter der Name.
3. Alle springen zurück und werden zusammen der i-Punkt. Zwei Ringe, ein Schimmer läuft durch die Schrift.
   Übrig bleibt „Simple Hub“, darunter die Auswahl.
Die Apps kommen aus dem Katalog (Name ohne „Simple“ davor; ohne Internet fünf bekannte), neue Apps
erscheinen also von selbst. Zu lange Namen: nur das erste Wort, notfalls mit „…“ (getestet bis 14 Apps).
Technik: Der Schriftzug ist vorgerechnet (`$IntroWordBig` 104×13, `$IntroWordMid` 85×10 und
`$IntroWordSmall` 71×9 Zellen, aus Dancing Script, SIL Open Font License, Schreibweg aus dem Simple Browser).
Jede Zelle hat eine Schreibzeit und je Stufe ein Zeichen. Alles hat harte Kanten in voller Farbe, keine
halbhellen Ränder (die wirkten unscharf). `Get-IntroShapes` sagt, wo Punkte und Ringe sind, `Render-Intro`
gibt nur geänderte Zellen aus. `$IntroEdge` ist der Rand eines runden Punkts: Zeichen für 32 Richtungen ×
17 Abstände, gespiegelt gleich. Ruhende Punkte sitzen genau in der Mitte einer Zelle, sonst werden sie schief.
Drei Stufen (`Get-IntroLevel`): 2 = Sechstel und schräge Kanten (U+1FB00–1FB8B), nur Windows Terminal ab
1.25, das zeichnet sie selbst; 1 = Viertel (andere moderne Terminals); 0 = halbe Blöcke (klassisches
Fenster, Consolas hat keine Viertel). Zum Testen: `SIMPLE_HUB_INTRO_LEVEL=0|1|2`.
Auf dem HP im Mittel rund 5 ms je Bild, 60 Bilder pro Sekunde.
Einmal am Tag und nach einem Hub-Update ganz (≈ 6 s), sonst kurz (≈ 1,2 s, ohne die App-Punkte). Gemerkt wird das
in `config.json` unter `intro` („Tag|Version|Anzahl Apps“). Jede Taste überspringt. Nur wenn interaktiv, VT-fähig (`$Host.UI.SupportsVirtualTerminal`) und
Fenster ≥ 74×20; die mittlere Schrift ab 92×27, die große ab 108×30.
Ab 0.1.3 auch direkt nach der Installation: `install.ps1` ruft `simple welcome` auf (still, kein Hinweis).
`SIMPLE_HUB_NO_INTRO` schaltet sie ab (`simple intro` zeigt sie trotzdem).

Erkennung „installiert“: Registry-Eintrag mit passendem `DisplayName` (HKCU, zur Info auch HKLM);
bei zip: `apps\<id>\simple-hub.json`. Version = `DisplayVersion`.
Entfernen: `QuietUninstallString` oder `UninstallString` + stille Argumente; danach warten, bis der
Registry-Eintrag weg ist (NSIS-Uninstaller kopieren sich nach %TEMP% und laufen dort weiter).
Für alle Benutzer installierte Apps (HKLM) werden nicht angefasst.

## Sicherheit

- Nur `https://` (http nur für `localhost`/`127.0.0.1` beim Testen), auch nach Umleitungen geprüft.
- Jede Datei (Installer und `simple.ps1` selbst) wird vor dem Ausführen per SHA-256 gegen den Katalog
  geprüft. Fehlt die Prüfsumme, wird nicht installiert.
- Download-Größe begrenzt auf Katalog-Größe + 1 MB.
- ZIP-Entpacken über .NET `ZipFile` (blockt Pfade außerhalb des Zielordners), Startpfad wird geprüft.
- Kein Admin, kein Token im Code. Vertrauensanker: HTTPS zu GitHub + Michis Repo.

## Darstellung

Ruhig: Text grau, Namen weiß, Nebensachen dunkelgrau, ein Akzent (Cyan), grün = erledigt, rot = Fehler.
Symbole ✓ × ● ○ · ↑ › und ein dünner Balken `━━━──` in modernen Terminals (Windows Terminal, VS Code);
im alten Konsolenfenster Ersatzzeichen (√, █░), die jede Schrift hat. Spinner beim Installieren,
Fortschrittsbalken mit Prozent und MB beim Laden. Keine Emojis, keine Banner.

## Offene Punkte

- **Simple AirPlay (entschieden 2026-12-10):** die neue .NET-9-Version aus
  `Projekte\KI-Projekte\Apps und Tools\simple airplay`. Inno-Setup auf `PrivilegesRequired=lowest`
  umgestellt (Version 1.0.1, Firewall-Regeln nur noch mit `/ALLUSERS` als Admin; sonst fragt Windows
  beim ersten Start). Bis 1.2.0 als „Beta“ im Katalog, seit 1.2.1 auf Michis Wunsch normal (Test mit echtem iPhone steht noch aus).
- **Simple Audio:** fürs Erste weggelassen (Michi).
- PowerShell 7 ist auf diesem PC nicht installiert → bisher nur mit 5.1 getestet.
