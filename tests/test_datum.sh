#!/usr/bin/env bash
# Belegdatum an erfundenen Belegen: Tabellen mit altem Erstelldatum, ausgenommene Daten, Datum im Dateinamen
# und das Zählen der Schreibweisen vor der Übernahme.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18797}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

# --- Schreibweisen der Dateinamen zählen: nur Zahlen, nie Namen ---
printf '%s\n' "/x/2025-03-14 Rechnung Geheim.pdf" "2025.3.4 Geheim.pdf" "20250314_Geheim.pdf" "2025_03_14 Geheim.pdf" \
    "14.03.2025 Geheim.pdf" "Geheim 14.03.25.pdf" "Geheim ohne.pdf" "/x/2025-01-01/Geheim.pdf" > "$ARBEIT/namen"
zahlen=$(scripts/datum.sh namen "$ARBEIT/namen") || schlecht "die Dateinamen werden gezählt"
[ "$zahlen" = "$(scripts/datum.sh namen < "$ARBEIT/namen")" ] || schlecht "auch über die Standardeingabe"
for zeile in "Dateien: 8" "JJJJ-MM-TT: 2" "JJJJMMTT oder JJJJ_MM_TT: 2" "TT.MM.JJJJ: 1" "TT.MM.JJ: 1" \
    "ohne erkanntes Datum: 2" "Datum aus dem Dateinamen einschalten: nein"; do
    grep -qxF "$zeile" <<< "$zahlen" || schlecht "gezählt: $zeile ($zahlen)"
done
if grep -q Geheim <<< "$zahlen"; then schlecht "die Zählung nennt keine Namen"; fi
grep -qxF "Datum aus dem Dateinamen einschalten: ja" <<< "$(printf '2025-03-14 a.pdf\n2025-04-01 b.pdf\nc.pdf\n' | scripts/datum.sh namen)" ||
    schlecht "überwiegt JJJJ-MM-TT, wird das Einschalten empfohlen"
gut "die Schreibweisen der Dateinamen werden gezählt, ohne Namen zu nennen"

echo "ARCHIV_IGNORIERTE_DATEN=03.05.1970" >> "$KONF"
starte
lege_konto_an

api() { curl -fsS -K "$ARBEIT/anmeldung" "$ADRESSE/api/$1"; }
lade() { curl -fsS -o /dev/null -K "$ARBEIT/anmeldung" -F "document=@$ARBEIT/$1" "$ADRESSE/api/documents/post_document/"; }
belegdatum() { # <eindeutiges Wort> <erwartetes Datum> <was der Fall zeigt>
    finde "$1" || schlecht "angekommen: $3"
    ist=$(frage "$1" | jq -r '.results[0].created')
    [ "${ist:0:10}" = "$2" ] || schlecht "$3: erwartet $2, ist $ist"
}
text() { printf '%s\n' "${@:2}" > "$ARBEIT/$1"; lade "$1"; }

python3 tests/tabellen.py "$ARBEIT/Vorlage.xlsx" Vorlagenwort 5 2019-01-07
lade Vorlage.xlsx
belegdatum Vorlagenwort 2025-03-14 "eine kopierte Tabelle bekommt das Datum aus ihrem Inhalt, nicht das der Vorlage"
text geburt.txt "Geburtstagswort, geboren am 03.05.1970" "Rechnung vom 14.03.2025"
belegdatum Geburtstagswort 2025-03-14 "ein ausgenommenes Datum wird übergangen"
text zukunft.txt "Zukunftswort, gültig bis 01.01.2099" "Rechnung vom 15.03.2025"
belegdatum Zukunftswort 2025-03-15 "ein Datum in der Zukunft wird übergangen"
text "2024-02-02 Rechnung.txt" "Ausgeschaltetwort, Rechnung vom 16.03.2025"
belegdatum Ausgeschaltetwort 2025-03-16 "ohne Einschalten zählt der Text, nicht der Dateiname"
text leer.txt "Datumsloswort"
finde Datumsloswort || schlecht "angekommen: Beleg ohne Datum"
grep -qxF "Belege mit dem Importtag als Datum: 1 von 5" <<< "$(scripts/datum.sh importtag "$PROJEKT-webserver-1")" ||
    schlecht "gezählt werden die Belege mit dem Importtag als Datum"
# shellcheck disable=SC2016
[ "$(archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && s6-setuidgid paperless python3 manage.py shell -c \
    "from django.conf import settings; print(settings.MATCH_REGEX_TIMEOUT_SECONDS)"' | tail -n 1)" = 1.0 ] ||
    schlecht "die Datumssuche hat eine Sekunde Zeit"
gut "Belegdatum aus dem Inhalt, ausgenommene und künftige Daten werden übergangen"

echo "ARCHIV_DATEINAME_DATUM=YMD" >> "$KONF"
starte
text "2024-02-03 Rechnung.txt" "Eingeschaltetwort, Rechnung vom 17.03.2025"
belegdatum Eingeschaltetwort 2024-02-03 "eingeschaltet zählt der Dateiname JJJJ-MM-TT"
text "03.04.2024 Rechnung.txt" "Deutschwort, Rechnung vom 18.03.2025"
belegdatum Deutschwort 2024-04-03 "eingeschaltet wird TT.MM.JJJJ im Dateinamen richtig gelesen"
gut "das Datum im Dateinamen lässt sich einschalten"
echo "Alle Prüfungen bestanden."
