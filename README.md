# paperless-steuerarchiv

Privates Dokumentenarchiv für Haus und Steuer auf Basis von [Paperless-ngx](https://docs.paperless-ngx.com/), erreichbar nur über [Tailscale](https://tailscale.com/), mit verschlüsselter Sicherung und Jahresliste je Steuerjahr.

*A private archive for household and tax documents built on Paperless-ngx. The English guide follows with the first usable version.*

**Stand:** im Aufbau, noch nicht installierbar.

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
