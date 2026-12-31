#!/usr/bin/env bash
# Überträgt auf dem Mac neue Dateien aus ausdrücklich genannten iCloud-Ordnern als Kopie ins Archiv.
# Die Originale werden nur gelesen. Kopiert wird zuerst in einen gewöhnlichen Ordner, von dort sendet importieren.sh.
# Aufruf: uebernehmen.sh liste | lauf | vorbereiten | einrichten | abschalten
#   liste       zeigt, was übernommen würde; liest keine Inhalte, lädt nichts und sendet nichts
#   lauf        überträgt, was noch nicht übernommen ist
#   vorbereiten wie einrichten, aber nichts läuft von selbst: überträgt nur, wenn man es anstößt
#   einrichten  überträgt ab jetzt jede Stunde und nach jeder Anmeldung
#   abschalten  beendet das wieder; Einstellungen und Merkzettel bleiben
# Einstellungen: ~/Library/Application Support/steuerarchiv/uebernahme.conf, siehe README. Nur Mittel des Macs, also bash 3.2.
# Den Befehl „dienst“ ruft nur das eigene kleine Programm auf: ein Lauf, der ausgibt, was als Mitteilung erscheinen soll.
set -euo pipefail
export LC_ALL=C

# „ACHTUNG“ steht vor allem, was Aufmerksamkeit braucht; daran erkennt es auch der Dienst.
fehler() { echo "ACHTUNG: $*" >&2; exit 1; }
problem() { echo "ACHTUNG: $*"; probleme=$((probleme + 1)); }
[ "$(uname)" = Darwin ] || fehler "uebernehmen.sh läuft nur auf dem Mac"
HIER=$(cd "$(dirname "$0")" && pwd -P)
EIGEN="$HOME/Library/Application Support/steuerarchiv"
KONF=$EIGEN/uebernahme.conf
# Je Archiv einer, der Name des Containers kommt dahinter: Was in einem Probe-Archiv liegt, fehlt dem richtigen noch.
# Je Zeile: Prüfsumme (oder „-“ für ein gemeldetes fremdes Format), Tabulator, Größe, Änderungszeit, Pfad.
MERKZETTEL=$EIGEN/uebernommen
# Pfade, deren Laden schon einmal hängen blieb; sie kommen zuletzt an die Reihe und halten so nichts auf.
ZULETZT=$EIGEN/zuletzt
# Was das Archiv liest.
FORMATE=" pdf jpg jpeg png tif tiff gif bmp webp heic txt csv md xlsx "
# Daran wird weitergearbeitet: Geändert kommen sie als neue Fassung desselben Dokuments, nicht als neuer Beleg.
MIT_FASSUNGEN=" xlsx "
# So lange darf das Laden einer Datei aus iCloud dauern, in Sekunden.
WARTEZEIT=${UEBERNAHME_WARTEZEIT:-600}
# So lange muss eine Datei unverändert sein, in Sekunden. Vorher schreibt vielleicht noch ein Scanner oder Browser daran.
RUHEZEIT=${UEBERNAHME_RUHEZEIT:-600}
TAG=86400
# Nach so vielen Sekunden bricht der Dienst einen Lauf ab, etwa weil der Server zwar verbunden ist, aber nie antwortet.
HOECHSTENS=${UEBERNAHME_HOECHSTENS:-$TAG}
# Lauf endete, ohne dass etwas falsch ist: Server nicht erreichbar, oder es läuft schon einer.
OHNE_VERBINDUNG=75 LAEUFT_SCHON=76
DIENST=de.steuerarchiv.uebernahme
# Zeitpunkte der Dienstläufe seit dem letzten, der durchkam
OHNE_ERFOLG=$EIGEN/ohne-erfolg
PROGRAMM=$EIGEN/Steuerarchiv.app
DIENSTDATEI=$HOME/Library/LaunchAgents/$DIENST.plist
PROTOKOLL=$HOME/Library/Logs/steuerarchiv-uebernahme.log
ANSTOSS="Gleich jetzt: launchctl kickstart gui/$UID/$DIENST"
probleme=0

# Zeilen, die mit einem Zeitpunkt (Sekunden seit 1970) aus den letzten 24 Stunden beginnen
vom_letzten_tag() { [ ! -e "$1" ] || awk -F '\t' -v ab=$(($(date +%s) - TAG)) '$1 > ab' "$1"; }
# Ohne Lebenszeichen hinge ein Lauf nach einer Trennung fest, und mit ihm alle folgenden.
auf_dem_server() { ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=30 "$SERVER" "$1"; }
ohne_verbindung() { echo "Keine Verbindung zum Server, der nächste Lauf holt es nach"; exit $OHNE_VERBINDUNG; }
# launchd startet den Dienst nie doppelt, ein Lauf von Hand käme aber dazu. Die Sperre endet mit dem Lauf, auch nach einem Absturz.
sperre() {
    exec 9< "$EIGEN"
    local status=0
    perl -MErrno -MFcntl=:flock -e 'open my $s, "<&=", 9 or exit 2; flock $s, LOCK_EX | LOCK_NB or exit($!{EWOULDBLOCK} ? 1 : 2)' || status=$?
    case $status in
        0) ;;
        1) echo "Es läuft schon eine Übernahme"; exit $LAEUFT_SCHON ;;
        *) fehler "Es ließ sich nicht feststellen, ob schon eine Übernahme läuft" ;;
    esac
}

# --- Einstellungen: Zeile für Zeile, ein Tippfehler hält an, statt etwas durchzulassen ---
lies_einstellungen() {
    local zeile wert
    [ -r "$KONF" ] || fehler "Einstellungen fehlen: $KONF"
    SERVER=
    CONTAINER=
    : > "$ARBEIT/ordner"; : > "$ARBEIT/begriffe"
    while IFS= read -r zeile || [ -n "$zeile" ]; do
        case "$zeile" in ''|'#'*) continue ;; esac
        wert=$(sed -e 's/^[^=]*=//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' <<< "$zeile")
        [ -n "$wert" ] || fehler "Leere Angabe in uebernahme.conf: $zeile"
        case "$wert" in [\"\']*|"„"*|"“"*|"”"*|"‚"*|"‘"*|"’"*|"»"*|"«"*|*' #'*) fehler "Ohne Anführungszeichen und Kommentar angeben: $zeile" ;; esac
        case "$zeile" in
            SERVER=*) SERVER=$wert ;;
            CONTAINER=*) [ -z "$CONTAINER" ] || fehler "CONTAINER steht mehrfach in uebernahme.conf"; CONTAINER=$wert ;;
            ORDNER=*) merke_ordner "$wert" ;;
            AUSLASSEN=*) printf '%s\n' "$wert" >> "$ARBEIT/begriffe" ;;
            *) fehler "Unbekannte Angabe in uebernahme.conf: $zeile" ;;
        esac
    done < "$KONF"
    [ -n "$SERVER" ] && [[ "$SERVER" != -* ]] || fehler "In uebernahme.conf fehlt ein gültiger SERVER"
    CONTAINER=${CONTAINER:-${ARCHIV_CONTAINER:-steuerarchiv-webserver-1}}
    [[ "$CONTAINER" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || fehler "Ungültiger CONTAINER: $CONTAINER"
    MERKZETTEL=$MERKZETTEL-$CONTAINER
    # Was dieses Archiv ablehnte, mit Zeitpunkt.
    GESCHEITERT=$EIGEN/gescheitert-$CONTAINER
    # Welche Tabelle eine neue Fassung wovon ist und welchem Pfad sie gehört, siehe ordne_fassungen.
    FASSUNGEN=$EIGEN/fassungen-$CONTAINER
    [ -s "$ARBEIT/ordner" ] || fehler "In uebernahme.conf fehlt ORDNER"
}

# Der Mac speichert Umlaute oft zerlegt. Verglichen wird deshalb in einheitlicher Schreibweise.
einheitlich() { perl -CSD -MUnicode::Normalize -ne 'print NFC($_)'; }

# $1 = Ordner oder Muster für seinen Namen; ein neuer Jahresordner passt so von selbst.
merke_ordner() {
    local muster=$1 ordner name treffer=nein
    # Die Tilde steht hier wörtlich in den Einstellungen.
    # shellcheck disable=SC2088
    case "$muster" in '~/'*) muster=$HOME/${muster#??} ;; esac
    while [[ "$muster" = */ ]]; do muster=${muster%/}; done
    [[ "$muster" = /* ]] || fehler "ORDNER braucht einen vollständigen Pfad: $1"
    if [ -d "$muster" ]; then echo "$muster"; else find "$(dirname "$muster")" -mindepth 1 -maxdepth 1 \( -type d -o -type l \) || true; fi > "$ARBEIT/kandidaten"
    name=$(basename "$muster" | einheitlich)
    while IFS= read -r ordner; do
        # Rechts ohne Anführungszeichen, damit das Muster gilt.
        # shellcheck disable=SC2053
        [ "$ordner" = "$muster" ] || [[ "$(einheitlich <<< "${ordner##*/}")" == $name ]] || continue
        treffer=ja
        # Er könnte aus den genannten Ordnern hinausführen, und AUSLASSEN sähe nur den Namen seines Ziels.
        [ ! -L "$ordner" ] || fehler "$ordner ist ein Verweis, bitte den Ordner selbst nennen"
        (cd "$ordner" && pwd -P) >> "$ARBEIT/ordner" || fehler "$ordner ist nicht lesbar"
    done < "$ARBEIT/kandidaten"
    [ $treffer = ja ] || fehler "Kein Ordner passt zu $1. Entweder gibt es ihn nicht, oder dem Programm fehlt die Erlaubnis für „Dokumente“ (Systemeinstellungen, Datenschutz & Sicherheit, Dateien & Ordner)"
}

# Hält an, bevor etwas gelesen wird, wenn es das genannte Archiv nicht gibt. Verglichen wird der volle Name:
# Docker nimmt auch den Anfang einer Kennung an und träfe so womöglich ein anderes Archiv.
pruefe_ziel() {
    local antwort status=0
    antwort=$(auf_dem_server "docker inspect --type container -f '{{.Name}} {{.State.Running}}' $CONTAINER") || status=$?
    [ $status != 255 ] || ohne_verbindung
    [ "$antwort" = "/$CONTAINER true" ] || fehler "Auf dem Server läuft kein Archiv namens $CONTAINER, oder dem Benutzer dort fehlt der Zugriff auf Docker"
}

# --- Dateien suchen ---
# Schreibt je Datei: „aus“ oder „mit“, Name in zusammengesetzter Schreibweise, Pfad.
suche_dateien() {
    local ordner
    while IFS= read -r ordner; do
        # Verstecktes wie .DS_Store ist kein Beleg, ein Ordner „.download“ ein halber Download von Safari,
        # „~$Name.xlsx“ legt Excel an, solange eine Tabelle offen ist.
        # Verweise könnten aus den genannten Ordnern hinausführen.
        find "$ordner" -mindepth 1 \( -name '.*' ! -name '.*.icloud' -o -name '~[$]*' -o -type d -name '*.download' \) -prune -o -type f -print0 || fehler "$ordner ist nicht vollständig lesbar"
        find "$ordner" -mindepth 1 -name '.*' -prune -o -type l -print | sed 's/^/Verweis, wird nicht gelesen: /' >&2
    done < "$ARBEIT/ordner" > "$ARBEIT/funde"
    [ "$(tr -dc '\n' < "$ARBEIT/funde" | wc -c)" -eq 0 ] || fehler "Ein Dateiname enthält einen Zeilenumbruch, bitte umbenennen"
    tr '\0' '\n' < "$ARBEIT/funde" | sort -u > "$ARBEIT/pfade"
    # „fc“ gleicht Groß und Klein an, auch „ß“ und „SS“.
    # shellcheck disable=SC2016
    perl -CSD -Mfeature=fc -MUnicode::Normalize -e '
        open my $datei, "<:encoding(UTF-8)", shift or die;
        chomp(my @begriffe = <$datei>);
        $_ = fc NFC($_) for @begriffe;
        while (my $pfad = <STDIN>) {
            chomp $pfad;
            my $klein = fc NFC($pfad);
            my ($name) = NFC($pfad) =~ m{([^/]*)\z};
            $name =~ tr/\t/ /;
            print((grep { index($klein, $_) >= 0 } @begriffe) ? "aus" : "mit", "\t$name\t$pfad\n");
        }' "$ARBEIT/begriffe" < "$ARBEIT/pfade" > "$ARBEIT/liste" || fehler "Der Abgleich mit AUSLASSEN ist gescheitert"
}

# --- Je Datei entscheiden, im Lauf auch kopieren ---
if command -v sha256sum >/dev/null; then pruefsumme() { sha256sum; }; else pruefsumme() { shasum -a 256; }; fi
# $1 = Größe, Änderungszeit und Kennzeichen. Eine Zeit in der Zukunft zählt nicht, sonst wartete die Datei ewig.
gerade_geaendert() { local alter=${1#* }; alter=$(($(date +%s) - ${alter%% *})); [ $alter -ge 0 ] && [ $alter -lt "$RUHEZEIT" ]; }
# Kennzeichen des Macs für „liegt nur in iCloud“ (SF_DATALESS).
nur_in_icloud() { [ $((${1##* } & 0x40000000)) != 0 ]; }

gehe_durch() {
    local art=$1 wahl name pfad stand kennung endung zusatz
    neu=0 alt=0 aus=0 fremd=0 frisch=0 haenger=0
    vom_letzten_tag "$GESCHEITERT" | cut -f 2- > "$ARBEIT/gescheitert"
    if [ -e "$MERKZETTEL" ]; then cp "$MERKZETTEL" "$ARBEIT/merkzettel"; else : > "$ARBEIT/merkzettel"; fi
    awk '!/^-/' "$ARBEIT/merkzettel" | cut -f 2- > "$ARBEIT/bekannt"
    cut -d ' ' -f 3- "$ARBEIT/bekannt" > "$ARBEIT/bekannte-pfade"
    if [ -s "$ZULETZT" ]; then
        awk -F '\t' 'NR == FNR { spaet[$0]; next } $3 in spaet { ende = ende $0 "\n"; next } { print } END { printf "%s", ende }' "$ZULETZT" "$ARBEIT/liste" > "$ARBEIT/geordnet"
        mv "$ARBEIT/geordnet" "$ARBEIT/liste"
    fi
    while IFS=$'\t' read -r wahl name pfad; do
        if [ "$wahl" = aus ]; then
            aus=$((aus + 1))
            [ "$art" = lauf ] || echo "ausgelassen: $pfad"; continue
        fi
        if [[ "$name" == .*.icloud ]]; then problem "nicht geladen, bitte im Finder laden: $pfad"; continue; fi
        stand=$(stat -f '%z %m %f' "$pfad") || { problem "nicht lesbar: $pfad"; continue; }
        if gerade_geaendert "$stand"; then warte "$pfad"; continue; fi
        kennung="${stand% *} $pfad"
        endung=$(tr '[:upper:]' '[:lower:]' <<< "${name##*.}")
        if [[ "$FORMATE" != *" $endung "* ]]; then
            fremd=$((fremd + 1))
            if [ "$art" = liste ]; then
                echo "Format nicht unterstützt: $pfad"
            elif ! grep -qxF -- "-"$'\t'"$kennung" "$ARBEIT/merkzettel"; then
                # Einmal melden reicht, die Zahl steht in jedem Ergebnis.
                echo "ACHTUNG: Format nicht unterstützt, bleibt draußen: $pfad"
                printf -- '-\t%s\n' "$kennung" >> "$MERKZETTEL"
            fi
        elif grep -qxF -- "$kennung" "$ARBEIT/bekannt"; then
            alt=$((alt + 1))
        elif [ "${stand%% *}" = 0 ]; then
            problem "leer: $pfad"
        elif [ "$art" = lauf ] && grep -qxF -- "$kennung" "$ARBEIT/gescheitert"; then
            problem "gescheitert: $pfad"
        else
            neu=$((neu + 1)) zusatz=
            if [ "$art" = lauf ]; then kopiere "$pfad" "$name" "$stand"; continue; fi
            if nur_in_icloud "$stand"; then zusatz=", noch nicht geladen"; fi
            if grep -qxF -- "$pfad" "$ARBEIT/bekannte-pfade"; then echo "geändert$zusatz: $pfad"; else echo "neu$zusatz: $pfad"; fi
        fi
    done < "$ARBEIT/liste"
}

warte() { frisch=$((frisch + 1)); echo "gerade erst geändert, kommt später: $1"; }

# $1 = Pfad, $2 = Name der Kopie, $3 = Größe, Änderungszeit und Kennzeichen
kopiere() {
    local ordner=$ARBEIT/kopien/$neu summe nummer nachher='' status=0
    if nur_in_icloud "$3" && [ $haenger -ge 3 ]; then problem "nicht geladen, neuer Versuch beim nächsten Lauf: $1"; return; fi
    mkdir -p "$ordner"
    # Lesen lädt die Datei aus iCloud. „cp“ könnte sie als Verweis auf dieselben, noch fehlenden Daten anlegen.
    # Die Frist gilt auch nach „exec“ weiter und beendet ein hängendes Lesen.
    { perl -e 'alarm shift; exec @ARGV or die' "$WARTEZEIT" cat "$1" > "$ordner/$2" || status=$?; } 2>/dev/null
    if [ $status = 0 ] &&
        nachher=$(stat -f '%z %m %f' "$1") && [ "${nachher% *}" = "${3% *}" ] && ! nur_in_icloud "$nachher" &&
        [ "$(wc -c < "$ordner/$2" | tr -d ' ')" = "${3%% *}" ]; then
        summe=$(pruefsumme < "$ordner/$2")
        summe=${summe%% *} haenger=0
    else
        rm -rf "$ordner"
        # Dreimal nacheinander Frist abgelaufen (SIGALRM), wohl keine Verbindung zu iCloud: den Rest nicht mehr versuchen.
        if [ $status = 142 ]; then haenger=$((haenger + 1)); echo "$1" >> "$ZULETZT"; fi
        if nur_in_icloud "$3"; then problem "nicht geladen, neuer Versuch beim nächsten Lauf: $1"; return; fi
        if [ $status = 0 ] && [ -n "$nachher" ] && [ "${nachher% *}" != "${3% *}" ]; then warte "$1"; return; fi
        problem "nicht lesbar, neuer Versuch beim nächsten Lauf: $1"
        return
    fi
    # Denselben Inhalt nur einmal senden, auch wenn er unter mehreren Namen vorliegt.
    if grep -q "^$summe"$'\t' "$ARBEIT/merkzettel"; then
        printf '%s\t%s\n' "$summe" "${3% *} $1" >> "$MERKZETTEL"
        rm -rf "$ordner"; return
    fi
    nummer=$(awk -F '\t' -v s="$summe" '$2 == s { print $1; exit }' "$ARBEIT/unterwegs")
    [ -z "$nummer" ] || rm -rf "$ordner"
    printf '%s\t%s\t%s\n' "${nummer:-$neu}" "$summe" "${3% *} $1" >> "$ARBEIT/unterwegs"
    if ! grep -qxF -- "$1" "$ARBEIT/bekannte-pfade"; then return; fi
    # Ob eine Tabelle eine neue Fassung wird, zeigt sich erst, wenn alle Dateien angesehen sind.
    if [[ "$MIT_FASSUNGEN" = *" $(tr '[:upper:]' '[:lower:]' <<< "${2##*.}") "* ]]; then echo "$1" >> "$ARBEIT/geaendert"
    else echo "geändert, kommt als neuer Beleg: $1"; fi
}

# Entscheidet für jede geänderte Tabelle, ob sie die Fassung fortsetzt, die unter ihrem Pfad zuletzt übernommen wurde.
# Das tut sie nur, wenn beides gilt, sonst wird sie ein eigenes Dokument (lieber eines zu viel als zwei Jahre in einem):
# - Die Fassung gehört diesem Pfad: Er hat sie als erster und einziger gesendet, oder die Datei wurde seither umbenannt.
#   Umbenannt heißt: neuer Pfad, gleicher Inhalt, der alte Pfad ist weg, und es ist dieselbe Datei (Inode), keine Kopie.
# - Keine andere vorhandene Datei steht auf dieser Fassung oder einer späteren davon. Sonst ist eine der beiden eine Kopie
#   als Vorlage, etwa fürs neue Jahr.
# Festgehalten wird das vor dem Senden: Reißt die Verbindung danach ab, hat das Archiv die Fassung womöglich schon.
ordne_fassungen() {
    [ -e "$MERKZETTEL" ] || : > "$MERKZETTEL"
    [ -e "$FASSUNGEN" ] || : > "$FASSUNGEN"
    perl -Mfeature=fc -MEncode -MUnicode::Normalize -e '
        my ($merkzettel, $unterwegs, $pfade, $fassungen, $geaendert, $vorgaenger, $bekannt, $arten) = @ARGV;
        sub zeilen { open my $datei, "<", $_[0] or die "$_[0]: $!"; chomp(my @zeilen = <$datei>); @zeilen }
        sub form { fc NFC(decode("UTF-8", $_[0])) }
        my (%da, %form, %stand, %davor, %besitzer, %inode, %frueher, %gruppe, %gilt, %anzahl, %fertig);
        for (zeilen($pfade)) { $da{$_} = $form{form($_)} = 1 }
        # Nicht geladen heißt eine Datei womöglich „.Name.icloud“. Außerhalb der genannten Ordner zählt sie auch.
        # Nur anders geschrieben, etwa groß statt klein, ist es dieselbe Datei: Der Mac unterscheidet das nicht.
        sub vorhanden {
            my $pfad = shift;
            my $platzhalter = $pfad =~ s{([^/]*)\z}{.$1.icloud}r;
            $da{$pfad} || $da{$platzhalter} || !$form{form($pfad)} && (-e $pfad || -e $platzhalter);
        }
        # Die Fassung selbst und alle, aus denen sie hervorging, die älteste zuletzt.
        sub kette { my ($summe, %gesehen, @kette) = @_; while (defined $summe && !$gesehen{$summe}++) { push @kette, $summe; $summe = $davor{$summe} } @kette }
        # Je Zeile: Prüfsumme, frühere Fassung (- keine, = nur umbenannt), Inode, Pfad (leer: gehört keinem).
        sub merke {
            my ($summe, $alt, $inode, $pfad) = split /\t/, $_[0], 4;
            if ($alt eq "=") {
                my ($vorher, $anfang) = ($besitzer{$summe}, (kette($summe))[-1]);
                for (keys %besitzer) { $besitzer{$_} = $pfad if $besitzer{$_} eq $vorher && (kette($_))[-1] eq $anfang }
            }
            elsif ($alt ne "-") { $davor{$summe} = $alt }
            $besitzer{$summe} //= $pfad;
            $inode{$summe} = $inode if $besitzer{$summe} eq $pfad;
        }
        my @buch = zeilen($fassungen);
        my %steht = map { $_ => 1 } @buch;
        merke($_) for @buch;
        sub schreibe { my $zeile = join "\t", @_; return if $steht{$zeile}++; push @buch, $zeile; merke($zeile) }
        sub inode { (stat $_[0])[1] // 0 }

        for (zeilen($merkzettel)) { $stand{$2} = $1 if /^([^-\t][^\t]*)\t\S+ \S+ (.*)/ }
        $frueher{$_} = $stand{$_} for zeilen($geaendert);
        my @unterwegs = map { /^\d+\t([^\t]+)\t\S+ \S+ (.*)/ or die; [$_, $1, $2] } zeilen($unterwegs);
        $stand{$_->[2]} = $_->[1] for @unterwegs;
        my %bekannt = map { $_ => 1 } zeilen($bekannt);
        for my $pfad (grep { !$bekannt{$_} } sort keys %stand) {
            my ($summe, $inode) = ($stand{$pfad}, inode($pfad));
            my $vorher = $besitzer{$summe} // "";
            next if $vorher eq "" || $vorher eq $pfad || !$inode || $inode{$summe} ne $inode || vorhanden($vorher);
            schreibe($summe, "=", $inode, $pfad);
        }
        # Spätere Fassungen zuerst: Wer ein Dokument zuletzt fortsetzte, geht einem wiederhergestellten alten Stand vor.
        my @geaendert = grep { defined $frueher{$_->[2]} } @unterwegs;
        open my $aus, ">", $vorgaenger or die;
        for (sort { kette($frueher{$b->[2]}) <=> kette($frueher{$a->[2]}) } @geaendert) {
            my ($summe, $pfad) = @$_[1, 2];
            my $alt = $frueher{$pfad};
            next if $gruppe{$summe} || ($besitzer{$alt} // "") ne $pfad;
            next if grep { my $anderer = $_; $anderer ne $pfad && (grep { $_ eq $alt } kette($stand{$anderer})) && vorhanden($anderer) } keys %stand;
            $davor{$summe} = $alt;
            $gruppe{$summe} = $gilt{$pfad} = 1;
            print $aus "$summe\t$alt\n";
        }
        close $aus or die;
        print "geändert, kommt als ", ($gruppe{$_->[1]} ? "neue Fassung" : "neuer Beleg"), ": $_->[2]\n" for @geaendert;
        # Liegt derselbe Inhalt unter mehreren Pfaden, gilt der fortgesetzte als erster. Gibt es keinen, gehört er keinem.
        @unterwegs = sort { ($gilt{$b->[2]} // 0) <=> ($gilt{$a->[2]} // 0) } @unterwegs;
        $anzahl{$_->[1]}++ for @unterwegs;
        for (@unterwegs) {
            my ($summe, $pfad) = @$_[1, 2];
            next if index($arten, " " . lc(($pfad =~ /([^.]*)\z/)[0]) . " ") < 0 || $fertig{$summe}++;
            schreibe($summe, $gruppe{$summe} ? $davor{$summe} : "-", inode($pfad), $gilt{$pfad} || $anzahl{$summe} == 1 ? $pfad : "");
        }
        # In einem Zug ersetzt, damit ein Abbruch keine halbe Zeile hinterlässt.
        open $aus, ">", "$fassungen.neu" or die;
        print $aus "$_\n" for @buch;
        close $aus or die;
        rename "$fassungen.neu", $fassungen or die;
        open $aus, ">", $unterwegs or die;
        print $aus "$_->[0]\n" for @unterwegs;
        close $aus or die;' \
        "$MERKZETTEL" "$ARBEIT/unterwegs" "$ARBEIT/pfade" "$FASSUNGEN" "$ARBEIT/geaendert" "$ARBEIT/vorgaenger" "$ARBEIT/bekannte-pfade" "$MIT_FASSUNGEN" ||
        fehler "Es ließ sich nicht feststellen, welche geänderten Tabellen neue Fassungen sind"
}

# --- Senden und nur merken, was Paperless bestätigt ---
sende() {
    local zeile rest nummer pfad ausgang offen status=0
    eingelesen=0 vorhanden=0
    [ -s "$ARBEIT/unterwegs" ] || return 0
    ARCHIV_CONTAINER=$CONTAINER ARCHIV_VORGAENGER=$ARBEIT/vorgaenger "$HIER/importieren.sh" --server "$SERVER" "$ARBEIT/kopien" > "$ARBEIT/ausgabe" 2>&1 || status=$?
    while IFS= read -r zeile; do
        ausgang=${zeile%%: *} rest=${zeile#*: }; nummer=${rest%%/*}
        pfad=$(awk -F '\t' -v n="$nummer" '$1 == n { print; exit }' "$ARBEIT/unterwegs" | cut -f 3- | cut -d ' ' -f 3-)
        case "$ausgang" in
            eingelesen) eingelesen=$((eingelesen + 1)); echo "eingelesen: $pfad" ;;
            "schon vorhanden") vorhanden=$((vorhanden + 1)); echo "schon vorhanden: $pfad" ;;
            # Der Grund steht für sich, er lautet nicht immer gleich. Neu gesendet wird erst nach einem Tag oder einer Änderung.
            gescheitert)
                problem "gescheitert: $pfad"; echo "  Grund: ${rest#*: }"
                awk -F '\t' -v n="$nummer" '$1 == n' "$ARBEIT/unterwegs" | cut -f 3- | sed "s/^/$(date +%s)"$'\t/' >> "$GESCHEITERT"
                echo "$nummer" >> "$ARBEIT/erledigt"; continue ;;
            Ergebnis|*" Dateien werden übertragen.") continue ;;
            *) echo "$zeile"; continue ;;
        esac
        echo "$nummer" >> "$ARBEIT/erledigt"
        awk -F '\t' -v n="$nummer" '$1 == n' "$ARBEIT/unterwegs" | cut -f 2- >> "$MERKZETTEL"
    done < "$ARBEIT/ausgabe"
    offen=$(($(cut -f 1 "$ARBEIT/unterwegs" | sort -u | wc -l) - $(wc -l < "$ARBEIT/erledigt")))
    [ $offen != 0 ] || return 0
    echo "Vom Archiv nicht bestätigt: $offen"
    [ $status != 255 ] || ohne_verbindung
    problem "Das Archiv hat nicht alles bestätigt, der Rest kommt beim nächsten Lauf"
}

# --- Dienst ---
# $1 = Sekunden, danach der Befehl. Beendet auch alles, was er gestartet hat: Die Shell selbst wartet sonst weiter,
# bis etwa ein hängendes ssh zurückkommt, und hält so lange die Sperre.
mit_frist() {
    # shellcheck disable=SC2016
    perl -e '
        my $frist = shift;
        my $kind = fork // die;
        if (!$kind) { exec @ARGV or die }
        $SIG{ALRM} = sub {
            my (@alle, %kinder) = $kind;
            for (`ps -ax -o pid= -o ppid=`) { my ($p, $eltern) = split; push @{$kinder{$eltern}}, $p }
            for (my $i = 0; $i < @alle; $i++) { push @alle, @{$kinder{$alle[$i]} || []} }
            kill TERM => @alle;
        };
        alarm $frist;
        1 until waitpid($kind, 0) == $kind;
        exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' "$@"
}

# Ein Lauf, der nur ausgibt, was der Mac mitteilen soll: Neues sofort, Andauerndes höchstens einmal am Tag.
dienst() {
    local zeile jetzt anzahl status=0 gemeldet=$EIGEN/gemeldet
    mit_frist "$HOECHSTENS" "$HIER/uebernehmen.sh" lauf > "$ARBEIT/protokoll" 2>&1 || status=$?
    jetzt=$(date +%s)
    case $status in
        "$LAEUFT_SCHON"|"$OHNE_VERBINDUNG")
            echo "$jetzt" >> "$OHNE_ERFOLG"
            # Mindestens drei Versuche: Nach tagelanger Pause scheitert der erste oft nur, weil das WLAN noch fehlt.
            if [ $((jetzt - $(head -n 1 "$OHNE_ERFOLG"))) -ge $((3 * TAG)) ] && [ "$(wc -l < "$OHNE_ERFOLG")" -ge 3 ]; then
                echo "ACHTUNG: Seit drei Tagen kam keine Übernahme zustande, neue Unterlagen fehlen im Archiv" >> "$ARBEIT/protokoll"
            fi ;;
        *)
            rm -f "$OHNE_ERFOLG"
            # Ab 128 endete der Lauf durch ein Signal, auch wenn das Ergebnis schon dasteht.
            if [ $status -ge 128 ] || { [ $status != 0 ] && ! grep -q '^Ergebnis' "$ARBEIT/protokoll"; }; then
                echo "ACHTUNG: Die Übernahme ist abgebrochen" >> "$ARBEIT/protokoll"
            fi ;;
    esac
    vom_letzten_tag "$gemeldet" > "$ARBEIT/gemeldet"
    cut -f 2- "$ARBEIT/gemeldet" > "$ARBEIT/schon-gemeldet"
    { grep '^ACHTUNG' "$ARBEIT/protokoll" || true; } | while IFS= read -r zeile; do
        if grep -qxF -- "$zeile" "$ARBEIT/schon-gemeldet"; then continue; fi
        printf '%s\t%s\n' "$jetzt" "$zeile" >> "$ARBEIT/gemeldet"
        echo "$zeile"
    done > "$ARBEIT/neu"
    cp "$ARBEIT/gemeldet" "$gemeldet"
    # Das Protokoll reicht einige Tage zurück, denn manches steht nur in einem Lauf, etwa der Grund einer Ablehnung.
    mkdir -p "$(dirname "$PROTOKOLL")"
    { [ ! -e "$PROTOKOLL" ] || cat "$PROTOKOLL"; echo "--- $(date '+%Y-%m-%d %H:%M')"; cat "$ARBEIT/protokoll"; } | tail -n 5000 > "$ARBEIT/protokoll-neu"
    cp "$ARBEIT/protokoll-neu" "$PROTOKOLL"
    # Eine Mitteilung hat nur Platz für wenige Zeilen.
    anzahl=$(wc -l < "$ARBEIT/neu")
    if [ "$anzahl" -le 2 ]; then cat "$ARBEIT/neu"; else tail -n 1 "$ARBEIT/neu"; echo "und $((anzahl - 1)) weitere Meldungen, siehe Protokoll"; fi
}

# macOS gibt „Dokumente“ je Programm frei. Ein eigenes kleines Programm bekommt die Erlaubnis nur für diese Übernahme,
# sonst bekäme sie die Shell und damit jedes Skript.
baue_programm() {
    local quelle=$ARBEIT/programm.applescript marke=$EIGEN/startet-nicht
    [[ "$HIER$HOME" != *[\"\\\']* ]] || fehler "Der Pfad enthält Anführungszeichen"
    # Startet das Skript gar nicht, kann es das nicht selbst melden. Auch das kommt höchstens einmal am Tag.
    cat > "$quelle" <<ENDE
set meldung to do shell script "'$HIER/uebernehmen.sh' dienst || find '$marke' -mmin -1440 | grep -q . || { touch '$marke'; echo 'ACHTUNG: Die Übernahme startet nicht'; }"
if meldung is not "" then display notification meldung with title "Steuerarchiv"
ENDE
    # Ein neu gebautes Programm verliert seine Erlaubnis, deshalb nur bei einer Änderung.
    if [ -d "$PROGRAMM" ] && cmp -s "$quelle" "$EIGEN/programm.applescript"; then return; fi
    rm -rf "$PROGRAMM"
    osacompile -o "$PROGRAMM" "$quelle"
    plutil -replace CFBundleIdentifier -string "$DIENST" "$PROGRAMM/Contents/Info.plist"
    plutil -replace LSUIElement -bool true "$PROGRAMM/Contents/Info.plist"
    plutil -replace NSDocumentsFolderUsageDescription -string "Überträgt neue Unterlagen aus den genannten Ordnern als Kopie ins Archiv." "$PROGRAMM/Contents/Info.plist"
    codesign --force --sign - "$PROGRAMM" 2>/dev/null || fehler "Das Programm ließ sich nicht signieren"
    cp "$quelle" "$EIGEN/programm.applescript"
}

# $1 = Zeitplan oder nichts
richte_ein() {
    local versuche=0
    baue_programm
    mkdir -p "$(dirname "$DIENSTDATEI")"
    # Ohne MaterializeDatalessFiles lädt macOS für Dienste nichts aus iCloud nach.
    cat > "$DIENSTDATEI" <<ENDE
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$DIENST</string>
<key>ProgramArguments</key><array><string>$PROGRAMM/Contents/MacOS/applet</string></array>
$1
<key>MaterializeDatalessFiles</key><true/>
</dict></plist>
ENDE
    launchctl bootout "gui/$UID/$DIENST" 2>/dev/null || true
    # Einen laufenden Dienst beendet macOS nicht sofort, so lange scheitert das Anmelden.
    until launchctl bootstrap "gui/$UID" "$DIENSTDATEI" 2>/dev/null; do
        versuche=$((versuche + 1))
        [ $versuche -lt 30 ] || fehler "Der Dienst ließ sich nicht anmelden"
        sleep 1
    done
}

[ $# = 1 ] || fehler "Aufruf: uebernehmen.sh liste | lauf | vorbereiten | einrichten | abschalten"
if [ "$1" = abschalten ]; then
    launchctl bootout "gui/$UID/$DIENST" 2>/dev/null || true
    rm -rf "$DIENSTDATEI" "$PROGRAMM" "$EIGEN/programm.applescript" "$OHNE_ERFOLG"
    echo "Abgeschaltet."; exit
fi
umask 077
ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT; : > "$ARBEIT/unterwegs"; : > "$ARBEIT/erledigt"; : > "$ARBEIT/vorgaenger"; : > "$ARBEIT/geaendert"
if [ "$1" = dienst ]; then dienst; exit; fi
lies_einstellungen
case "$1" in
    liste)
        suche_dateien
        gehe_durch liste
        echo "Ziel: $CONTAINER auf $SERVER"
        echo "Ergebnis: $neu neu, $alt schon übernommen, $aus ausgelassen, $fremd Format nicht unterstützt, $frisch gerade erst geändert" ;;
    lauf)
        sperre
        pruefe_ziel
        suche_dateien
        gehe_durch lauf
        ordne_fassungen
        sende
        echo "Ergebnis: $eingelesen eingelesen, $vorhanden schon vorhanden, $alt schon übernommen, $aus ausgelassen, $fremd Format nicht unterstützt, $frisch gerade erst geändert, $probleme Probleme"
        [ $probleme = 0 ] || exit 1
        # Daran erkennt eine Überwachung auf dem Server, dass die Übernahme in dieses Archiv noch läuft.
        auf_dem_server "umask 077; d=~/.local/state/steuerarchiv; z=\$d/uebernahme-ok-$CONTAINER; mkdir -p \$d && echo \"\$(date +%s) $fremd\" > \$z.neu && mv \$z.neu \$z" || {
            [ $? != 255 ] || ohne_verbindung
            fehler "Der Zeitpunkt ließ sich nicht auf dem Server ablegen"
        } ;;
    vorbereiten)
        richte_ein ""
        echo "Vorbereitet, läuft nicht von selbst. $ANSTOSS" ;;
    einrichten)
        # Zur vollen Stunde statt „alle 3600 Sekunden“: Nur so holt macOS einen verschlafenen Lauf beim Aufwachen nach.
        richte_ein "<key>RunAtLoad</key><true/><key>StartCalendarInterval</key><dict><key>Minute</key><integer>0</integer></dict>"
        echo "Eingerichtet. Der erste Lauf beginnt jetzt, danach jede Stunde und nach jeder Anmeldung." ;;
    *) fehler "Unbekannter Befehl: $1" ;;
esac
