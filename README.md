# paperless-steuerarchiv

Privates Dokumentenarchiv für Haus und Steuer auf Basis von [Paperless-ngx](https://docs.paperless-ngx.com/), erreichbar nur über [Tailscale](https://tailscale.com/), mit verschlüsselter Sicherung und Jahresliste je Steuerjahr.

*A private archive for household and tax documents built on Paperless-ngx. The English guide follows with the first usable version.*

**Stand:** im Aufbau, noch nicht installierbar.

## Einrichten

Voraussetzung: Linux-Server mit systemd und aktuellem Docker Compose, rund 5 GB Platz für die Programme und bis zu 2,7 GB Arbeitsspeicher. Dazu ein leeres Laufwerk für die Daten (etwa ein Zusatzlaufwerk des Anbieters) und ein zweiter Rechner im eigenen Netz, der beim Aufschließen hilft.

Alle Befehle laufen im Projektordner: `git clone https://github.com/henemm/paperless-steuerarchiv.git && cd paperless-steuerarchiv`

1. **Zweiter Rechner:** Schlüsseldienst [Tang](https://github.com/latchset/tang) installieren (Debian, Ubuntu: `apt install tang`, dann `systemctl enable --now tangd.socket`), nur für den Server erreichbar machen und seine Schlüssel sichern (`/var/db/tang` oder `/var/lib/tang`). Werden sie gelöscht, hilft nur noch das Notfall-Passwort. Den Fingerabdruck zeigt dort `tang-show-keys <Port>`.
2. **Laufwerk verschlüsseln:** Auf dem Server `sudo apt install clevis clevis-luks`, den Namen des leeren Laufwerks mit `lsblk` nachsehen, dann
   `sudo scripts/laufwerk-anlegen.sh /dev/<Laufwerk> http://<zweiter Rechner>:<Port> <Fingerabdruck>`
   Dabei vergibst du ein Notfall-Passwort. Es gehört in den Passwortmanager.
3. **Datenordner vorbereiten,** ohne sudo: `scripts/einrichten.sh /srv/archiv`
4. `/srv/archiv/konfiguration/archiv.conf` prüfen (Port und Adresse). Vorlage: [archiv.conf.example](archiv.conf.example).
5. **Starten:** `sudo scripts/dienst.sh einrichten`. Nach jeder neuen Version noch einmal aufrufen.
6. Adresse im Browser öffnen und sofort das Verwalterkonto anlegen: Bis dahin kann das jeder, der die Adresse erreicht. Der Port ist nur auf dem Server selbst offen; vom eigenen Rechner aus geht es mit `ssh -L 8000:127.0.0.1:8000 <server>` und dann http://localhost:8000.

Von Hand anhalten und starten: `sudo systemctl stop steuerarchiv` und `sudo systemctl start steuerarchiv`. Anhalten schließt auch das Laufwerk zu, außer es wird noch benutzt, etwa von einem Terminal in diesem Ordner: Nachsehen mit `systemctl status steuerarchiv`.

### Nach einem Neustart

Der Startdienst holt sich die Hilfe des zweiten Rechners, schließt das Laufwerk auf und startet erst dann Paperless. Der zweite Rechner allein kann das Laufwerk nicht öffnen, der fertige Schlüssel geht nie über die Leitung.

Antwortet der zweite Rechner nicht, bleibt das Archiv zu und nichts wird geschrieben. Der Server selbst startet normal. Der Versuch wird jede Minute wiederholt. Wer nach 15 Minuten Bescheid bekommen möchte, legt ein ausführbares Programm unter `/etc/steuerarchiv/melden` ab: Es bekommt die Störung einmal als Satz übergeben, etwa für eine Mail. Den Grund zeigt auch `journalctl -u steuerarchiv`.

Ist der zweite Rechner verloren, geht es mit dem Notfall-Passwort: `sudo cryptsetup open "$(. /etc/steuerarchiv/laufwerk.conf; echo "$ARCHIV_LAUFWERK")" archiv`, dann `sudo systemctl start steuerarchiv`. Das gilt bis zum nächsten Anhalten oder Neustart. Damit es wieder von selbst geht, einen neuen zweiten Rechner anlernen (`<Laufwerk>` ist der Wert aus `/etc/steuerarchiv/laufwerk.conf`):

1. `sudo clevis luks list -d <Laufwerk>` zeigt die Nummer des alten Eintrags.
2. `sudo clevis luks bind -d <Laufwerk> tang '{"url":"http://<neuer Rechner>:<Port>","thp":"<Fingerabdruck>"}'` fragt nach dem Notfall-Passwort.
3. `sudo clevis luks unbind -d <Laufwerk> -s <alte Nummer>` entfernt den alten. Nach einem Diebstahl ist das wichtig, sonst hilft der alte Rechner weiter beim Aufschließen.

Zieht das Laufwerk auf einen neuen Server um, dort nicht neu verschlüsseln. Es genügen der leere, mit `sudo chattr +i /srv/archiv` gesperrte Ordner und die Datei `/etc/steuerarchiv/laufwerk.conf` mit zwei Zeilen, `ARCHIV_LAUFWERK=/dev/disk/by-uuid/<Kennung aus sudo cryptsetup luksUUID>` und `ARCHIV_DATEN=/srv/archiv`. Dann aufschließen, mit `sudo mount /dev/mapper/archiv /srv/archiv` einhängen und `sudo scripts/dienst.sh einrichten`.

Bricht das Verschlüsseln durch einen Stromausfall ab, hält das Skript das Laufwerk beim nächsten Mal für benutzt. Bei jedem anderen Abbruch räumt es selbst auf.

Die Verschlüsselung schützt das Laufwerk und Kopien davon, wenn der zweite Rechner nicht erreichbar ist. Sie schützt nicht vor jemandem, der in den laufenden Server eindringt.

### Nur ausprobieren

Mit erfundenen Belegen, ohne verschlüsseltes Laufwerk und ohne Startdienst:

`scripts/einrichten.sh --ohne-laufwerk <anderer Ordner>`, dann `docker compose --env-file <anderer Ordner>/konfiguration/archiv.conf up -d --wait`

Nimm nie den Ordner, in den später das Laufwerk eingehängt wird. Läuft schon ein Archiv, braucht die Probe einen anderen Port und einen eigenen Namen: `docker compose -p probe --env-file …`.

Was die Vorlage sicherstellt:

- Der Port ist nur auf dem Server selbst erreichbar (127.0.0.1).
- Dokumente, Datenbank, Suchindex und Zwischenbilder liegen im Datenordner. Ist das Laufwerk nicht eingehängt, startet nichts, und in den leeren Ordner kann niemand schreiben.
- Paperless kommt nicht ins Internet und kann dort auch keine Namen nachschlagen. KI-Funktion, externe Texterkennung und Mail-Abruf sind aus.
- Beim Anhalten wird ein Beleg, der gerade gelesen wird, noch fertig (bis zu fünf Minuten). Nach einem Stromausfall mitten im Einlesen fehlt er womöglich ohne Meldung: dann neu hochladen.
- Docker schreibt keine Protokolle, weil sie Dateinamen enthalten. Paperless führt eigene unter `daten/log`. Startet etwas nicht, zeigt `docker compose --env-file /srv/archiv/konfiguration/archiv.conf up` (ohne `-d`) bei eingehängtem Laufwerk die Meldungen, etwa während der Startdienst noch auf Paperless wartet (bis zu 20 Minuten). Danach `sudo systemctl restart steuerarchiv`.

Was sie nicht verhindert: Die Container erreichen Dienste des Servers, die dessen Firewall aus Docker-Netzen zulässt, oft den Webserver auf Port 80 und 443.

Selbst prüfen, jeweils mit einem Wegwerf-Archiv und erfundenen Belegen, je gut zwei Minuten: `tests/test_archiv.sh` (Suche und Abschottung), `tests/test_anhalten.sh` (kein Beleg geht beim Anhalten verloren), `tests/test_laufwerk.sh` (ohne Laufwerk startet nichts). `tests/test_dienst.sh anlegen`, `ausfall` und `docker` spielen Verschlüsselung und Startdienst durch; das verändert den Rechner und läuft nur auf einem Wegwerf-Rechner.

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
