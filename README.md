# paperless-steuerarchiv

Privates Dokumentenarchiv für Haus und Steuer auf Basis von [Paperless-ngx](https://docs.paperless-ngx.com/), erreichbar nur über [Tailscale](https://tailscale.com/), mit verschlüsselter Sicherung und Jahresliste je Steuerjahr.

*A private archive for household and tax documents built on Paperless-ngx. The English guide follows with the first usable version.*

**Stand:** im Aufbau, noch nicht installierbar.

## Archiv ausprobieren

Voraussetzung: Linux-Server mit aktuellem Docker Compose, rund 5 GB Platz für die Programme und bis zu 2,7 GB Arbeitsspeicher.

1. Projekt holen und in den Ordner wechseln, alle Befehle laufen von dort:
   `git clone https://github.com/henemm/paperless-steuerarchiv.git && cd paperless-steuerarchiv`
2. Datenordner vorbereiten. Er muss ein eingehängtes, mit LUKS verschlüsseltes Laufwerk sein und dir gehören (einmalig `sudo chown "$USER": /srv/archiv`). Danach ohne sudo:
   `scripts/einrichten.sh /srv/archiv`
3. `/srv/archiv/konfiguration/archiv.conf` prüfen (Port und Adresse). Vorlage: [archiv.conf.example](archiv.conf.example).
4. Starten: `docker compose --env-file /srv/archiv/konfiguration/archiv.conf up -d --wait`
5. Adresse im Browser öffnen und sofort das Verwalterkonto anlegen: Bis dahin kann das jeder, der die Adresse erreicht. Der Port ist nur auf dem Server selbst offen; vom eigenen Rechner aus geht es mit `ssh -L 8000:127.0.0.1:8000 <server>` und dann http://localhost:8000.

**Nur ausprobieren,** mit erfundenen Belegen und ohne verschlüsseltes Laufwerk: `scripts/einrichten.sh --ohne-laufwerk <anderer Ordner>`. Nimm nie den Ordner, in den später das Laufwerk eingehängt wird. Sonst startet das Archiv bei fehlendem Laufwerk mit den Probeordnern und schreibt unverschlüsselt. Läuft schon ein Archiv, braucht die Probe einen anderen Port und einen eigenen Namen: `docker compose -p probe --env-file …`.

Was die Vorlage sicherstellt:

- Der Port ist nur auf dem Server selbst erreichbar (127.0.0.1).
- Dokumente, Datenbank, Suchindex und Zwischenbilder liegen im Datenordner. Fehlen dessen Unterordner, weil das Laufwerk nicht eingehängt ist, startet nichts.
- Paperless kommt nicht ins Internet und kann dort auch keine Namen nachschlagen. KI-Funktion, externe Texterkennung und Mail-Abruf sind aus.
- Beim Anhalten wird ein Beleg, der gerade gelesen wird, noch fertig (bis zu fünf Minuten). Nach einem Stromausfall mitten im Einlesen fehlt er womöglich ohne Meldung: dann neu hochladen.
- Docker schreibt keine Protokolle, weil sie Dateinamen enthalten. Paperless führt eigene unter `daten/log`. Startet etwas nicht, erst mit `docker compose --env-file … stop` anhalten, dann zeigt der Startbefehl ohne `-d --wait` die Meldungen.

Was sie nicht verhindert: Die Container erreichen Dienste des Servers, die dessen Firewall aus Docker-Netzen zulässt, oft den Webserver auf Port 80 und 443.

Selbst prüfen, jeweils mit einem Wegwerf-Archiv und erfundenen Belegen, je gut zwei Minuten: `tests/test_archiv.sh` (Suche und Abschottung), `tests/test_anhalten.sh` (kein Beleg geht beim Anhalten verloren), `tests/test_laufwerk.sh` (ohne Laufwerk startet nichts).

## Mitarbeiten: Schutzprüfungen einrichten

Vor jedem Commit und Push wird auf Geheimnisse, auf Begriffe einer privaten Sperrliste und auf Binärdateien geprüft. Einmalig nach dem Klonen:

1. [gitleaks](https://github.com/gitleaks/gitleaks) ab Version 8.30 installieren.
2. Prüfungen einschalten: `git config core.hooksPath .githooks`
3. Sperrliste außerhalb des Repos anlegen (sie darf leer sein), ein Begriff je Zeile, etwa eigene Namen, Rechnernamen und Adressen:
   `mkdir -p ~/.config/paperless-steuerarchiv && touch ~/.config/paperless-steuerarchiv/sperrliste.txt`

Ganze Historie prüfen: `scripts/schutz.sh historie`. Tests: `tests/test_schutz.sh`.

`--no-verify` umgeht die örtlichen Prüfungen. Die Prüfung auf GitHub sucht deshalb zusätzlich nach Geheimnissen; die private Sperrliste kennt sie nicht.

## Lizenz

Eigener Code: [MIT](LICENSE). Paperless-ngx und die übrigen Bausteine werden nur eingebunden und stehen unter ihren eigenen Lizenzen.
