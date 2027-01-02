# paperless-steuerarchiv

Deutsch · [English](README.en.md)

Privates Dokumentenarchiv für Haus und Steuer auf Basis von [Paperless-ngx](https://docs.paperless-ngx.com/), erreichbar nur über [Tailscale](https://tailscale.com/), mit verschlüsselter Sicherung und einem getrennten Zugang für Claude.

**Stand:** jung, aber benutzbar. Archiv, Sicherung, Ordnung, Import und die Konten für Claude laufen auf einem Server und sind mit erfundenen Belegen erprobt, auch das Zurückspielen und ein Neustart. Die Verbindung für Claude ist bisher nur mit einem nachgestellten GitHub geprüft, noch nicht aus dem Internet. Eine Jahresliste je Steuerjahr gibt es noch nicht.

## Einrichten

Voraussetzung: Linux-Server mit systemd, nftables, Docker ab Version 28 und aktuellem Docker Compose, angemeldet in deinem Tailscale-Netz, rund 7 GB Platz für die Programme und bis zu 4,4 GB Arbeitsspeicher (beim Einlesen von 50 Belegen auf einmal waren es rund 2,3 GB). Dazu ein leeres Laufwerk für die Daten (etwa ein Zusatzlaufwerk des Anbieters) und ein zweiter Rechner im eigenen Netz, der beim Aufschließen hilft.

Alle Befehle laufen im Projektordner: `git clone https://github.com/henemm/paperless-steuerarchiv.git && cd paperless-steuerarchiv`

1. **Zweiter Rechner:** Schlüsseldienst [Tang](https://github.com/latchset/tang) installieren (Debian, Ubuntu: `apt install tang`, dann `systemctl enable --now tangd.socket`), nur für den Server erreichbar machen und seine Schlüssel sichern (`/var/db/tang` oder `/var/lib/tang`). Werden sie gelöscht, hilft nur noch das Notfall-Passwort. Den Fingerabdruck zeigt dort `tang-show-keys <Port>`.
2. **Laufwerk verschlüsseln:** Auf dem Server `sudo apt install clevis clevis-luks`, den Namen des leeren Laufwerks mit `lsblk` nachsehen, dann
   `sudo scripts/laufwerk-anlegen.sh /dev/<Laufwerk> http://<zweiter Rechner>:<Port> <Fingerabdruck>`
   Dabei vergibst du ein Notfall-Passwort. Es gehört in den Passwortmanager.
3. **Datenordner vorbereiten,** ohne sudo: `scripts/einrichten.sh /srv/archiv`
4. `/srv/archiv/konfiguration/archiv.conf` anpassen: `ARCHIV_PORT` ist ein freier Port, `ARCHIV_URL` die spätere Adresse `https://<server>.<dein-netz>.ts.net:<Port>`. Den Namen zeigt `tailscale status --json | jq -r .Self.DNSName` (ohne den Punkt am Ende). Vorlage: [archiv.conf.example](archiv.conf.example).
5. **Starten:** `sudo scripts/dienst.sh einrichten`. Nach jeder neuen Version noch einmal aufrufen.
6. **Verwalterkonto anlegen,** bevor andere Geräte zugreifen können: `sudo docker exec -it steuerarchiv-webserver-1 createsuperuser`. Solange es kein Konto gibt, kann es jeder anlegen, der die Adresse erreicht. Es ist nur für die Wartung da; für den Alltag folgen die [Alltagskonten](#alltagskonto-und-zweiter-faktor).
7. **Freigeben** wie im nächsten Abschnitt. Bis dahin ist das Archiv nur auf dem Server selbst erreichbar.

Von Hand anhalten und starten: `sudo systemctl stop steuerarchiv` und `sudo systemctl start steuerarchiv`. Anhalten schließt auch das Laufwerk zu, außer es wird noch benutzt, etwa von einem Terminal in diesem Ordner: Nachsehen mit `systemctl status steuerarchiv`. Ein [geteiltes Laufwerk](#laufwerk-mit-anderen-diensten-teilen) bleibt immer offen.

### Für die eigenen Geräte freigeben

Das Archiv ist nur im eigenen Tailscale-Netz erreichbar, nie aus dem Internet.

1. In der Verwaltung von Tailscale unter „DNS“ MagicDNS und „HTTPS Certificates“ einschalten. Der Name des Servers steht danach in öffentlichen Zertifikatslisten, erreichbar wird er dadurch nicht.
2. Unter „Access controls“ festlegen, wer das Archiv öffnen darf. Das Beispiel erlaubt es nur dem Inhaber des Netzes:

   ```json
   "hosts":  { "archiv": "<Tailscale-Adresse des Servers>" },
   "grants": [ { "src": ["autogroup:owner"], "dst": ["archiv"], "ip": ["tcp:<Port>"] } ],
   "tests":  [ { "src": "<deine Anmeldung>",    "accept": ["archiv:<Port>"] },
               { "src": "<jemand anderes>", "deny":   ["archiv:<Port>"] } ]
   ```

   Regeln ergänzen sich: Solange eine andere alles erlaubt (`"src": ["*"], "dst": ["*"]`, so ist es bei neuen Netzen), schränkt diese nichts ein. Der zweite Test deckt das auf; für `<jemand anderes>` taugt ein anderes Konto oder, wenn du allein bist, ein Tag wie `tag:server`. Zum Inhaber zählen auch alle seine Geräte ohne Tag: Server, die das Archiv nicht öffnen sollen, brauchen deshalb einen. Vor dem Entfernen der allgemeinen Regel für alles andere, was du nutzt, eigene Regeln anlegen, auch für den eigenen Zugang zum Server.
3. Auf dem Server `sudo tailscale serve --bg --https=<Port> http://127.0.0.1:<Port>`, mit dem Port aus `archiv.conf`. Das übersteht Neustarts. Nie `tailscale funnel`: Das öffnet das Archiv für das ganze Internet. `tailscale serve status` muss „tailnet only“ zeigen.
4. Die Adresse aus `ARCHIV_URL` im Browser öffnen und anmelden.
5. **Von außen prüfen:** Aus einem fremden Netz, etwa über das Mobiltelefon und ohne Tailscale, `nmap -Pn -p- <öffentliche Adresse>` und für IPv6 `nmap -6 -Pn -p- <öffentliche IPv6-Adresse>`, einmal vor Schritt 3 und einmal danach. Es darf kein Port hinzugekommen sein.

Zurücknehmen: `sudo tailscale serve --https=<Port> off`.

### Nach einem Neustart

Der Startdienst holt sich die Hilfe des zweiten Rechners, schließt das Laufwerk auf und startet erst dann Paperless. Der zweite Rechner allein kann das Laufwerk nicht öffnen, der fertige Schlüssel geht nie über die Leitung.

Antwortet der zweite Rechner nicht, bleibt das Archiv zu und nichts wird geschrieben. Der Server selbst startet normal. Der Versuch wird jede Minute wiederholt. Wer nach 15 Minuten Bescheid bekommen möchte, legt ein ausführbares Programm unter `/etc/steuerarchiv/melden` ab: Es bekommt die Störung einmal als Satz übergeben, etwa für eine Mail. Den Grund zeigt auch `journalctl -u steuerarchiv`.

Ist der zweite Rechner verloren, geht es mit dem Notfall-Passwort (bei einem geteilten Laufwerk wie im nächsten Abschnitt): `sudo cryptsetup open "$(. /etc/steuerarchiv/laufwerk.conf; echo "$ARCHIV_LAUFWERK")" archiv`, dann `sudo systemctl start steuerarchiv`. Das gilt bis zum nächsten Anhalten oder Neustart. Damit es wieder von selbst geht, einen neuen zweiten Rechner anlernen (`<Laufwerk>` ist der Wert aus `/etc/steuerarchiv/laufwerk.conf`):

1. `sudo clevis luks list -d <Laufwerk>` zeigt die Nummer des alten Eintrags.
2. `sudo clevis luks bind -d <Laufwerk> tang '{"url":"http://<neuer Rechner>:<Port>","thp":"<Fingerabdruck>"}'` fragt nach dem Notfall-Passwort.
3. `sudo clevis luks unbind -d <Laufwerk> -s <alte Nummer>` entfernt den alten. Nach einem Diebstahl ist das wichtig, sonst hilft der alte Rechner weiter beim Aufschließen.

Zieht das Laufwerk auf einen neuen Server um, dort nicht neu verschlüsseln. Es genügen der leere, mit `sudo chattr +i /srv/archiv` gesperrte Ordner und die Datei `/etc/steuerarchiv/laufwerk.conf` mit zwei Zeilen, `ARCHIV_LAUFWERK=/dev/disk/by-uuid/<Kennung aus sudo cryptsetup luksUUID>` und `ARCHIV_DATEN=/srv/archiv`. Dann aufschließen, mit `sudo mount /dev/mapper/archiv /srv/archiv` einhängen und `sudo scripts/dienst.sh einrichten`.

Bricht das Verschlüsseln durch einen Stromausfall ab, hält das Skript das Laufwerk beim nächsten Mal für benutzt. Bei jedem anderen Abbruch räumt es selbst auf.

Die Verschlüsselung schützt das Laufwerk und Kopien davon, wenn der zweite Rechner nicht erreichbar ist. Sie schützt nicht vor jemandem, der in den laufenden Server eindringt.

### Laufwerk mit anderen Diensten teilen

Trägt das verschlüsselte Laufwerk mehrere Dienste, öffnet es einer davon oder ein eigener Dienst für alle. Das Archiv benutzt dann nur seinen Bereich, etwa ein logisches Laufwerk von LVM, und schließt das Laufwerk nie zu. Es ersetzt die Schritte 1 und 2 unter „Einrichten“:

1. **Bereich anlegen:** `sudo lvcreate -L <Größe> -n archiv <Gruppe>`, dann `sudo mkfs.ext4 -m 0 /dev/mapper/<Gruppe>-archiv`. Bindestriche in den Namen verdoppelt LVM, den genauen Namen zeigt `ls /dev/mapper`. Einen Bereich, der nicht auf einem verschlüsselten Laufwerk liegt, lehnt das Archiv ab.
2. **Einhängen:** `sudo mkdir -p /srv/archiv && sudo chattr +i /srv/archiv`, dann `sudo mount -o nodev,nosuid /dev/mapper/<Gruppe>-archiv /srv/archiv` und `sudo chown "$(id -un):" /srv/archiv && sudo chmod 700 /srv/archiv`. Der gesperrte leere Ordner verhindert, dass ohne den Bereich etwas unverschlüsselt geschrieben wird.
3. **Eintragen** in `/etc/steuerarchiv/laufwerk.conf`, den Ordner vorher mit `sudo mkdir -p /etc/steuerarchiv` anlegen:

   ```
   ARCHIV_LAUFWERK=/dev/disk/by-uuid/<Kennung aus sudo cryptsetup luksUUID>
   ARCHIV_DATEN=/srv/archiv
   ARCHIV_GERAET=/dev/mapper/<Gruppe>-archiv
   ARCHIV_OEFFNET_SELBST=nein
   ```

4. **Reihenfolge festlegen** in `/etc/systemd/system/steuerarchiv.service.d/laufwerk.conf`, auch diesen Ordner vorher mit `sudo mkdir -p` anlegen, danach `sudo systemctl daemon-reload`:

   ```
   [Unit]
   Wants=<Dienst, der das Laufwerk öffnet>.service
   After=<Dienst, der das Laufwerk öffnet>.service
   ```

Weiter geht es mit Schritt 3 unter „Einrichten“.

- **Anhalten** hängt nur den Bereich des Archivs aus. Das Laufwerk bleibt offen, die anderen Dienste laufen weiter. Umgekehrt stört es das Archiv nicht, wenn sie anhalten, solange das Laufwerk offen bleibt.
- **Noch nicht offen:** Das Archiv versucht es jede Minute neu und meldet sich nach 15 Minuten einmal, wie oben. Öffnen muss das Laufwerk der andere Dienst, auch er sollte es deshalb wiederholt versuchen.
- **Notfall-Passwort:** `sudo cryptsetup open <Laufwerk> <Name>` mit dem Namen, den der andere Dienst benutzt, bei LVM danach `sudo vgchange -ay <Gruppe>`, dann `sudo systemctl start steuerarchiv`.
- **Ändern:** Die beiden letzten Zeilen in `laufwerk.conf` nur bei angehaltenem Archiv ändern.
- **Zurückspielen:** Den leeren Bereich vorher wie in Schritt 2 einhängen, auf einem neuen Server auch die Schritte 3 und 4 erledigen.

## Am Telefon

Suchen, Ansehen und Hochladen am iPhone, ohne eigene App: [Anleitung](ANLEITUNG-TELEFON.md).

## Ordnen

`sudo scripts/ordnung.sh einrichten` legt im laufenden Archiv eine Ordnung für Haus und Steuer an:

- **Tags:** „Haus“ und „Steuer“ für den Bereich, beide zugleich sind möglich, etwa bei einer Handwerkerrechnung. „für Steuerberater“ und „erledigt“ vergibst du nur von Hand.
- **Dokumenttypen:** Rechnung, Vertrag, Bescheid, Bescheinigung, Steuererklärung, Wartungsprotokoll, Sonstiges.
- **Felder:** Steuerjahr, Steuerkategorie, Betrag, Lohnanteil, Zahlungsdatum, Zahlungsart, Frist, geprüft. Jeder neue Beleg bekommt sie leer und mit „geprüft: nein“. Auf Wunsch schlägt [Claude](#steuerfelder-neuer-belege) die Werte vor. Dazu „Hinweis an Claude“ und „Antwort von Claude“: [Was du Claude zu einem Beleg sagen willst](#hinweis-an-claude). „Person“ gibt es erst, wenn du [deinen Haushalt einträgst](#person).
- **Ansichten:** fertige Suchen. „Fristen – nächste 60 Tage“ zeigt Belege mit einer Frist bis in 60 Tagen, Überschrittenes noch 30 Tage lang, bis sie das Tag „erledigt“ tragen. „Eingang – bitte prüfen“ zeigt Neues. Dazu „Steuer 2026“, „Für den Steuerberater“, „Ohne Absender oder Art“, „Rückfragen von Claude“ und „Handwerker ohne Lohnanteil“. Jedes [Alltagskonto](#alltagskonto-und-zweiter-faktor) sieht die ersten beiden auf der Startseite und alle in der Seitenleiste. Was du dort ausblendest, bleibt ausgeblendet.

Das Steuerjahr in der Ansicht ist fest: Umgestellt wird es, wenn die Erklärung abgegeben ist, in der Oberfläche über den Filter der Ansicht.

Bereich und Dokumenttyp schlägt Paperless mit der Zeit selbst vor. Es lernt dabei nur aus deinen eingeordneten Belegen, auf dem Server und ohne KI-Dienst. Bis genug davon da sind, ordnest du von Hand ein oder überlässt es [Claude](#vermittler-zu-claude).

Ist es sich beim Absender nicht sicher genug, bleibt das Feld leer statt falsch. Öffnest du einen solchen Beleg im Eingang, steht der vermutete Absender als Vorschlag unter dem Feld, ein Klick übernimmt ihn. Liegt der Beleg nicht mehr im Eingang oder gibt es keinen Eingang, weil Claude nie eingerichtet war, holt der Knopf „Vorschlagen“ die Vorschläge. Was das Lernen vorschlägt, zeigt die Oberfläche auch, wenn Claude eingeschaltet oder gerade nicht erreichbar ist: Der Befehl oben stellt dafür jedes Alltags- und Verwalterkonto einmal auf beide Quellen, außer du hast dort nur das Lernen gewählt; ändern kannst du das in deinen Einstellungen. In einem Archiv, das schon länger läuft, und nach jedem neuen Verwalterkonto ruf ihn dafür noch einmal auf.

Die Steuerkategorien sind Sortierfächer und sagen nichts darüber, wie etwas steuerlich zu behandeln ist.

Alles lässt sich in der Oberfläche anpassen. Ein erneuter Aufruf ändert bis auf diese einmalige Umstellung nichts Vorhandenes, auch keine Auswahllisten. Er ergänzt aber, was dem Namen nach fehlt: Gelöschtes und Umbenanntes legt er wieder an.

## Belegdatum

Paperless nimmt als Belegdatum das erste gültige Datum im erkannten Text, auch bei Tabellen und Office-Dateien. Nur wenn dort keines steht, gilt bei diesen das Erstelldatum der Datei, sonst der Tag des Einlesens. Ein Datum in der Zukunft wird übergangen. Das Datum wird beim Einlesen festgelegt, deshalb beides **vor dem ersten Import** in `archiv.conf` regeln und mit `sudo systemctl reload steuerarchiv` übernehmen:

- **Ausgenommene Daten:** `ARCHIV_IGNORIERTE_DATEN`, etwa Geburtstage, die auf vielen Belegen über dem Rechnungsdatum stehen.
- **Datum im Dateinamen:** `ARCHIV_DATEINAME_DATUM=YMD`, nur wenn die meisten Namen ein Datum als JJJJ-MM-TT tragen. Ein Name mit `14.03.25` ergäbe dann das Jahr 2014. `scripts/datum.sh namen <Liste>` zählt die Schreibweisen einer Liste von Dateinamen, auch auf einem Mac, nennt keine Namen und sagt, ob das Einschalten passt. Die Liste liefert zum Beispiel `find <Ordner> -type f`.

Nach dem Import zeigt `scripts/datum.sh importtag`, bei wie vielen Belegen nur der Tag der Ankunft als Datum steht, und nennt ihre Nummern. Aus diesem Tag wird nie ein Steuerjahr. Trag dort das richtige Datum selbst ein.

## Importieren

`sudo scripts/importieren.sh <Ordner>` schickt alle Dateien eines Ordners samt Unterordnern als Kopie ins laufende Archiv. Die Originale werden nur gelesen, nie verändert, verschoben oder gelöscht. Einzelne Belege lassen sich auch einfach im Browser in die Oberfläche ziehen.

Liegen die Belege auf einem anderen Rechner, auch einem Mac, dort das Projekt klonen und das SSH-Ziel des Servers angeben: `scripts/importieren.sh --server <SSH-Ziel> <Ordner>`. Der Benutzer auf dem Server braucht Zugriff auf Docker, also root oder ein Mitglied der Gruppe `docker`. Die Kopien gehen durch die SSH-Verbindung direkt auf das verschlüsselte Laufwerk.

- **Abgleich-Ordner werden abgelehnt,** etwa aus iCloud, Syncthing, Dropbox oder Nextcloud: Darin können Dateien fehlen oder sich gerade ändern. Auf dem Mac gilt das immer auch für „Schreibtisch“ und „Dokumente“. Die Belege vorher in einen gewöhnlichen Ordner kopieren, zum Beispiel `~/Belege`.
- **Alles oder nichts bei der Übertragung:** Paperless beginnt erst, wenn jede Datei vollständig und mit richtiger Prüfsumme angekommen ist.
- **Ergebnis je Datei:** „eingelesen“, „schon vorhanden“ oder „gescheitert“ mit Grund. Gescheitert sind etwa defekte Dateien und Formate, die Paperless nicht kennt. Den Import kannst du beliebig oft wiederholen.
- **Gescannte Seiten** werden auch dann erkannt, wenn dasselbe PDF echten Text enthält, etwa eine Anlage hinter einem digitalen Anschreiben, ein ausgefülltes Formular oder ein signierter oder gegen Änderungen geschützter Beleg. Dafür bekommt jeder Beleg eine zweite, durchsuchbare Fassung, was zusätzlich Platz kostet. Das Original bleibt unverändert, eine Signatur ist nur dort gültig. Steht auf einer gescannten Seite schon etwas echter Text, etwa eine aufgedruckte Seitenzahl, wird ihr Bild nicht gelesen.
- **Doppelte** erkennt Paperless am Inhalt, nicht am Namen: Dieselbe Datei kommt kein zweites Mal ins Archiv, auch nicht, wenn sie dort im Papierkorb liegt. Ein neuer Scan desselben Papiers ist dagegen eine andere Datei.
- **Papierkorb** hält Gelöschtes 365 Tage. So lange gilt dieselbe Datei als vorhanden; brauchst du sie wieder, stelle sie dort wieder her.
- **Anmeldung im Browser** gilt 14 Tage, die App am Telefon betrifft das nicht. Einen Eingangsordner gibt es nicht: Belege, die man in den Ordner `eingang` im Datenordner legt, werden nicht gelesen.
- **Übersprungen** werden versteckte Dateien und Verweise auf andere Orte.

### Ordner vom Mac regelmäßig übernehmen

`scripts/uebernehmen.sh` überträgt auf einem Mac jede Stunde und nach jeder Anmeldung neue Dateien aus Ordnern, die du nennst, auch aus iCloud. Es geht nur in eine Richtung: Die Originale werden nur gelesen, und was du auf dem Mac löschst, bleibt im Archiv. Schläft der Mac oder ist er ausgeschaltet, holt er das beim Aufwachen oder nach der nächsten Anmeldung nach.

1. **Vorbereiten:** Auf dem Mac das Projekt klonen, nicht nach „Dokumente“ oder „Schreibtisch“. Die SSH-Verbindung zum Server muss ohne Eingabe klappen, für den Benutzer dort gilt dasselbe wie oben.
2. **Einstellungen** anlegen in `~/Library/Application Support/steuerarchiv/uebernahme.conf`:
   ```
   SERVER=<SSH-Ziel>
   ORDNER=~/Documents/Unterlagen 20[0-9][0-9]
   AUSLASSEN=<Begriff>
   ```
   `ORDNER` und `AUSLASSEN` darf es mehrfach geben. Beides ohne Anführungszeichen. Ein Muster aus `*` und Bereichen wie `[0-9]` gilt nur im letzten Teil des Pfads. Mit `20[0-9][0-9]` kommt ein neuer Jahresordner von selbst dazu. `AUSLASSEN` hält jede Datei zurück, in deren Pfad der Begriff vorkommt, Groß und Klein egal. Heißt der Container des Archivs anders als üblich oder soll es zuerst in ein Probe-Archiv gehen, kommt `CONTAINER=<Name>` dazu. Ohne diese Zeile gilt `steuerarchiv-webserver-1`. Läuft auf dem Server kein Container dieses Namens, bricht die Übernahme ab, bevor sie etwas liest.
3. **Liste ansehen:** `scripts/uebernehmen.sh liste` zeigt jede Datei, was mit ihr geschähe und in welches Archiv sie käme. Dabei wird nichts gelesen, geladen oder übertragen.
4. **Einschalten:** `scripts/uebernehmen.sh einrichten`. Der erste Lauf beginnt sofort. Dabei fragt macOS nach dem Zugriff auf „Dokumente“ und nach Mitteilungen, beides erlauben. Die Erlaubnis bekommt nur ein eigenes kleines Programm namens „Steuerarchiv“.

- **Nur in iCloud gespeicherte Dateien** lädt der Mac dafür nach. Gelingt das nicht, wird die Datei gemeldet und kommt beim nächsten Lauf.
- **Gerade erst geänderte Dateien** warten, bis sie zehn Minuten unverändert sind. So kommt nichts halb Gespeichertes ins Archiv.
- **Excel-Tabellen** (`.xlsx`) kommen mit allen Blättern an, auch ausgeblendeten, und sind darüber auffindbar. Im Text stehen die Ergebnisse, nicht die Formeln. Das Original bleibt unverändert abrufbar, zum Ansehen gibt es zusätzlich eine PDF-Fassung.
- **Andere Formate,** etwa von Word oder das ältere `.xls`, bleiben draußen und werden einmal gemeldet.
- **Geänderte Dateien** kommen als neuer Beleg dazu, die frühere Fassung bleibt im Archiv.
- **Geänderte Tabellen** werden eine neue Fassung desselben Dokuments. Die Suche kennt nur die neueste, die früheren bleiben am Dokument abrufbar. Eine Kopie als Vorlage, etwa fürs neue Jahr, wird ein eigenes Dokument, sobald sie sich vom Vorbild unterscheidet. Änderst du nach dem Kopieren zuerst das Vorbild, werden beide eigene Dokumente, und der gemeinsame alte Stand bleibt als eigener Beleg stehen. Auch eine umbenannte Tabelle setzt ihr Dokument fort, wenn zwischen Umbenennen und Ändern eine Übernahme lief; sonst wird sie ein eigenes. Stellst du genau einen früheren Stand wieder her, bleibt im Archiv die zuletzt übernommene Fassung die neueste, bis du wieder etwas änderst.
- **Probleme** zeigt der Mac als Mitteilung, dasselbe Problem höchstens einmal am Tag. Einzelheiten zu den letzten Läufen stehen in `~/Library/Logs/steuerarchiv-uebernahme.log`. Was das Archiv ablehnt, sendet der Mac nach einem Tag noch einmal, nach einer Änderung schon beim nächsten Lauf.
- **Ohne Verbindung zum Server** passiert nichts, der nächste Lauf holt es nach. Erst wenn drei Tage lang keiner durchkam, erscheint eine Mitteilung.
- **Ausbleiben bemerken:** Nach jedem Lauf ohne Probleme schreibt der Mac Zeitpunkt (Sekunden seit 1970) und Zahl der fremden Formate auf den Server nach `~/.local/state/steuerarchiv/uebernahme-ok-<Container>`, also üblicherweise `uebernahme-ok-steuerarchiv-webserver-1`. Richte dort eine Überwachung ein, die meldet, wenn der Zeitpunkt älter als drei Tage ist. Das fällt auch auf, wenn der Mac aus ist und selbst nichts mitteilen kann. Fehlt die Datei, gab es noch keinen Lauf ohne Probleme; dann sollte die Überwachung schweigen.
- **Einmal von Hand:** `scripts/uebernehmen.sh lauf`. **Beenden:** `scripts/uebernehmen.sh abschalten`.
- **Erst ausprobieren:** `scripts/uebernehmen.sh vorbereiten` statt `einrichten` legt dasselbe Programm an, das aber nicht von selbst läuft. Es überträgt nur, wenn du den angezeigten Befehl ausführst. Ein späteres `einrichten` schaltet den stündlichen Lauf dazu. Was schon übernommen ist, merkt sich der Mac je Archiv getrennt.

## Alltagskonto und zweiter Faktor

Für den Alltag bekommt jede Person ein eigenes Konto. Alle diese Konten sehen und ändern dasselbe; eigene, für die anderen unsichtbare Belege gibt es damit nicht.

1. **Verwalter umbenennen,** wer mag: angemeldet als Verwalter unter „Benutzer & Gruppen“ das eigene Konto in „admin“ umbenennen. Belege, Rechte, zweiter Faktor und die Zugänge für Claude bleiben, und der alte Name wird für ein Alltagskonto frei.
2. **Anlegen,** je Person einmal: `sudo scripts/konten.sh alltag <Name>`, etwa mit `anna`. Das Konto lädt hoch, sucht, ändert und löscht Belege samt Papierkorb, Tags, Feldern und gespeicherten Ansichten. Benutzer, Einstellungen, Arbeitsabläufe, Mail und Protokolle erreicht es nicht. Damit alle dasselbe sehen, haben Belege, Tags, Absender, Dokumenttypen, Speicherpfade und Ansichten ab dann keinen Besitzer, neue ebenso wie die, die bisher Verwalterkonten oder einem Alltagskonto gehörten. Das Verwalterkonto sieht und kann weiter alles. *Geklappt:* Der Befehl meldet „neu: anna“ und „Das Alltagskonto ist eingerichtet.“
3. **Kennwort setzen:** Das Konto hat zunächst keines. Als Verwalter unter „Benutzer & Gruppen“ das Konto bearbeiten. *Geklappt:* Die Anmeldung mit dem neuen Konto zeigt die vorhandenen Belege.
4. **Zweiter Faktor,** für jedes Konto: darin angemeldet oben rechts „Mein Profil“, dort die Zwei-Faktor-Authentifizierung mit einer Code-App oder dem Passwortmanager einrichten. Die zehn Wiederherstellungscodes in den Passwortmanager legen; sie werden nur dabei gezeigt. Sie gelten bei der Anmeldung im Browser; Apps wie die am Telefon verlangen den Code aus der Code-App. *Geklappt:* Beim nächsten Anmelden fragt die Seite nach dem Code.
5. **Geräte umstellen:** am Telefon neu mit dem eigenen Alltagskonto anmelden ([Anleitung](ANLEITUNG-TELEFON.md)). Danach als Verwalter unter „Mein Profil“ einen neuen API-Schlüssel erzeugen, damit der alte auf dem Telefon nicht mehr gilt. *Geklappt:* Am Telefon sind die Belege zu sehen, und die App mit dem alten Schlüssel käme nicht mehr hinein.

Wer früher das eine gemeinsame Konto „alltag“ eingerichtet hat, legt die Konten je Person ebenso an: Sie übernehmen alles, und „alltag“ kann danach auf inaktiv gesetzt werden, samt neuem API-Schlüssel für Geräte, die es benutzt haben.

Scheidet eine Person aus, genügt es, ihr Konto unter „Benutzer & Gruppen“ auf inaktiv zu setzen; die anderen Konten und die Belege bleiben, wie sie sind.

Der Code wird nur bei der Anmeldung verlangt. Schon angemeldete Geräte und Zugangsschlüssel, auch die für Claude, gelten weiter; bei einem verlorenen Gerät hilft deshalb [Telefon verloren](ANLEITUNG-TELEFON.md#telefon-verloren). Sind Code-App und Wiederherstellungscodes weg, schaltet der Verwalter den zweiten Faktor eines Kontos unter „Benutzer & Gruppen“ ab. Trifft es den Verwalter selbst, mit `createsuperuser` wie bei der Einrichtung ein zweites Verwalterkonto anlegen, damit abschalten und es danach löschen.

## Zugang für Claude

`sudo scripts/konten.sh einrichten` legt im laufenden Archiv zwei Konten an, die Claude über die Schnittstelle von Paperless benutzen kann:

- **„claude-lesen“** sucht und liest alle Belege samt Text, Vorschau, Notizen und Original. Es ändert nichts.
- **„claude-pflegen“** kann dazu Tags und Felder eines einzelnen Belegs setzen, nur „geprüft“ nicht: Das setzt und nimmt allein ein Mensch. Auch „Hinweis an Claude“ und „Antwort von Claude“ ändert es nicht. Dabei muss es immer alle Felder des Belegs mitsenden, weil Paperless fehlende löscht; sonst wird der Aufruf abgelehnt. Verweise auf andere Belege kann es nicht ändern. Der Änderungsverlauf des Belegs nennt dann dieses Konto.

Alles andere ist für beide gesperrt: hochladen, löschen, Papierkorb, Titel, Text, Datum, Besitzer und Rechte ändern, Seiten drehen oder entfernen, neue Fassungen, erneutes Verarbeiten, Sammelbearbeitung, Einstellungen, Anmeldung in der Oberfläche. Weil Paperless das nicht selbst trennt, läuft darin eine eigene Sperre mit einer festen Liste des Erlaubten ([sperre/apps.py](sperre/apps.py)). Andere Konten betrifft sie nicht.

- **Zugangsschlüssel erzeugen:** `sudo scripts/konten.sh schluessel lesen <neue Datei>`, ebenso mit `pflegen`. Der Schlüssel steht nur in dieser Datei, nie auf dem Bildschirm, und ersetzt den vorigen. Für die Verbindung im nächsten Abschnitt bleibt sie liegen, sonst nach dem Übertragen löschen.
- **Widerrufen:** `sudo scripts/konten.sh widerrufen lesen` oder `pflegen`. Das gilt sofort.
- **Neue Belege** gibt ein Arbeitsablauf („Neue Belege: für Claude sichtbar“) beiden Konten frei. Neue Tags, Dokumenttypen, Korrespondenten und Speicherpfade sieht Claude erst, wenn du `einrichten` noch einmal aufrufst. Das ändert an anderen Konten und vorhandenen Freigaben nichts.
- **Eigene Arbeitsabläufe:** Gibt es einen eingeschalteten, der auf geänderte Belege reagiert oder nach Zeitplan läuft und mehr tut als eine Mail zu senden, ist „pflegen“ so lange gesperrt. Sonst könnte ein gesetzter Tag etwa das Löschen auslösen.
- **Neue Version von Paperless:** Die Sperre gilt nur für die geprüfte Version, mit einer anderen startet Paperless nicht. Beim Wechsel `VERSION` in `sperre/apps.py` und das Abbild in `compose.yaml` zusammen ändern und erst ausliefern, wenn `tests/test_konten.sh` damit besteht.

## Claude verbinden

Claude kann das Archiv durchsuchen, Belege lesen und auf Wunsch Tags und Felder pflegen, in der App, im Browser und in Claude Code. Dazu laufen neben dem Archiv zwei Zugänge auf Basis von [mcp-server-paperless](https://github.com/gardenbaum/mcp-server-paperless) in fester Version 0.6.3 und davor eine Anmeldung über GitHub, die genau ein Konto zulässt. Ohne die Angaben unten bleibt alles davon aus.

**Vorher wissen:** Was Claude aus dem Archiv liest, geht an Anthropic. Und weil Claude aus dem Internet kommt, muss die Anmeldung dort erreichbar sein. Das Archiv selbst bleibt nur im eigenen Netz.

| | lesen | pflegen |
|---|---|---|
| Suchen, Belege und Angaben lesen, herunterladen | ja | ja |
| In den Kontoumsätzen suchen | ja | nein |
| Vorhandene Tags und Felder an Belegen ändern | nein | ja |
| Titel, Datum oder Text ändern, hochladen, Tags anlegen, Felder entfernen, löschen | nein | nein |

1. **Vorbereiten,** ohne sudo: `scripts/einrichten.sh /srv/archiv`, auch wenn das Archiv schon läuft. Das ergänzt nur, was fehlt.
2. **Schlüssel erzeugen,** nach „Zugang für Claude“: `sudo scripts/konten.sh schluessel lesen /srv/archiv/geheimnisse/archiv-lesen` und `sudo scripts/konten.sh schluessel pflegen /srv/archiv/geheimnisse/archiv-pflegen`. Diese beiden Dateien bleiben liegen.
3. **GitHub App anlegen** (GitHub, Settings, Developer settings), ohne Berechtigungen und ohne Webhook. Als „Callback URL“ gehören zwei Adressen hinein: `<Adresse>/lesen/auth/callback` und `<Adresse>/pflegen/auth/callback`. Das „Client secret“ kommt in die Datei `/srv/archiv/geheimnisse/github`, nur für dich lesbar (`install -m 600 /dev/null /srv/archiv/geheimnisse/github`, dann mit einem Editor einfügen).
4. **Eintragen** in `/srv/archiv/konfiguration/archiv.conf`: `ARCHIV_CLAUDE_URL` (die öffentliche Adresse), `ARCHIV_CLAUDE_PORT`, `ARCHIV_CLAUDE_KONTO` (die Nummer deines GitHub-Kontos) und `ARCHIV_CLAUDE_APP` (die „Client ID“). Fehlen die Zeilen, stehen sie samt Erklärung in [archiv.conf.example](archiv.conf.example).
5. **Einschalten:** `sudo scripts/dienst.sh einrichten`. Startet die Verbindung nicht, sagt der Befehl das, und das Archiv läuft trotzdem. Ob die Angaben zu GitHub stimmen, zeigt erst die erste Anmeldung.
6. **Nach außen freigeben** mit einem Webserver, der https spricht und an `http://127.0.0.1:<ARCHIV_CLAUDE_PORT>` weiterleitet, den Namen aus der Anfrage (`Host`) unverändert. Nötig sind nur der Pfad aus `ARCHIV_CLAUDE_URL` und, mit demselben Pfad dahinter, `/.well-known/oauth-authorization-server` und `/.well-known/oauth-protected-resource`. Die Zahl der Anfragen je Absender dort begrenzen. Nie den Port des Archivs freigeben.
7. **In Claude hinzufügen,** als eigenen Connector: `<Adresse>/lesen/mcp`. Den zweiten, `<Adresse>/pflegen/mcp`, erst, wenn du ihn brauchst. Lass Claude vor jeder Änderung fragen und bestätige sie einzeln.

- **Suchen:** Claude findet ein Wort auch in zusammengesetzten, „rinne“ also in „Dachrinne“, so wie das Suchfeld im Archiv. Dadurch kommen auch mehr unpassende Treffer. Der MCP-Server bietet das selbst noch nicht an, [claude/starten.py](claude/starten.py) ergänzt es beim Start, und nur für die geprüfte Version. Mit einer anderen starten die Zugänge nicht: `GEPRUEFT` dort erst anpassen, wenn `tests/test_zugang.sh` damit besteht.
- **Kontoumsätze:** Mit „lesen“ kannst du auch nach Zahlungen fragen, sobald die [Bank verbunden](#umsätze-von-der-bank) ist: nach Empfänger, Verwendungszweck, Zeitraum, Betrag oder dem Beleg dazu, etwa „Was ging dieses Jahr an die Stadtwerke?“. Das umfasst alle Umsätze, auch private und solche ohne Beleg. Was Claude davon liest, geht wie bei den Belegen an Anthropic.
  - **Was Claude sieht:** eine Kopie mit Tag, Betrag, Name, Verwendungszweck und zugeordnetem Beleg. Kontonummern sind durch „[Konto]“ ersetzt, soweit sie an Form oder Bestand zu erkennen sind. An die Bank und ihre Zugangswerte kommt Claude nicht.
  - **Wer es kann:** nur wer sich bei Claude mit dem eingetragenen GitHub-Konto anmeldet. Andere Konten im Archiv sehen die Umsätze nicht.
  - **Wie viel:** höchstens 50 Umsätze je Antwort, die neuesten zuerst. Mit vielen Fragen nacheinander ist trotzdem jeder Umsatz erreichbar. Anzahl und Summen rechnet das Programm immer über alle Treffer, Ein- und Ausgänge getrennt und mit und ohne Umbuchungen zwischen den eigenen Konten.
  - **Grenzen:** Vorgemerkte Umsätze fehlen. Der Beleg ist nach Regeln zugeordnet und von keinem Menschen bestätigt; er steht auch dann dabei, wenn du die Zahlung am Beleg zurückgenommen hast.
- **Anmelden:** Bestätige eine Anmeldung nur, wenn du sie gerade selbst in Claude gestartet hast. Sie gilt 30 Tage, danach fragt Claude neu.
- **Die Grenze zieht das Archiv:** Was ein Konto nicht darf, lehnt Paperless ab, auch wenn Claude es versucht. In Belegen kann Text stehen, der Claude zu etwas verleiten soll. Mit „lesen“ kann daraus keine Änderung werden.
- **Gleichzeitig ändern:** Ändert jemand denselben Beleg in derselben Sekunde im Browser, kann eine der beiden Änderungen verloren gehen.
- **Sofort sperren:** `sudo scripts/konten.sh widerrufen lesen` oder `pflegen`, oder der App in den Einstellungen deines GitHub-Kontos den Zugriff entziehen.
- **Schlüssel wechseln:** die alte Datei aus Schritt 2 löschen, neu erzeugen, dann `sudo scripts/dienst.sh einrichten`. Das ist auch nach dem Zurückspielen einer Sicherung nötig.
- **Abschalten:** `ARCHIV_CLAUDE_URL` leeren und `sudo scripts/dienst.sh einrichten`.

## Vermittler zu Claude

Ein kleiner Zusatz neben dem Archiv nimmt Fragen von Paperless entgegen und lässt sie das Programm Claude Code beantworten, über dein Claude-Abo statt über einen Schlüssel mit Abrechnung je Anfrage. Claude bekommt dabei nur den Text der Frage, keine Werkzeuge und keinen Zugriff auf das Archiv. Paperless selbst bleibt ohne Internet. Damit ordnet Claude neue Belege ein:

- **Zuerst die Regeln:** Paperless trägt ein, was seine Zuordnungsregeln und das eingebaute Lernen wissen. Einen unsicheren Absender lässt es leer.
- **Dann Claude:** Es liest den Beleg, ohne diese Werte zu kennen, und ergänzt Titel und Datum. Weicht seine Lesart ab, prüft ein zweiter Durchgang beides am Beleg, und dessen Ergebnis gilt. Ändern sich dabei Absender, Art oder Schlagwörter, steht das als Notiz am Beleg, zum Beispiel „Claude: Geändert: Art „Bescheid“ statt „Rechnung“.“ Titel und Datum setzt Claude ohne Notiz, die alten Werte stehen im Verlauf des Belegs.
- **Eingang:** Jeder neue Beleg trägt das Schlagwort „Eingang“. Es fällt weg, wenn der erste Durchgang das Ergebnis bestätigt; erst dann lernt Paperless aus dem Beleg. Was im Eingang bleibt, ist unsicher, der Grund steht in der Notiz. Ordne es selbst ein und nimm das Schlagwort weg.
- **Grenzen:** Neu anlegen kann Claude nur Absender. „geprüft“ und „für Steuerberater“ setzt es beim Einordnen nie. Das Konto „pflegen“ aus „Zugang für Claude“ kann „für Steuerberater“ nach wie vor setzen, „geprüft“ nicht. Was du beim Hochladen gewählt oder inzwischen selbst geändert oder geleert hast, bleibt.
- **Ausfall:** Ist Claude nicht erreichbar, liegt der Beleg trotzdem im Archiv, und die Aufgabe steht in Paperless als gescheitert. Alle 15 Minuten holt Paperless nach, was noch offen ist: jeden Beleg im Eingang ohne eine Notiz, die mit „Claude:“ beginnt. Das übersteht auch einen Absturz. Soll Claude einen Beleg noch einmal lesen, lösche diese Notiz und setze „Eingang“, falls es fehlt.

**Vorher wissen:** Der Text jedes neuen Belegs geht an Anthropic, dazu die Namen deiner Absender, Dokumenttypen, Bereiche und Steuerkategorien. Nutzt du [„Person“](#person), gehen auch die Namen aus deiner Haushaltsdatei mit. Öffnest du einen Beleg, der noch im Eingang liegt, holt die Oberfläche von selbst noch einmal Vorschläge, auch dann nur mit dem Text dieses Belegs. Fragen an das ganze Archiv („Chat“) beantwortet Paperless damit nicht. Der Vermittler läuft nur auf Servern mit x86-64 und braucht bis zu 768 MB Arbeitsspeicher.

1. **Bei Claude anmelden:** Auf dem Server, mit installiertem Claude Code, `scripts/ki_anmelden.py --aussen https://<Adresse des Archivs>/claude-anmelden/` starten und die genannte Seite öffnen, das geht auch am Handy. Die Seite lauscht nur auf dem Server selbst; damit sie bei dir ankommt, muss der Webserver vor dem Archiv diesen Pfad an `http://127.0.0.1:8790/` weiterreichen, mit derselben Zugangssperre wie das Archiv und ohne den Pfad zu protokollieren. Prüfe das von einem anderen Gerät aus: Ein Aufruf auf dem Server selbst gelingt auch dann, wenn sonst niemand durchkommt. Die Seite führt zur Zustimmung bei Claude und nimmt den Code entgegen, der danach erscheint. Der Schlüssel wird erprobt und liegt dann in `/srv/archiv/geheimnisse/ki`, nur für dich lesbar. Er gilt ein Jahr; danach denselben Befehl noch einmal, sonst ist nichts zu tun.
2. **Eintragen** in `/srv/archiv/konfiguration/archiv.conf`: `ARCHIV_KI_MODELL`, am besten `sonnet`. In der Messung mit erfundenen Belegen trug `haiku` einzelne falsche Steuerwerte ein, `sonnet` keinen: Was es nicht sicher las, blieb leer. Fehlt die Zeile, steht sie samt Erklärung in [archiv.conf.example](archiv.conf.example).
3. **Einschalten:** `sudo scripts/dienst.sh einrichten`. Startet der Vermittler nicht, sagt der Befehl das, und das Archiv läuft trotzdem.
4. **Eingang und Ablauf anlegen:** `sudo scripts/ordnung.sh einrichten`. Belege, die schon im Archiv sind, bleiben, wie sie sind.

**Abschalten:** `ARCHIV_KI_MODELL` leeren und `sudo scripts/dienst.sh einrichten`. Neue Belege tragen dann weiter „Eingang“, und Paperless lernt erst aus ihnen, wenn du es nach dem Einordnen wegnimmst. Willst du das nicht, ordne zuerst alles im Eingang ein und lösche danach das Schlagwort. Löschst du es früher, lernt Paperless auch aus dem, was noch unsicher war. Schaltest du wieder ein, liest Claude auch alles, was dann noch ungelesen im Eingang liegt. Was es nicht lesen soll, nimm vorher aus dem Eingang.

### Verbrauch

Der Vermittler hält je Anfrage eine Zeile fest: Zeit, Modell, Zweck (erster Durchgang, Prüfung, Steuerfelder, Hinweis, Vorschläge), Eingabe, aus dem Zwischenspeicher gelesene Eingabe und Ausgabe in Tokens, Dauer und ob sie gelungen ist. Nennt Claude bei einer gescheiterten Anfrage keinen Verbrauch, steht dort „unbekannt“ statt null. Inhalte, Titel, Absender oder Schlüssel stehen nie darin. Zusammengefasst je Tag und je Monat, mit Durchschnitt je Anfrage:

```
scripts/verbrauch.py            # oder: scripts/verbrauch.py <Datenordner> --tage 31
```

Das Protokoll liegt in `/srv/archiv/verbrauch`, also auf dem verschlüsselten Laufwerk, und ist nur für den Besitzer des Archivs lesbar. Einzelne Zeilen bleiben für den laufenden und die drei Monate davor, ältere Monate nur als Summen. Die Sicherung nimmt das Protokoll nicht mit: Nach einem Zurückspielen beginnt es neu. Lässt sich nicht schreiben, wird die Anfrage trotzdem beantwortet. Erfasst wird nur, was über den Vermittler läuft: Gespräche in der Claude-App über „lesen“ und „pflegen“ zählt die App selbst, Regeln verbrauchen nichts.

### Steuerfelder neuer Belege

Nach dem Einordnen liest Claude den Beleg ein zweites Mal und füllt die Felder für die Steuer. Feste Regeln suchen vorher Beträge, Tage und Kategorie im Text. Claude bekommt ihre Werte dazu, prüft sie und ergänzt, was fehlt. Bei der Steuerkategorie gelten eindeutige Regeln (etwa „Zuwendungsbestätigung“), dann deine Zuordnungsliste, dann Claude. Zuletzt zählen allgemeine Wörter wie „Garten“ oder „Wartung“, und nur, wenn der Beleg schon das Schlagwort „Steuer“ trägt.

- **Betrag:** Gesamtbetrag brutto, ohne Skonto.
- **Lohnanteil:** zuerst der, den der Beleg selbst nennt. Nennt er ihn nur netto und dazu einen eindeutigen Steuersatz, rechnen die Regeln den Bruttowert aus. Nennt die Rechnung eines Handwerkers oder einer Haushaltshilfe keinen, zählen ihre Positionen für Arbeit und Fahrt mit dem Steuersatz der Rechnung: Besteht sie nur daraus, ist es der ganze Betrag, sonst bleiben Material und Arbeit in der Werkstatt draußen. Das gilt nur, wenn die Positionen genau die Summe der Rechnung ergeben und jede klar zuzuordnen ist. Steckt Material mit in einer Arbeitszeile, bleibt das Feld leer. Geschätzt wird nie. Mehrere Rechnungen in einem Beleg, Abschlagsrechnungen, Übersichten und Angebote ergeben keinen Lohnanteil. Hier gelten die Regeln vor Claude: Claude liest nur nach, was sie nicht finden, und ein Lohnanteil von Claude zählt nur, wenn er so im Beleg steht und dort als brutto oder netto bezeichnet ist. Widersprechen sich beide, bleibt das Feld leer. Eine Notiz nennt die gezählten Positionen und wie gerechnet wurde oder bei Handwerkern und Haushaltshilfen den Grund, warum das Feld leer blieb.
- **Zahlungsdatum:** nur ein Tag, den der Beleg als Zahlung oder Abbuchung nennt, nie das Rechnungsdatum.
- **Frist:** der späteste als Datum genannte Tag für eine Kündigung, einen Einspruch oder eine Abgabe. Ein Zahlungsziel ist keine Frist, es steht weiter im Text des Belegs.
- **Steuerjahr:** Jahr der Zahlung, sonst das Jahr, um das es im Beleg geht, sonst das der Ausstellung. Ohne erkennbares Datum bleibt es leer.
- **Steuerkategorie:** Findet eine eindeutige Regel oder die Liste eine, bekommt der Beleg auch das Schlagwort „Steuer“, falls es fehlt. Das gilt nicht, wenn du seine Schlagwörter selbst geändert hast. Ohne „Steuer“ bleiben Steuerjahr und Steuerkategorie leer. „Sonstiges oder unklar“ trägt Claude nicht ein, das steht nur in der Notiz.

**Zuordnungsliste:** Manches sagt der Beleg selbst nicht, etwa dass du ein Programm für die Arbeit nutzt. Das schreibst du in `/srv/archiv/konfiguration/steuerfach/zuordnung.json`. Sie gilt ab dem nächsten Beleg ohne Neustart und ist in der Sicherung enthalten. Ein Eintrag nennt Absender, Dokumenttyp und Steuerkategorie genau so, wie sie im Archiv heißen. Mit `produkte` gilt er nur, wenn einer dieser Texte auf dem Beleg steht:

```json
[
  {"absender": "Musterverein", "art": "Rechnung", "fach": "Kinder"},
  {"absender": "Musterladen", "art": "Rechnung", "fach": "Arbeit", "produkte": ["Musterprogramm Plus"]}
]
```

Ohne Datei gelten nur Regeln und Claude. Widersprechen sich zwei passende Einträge, zählt keiner. Ist die Datei fehlerhaft, liest Claude trotzdem weiter, und die Notiz am Beleg sagt es.

**Vorhandene Belege nachtragen:** Neue Regeln und Einträge in der Liste gelten von selbst nur für neue Belege. Für die alten gibt es einen eigenen Lauf, ohne Claude. Der erste Befehl zeigt je Belegnummer, was sich ändern würde, der zweite trägt es ein:

```bash
sudo scripts/steuerfach.sh zeigen
sudo scripts/steuerfach.sh eintragen
```

Sichere vorher, rückgängig geht es nur von Hand oder aus der Sicherung. Eingetragen werden die Steuerkategorie, auch anstelle einer von Claude, das Schlagwort „Steuer“ und ein leeres Steuerjahr. Das Steuerjahr bleibt leer, wenn Claude es offen gelassen hat oder der Beleg kein eigenes Datum trägt. Der alte Wert steht danach als Notiz am Beleg: „Steuerfach nachgetragen: …“. Geprüfte Belege, von dir geänderte oder geleerte Felder und selbst gewählte Schlagwörter bleiben. Ein allgemeines Wort füllt nur ein leeres oder unklares Fach an Belegen mit „Steuer“. Passt nichts, bleibt der Beleg, wie er ist. Ist die Liste fehlerhaft, ändert der Lauf nichts.

**Zahlungsziele aus „Frist“ nehmen:** Frühere Fassungen trugen dort auch Zahlungsziele ein. Dieser Lauf nimmt sie ohne Claude heraus, `zeigen` nennt vorher nur die Belegnummern und Tage:

```bash
sudo scripts/fristen.sh zeigen
sudo scripts/fristen.sh entfernen
```

Sichere auch hier vorher. Der Tag steht danach als Notiz am Beleg: „Frist entfernt: 15.09.2025 ist ein Zahlungsziel.“ Geprüfte Belege, von dir eingetragene Fristen und alles, was nicht eindeutig ein Zahlungsziel ist, bleiben. Hast du einen übrigen Beleg angesehen und es ist doch eines, nenne seine Nummer: `sudo scripts/fristen.sh entfernen 12 34`. Die Ansicht „Fristen – nächste 60 Tage“ stellt `sudo scripts/ordnung.sh einrichten` um, wenn du ihre Bedingung für „Frist“ nicht selbst geändert hast.

Alles sind Vorschläge, bis du „geprüft“ setzt. Was Claude nicht sicher liest, bleibt leer. Das und jede Abweichung von den Regeln steht als Notiz am Beleg, zum Beispiel „Claude, Steuerfelder: Betrag 1.143,00 €, die Regeln lesen 1.000,00 €; Frist offen, unsicher gelesen: 28.03.2025.“ Was du selbst eingetragen hast, bleibt; liest Claude dort etwas anderes, nennt es die Notiz. An einem Beleg, den du schon auf „geprüft“ gesetzt hast, ändert Claude nichts mehr und schreibt nur die Notiz. Ist Claude nicht erreichbar, wartet zuerst das Einordnen, bis es wieder geht. Fällt Claude erst danach aus, holt das Archiv die Felder nach, auch nach einem Neustart. Nimmst du einen Beleg während eines Ausfalls selbst aus dem Eingang, bevor Claude ihn eingeordnet hat, bleiben seine Steuerfelder leer. Meldet Claude sieben Tage nach dem Einordnen immer noch Fehler, steht am Beleg, dass die Felder nicht gelesen wurden. Jeder gelesene Beleg trägt eine Notiz „Claude, Steuerfelder: …“, notfalls „gelesen, nichts Auffälliges“. Löschst du sie, liest Claude die Felder noch einmal.

### Person

Das Feld „Person“ sagt, wem im Haushalt ein Beleg gehört, oder „gemeinsam“. Wer dazugehört, schreibst du in `/srv/archiv/konfiguration/steuerfach/personen.json`, die Datei ist in der Sicherung enthalten:

```json
{
  "personen": [
    {"person": "Tom", "namen": ["Tom Beispiel", "T. Beispiel"]},
    {"person": "Erika", "namen": ["Erika Beispiel"]},
    {"person": "gemeinsam", "namen": ["Familie Beispiel", "Eheleute Beispiel"]}
  ],
  "zuordnung": [
    {"absender": "Musterwerke", "person": "gemeinsam"},
    {"absender": "Musterverein", "art": "Rechnung", "person": "Erika"}
  ]
}
```

Nenne unter `namen` jede Schreibweise, Vorname zuerst und ohne Komma; „Beispiel, Tom“ und „Tom und Erika Beispiel“ erkennt das Archiv daraus selbst. Steht auf einem Beleg jemand, der einem von euch nur ähnelt, etwa mit weiterem Vornamen oder Doppelnamen, finden die Regeln niemanden; einen akademischen Titel schreibst du deshalb dazu („Dr. Erika Beispiel“). Ebenso, wenn der Brief an dich geht, aber ein Kind, einen Patienten oder eine versicherte Person nennt, die nicht in der Datei steht. Dann gilt nur, was Claude sicher liest. Ein Eintrag unter `zuordnung` nennt Absender (`absender`), Dokumenttyp (`art`) oder Steuerkategorie (`fach`), einzeln oder zusammen. Der genaueste gilt, einer mit Absender immer vor einem ohne; widersprechen sich zwei gleich genaue, zählt keiner. Danach legt `sudo scripts/ordnung.sh einrichten` das Feld an, leer auch an vorhandenen Belegen. Ohne Datei gibt es das Feld nicht. Kommt später jemand dazu, ergänze die Auswahl des Felds auch in Paperless; bis dahin bleibt „Person“ an seinen Belegen leer, und die Notiz sagt es.

An neuen Belegen mit dem Schlagwort „Steuer“ füllt sich das Feld so:

1. **Zuordnung:** Passt ein Eintrag unter `zuordnung`, gilt er. Liest Claude jemand anderen, nennt es die Notiz.
2. **Regeln und Claude:** Sonst suchen feste Regeln die Namen im Beleg, und Claude liest ihn für sich, ohne deren Ergebnis zu kennen. Kommen beide auf dieselbe Person, steht sie im Feld. Lesen sie Verschiedenes, bleibt es leer, und die Notiz nennt beides.
3. **Nur Claude:** Finden die Regeln niemanden, gilt, was Claude sicher liest.

Findet sich niemand, steht „Person unklar“ in der Notiz. Was du selbst gewählt oder geleert hast, bleibt, ebenso ein Beleg mit „geprüft: ja“. Ist die Datei fehlerhaft, bleibt „Person“ leer, und die Notiz sagt es; die anderen Felder füllt Claude trotzdem. An Anthropic gehen dabei mit jedem neuen Beleg alle, die im Feld „Person“ zur Wahl stehen, mit ihren Schreibweisen aus der Datei. Die Einträge unter `zuordnung` gehen nicht mit.

**Vorhandene Belege nachtragen:** Für Belege mit Steuerkategorie, die schon im Archiv liegen, gibt es einen eigenen Lauf. Es gilt dieselbe Reihenfolge wie bei neuen. `zeigen` zählt, was die Zuordnung entscheidet und wie viele Belege Claude lesen müsste, und fragt Claude dabei nicht. Trag danach zuerst einige wenige ein, nenne dazu ihre Nummern, und dann alle:

```bash
sudo scripts/personen.sh zeigen
sudo scripts/personen.sh eintragen 12 34
sudo scripts/personen.sh eintragen
```

Sichere vorher, rückgängig geht es nur von Hand oder aus der Sicherung. Der Text jedes Belegs, den die Zuordnung nicht entscheidet, geht dafür noch einmal an Anthropic, und jeder braucht etwa so lange wie ein neuer; neue Belege warten in der Zeit mit. Andere Felder ändern sich nicht. Das Ergebnis steht als Notiz am Beleg, etwa „Nachtrag: Person Tom.“ oder „Nachtrag: Person offen, gelesen: Erika, die Regeln lesen Tom.“ Geprüfte Belege und was du selbst gewählt oder geleert hast, bleiben. Ist Claude dreimal hintereinander nicht erreichbar, hält der Lauf an, und der nächste Aufruf macht dort weiter; hält er immer wieder an derselben Stelle, nenne die Nummern der Belege dahinter. Abbrechen kannst du jederzeit. Was schon gelesen und offen ist, liest Claude nur noch einmal, wenn du die Nummer nennst. Fehlt die Datei, ist sie fehlerhaft oder fehlt jemand daraus in der Auswahl des Felds, ändert der Lauf nichts. Die Ausgabe nennt nur Belegnummern, keine Namen.

**Lohnanteil nachtragen:** Für Rechnungen im Fach „Handwerker und Haushaltshilfe“, die schon im Archiv liegen, gibt es einen eigenen Lauf mit denselben Regeln wie bei neuen. `zeigen` zählt, bei wie vielen die Regeln einen Lohnanteil finden und warum bei den anderen nicht, und fragt Claude dabei nicht. Trag danach zuerst einige wenige ein, nenne dazu ihre Nummern, und dann alle:

```bash
sudo scripts/lohnanteil.sh zeigen
sudo scripts/lohnanteil.sh eintragen 12 34
sudo scripts/lohnanteil.sh eintragen
```

Sichere vorher. Der Text jedes dieser Belege geht dafür noch einmal an Anthropic. Gefüllt wird nur ein leerer Lohnanteil, andere Felder ändern sich nicht. Geprüfte Belege und was du selbst oder Claude nach deinem Hinweis geleert hat, bleiben. Das Ergebnis steht als Notiz am Beleg, etwa „Nachtrag: Lohnanteil 238,00 € gerechnet aus 200,00 € netto und 19 % Mehrwertsteuer.“, „Nachtrag: Lohnanteil 178,50 € ist der ganze Rechnungsbetrag, nur Arbeit und Fahrt: Arbeitszeit 120,00 € netto, Anfahrt 30,00 € netto.“ oder „Nachtrag: Lohnanteil offen, kein Lohnanteil genannt.“ Was leer blieb, zeigt die Ansicht „Handwerker ohne Lohnanteil“. Ist Claude dreimal hintereinander nicht erreichbar, hält der Lauf an, und der nächste Aufruf macht dort weiter; hält er immer wieder an derselben Stelle, nenne die Nummern der Belege dahinter. Die Ausgabe nennt nur Belegnummern, keine Beträge.

`sudo scripts/lohnanteil.sh zuruecknehmen` leert alles wieder, was der Lauf gefüllt hat, und löscht seine Notizen; mit Nummern dahinter nur an diesen Belegen. Was du seither geändert oder geprüft hast, bleibt. Zurückgenommenes trägt der Lauf nur wieder ein, wenn du die Nummer nennst.

Steht an einer Übersicht oder an einem Beleg mit mehreren Rechnungen ein Lohnanteil, zählt er womöglich doppelt. `sudo scripts/lohnanteil.sh leeren 12` leert ihn, nur mit Nummern, und die Notiz nennt den alten Wert: „Nachtrag: Lohnanteil geleert, vorher 1.300,50 €: mehrere Rechnungen in einem Beleg.“ Einzelne Rechnungen, Geprüftes und von Hand Eingetragenes bleiben. `zuruecknehmen` trägt den alten Wert wieder ein.

### Hinweis an Claude

Liegt ein Beleg falsch oder weißt du etwas, das nicht auf ihm steht, schreibst du es in eigenen Worten in das Feld „Hinweis an Claude“, im Browser oder in der App am Telefon. Zum Beispiel: „Das war die Reparatur in der vermieteten Wohnung“. Nach dem Speichern liest Claude den Beleg mit deinem Hinweis, trägt die Werte ein und schreibt in das Feld „Antwort von Claude“, was es geändert hat, was vorher da stand und warum. Das dauert meist unter einer Minute.

- **Was Claude ändern kann:** Titel, Datum, Absender, Art, Schlagwörter außer „für Steuerberater“ und die Felder für die Steuer. Dein Hinweis geht dabei vor Regeln und Zuordnungsliste. Löschen und „geprüft“ setzen kann Claude nicht.
- **Was bleibt:** Ein Beleg mit „geprüft: ja“ bleibt ganz, wie er ist, das sagt die Antwort dann. Was du selbst eingetragen hast oder beim Hochladen an Titel, Datum, Absender, Art und Schlagwörtern gewählt hast, bleibt ebenfalls. Die Antwort nennt, was nach dem Hinweis dort stünde.
- **Rückfragen:** Ist ein Hinweis nicht eindeutig, ändert Claude nichts und fragt in der Antwort nach. Solche Belege zeigt die Ansicht „Rückfragen von Claude“. Ergänze den Hinweis, dann macht Claude weiter. Leerst du ihn, verschwindet die Rückfrage.
- **Einmal je Hinweis:** Derselbe Hinweis wirkt nur einmal. Änderst du ihn, liest Claude den Beleg noch einmal.
- **Wer Hinweise geben darf:** nur Menschen mit einem Alltagskonto oder dem Verwalterkonto. Was Claude über „lesen“ oder „pflegen“ schreibt, zählt nicht.
- **Ausfall:** Ist Claude nicht erreichbar, holt Paperless den Hinweis innerhalb von 15 Minuten nach, sobald es wieder geht. Wird ein Beleg noch eingeordnet, wartet der Hinweis so lange.

An Anthropic gehen dabei der Hinweis, die letzte Antwort, der Text des Belegs, seine eingetragenen Werte und die Namen deiner Absender, Dokumenttypen, Schlagwörter und Steuerkategorien, dazu die Auswahl im Feld „Person“, falls es sie gibt. Notizen gehen nicht mit. Schreib dort hinein, was Claude nicht lesen soll.

## Umsätze von der Bank

Ein weiterer Zusatz holt jeden Morgen die Umsätze deiner Konten, nur lesend, über den Dienst [Enable Banking](https://enablebanking.com/). Er liegt neben dem Archiv und hat keinen Weg dorthin. Überweisungen kann er nicht auslösen, den Kontostand fragt er nicht ab. Jeder gebuchte Umsatz wird einmal abgelegt, in `/srv/archiv/bank`, und bleibt dort, auch wenn du die Verbindung trennst.

**Vorher wissen:** Die Umsätze laufen über den Anbieter, dem du bei deiner Bank den Zugriff erlaubst. Die Zustimmung gilt je nach Bank bis zu 180 Tage, danach bestätigst du neu. Umsätze, die älter als etwa 90 Tage sind, geben viele Banken nur kurz nach der Bestätigung heraus; deshalb holt der Zusatz dann sofort alles, was er bekommt. Den ältesten Tag zeigt die Seite. Fehlt etwas, hilft eine neue Bestätigung.

1. **Schlüssel anlegen,** ohne sudo: `scripts/bank.sh schluessel`. Der Schlüssel bleibt auf dem verschlüsselten Laufwerk. Das Zertifikat dazu, `/srv/archiv/konfiguration/bank-zertifikat.pem`, ist nicht geheim und wird gleich hochgeladen.
2. **Anwendung anmelden:** Bei Enable Banking ein Konto anlegen und eine Anwendung für „Production“ registrieren, mit dem Zertifikat aus Schritt 1 und der Rückkehradresse `<Adresse der Seite>/rueckkehr`. Die Adresse der Seite legst du selbst fest, etwa `https://<server>.<dein-netz>.ts.net:<Port>`; aus dem Internet muss sie nicht erreichbar sein. Danach dort jedes gewünschte Konto verknüpfen („Activate by linking accounts“). Nicht verknüpfte fehlen später.
3. **Eintragen** in `/srv/archiv/konfiguration/archiv.conf`: `ARCHIV_BANK_URL` (die Adresse der Seite, ohne Schrägstrich am Ende), `ARCHIV_BANK_APP` (die „Application ID“), `ARCHIV_BANK_NAME` (die Bank, genau wie bei Enable Banking geschrieben) und `ARCHIV_BANK_LAND`. Fehlen die Zeilen, stehen sie samt Erklärung in [archiv.conf.example](archiv.conf.example).
4. **Einschalten:** `sudo scripts/dienst.sh einrichten`. Startet die Bankverbindung nicht, sagt der Befehl das, und das Archiv läuft trotzdem.
5. **Seite freigeben,** wie unter „Für die eigenen Geräte freigeben“, mit eigenem Port: `sudo tailscale serve --bg --https=<Port> http://127.0.0.1:<ARCHIV_BANK_PORT>`. Die Seite hat keine eigene Anmeldung: Wer sie öffnen kann, kann die Verbindung trennen. Gib den Port deshalb in den „Access controls“ nur dir frei und nie über `tailscale funnel`. Ein anderer Webserver davor muss den Namen aus der Anfrage (`Host`) unverändert weiterreichen, gut 200 Sekunden auf eine Antwort warten und darf den Pfad nicht protokollieren.
6. **Verbinden:** Die Seite öffnen, „Mit der Bank verbinden“ und bei der Bank bestätigen. Zustimmung erneuern und Verbindung trennen geht ebenfalls dort. Umsätze zeigt die Seite nie.

- **Meldungen** bekommt `/etc/steuerarchiv/melden`, jede einmal: 14 Tage vor dem Ende der Zustimmung, sofort, wenn sie beendet ist, und bei einer anderen Störung am dritten Tag. Scheitert nur das Eintragen der Zahlungen, kommt dafür am dritten Tag eine eigene. Den Grund nennt `journalctl -u steuerarchiv-bank`.
- **Überwachen:** Solange eine Bank verbunden ist, steht in `/var/lib/steuerarchiv/bank-ok` der Zeitpunkt des letzten vollständigen Abrufs in Sekunden seit 1970. Ohne Verbindung fehlt die Datei. Den Stand jetzt nennt `sudo docker exec steuerarchiv-bank-1 python /app/bank.py stand`, ohne den Anbieter zu fragen: `GETRENNT`, `VERBUNDEN` oder `BEENDET` und das Ende der Zustimmung, ebenfalls in Sekunden.
- **Sofort abrufen:** `sudo systemctl start steuerarchiv-bank`. Viele Banken erlauben nur wenige Abrufe am Tag.
- **Abgleich messen:** `sudo scripts/abgleich.sh` zählt, zu wie vielen Rechnungen und Bescheiden sich eine Zahlung findet. Das geht nach festen Regeln, ohne Claude. Sicher ist ein Treffer nur, wenn der Betrag gleich ist und dazu die Rechnungs- oder Kundennummer im Verwendungszweck steht oder der ganze Name passt, die Zahlung höchstens 60 Tage nach dem Beleg kam und beides nur einmal vorkommt, auch in den 45 Tagen davor und danach. Steht im Verwendungszweck eine andere Nummer derselben Form oder ein Hinweis auf einen Teilbetrag wie „Teil 2“, „Abschlag“ oder „2. Rate“, ist der Treffer nicht sicher, ebenso wenn derselbe Betrag später zurückkam. Eingänge sind nie sicher, auch Erstattungen nicht. Alles andere gilt als unklar, auch Skonto, Abschläge und Sammelzahlungen. Die letzte Spalte zeigt zum Vergleich, wie oft Betrag und Zeitraum allein schon entscheiden würden. So aufgerufen trägt der Befehl nichts ein und gibt nur Zahlen aus.
- **Zahlungen eintragen:** `sudo scripts/abgleich.sh zeigen` nennt, was bei den sicheren Treffern eingetragen würde, und ändert nichts. Sichere danach mit `sudo systemctl start steuerarchiv-sicherung` und trage mit `sudo scripts/abgleich.sh eintragen` ein. Gefüllt werden nur leere Felder:
  - **Zahlungsdatum** ist der Tag der Buchung. Fallen Buchung und Wertstellung in zwei verschiedene Jahre, bleibt es offen, und beide Tage stehen in der Notiz, denn davon kann das Steuerjahr abhängen.
  - **Zahlungsart** kommt aus dem Umsatz, wenn er eine Karte, einen Onlinedienst oder eine Lastschrift nennt. Sonst bleibt sie leer, denn Überweisungen und Abbuchungen sehen in den Umsätzen meist gleich aus.
  - **Notiz:** Jeder geänderte Beleg trägt eine, zum Beispiel „Bank: Zahlungsdatum 20.03.2031, Zahlungsart Karte eingetragen (Stufe 1, Rechnungsnummer).“ Name, Betrag und Kontonummer stehen dort nie.
  - **Was bleibt:** Geprüfte Belege und alles, was du selbst eingetragen oder geleert hast. Widerspricht ein vorhandener Wert der gefundenen Zahlung, bleibt auch das andere Feld leer, und der Befehl nennt den Beleg. „geprüft“ setzt der Befehl nie. Passen nur Name oder Kundennummer, wartet er, bis Umsätze aus den 105 Tagen nach dem Beleg da sind, damit eine zweite passende Zahlung noch auffällt.
  - **Nicht mehr sicher:** Kommt das Geld nach dem Eintragen zurück oder taucht eine zweite passende Zahlung auf, ändert der Befehl nichts, nennt aber den Beleg, damit du ihn prüfst.
  - **Von selbst:** Nach jedem gelungenen Abruf am Morgen läuft das Eintragen ohne dein Zutun, auch für ältere Belege, deren Zahlung erst jetzt sicher ist. Was du zurückgenommen oder geleert hast, bleibt leer. Was neu dazukam und was du prüfen solltest, steht nur im Protokoll: `journalctl -u steuerarchiv-bank`. Dabei entsteht auch die Kopie neu, in der [Claude suchen kann](#claude-verbinden), in `/srv/archiv/lesekopie`. Nur diese Kopie erneuert `sudo scripts/abgleich.sh kopie`, ohne etwas einzutragen.
  - **Zurücknehmen:** `sudo scripts/abgleich.sh zuruecknehmen` leert, was so gefüllt wurde, und entfernt die Notiz. Was du seither geändert oder geprüft hast, bleibt. Zurückgenommenes trägt der Befehl nur wieder ein, wenn du die Nummer des Belegs nennst. Hast du die Notiz selbst gelöscht, bleiben die Werte stehen, und der Befehl leert sie erst, wenn du die Nummer nennst. Nummern gehen bei allen dreien: `sudo scripts/abgleich.sh eintragen 12 34`.
- **Sichern:** Die nächtliche Sicherung nimmt die Umsätze mit.
- **Abschalten:** zuerst auf der Seite die Verbindung trennen, dann `ARCHIV_BANK_URL` leeren und `sudo scripts/dienst.sh einrichten`. Trennen kannst du auch [beim Anbieter](https://enablebanking.com/data-sharing-consents/). Die bisherigen Umsätze bleiben, und Claude kann weiter darin suchen, bis du `/srv/archiv/lesekopie/umsaetze.json` löschst.

## Sichern

Jede Nacht gegen 01:40 Uhr (Zeitzone des Servers) schreibt Paperless einen vollständigen Export, dazu kommt ein Abzug der Datenbank. Beides geht mit [restic](https://restic.net/) verschlüsselt auf einen zweiten Rechner. War der Server um diese Zeit aus, wird die Sicherung nachgeholt.

1. **Ziel:** Auf dem zweiten Rechner den [rest-server](https://github.com/restic/rest-server) mit `--append-only --private-repos` und eigenem Zugang für das Archiv einrichten, nur für den Server erreichbar. Mit diesem Zugang lässt sich dann nichts löschen oder überschreiben. Das schützt nur, solange der Server auf keinem anderen Weg an den zweiten Rechner kommt, auch nicht über einen dritten.
2. **Zugang:** `sudo apt install restic`, dann `/etc/steuerarchiv/sicherung.conf` anlegen, nur für root lesbar (`sudo install -m 600 /dev/null /etc/steuerarchiv/sicherung.conf`), mit drei Zeilen: `RESTIC_REPOSITORY=rest:http://<zweiter Rechner>:<Port>/<Zugang>/`, `RESTIC_REST_USERNAME=<Zugang>` und `RESTIC_REST_PASSWORD=<Kennwort>`.
3. **Einschalten:** `sudo scripts/dienst.sh einrichten`, dann `sudo scripts/sicherung.sh einrichten`. Dabei vergibst du ein Sicherungs-Passwort. Es gehört in den Passwortmanager: Auf dem Server liegt es nur auf dem verschlüsselten Laufwerk, und ohne es ist die Sicherung wertlos.
4. **Zurückspielen üben:** `sudo scripts/sicherung.sh probe` holt die letzte Sicherung in ein zweites, abgeschottetes Paperless, vergleicht jeden Eintrag, jede Prüfsumme und die Suche mit dem Export und löscht die Kopie wieder. Das braucht vorübergehend noch einmal bis zu 2,7 GB Arbeitsspeicher und den doppelten Platz des Exports. Nach jeder neuen Version und sonst alle paar Monate wiederholen.

Gut zu wissen:

- Der Export verdoppelt den Platz, den die Dokumente auf dem Laufwerk brauchen. Gesichert wird nur, wenn daneben noch einmal so viel frei ist wie die Dokumente belegen, denn umbenannte Belege liegen zeitweise doppelt im Export. Die Probe braucht etwa das Doppelte.
- Alte Stände bleiben alle erhalten, nichts wird von selbst aufgeräumt. Unveränderte Dateien belegen am Ziel nur einmal Platz.
- Scheitert die nächtliche Sicherung, bekommt `/etc/steuerarchiv/melden` das als Satz. Den Grund nennt `journalctl -u steuerarchiv-sicherung`, die Einzelheiten `/srv/archiv/sicherung/protokoll`; sie stehen nicht im Systemprotokoll, weil sie Dateinamen nennen können.
- Vor jedem Export vergleicht die Sicherung jede Datei mit ihrer Prüfsumme. Ist eine beschädigt oder fehlt sie, bekommt `/etc/steuerarchiv/melden` einmal Anzahl und Nummern der Dokumente, keine Titel, und erneut, wenn ein weiteres dazukommt. Fehlt eine Datei, scheitert außerdem jede Nacht die Sicherung, bis sie wieder da ist. Solange die Störung dauert, stehen sie auch in `/var/lib/steuerarchiv/beschaedigt`. Die frühere, heile Fassung steckt in den alten Ständen (`--stand`).
- Läuft gar keine Sicherung, meldet sich auch nichts. Eine Überwachung prüft deshalb `/var/lib/steuerarchiv/sicherung-ok`: Dort steht der Zeitpunkt der letzten vollständigen Sicherung in Sekunden seit 1970.

### Ernstfall: Server oder Laufwerk verloren

Du brauchst das Sicherungs-Passwort und den Zugang zum Ziel, beides aus dem Passwortmanager, und dieses Projekt in der Version, mit der gesichert wurde: Paperless liest nur Exporte der eigenen Version zuverlässig ein.

1. Neues Laufwerk verschlüsseln wie unter „Einrichten“, Schritte 1 und 2, oder einen leeren Bereich vorbereiten wie unter „Laufwerk mit anderen Diensten teilen“, Schritte 1 bis 4.
2. restic installieren und `/etc/steuerarchiv/sicherung.conf` anlegen wie oben.
3. `sudo scripts/sicherung.sh zurueckspielen` holt die letzte Sicherung, liest sie ein und vergleicht sie. Ist sie unbrauchbar oder fehlt darin etwas, nennt `sudo scripts/sicherung.sh staende` alle älteren, und `sudo scripts/sicherung.sh zurueckspielen --stand <Kennung>` holt eine davon. Ein vorhandenes Archiv überschreibt der Befehl nie. Bricht er ab, vor dem nächsten Versuch die Ordner `export`, `dokumente`, `daten` und `datenbank` unter `/srv/archiv` leeren.
4. `sudo scripts/dienst.sh einrichten`, dann `sudo scripts/sicherung.sh einrichten`, damit wieder jede Nacht gesichert wird. Auf einem neuen Server danach `ARCHIV_URL` in `archiv.conf` anpassen, mit `sudo systemctl reload steuerarchiv` übernehmen und das Archiv wieder freigeben.

Konten und Kennwörter sind danach wie vorher. Zugangsschlüssel für Programme (API-Token) enthält der Export nicht, sie sind neu anzulegen, die für Claude wie unter „Claude verbinden“, Schlüssel wechseln. Bis dahin meldet das Einrichten, dass die Verbindung für Claude nicht startet.

## Nur ausprobieren

Mit erfundenen Belegen, ohne verschlüsseltes Laufwerk und ohne Startdienst:

`scripts/einrichten.sh --ohne-laufwerk <anderer Ordner>`, dann `docker compose --env-file <anderer Ordner>/konfiguration/archiv.conf up -d --wait`

Dann http://localhost:8000 öffnen und das Verwalterkonto anlegen. Safari meldet sich dort nicht an, weil das Archiv Sitzungen nur für verschlüsselte Verbindungen vergibt; Chrome und Firefox machen für localhost eine Ausnahme.

Nimm nie den Ordner, in den später das Laufwerk eingehängt wird. Läuft schon ein Archiv, braucht die Probe einen anderen Port und eigene Namen: `ARCHIV_BRUECKE= docker compose -p probe --env-file …`.

Was die Vorlage sicherstellt:

- Der Port ist nur auf dem Server selbst erreichbar (127.0.0.1).
- Dokumente, Datenbank, Suchindex und Zwischenbilder liegen im Datenordner. Ist das Laufwerk nicht eingehängt, startet nichts davon, und in den leeren Ordner kann niemand schreiben.
- Paperless kommt nicht ins Internet und kann dort auch keine Namen nachschlagen. KI-Funktion, externe Texterkennung und Mail-Abruf sind aus.
- Tabellen lesen zwei Zusatzdienste, [Tika](https://tika.apache.org/) den Text und [Gotenberg](https://gotenberg.dev/) die PDF-Ansicht. Sie kommen nicht ins Internet und nicht an die Datenbank und behalten nichts. Fallen sie aus oder starten sie nicht, läuft das Archiv weiter, nur Tabellen scheitern; die Übernahme vom Mac holt sie später nach.
- Beim Anhalten wird ein Beleg, der gerade gelesen wird, noch fertig (bis zu fünf Minuten). Nach einem Stromausfall oder einem Absturz von Docker mitten im Einlesen fehlt er womöglich ohne Meldung: dann neu hochladen.
- Docker schreibt keine Protokolle, weil sie Dateinamen enthalten. Paperless führt eigene unter `daten/log`. Startet etwas nicht, zeigt `docker compose --env-file /srv/archiv/konfiguration/archiv.conf up --timeout 300` (ohne `-d`) bei eingehängtem Laufwerk die Meldungen, etwa während der Startdienst noch auf Paperless wartet (bis zu 20 Minuten). Danach `sudo systemctl restart steuerarchiv`.

Dazu kommt im Betrieb die Netzsperre des Startdienstes: Paperless kann keine Verbindung zum Server oder zu anderen Geräten aufbauen, nur antworten. Die Anmeldung für Claude, der Vermittler und die Bankverbindung dürfen zusätzlich verschlüsselt ins Internet und dort Namen nachschlagen, aber nicht ins eigene Netz. Die Sperre steht als eigene Tabelle `steuerarchiv` in nftables (`sudo nft list table inet steuerarchiv`), unabhängig von ufw. Lässt sie sich nicht setzen, startet nichts. Wird der Dienst `nftables` neu geladen, kommt sie von selbst wieder; wer mit `nft flush ruleset` von Hand alle Regeln löscht, braucht danach `sudo systemctl reload steuerarchiv`. Nur beim Ausprobieren ohne Startdienst fehlt sie: Dann erreicht Paperless Dienste des Servers, die dessen Firewall aus Docker-Netzen zulässt, oft den Webserver auf Port 80 und 443.

Selbst prüfen, jeweils mit einem Wegwerf-Archiv und erfundenen Belegen, je gut zwei Minuten: `tests/test_archiv.sh` (Suche und Abschottung), `tests/test_start.sh` (ein gescheiterter Start nennt den Grund), `tests/test_anhalten.sh` (kein Beleg geht beim Anhalten verloren), `tests/test_laufwerk.sh` (ohne Laufwerk startet nichts), `tests/test_ordnung.sh` (Ordnung einrichten), `tests/test_import.sh` (Import, Doppeltes, Defektes), `tests/test_uebernahme.sh` (Übernahme von einem nachgestellten Mac), `tests/test_tabellen.sh` (Tabellen mit mehreren Blättern, Fassungen, Ausfall der Umwandlung), `tests/test_scans.sh` (gescannte Seiten in gemischten, signierten und geschützten PDFs, gut zwei Minuten), `tests/test_datum.sh` (Belegdatum und Zählen der Schreibweisen), `tests/test_fassungen.sh` (welche geänderte Tabelle zu welchem Dokument gehört, ohne Docker, wenige Sekunden), `tests/test_konten.sh` (was die Konten für Claude dürfen und was nicht, gut vier Minuten), `tests/test_alltag.sh` (was die Alltagskonten dürfen und der zweite Faktor), `tests/test_verbindung.sh` (wer sich anmelden darf, wenige Sekunden), `tests/test_zugang.sh` (was Claude danach mit den Belegen kann), `tests/test_vermittler.sh` (der Vermittler zu Claude mit einem Ersatzprogramm, eine halbe Minute), `tests/test_verbrauch.sh` (das Verbrauchsprotokoll, wenige Sekunden, ohne Docker), `tests/test_ki_anmelden.sh` (die Seite für die Anmeldung bei Claude, wenige Sekunden, ohne Docker), `tests/test_anbieter.sh` (die Aufrufe beim Bankdienst, nur lesend, wenige Sekunden, ohne Docker), `tests/test_bank.sh` (jeder Umsatz kommt genau einmal an, ebenso), `tests/test_zustimmung.sh` (Zustimmung bei der Bank erteilen, erneuern, widerrufen, ebenso), `tests/test_bankseite.sh` (die Seite dazu, ebenso), `tests/test_bankdienst.sh` (dieselbe Seite im abgeschotteten Container, eine halbe Minute), `tests/test_bankabruf.sh` (der tägliche Abruf und seine Meldungen, wenige Sekunden, ohne Docker), `tests/test_abgleich.sh` (welche Zahlung zu welchem Beleg gehört, ebenso), `tests/test_lesekopie.sh` (was Claude von den Umsätzen sieht und wie es darin sucht, ebenso), `tests/test_zahlungen.sh` (Zahlungen eintragen und zurücknehmen), `tests/test_einordnen.sh pruefen` und `ausfall` (neue Belege einordnen, ebenfalls mit Ersatzprogramm), `tests/test_vorschlaege.sh` (Steuerfelder vorschlagen, ebenso), `tests/test_vorschlaege.sh person` (das Feld „Person“) und `tests/test_vorschlaege.sh lohnanteil` (der Lohnanteil an neuen und vorhandenen Belegen), `tests/test_hinweis.sh` (Hinweise an Claude und seine Antworten, ebenso, knapp zehn Minuten). Ohne Archiv misst `tests/test_steuerfelder.sh`, was die Regeln allein lesen. `tests/messen_einordnen.sh haiku` misst mit dem echten Claude, wie viele Belege richtig eingeordnet werden, und verbraucht dabei etwas vom Abo; mit einem Ordner als zweiter Angabe auch für eigene Belege. `tests/test_sicherung.sh sichern`, `beschaedigt`, `probe` und `ernstfall` spielen Sichern und Zurückspielen gegen ein nachgestelltes Ziel durch und brauchen dazu restic. `tests/test_dienst.sh anlegen`, `ausfall`, `docker`, `netz`, `sicherung`, `umzug` und `geteilt` spielen Verschlüsselung, Startdienst, Netzsperre, nächtliche Sicherung und ein geteiltes Laufwerk durch; das verändert den Rechner und läuft nur auf einem Wegwerf-Rechner.

## Mitarbeiten: Schutzprüfungen einrichten

Vor jedem Commit und Push wird auf Geheimnisse, auf Begriffe einer privaten Sperrliste, auf Binärdateien und auf Sitzungslinks von Claude Code geprüft. Einmalig nach dem Klonen:

1. [gitleaks](https://github.com/gitleaks/gitleaks) ab Version 8.30 installieren.
2. Prüfungen einschalten: `git config core.hooksPath .githooks`
3. Sperrliste außerhalb des Repos anlegen (sie darf leer sein), ein Begriff je Zeile, etwa eigene Namen, Rechnernamen und Adressen. Begriffe gelten auch als Wortteil, mit vorangestelltem `=` nur als ganzes Wort:
   `mkdir -p ~/.config/paperless-steuerarchiv && touch ~/.config/paperless-steuerarchiv/sperrliste.txt`

Texte für Issues und Pull Requests prüfen: `scripts/schutz.sh nachricht <Datei>`. Ganze Historie prüfen: `scripts/schutz.sh historie`. Tests: `tests/test_schutz.sh`.

`--no-verify` umgeht die örtlichen Prüfungen. Die Prüfung auf GitHub sucht deshalb noch einmal nach Geheimnissen, Binärdateien und Sitzungslinks; die private Sperrliste kennt sie nicht.

## Lizenz

Eigener Code: [MIT](LICENSE). Paperless-ngx und die übrigen Bausteine werden nur eingebunden und stehen unter ihren eigenen Lizenzen.
