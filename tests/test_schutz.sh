#!/usr/bin/env bash
# Prüft die Schutzprüfungen in einem Wegwerf-Repo mit erfundenen Werten.
set -uo pipefail
QUELLE=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
rot=0
erwarte() { # erwarte ok|stopp <Name> <Befehl...>
    local soll=$1 name=$2 ist=ok; shift 2
    "$@" > "$T/aus" 2>&1 || ist=stopp
    if [ "$ist" = stopp ] && [ "$soll" = stopp ] && ! grep -q 'SCHUTZ:' "$T/aus"; then ist="stopp ohne Schutzmeldung"; fi
    if [ "$ist" = "$soll" ]; then echo "ok    $name"; else echo "FEHLT $name (soll $soll, ist $ist)"; cat "$T/aus"; rot=1; fi
}
# Zusammengesetzt, damit diese Datei selbst kein Geheimnis enthält.
GEHEIM="ghp""_$(printf 'aB3dE6gH9jK2mN5pQ8sT1vW4yZ7bC0eF3hJ6')"

# Ebenso die Sitzungslinks, die Claude Code von selbst an Texte hängt.
LINK="https://claude"".ai/code/session_01Beispiel"
ZEILE="Claude-Session"": unbekannt"

mkdir "$T/repo"; cd "$T/repo" || exit 1
git init -q -b main; git init -q --bare "$T/fern.git"; git remote add origin "$T/fern.git"
git config user.name test; git config user.email test@example.invalid
cp -R "$QUELLE/.githooks" "$QUELLE/scripts" .; git config core.hooksPath .githooks
git config schutz.sperrliste "$T/liste.txt"

echo a > a.txt; git add .
erwarte stopp "ohne Sperrliste" git commit -qm eins
printf '# nur ein Kommentar\n\n' > "$T/liste.txt"
erwarte ok "leere Sperrliste" scripts/schutz.sh index
printf '# Kommentar\n\n  Musterfrau \r\nÜberseeweg\n' > "$T/liste.txt"
erwarte ok "harmloser Commit" git commit -qm eins
erwarte ok "harmloser Push" git push -q origin main

echo "token = \"$GEHEIM\"" > b.txt; git add b.txt
erwarte stopp "Geheimnis beim Commit" git commit -qm zwei
grep -q "$GEHEIM" "$T/aus" && { echo "FEHLT Geheimnis steht in der Ausgabe"; rot=1; }
git commit -qnm zwei
erwarte stopp "Geheimnis beim Push" git push -q origin main
git rm -q b.txt; git commit -qnm drei
erwarte stopp "gelöschtes Geheimnis in der Historie" git push -q origin main
git reset -q --hard origin/main

echo "Rechnung an musterFRAU" > c.txt; git add c.txt
erwarte stopp "Sperrwort beim Commit" git commit -qm zwei
git commit -qnm zwei
erwarte stopp "Sperrwort beim Push" git push -q origin main
git reset -q --hard origin/main
echo x > "überseeweg.txt"; git -c core.quotepath=true add .
erwarte stopp "Sperrwort im Dateinamen" git commit -qm zwei
git reset -q --hard origin/main

echo x > d.txt; git add d.txt
erwarte stopp "Sperrwort in der Nachricht" git commit -qm "für Musterfrau"
erwarte stopp "Sperrwort als Autor" git commit -qm zwei --author="Musterfrau <x@example.invalid>"
git reset -q --hard origin/main
erwarte stopp "Sperrwort im Zweignamen" git push -q origin main:refs/heads/musterfrau
git tag -a v1 -m "Musterfrau"
erwarte stopp "Sperrwort im Tag" git push -q origin v1
git tag -d v1 >/dev/null

# Auch bei leerer Sperrliste, denn so läuft die Prüfung auf GitHub.
: > "$T/liste.txt"
echo x > g.txt; git add g.txt
erwarte stopp "Sitzungslink in der Nachricht" git commit -qm "zwei" -m "$LINK"
erwarte stopp "Sitzungszeile in der Nachricht" git commit -qm "zwei" -m "$ZEILE"
echo "Siehe $LINK." | tr "[:lower:]" "[:upper:]" > "$T/text"
erwarte stopp "Sitzungslink in einem Text" scripts/schutz.sh nachricht "$T/text"
echo "Sitzungslinks und die Zeile Claude-Session weglassen, siehe https://claude.ai/code" > "$T/text"
erwarte ok "Text über Sitzungslinks" scripts/schutz.sh nachricht "$T/text"
echo "$LINK" > g.txt; git add g.txt
erwarte stopp "Sitzungslink in einer Datei" git commit -qm zwei
echo x > g.txt; git add g.txt; git commit -qnm "zwei" -m "$ZEILE"
erwarte stopp "Sitzungszeile beim Push" git push -q origin main
erwarte stopp "Sitzungszeile in der Historie" scripts/schutz.sh historie
git reset -q --hard origin/main

printf 'Musterfrau\n=Tina\n=\n' > "$T/liste.txt"
echo "Kantinabetrieb" > f.txt; git add f.txt
erwarte ok "ganzes Wort nur als Wortteil" scripts/schutz.sh index
echo "Gruß an tina." > f.txt; git add f.txt
erwarte stopp "ganzes Wort" scripts/schutz.sh index
echo "an Musterfrauen" > f.txt; git add f.txt
erwarte stopp "Begriff ohne = auch als Wortteil" scripts/schutz.sh index
echo "tina" > "$T/nachricht"
erwarte stopp "ganzes Wort in der Nachricht" scripts/schutz.sh nachricht "$T/nachricht"
git reset -q --hard origin/main

printf '\0\1\2' > e.bin; git add e.bin
erwarte stopp "Binärdatei" git commit -qm zwei
git reset -q --hard origin/main
cp "$T/liste.txt" liste.txt; git config schutz.sperrliste "$PWD/liste.txt"
erwarte stopp "Sperrliste im Repo" scripts/schutz.sh index
git config schutz.sperrliste "$T/liste.txt"; rm liste.txt
erwarte ok "ganze Historie sauber" scripts/schutz.sh historie
exit $rot
