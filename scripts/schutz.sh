#!/usr/bin/env bash
# Prüft auf Geheimnisse (gitleaks), auf Begriffe einer privaten Sperrliste und auf Sitzungslinks von Claude.
# Aufruf: schutz.sh index | nachricht <datei> | historie [<commit>...] | push (Zeilen von git auf stdin)
# Die Sperrliste liegt außerhalb des Repos, ein Begriff je Zeile, # leitet Kommentare ein.
# Begriffe gelten auch als Wortteil, mit vorangestelltem = nur als ganzes Wort.
#   git config schutz.sperrliste <pfad>   (sonst ~/.config/paperless-steuerarchiv/sperrliste.txt)
# Ohne Sperrliste oder gitleaks wird angehalten. Treffer werden nie im Wortlaut ausgegeben.
set -euo pipefail

fehler() { echo "SCHUTZ: $*" >&2; exit 1; }

WURZEL=$(git rev-parse --show-toplevel)
cd "$WURZEL"
LISTE=$(git config --path --get schutz.sperrliste || echo "$HOME/.config/paperless-steuerarchiv/sperrliste.txt")
[ -r "$LISTE" ] || fehler "Sperrliste fehlt: $LISTE (anlegen, sie darf leer sein; siehe README)"
case "$(cd "$(dirname "$LISTE")" && pwd -P)/" in
    "$(pwd -P)"/*) fehler "Die Sperrliste muss außerhalb des Repos liegen" ;;
esac
command -v gitleaks >/dev/null || fehler "gitleaks ist nicht installiert (siehe README)"

# Umlaute in Dateinamen lesbar ausgeben, sonst greift die Sperrliste dort nicht.
git() { command git -c core.quotepath=false "$@"; }

ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT
sed -e 's/\r$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$LISTE" | { grep -v -e '^#' -e '^$' || true; } > "$ARBEIT/alle"
{ grep -v '^=' "$ARBEIT/alle" || true; } > "$ARBEIT/liste"
sed -n 's/^=[[:space:]]*\(.\)/\1/p' "$ARBEIT/alle" > "$ARBEIT/woerter"

# $1 = Begriffe, $2 = Datei mit zu prüfendem Text, $3 = Bezeichnung, $4 = -w für ganze Wörter
abgleich() {
    local anzahl status=0
    # Bei leerer Liste gibt grep keine Anzahl aus.
    [ -s "$1" ] || return 0
    anzahl=$(grep -a -i -F ${4:+"$4"} -c -f "$1" -- "$2") || status=$?
    [ "$status" -le 1 ] || fehler "Abgleich mit der Sperrliste ist gescheitert ($3)"
    [ "$anzahl" = 0 ] || fehler "$anzahl Zeile(n) mit Begriffen der Sperrliste in: $3"
}

# Claude Code hängt solche Links von selbst an Commits und Pull Requests.
# $1 = Datei mit zu prüfendem Text, $2 = Bezeichnung
keine_sitzungslinks() {
    local status=0
    grep -a -i -q -E 'claude\.ai/code/session_|claude-session[:]' -- "$1" || status=$?
    [ "$status" -le 1 ] || fehler "Suche nach Sitzungslinks ist gescheitert ($2)"
    [ "$status" = 1 ] || fehler "Sitzungslink von Claude in: $2 (Link oder Zeile entfernen)"
}

# $1 = Datei mit zu prüfendem Text, $2 = Bezeichnung
gegen_liste() {
    keine_sitzungslinks "$1" "$2"
    abgleich "$ARBEIT/liste" "$1" "$2"
    abgleich "$ARBEIT/woerter" "$1" "$2" -w
}

# Binärdateien lassen sich nicht verlässlich prüfen und gehören nicht ins Repo.
keine_binaerdateien() {
    if grep -q -a -E '^-[[:space:]]-[[:space:]]' "$1"; then
        fehler "Binärdatei in: $2 (Testbelege werden aus Text erzeugt)"
    fi
}

pruefe_index() {
    git diff --cached --no-ext-diff --no-textconv --numstat > "$ARBEIT/zahlen"
    keine_binaerdateien "$ARBEIT/zahlen" "vorgemerkte Änderungen"
    git diff --cached --no-ext-diff --no-textconv --no-color -U0 --diff-filter=d > "$ARBEIT/text"
    git var GIT_AUTHOR_IDENT >> "$ARBEIT/text"
    git var GIT_COMMITTER_IDENT >> "$ARBEIT/text"
    gegen_liste "$ARBEIT/text" "vorgemerkte Änderungen"
    gitleaks git --staged --redact --no-banner --log-level error . >&2 || fehler "gitleaks: Geheimnis in vorgemerkten Änderungen"
}

pruefe_historie() {
    local commit=$1
    git log -m --root --no-ext-diff --no-textconv --numstat --format= "$commit" > "$ARBEIT/zahlen"
    keine_binaerdateien "$ARBEIT/zahlen" "Historie"
    git log -m --root --no-ext-diff --no-textconv --no-color -p --format='%an %ae %cn %ce%n%B' "$commit" > "$ARBEIT/text"
    gegen_liste "$ARBEIT/text" "Historie"
    gitleaks git --redact --no-banner --log-level error --log-opts="-m $commit" . >&2 || fehler "gitleaks: Geheimnis in der Historie"
}

case "${1:-}" in
    index) pruefe_index ;;
    nachricht) gegen_liste "$2" "Commit-Nachricht" ;;
    historie)
        shift
        # Ohne Angabe: alle Zweige und Tags. Hashes enthalten keine Leerzeichen.
        # shellcheck disable=SC2046
        [ $# -gt 0 ] || set -- $(git for-each-ref --format='%(objectname)')
        for commit in "$@"; do pruefe_historie "$commit"; done ;;
    push)
        while read -r lokal_ref lokal_sha fern_ref _; do
            [[ "$lokal_sha" =~ ^0+$ ]] && continue
            echo "$lokal_ref $fern_ref" > "$ARBEIT/ref"
            if [ "$(git cat-file -t "$lokal_sha")" = tag ]; then git cat-file tag "$lokal_sha" >> "$ARBEIT/ref"; fi
            gegen_liste "$ARBEIT/ref" "Name oder Text von Zweig/Tag"
            pruefe_historie "$lokal_sha"
        done ;;
    *) fehler "Aufruf: schutz.sh index | nachricht <datei> | historie [<commit>...] | push" ;;
esac
