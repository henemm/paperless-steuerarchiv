#!/usr/bin/env bash
# Zahlungen am Beleg eintragen und zurücknehmen, im Wegwerf-Archiv mit erfundenen Belegen und Umsätzen, ohne Bank und ohne Claude.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18781}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

api() { local pfad=$1; shift; curl -sS --fail-with-body -K "$ARBEIT/anmeldung" "$@" "$ADRESSE/api/$pfad"; }
sende() { api "$2" -X "$1" -H 'Content-Type: application/json' -d "$3"; }
im_archiv() { archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell --no-imports'; }
kennung() { jq --arg name "$1" '.results[] | select(.name == $name) | .id' "$ARBEIT/feldliste"; }
art() { jq -r --arg name "$1" '.results[] | select(.name == "Zahlungsart") | .extra_data.select_options[] | select(.label == $name) | .id' "$ARBEIT/feldliste"; }
nr() { jq -r --arg wort "$1" '.[$wort]' "$ARBEIT/nummern"; }
# Zahlungsdatum|Zahlungsart, „-“ für leer, „fehlt“ ohne Feld
felder() {
    api "documents/$(nr "$1")/" | jq -r --argjson f "$(cat "$ARBEIT/feldliste")" '
        [.custom_fields[] | . as $e | ($f.results[] | select(.id == $e.field)) as $feld | {
            ($feld.name): (if $e.value == null then "-" elif $feld.data_type == "select"
                then ($feld.extra_data.select_options[] | select(.id == $e.value) | .label) else ($e.value | tostring) end)}]
        | add // {} | [.["Zahlungsdatum", "Zahlungsart"] | . // "fehlt"] | join("|")'
}
notiz() { api "documents/$(nr "$1")/" | jq -r '[.notes[] | select(.note | startswith("Bank: ")) | .note] | join(" / ")'; }
notiznummer() { api "documents/$(nr "$1")/" | jq '[.notes[] | select(.note | startswith("Bank: ")) | .id][0]'; }
ist() { [ "$(felder "$1")|$(notiz "$1")" = "$2" ] || schlecht "$3 ($1: $(felder "$1")|$(notiz "$1"))"; }
# von_hand <Beleg> <Feld> <Wert als JSON>
von_hand() {
    sende PATCH "documents/$(nr "$1")/" "$(api "documents/$(nr "$1")/" | jq --argjson feld "$(kennung "$2")" --argjson wert "$3" \
        '{custom_fields: [.custom_fields[] | if .field == $feld then .value = $wert else . end]}')" >/dev/null || schlecht "„$2“ von Hand"
}
# Alles an den Belegen außer dem Zeitpunkt der letzten Änderung; „genau“ nimmt auch den dazu.
stand() { api 'documents/?page_size=100' | jq -S --arg art "${1:-}" '[.results[] | {id, title, tags, custom_fields, notes, modified: (if $art == "genau" then .modified else null end)}] | sort_by(.id)'; }
zahlungen() {
    ARCHIV_CONTAINER=$PROJEKT-webserver-1 ARCHIV_BANK_ABBILD=$PROJEKT-bank ARCHIV_DATEN=$DATEN "${PROGRAMM:-scripts/abgleich.sh}" "$@" 2>"$ARBEIT/fehler" | tee -a "$ARBEIT/ausgabe"
}
lauf() { zahlungen "$@" > "$ARBEIT/lauf" || { tail -n 5 "$ARBEIT/fehler" >&2; schlecht "abgleich.sh $*"; }; }
# nennt <Gruppe> <Beleg …>: Die Zusammenfassung nennt unter der Gruppe genau diese Belege.
nennt() {
    local gruppe=$1 nummern
    shift
    nummern=$(for wort in "$@"; do nr "$wort"; done | sort -n | paste -sd, | sed 's/,/, /g')
    grep -qxF "$gruppe: $# (Beleg $nummern)" "$ARBEIT/lauf" || schlecht "„$gruppe“ nennt $* ($(cat "$ARBEIT/lauf"))"
}

docker build --quiet -t "$PROJEKT-bank" bank >/dev/null || schlecht "Abbild bauen"
starte
lege_konto_an
ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung einrichten"
api 'custom_fields/?page_size=100' > "$ARBEIT/feldliste"

# --- Belege, wie das Archiv sie nach dem Einordnen kennt, und die Umsätze dazu ---
im_archiv <<'PY' | tail -n 1 > "$ARBEIT/nummern" || schlecht "Belege anlegen"
import json
from datetime import date
from documents.models import Correspondent, CustomField, CustomFieldInstance, Document, DocumentType
feld = {f.name: f for f in CustomField.objects.all()}
rechnung, _ = DocumentType.objects.get_or_create(name="Rechnung")
wahl = {o["label"]: o["id"] for o in feld["Zahlungsart"].extra_data["select_options"]}
nummern = {}
def lege_an(wort, betrag, text, tag=date(2031, 3, 10), ohne=(), **werte):
    absender, _ = Correspondent.objects.get_or_create(name=f"Werkstatt {wort}")
    beleg = Document.objects.create(title=wort, content=f"{wort} {text}", checksum=wort, mime_type="application/pdf", created=tag, correspondent=absender, document_type=rechnung)
    for name, angabe in {"Betrag": {"value_monetary": f"EUR{betrag}.00"}, "Zahlungsdatum": {}, "Zahlungsart": {}, "geprüft": {"value_bool": False}, **werte}.items():
        if name not in ohne:
            CustomFieldInstance.objects.create(document=beleg, field=feld[name], **angabe)
    nummern[wort] = beleg.pk
def nummer(n):
    return f"Rechnungsnummer: {n}\nBitte überweisen Sie den Betrag."
lege_an("NUMMER", 101, nummer(710001))
lege_an("NAME", 102, "Vielen Dank")
lege_an("WARTET", 103, "Vielen Dank", tag=date(2032, 1, 20))
lege_an("WECHSEL", 104, nummer(710004), tag=date(2031, 12, 15))
lege_an("GEPRUEFT", 105, nummer(710005))
lege_an("ANDERS", 106, nummer(710006))
lege_an("GELEERT", 107, nummer(710007))
lege_an("OHNEFELD", 108, nummer(710008), ohne=("Zahlungsart",))
lege_an("TEIL", 109, nummer(710009))
lege_an("SCHONDA", 110, nummer(710010), Zahlungsart={"value_select": wahl["Onlinedienst"]})
lege_an("NOTIZ", 111, nummer(710011))
lege_an("SPAETER", 112, nummer(710012))
lege_an("GELOESCHT", 113, nummer(710013))
lege_an("PAPIERKORB", 114, nummer(710014))
lege_an("KARTE", 115, nummer(710015))
lege_an("OFFEN", 116, nummer(710016))
lege_an("BAR", 117, nummer(710017), Zahlungsart={"value_select": wahl["Bar"]})
print(json.dumps(nummern))
PY
PYTHONDONTWRITEBYTECODE=1 python3 - "$DATEN/bank" <<'PY' || schlecht "Umsätze anlegen"
import sys
from pathlib import Path
sys.path.insert(0, "bank")
import ablage
ablage.ORDNER = Path(sys.argv[1])
ablage.richte_ein()
def roh(nummer, tag, betrag, name, zweck, wert=None):
    return {"entry_reference": str(nummer), "booking_date": tag, "value_date": wert or tag, "transaction_amount": {"amount": f"{betrag}.00", "currency": "EUR"},
            "credit_debit_indicator": "DBIT", "creditor": {"name": name}, "remittance_information": [zweck]}
umsaetze = [roh(n, "2031-03-20", 100 + n, "Werkstatt Irgendwo", f"PayPal Rechnung 7100{n:02}") for n in (1, 5, 6, 7, 8, 10, 11, 12, 13, 14)]
umsaetze += [roh(2, "2031-03-20", 102, "Werkstatt NAME", "Danke"), roh(3, "2032-01-25", 103, "Werkstatt WARTET", "Danke"),
             roh(4, "2032-01-02", 104, "Werkstatt Irgendwo", "PayPal Rechnung 710004", wert="2031-12-31"), roh(9, "2031-03-20", 109, "Werkstatt Irgendwo", "Rechnung 710009 Teil 2"),
             roh(15, "2031-03-20", 115, "Werkstatt Irgendwo", "VISA Rechnung 710015"),
             roh(17, "2031-03-20", 117, "Werkstatt Irgendwo", "Rechnung 710017"),
             roh(90, "2031-01-02", 7, "Kiosk", ""), roh(91, "2032-03-01", 8, "Kiosk", "")]
# So viele wie in einer echten Ablage und mit langen Zwecken: Der Container hat keinen Platz für Zwischendateien. In fremder Währung zählen sie beim Abgleich nicht.
umsaetze += [roh(n, "2031-04-01", 1, "Kiosk", "".join(f"Position {i} laut Auftrag 302-{n:07}-{i:07}, Artikel {n * i}. " for i in range(1, 17))) | {"transaction_amount": {"amount": "1.00", "currency": "USD"}}
             for n in range(1000, 6000)]
with ablage.ablage() as db:
    db.execute("INSERT INTO konten VALUES ('k', 'u', 0, NULL, '{}')")
    ablage.uebernimm(db, "k", [ablage.deute(r) for r in umsaetze], "2031-01-01", True)
PY
von_hand GEPRUEFT geprüft true
von_hand ANDERS Zahlungsdatum '"2031-03-11"'
von_hand GELEERT Zahlungsdatum '"2031-03-11"'
von_hand GELEERT Zahlungsdatum null
sende POST "documents/$(nr NOTIZ)/notes/" '{"note": "Bank: Zahlungsdatum 01.01.2031 eingetragen, glaube ich."}' >/dev/null || schlecht "Notiz von Hand"
MENSCH="Bank: Zahlungsdatum 01.01.2031 eingetragen, glaube ich."
anfang=$(stand) anfang_genau=$(stand genau)

# --- Zeigen ---
lauf zeigen
[ "$(stand genau)" = "$anfang_genau" ] || schlecht "zeigen ändert nichts"
grep -qxF "Beleg $(nr NUMMER): Zahlungsdatum 20.03.2031, Zahlungsart Onlinedienst eingetragen (Stufe 1, Rechnungsnummer)" "$ARBEIT/lauf" || schlecht "zeigen nennt, was käme ($(cat "$ARBEIT/lauf"))"
grep '^Beleg' "$ARBEIT/lauf" > "$ARBEIT/gezeigt"
[ ! -e "$DATEN/lesekopie/umsaetze.json" ] || schlecht "zeigen schreibt keine Kopie für Claude"
gut "zeigen nennt die geplanten Einträge und ändert nichts"

# --- Eintragen ---
lauf eintragen
[ "$(grep '^Beleg' "$ARBEIT/lauf")" = "$(cat "$ARBEIT/gezeigt")" ] || schlecht "eingetragen wird genau das Gezeigte"
VOLL="2031-03-20|Onlinedienst|Bank: Zahlungsdatum 20.03.2031, Zahlungsart Onlinedienst eingetragen (Stufe 1, Rechnungsnummer)."
ist NUMMER "$VOLL" "Datum und Art stehen am Beleg"
ist KARTE "2031-03-20|Karte|Bank: Zahlungsdatum 20.03.2031, Zahlungsart Karte eingetragen (Stufe 1, Rechnungsnummer)." "die Karte nennt der Umsatz"
ist NAME "2031-03-20|-|Bank: Zahlungsdatum 20.03.2031 eingetragen (Stufe 2, Name)." "eine unbekannte Zahlungsart bleibt leer"
ist WECHSEL "-|Onlinedienst|Bank: Zahlungsart Onlinedienst eingetragen; Zahlungsdatum offen, gebucht am 02.01.2032, Wertstellung 31.12.2031 (Stufe 1, Rechnungsnummer)." "über den Jahreswechsel bleibt das Datum offen"
ist SCHONDA "2031-03-20|Onlinedienst|Bank: Zahlungsdatum 20.03.2031 eingetragen (Stufe 1, Rechnungsnummer)." "nur Leeres wird gefüllt"
ist OHNEFELD "2031-03-20|fehlt|Bank: Zahlungsdatum 20.03.2031 eingetragen (Stufe 1, Rechnungsnummer)." "ein fehlendes Feld kommt nicht dazu"
gut "sichere Zahlungen stehen mit Datum, Art und Herkunft am Beleg"
KOPIE=$DATEN/lesekopie/umsaetze.json
[ "$(stat -c '%a %u' "$KOPIE")" = "600 $(stat -c %u "$DATEN/bank/umsaetze.sqlite")" ] || schlecht "die Kopie für Claude gehört dem Besitzer der Umsätze allein"
# zugeordnet <Betrag>: der Beleg, den die Kopie zu diesem Umsatz nennt
zugeordnet() { jq -r --arg b "$1" '[.umsaetze[] | select(.betrag == $b) | .beleg | tostring] | join(" ")' "$KOPIE"; }
[ "$(jq '.umsaetze | length' "$KOPIE")" = "$(python3 -c 'import sqlite3, sys; print(sqlite3.connect(sys.argv[1]).execute("SELECT count(*) FROM umsaetze").fetchone()[0])' "$DATEN/bank/umsaetze.sqlite")" ] || schlecht "die Kopie nennt jeden Umsatz"
[ "$(zugeordnet 101) $(zugeordnet 102)" = "$(nr NUMMER) $(nr NAME)" ] || schlecht "die Kopie nennt zum Umsatz den Beleg"
[ "$(zugeordnet 103) $(zugeordnet 7)" = "null null" ] || schlecht "ohne sichere Zahlung nennt die Kopie keinen Beleg"
[ "$(jq '[.umsaetze[] | select(.waehrung == "USD" and (.zweck | length) > 800)] | length' "$KOPIE")" = 5000 ] || schlecht "auch eine große Ablage mit langen Zwecken steht ganz in der Kopie"
# Einmal genügt, jede weitere Kopie dieser Größe dauert lange.
python3 -c 'import sqlite3, sys; db = sqlite3.connect(sys.argv[1]); db.execute("DELETE FROM umsaetze WHERE waehrung = ?", ("USD",)); db.commit()' "$DATEN/bank/umsaetze.sqlite" || schlecht "große Ablage wieder verkleinern"
gut "nach dem Eintragen liegt die Kopie für Claude bereit, mit dem Beleg zur Zahlung"
ist GEPRUEFT "-|-|" "Geprüftes bleibt"
ist ANDERS "2031-03-11|-|" "widerspricht ein Wert der Zahlung, kommt auch das andere Feld nicht aus ihr"
ist BAR "-|Bar|" "was bar bezahlt ist, steht nicht auf dem Konto"
ist GELEERT "-|Onlinedienst|Bank: Zahlungsart Onlinedienst eingetragen (Stufe 1, Rechnungsnummer)." "von Hand Geleertes bleibt leer"
for wort in TEIL WARTET OFFEN; do ist "$wort" "-|-|" "ohne sichere Zahlung bleibt alles leer"; done
ist NOTIZ "2031-03-20|Onlinedienst|$MENSCH / ${VOLL##*|}" "die Notiz eines Menschen zählt nicht als eigene"
nennt "geprüft, bleibt" GEPRUEFT
nennt "wartet auf weitere Umsätze" WARTET
nennt "Zahlungsdatum von Hand geleert, bleibt" GELEERT
nennt "Zahlungsdatum steht schon da, aber anders, bitte prüfen" ANDERS
nennt "Zahlungsart steht schon da, aber anders, bitte prüfen" BAR
nennt "Zahlungsart fehlt am Beleg, bleibt so" OHNEFELD
nennt "Zahlungsart nicht erkennbar, bleibt leer" NAME
nennt "Zahlungsdatum offen, Buchung und Wertstellung in zwei Jahren" WECHSEL
[ "$(jq '[.[].custom_fields[] | select(.value == true)] | length' <<< "$(stand)")" = 1 ] || schlecht "„geprüft“ setzt der Lauf nie"
gut "Geprüftes, von Hand Geändertes und Unklares bleibt und wird genannt"

nachher=$(stand genau)
lauf eintragen
! grep -q '^Beleg' "$ARBEIT/lauf" || schlecht "ein zweiter Lauf trägt nichts ein"
[ "$(stand genau)" = "$nachher" ] || schlecht "nach einem zweiten Lauf ist alles gleich, auch der Zeitpunkt der Änderung"
gut "ein zweiter Lauf ändert nichts"

# --- Ein unbrauchbarer Plan ---
mkdir "$ARBEIT/kaputt"
cp scripts/abgleich.sh scripts/abgleich_belege.py scripts/zahlungen.py scripts/lesekopie.py "$ARBEIT/kaputt/"
gueltig="{'beleg': $(nr OFFEN), 'tag': '2031-03-20', 'wertstellung': None, 'art': None, 'stufe': 1, 'grund': 'Name', 'warten': False}"
for plan in "[$gueltig, {'beleg': 1}]" "[$gueltig, 5]" "{}"; do
    # Erst alles lesen, sonst bricht schon das Lesen der Belege ab und nicht der Plan.
    echo "import json, sys; sys.stdin.read(); print(json.dumps($plan))" > "$ARBEIT/kaputt/abgleich.py"
    if [ "$plan" = "{}" ]; then echo 'import sys; sys.stdin.read(); print("kein Plan")' > "$ARBEIT/kaputt/abgleich.py"; fi
    if PROGRAMM=$ARBEIT/kaputt/abgleich.sh zahlungen eintragen >/dev/null; then schlecht "ein unbrauchbarer Plan bricht ab"; fi
    grep -q "Der Plan ist nicht lesbar" "$ARBEIT/fehler" || schlecht "der Lauf nennt den Grund ($(tail -n 3 "$ARBEIT/fehler"))"
done
[ "$(stand genau)" = "$nachher" ] || schlecht "ein unbrauchbarer Plan trägt nichts ein"
gut "ein unbrauchbarer Plan bricht ab, bevor etwas geschrieben wird"

# --- Eine Zahlung, die sich später als unsicher erweist ---
buche() { PYTHONDONTWRITEBYTECODE=1 python3 - "$DATEN/bank/umsaetze.sqlite" "$1" <<'PY' || schlecht "Umsatz buchen"; }
import contextlib, json, sqlite3, sys
with contextlib.closing(sqlite3.connect(sys.argv[1])) as db, db:
    if sys.argv[2] == "zurück":
        roh = {"remittance_information": ["Retoure Rechnung 710012"], "debtor": {"name": "Beispielbank"}}
        db.execute("INSERT INTO umsaetze (konto, tag, betrag, waehrung, richtung, roh) VALUES ('k', '2031-03-24', '112.00', 'EUR', 'CRDT', ?)", (json.dumps(roh),))
    else:
        db.execute("DELETE FROM umsaetze WHERE richtung = 'CRDT'")
PY
buche zurück
lauf eintragen
nennt "eingetragen, aber nicht mehr sicher, bitte prüfen" SPAETER
[ "$(stand genau)" = "$nachher" ] || schlecht "eine zurückgekommene Zahlung ändert nichts von selbst"
von_hand SPAETER geprüft true
lauf eintragen
! grep -q "nicht mehr sicher" "$ARBEIT/lauf" || schlecht "einen geprüften Beleg nennt der Lauf nicht jedes Mal wieder"
von_hand SPAETER geprüft false
nachher=$(stand genau)
buche weg
gut "kommt eine eingetragene Zahlung zurück, nennt der Lauf den Beleg, bis er geprüft ist"

# --- Ein Fehler in der Datenbank ---
im_archiv <<'PY' >/dev/null || schlecht "Störung einbauen"
from django.db import connection
with connection.cursor() as c:
    c.execute("CREATE FUNCTION stoere() RETURNS trigger AS $$ BEGIN RAISE EXCEPTION 'Geheimer Belegtext'; END $$ LANGUAGE plpgsql")
    c.execute("CREATE TRIGGER stoere BEFORE UPDATE ON documents_customfieldinstance FOR EACH ROW EXECUTE FUNCTION stoere()")
PY
if zahlungen zuruecknehmen "$(nr NUMMER)" >/dev/null; then schlecht "ein Fehler in der Datenbank bricht ab"; fi
if grep -qE "Geheimer|Traceback" "$ARBEIT/fehler"; then schlecht "die Fehlermeldung nennt keinen Inhalt"; fi
grep -q "ABGLEICH: " "$ARBEIT/fehler" || schlecht "der Fehler wird gemeldet"
im_archiv <<'PY' >/dev/null || schlecht "Störung ausbauen"
from django.db import connection
with connection.cursor() as c:
    c.execute("DROP TRIGGER stoere ON documents_customfieldinstance")
    c.execute("DROP FUNCTION stoere()")
PY
[ "$(stand genau)" = "$nachher" ] || schlecht "nach einem Fehler ist nichts halb geändert"
gut "ein Fehler in der Datenbank ändert nichts und verrät keinen Inhalt"

# --- Zurücknehmen, nachdem Menschen weitergearbeitet haben ---
von_hand SPAETER Zahlungsart "\"$(art Karte)\""
von_hand KARTE geprüft true
api "documents/$(nr GELOESCHT)/notes/?id=$(notiznummer GELOESCHT)" -X DELETE >/dev/null || schlecht "Notiz löschen"
vor_rueck=$(stand) kopie_vorher=$(stat -c '%i %Y' "$KOPIE")
lauf zuruecknehmen "$(nr NUMMER)"
ist NUMMER "-|-|" "ein genannter Beleg ist wieder leer"
[ "$(stand | jq --argjson n "$(nr NUMMER)" 'map(select(.id != $n))')" = "$(jq -S --argjson n "$(nr NUMMER)" 'map(select(.id != $n))' <<< "$vor_rueck")" ] || schlecht "die anderen bleiben, wie sie sind"
lauf zuruecknehmen
ist SPAETER "-|Karte|" "ein seither von Hand geänderter Wert bleibt"
ist KARTE "2031-03-20|Karte|Bank: Zahlungsdatum 20.03.2031, Zahlungsart Karte eingetragen (Stufe 1, Rechnungsnummer)." "seither Geprüftes bleibt samt Notiz"
ist GELOESCHT "2031-03-20|Onlinedienst|" "ohne Notiz ändert die Rücknahme nichts"
nennt "Zahlungsart seither geändert, bleibt" SPAETER
nennt "geprüft, bleibt" KARTE
nennt "Notiz gelöscht, die Werte stehen noch da" GELOESCHT
nennt "schon zurückgenommen" NUMMER
ausser=$(jq -n --argjson a "$(nr SPAETER)" --argjson b "$(nr KARTE)" --argjson c "$(nr GELOESCHT)" '[$a, $b, $c]')
ohne() { jq -S --argjson a "$ausser" 'map(select(.id as $i | $a | index($i) | not))'; }
[ "$(stand | ohne)" = "$(ohne <<< "$anfang")" ] || schlecht "alle anderen Belege sind genau wie vor dem Eintragen"
[ "$(stat -c '%i %Y' "$KOPIE")" = "$kopie_vorher" ] || schlecht "die Rücknahme lässt die Kopie für Claude, wie sie ist"
gut "die Rücknahme stellt den Stand davor her, Arbeit von Menschen bleibt"

nachher=$(stand genau)
lauf zuruecknehmen
[ "$(stand genau)" = "$nachher" ] || schlecht "eine zweite Rücknahme ändert nichts"
lauf eintragen
[ "$(stand genau)" = "$nachher" ] || schlecht "Zurückgenommenes kommt nicht von selbst wieder"
lauf eintragen "$(nr NUMMER)" "$(nr OFFEN)"
ist NUMMER "$VOLL" "ausdrücklich genannt kommt es wieder"
nennt "keine sichere Zahlung" OFFEN
ist NAME "-|-|" "nicht genannte Belege bleiben"
lauf zuruecknehmen "$(nr NUMMER)"
ist NUMMER "-|-|" "auch das lässt sich zurücknehmen"
lauf zuruecknehmen "$(nr GELOESCHT)"
ist GELOESCHT "-|-|" "ausdrücklich genannt geht es auch ohne Notiz"
gut "Zurückgenommenes bleibt es, bis jemand den Beleg nennt"

# --- Papierkorb ---
in_den_papierkorb() { api "documents/$(nr PAPIERKORB)/" -X DELETE >/dev/null || schlecht "in den Papierkorb legen"; }
zurueckholen() { sende POST trash/ "{\"action\": \"restore\", \"documents\": [$(nr PAPIERKORB)]}" >/dev/null || schlecht "aus dem Papierkorb holen"; }
in_den_papierkorb
lauf eintragen "$(nr PAPIERKORB)"
lauf zuruecknehmen "$(nr PAPIERKORB)"
zurueckholen
ist PAPIERKORB "-|-|" "eine zurückgenommene Notiz kommt aus dem Papierkorb nicht wieder"
lauf eintragen "$(nr PAPIERKORB)"
in_den_papierkorb
lauf zuruecknehmen
zurueckholen
ist PAPIERKORB "$VOLL" "was im Papierkorb lag, kommt mit Werten und Notiz zurück"
lauf zuruecknehmen "$(nr PAPIERKORB)"
ist PAPIERKORB "-|-|" "danach lässt es sich zurücknehmen"
gut "der Papierkorb bringt Belege unverändert zurück"

# --- Nichts wird angestoßen: kein Ablauf, kein Einordnen, kein Hinweis an Claude ---
MARKE="angestoßen"
# aufgaben <Muster>: So oft hat das Archiv eine solche Aufgabe angenommen.
aufgaben() { archiv exec -T webserver cat /usr/src/paperless/data/log/celery.log | grep -cE "Task [A-Za-z_.]*($1)\\[[^]]*\\] received" || true; }
warte_auf() { for _ in {1..60}; do [ "$(aufgaben "$1")" -ge "$2" ] && return; sleep 1; done; schlecht "$3"; }
markiert() { api "documents/$(nr NUMMER)/" | jq --argjson marke "$(api 'tags/?page_size=100' | jq --arg m "$MARKE" '.results[] | select(.name == $m) | .id')" '.tags | index($marke) != null'; }
# Das Feld legt ordnung.sh nur mit eingerichtetem Claude an.
im_archiv <<PY >/dev/null || schlecht "Ablauf anlegen"
from documents.models import CustomField, Tag, Workflow, WorkflowAction, WorkflowTrigger
CustomField.objects.create(name="Hinweis an Claude", data_type="longtext")
ablauf = Workflow.objects.create(name="Bei jeder Änderung", order=9, enabled=True)
ablauf.triggers.add(WorkflowTrigger.objects.create(type=WorkflowTrigger.WorkflowTriggerType.DOCUMENT_UPDATED))
aktion = WorkflowAction.objects.create(type=WorkflowAction.WorkflowActionType.ASSIGNMENT)
aktion.assign_tags.add(Tag.objects.create(name="$MARKE"))
ablauf.actions.add(aktion)
PY
api 'custom_fields/?page_size=100' > "$ARBEIT/feldliste"
# Die Gegenprobe: Speichert ein Mensch, läuft beides an. Ohne Claude bleibt der Hinweis offen.
sende PATCH "documents/$(nr NUMMER)/" "$(api "documents/$(nr NUMMER)/" | jq --argjson feld "$(kennung "Hinweis an Claude")" \
    '{custom_fields: ([.custom_fields[] | select(.field != $feld)] + [{field: $feld, value: "Bitte ansehen"}])}')" >/dev/null || schlecht "Hinweis von Hand"
warte_auf lies_hinweis 1 "ein Hinweis von Hand stößt Claude an"
[ "$(markiert)" = true ] || schlecht "eine Änderung von Hand löst den Ablauf aus"
im_archiv <<PY >/dev/null || schlecht "Marke entfernen"
from documents.models import Document, Tag
Document.objects.get(pk=$(nr NUMMER)).tags.remove(Tag.objects.get(name="$MARKE"))
PY
gelesen=$(aufgaben 'lies_hinweis|lies_steuerfelder') gesucht=$(aufgaben index_document)
lauf eintragen "$(nr NUMMER)"
ist NUMMER "$VOLL" "mit offenem Hinweis wird ebenso eingetragen"
lauf zuruecknehmen "$(nr NUMMER)"
warte_auf index_document $((gesucht + 2)) "die Suche kennt den neuen Stand"
[ "$(markiert)|$(aufgaben 'lies_hinweis|lies_steuerfelder')" = "false|$gelesen" ] || schlecht "Eintragen und Zurücknehmen stoßen nichts an"
gut "Eintragen und Zurücknehmen lösen keinen Ablauf, kein Einordnen und keinen Hinweis an Claude aus"

for wort in Werkstatt WECHSEL 7100 101 114,00 EUR Danke Kiosk PayPal; do
    ! grep -qF "$wort" "$ARBEIT/ausgabe" || schlecht "die Ausgabe nennt keine Namen, Beträge und Nummern der Zahlungen, nicht $wort"
done
gut "die Ausgabe nennt nur Belegnummern, Tage und Zahlungsarten"
echo "Alle Prüfungen bestanden."
