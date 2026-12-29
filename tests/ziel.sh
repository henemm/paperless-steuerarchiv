#!/usr/bin/env bash
# Gemeinsamer Teil der Probeläufe, wird eingebunden: stellt ein Sicherungsziel nach, das nur Anfügen erlaubt.
# Aufruf: stelle_ziel_nach <Containername> <Port> <leerer Ordner> <Zugangsdatei>
stelle_ziel_nach() {
    local image=docker.io/restic/rest-server:0.15.0@sha256:5922067eb6f1ed8a632bc56101677ab4968a3b88a28806423e95ebb5eeecdebb kennwort
    kennwort=$(head -c 18 /dev/urandom | base64 | tr -d '/+=')
    docker run --rm --network none --entrypoint htpasswd "$image" -nbB archiv "$kennwort" > "$3/.htpasswd"
    docker run -d --name "$1" -p "127.0.0.1:$2:8000" -v "$3:/data" -e OPTIONS="--append-only --private-repos" "$image" >/dev/null
    printf 'RESTIC_REPOSITORY=rest:http://127.0.0.1:%s/archiv/\nRESTIC_REST_USERNAME=archiv\nRESTIC_REST_PASSWORD=%s\n' "$2" "$kennwort" > "$4"
}
