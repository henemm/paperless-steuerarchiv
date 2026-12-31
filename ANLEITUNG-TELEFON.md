# Das Archiv am iPhone

Belege suchen, ansehen und hochladen geht mit der App [Swift Paperless](https://github.com/paulgessinger/swift-paperless). Sie ist kostenlos, quelloffen und nicht vom Paperless-Projekt selbst, sondern von einem unabhängigen Entwickler. Du brauchst mindestens iOS 17.2.

## Einmal einrichten

1. **Tailscale** auf dem iPhone anmelden und eingeschaltet lassen. Ohne Tailscale ist das Archiv nicht erreichbar.
2. **Swift Paperless** aus dem App Store laden und öffnen.
3. Unter „Anonyme Nutzungsdaten teilen“ **„Nicht teilen“** wählen, dann „Los geht’s“.
4. **Adresse** eingeben: dieselbe, unter der du das Archiv im Browser öffnest. `https://` steht schon davor. Dann „Weiter“.
5. **Benutzername und Kennwort** wie im Browser eingeben, dann „Einloggen“. Das Kennwort speichert die App nicht. Nimm das Alltagskonto, nicht das Verwalterkonto. Verlangt dein Konto einen zweiten Code, fragt sie danach.

## Suchen und ansehen

Ins Feld „Suchen“ ein Wort tippen, das auf dem Beleg steht, etwa den Namen einer Firma oder „Gastherme“. Gesucht wird im ganzen Text, auch in gescannten Seiten. Ein Tipp auf den Beleg öffnet ihn.

## Hochladen

**Aus einer anderen App** (Fotos, Dateien, Mail): Foto oder PDF öffnen, „Teilen“ antippen, **„Paperless“** wählen, dann „Speichern“. Höchstens zehn auf einmal. Fehlt „Paperless“ in der Auswahl, steht es hinter „Mehr“.

**In der App** über das Pluszeichen oben rechts: „Dokument scannen“, „Dokument importieren“ oder „Fotos importieren“.

**Datum:** Beim Teilen ist als „Erstellt am“ schon heute eingetragen. Tippe auf das × daneben, dann liest das Archiv das Datum vom Beleg selbst ab.

Nach dem Hochladen braucht das Archiv einen Moment, um den Text zu lesen. Danach findest du den Beleg über die Suche.

## Was die App wohin sendet

- **Anmeldung und Belege** gehen nur an dein eigenes Archiv.
- **Neuerungen:** Nach einer neuen Fassung holt die App eine Seite mit den Änderungen von `swift-paperless.app` (liegt bei GitHub). Auch Versionshinweise und Datenschutzerklärung kommen von GitHub. Dabei sehen diese Dienste die Internetadresse des Telefons, aber nichts aus dem Archiv.
- **Nutzungsdaten** nur, wenn du „Teilen“ wählst. Du kannst das in den Einstellungen der App jederzeit ändern.
- **Trinkgeld** an den Entwickler läuft über Apple, Absturzberichte nur, wenn du sie in den iPhone-Einstellungen erlaubt hast.

Geprüft an Fassung 1.12.0 mit Paperless-ngx 3.6.3.

## Telefon verloren

Das Telefon in der Verwaltung von Tailscale entfernen, dann kommt es nicht mehr ans Archiv. Danach in der Oberfläche des Archivs unter deinem Profil einen neuen API-Schlüssel erzeugen. Belege, die du in der App „offline behalten“ hast, liegen weiter auf dem Telefon, geschützt durch dessen Sperre.
