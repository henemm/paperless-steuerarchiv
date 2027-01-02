# paperless-steuerarchiv

[Deutsch](README.md) · English

A private archive for household and tax documents built on [Paperless-ngx](https://docs.paperless-ngx.com/), reachable only through [Tailscale](https://tailscale.com/), with encrypted backups and separate access for Claude.

**Status:** young, but usable. Archive, backup, filing scheme, import and the accounts for Claude run on one server and have been tried with made-up documents, including a restore and a reboot. The connection for Claude has so far only been tested with a simulated GitHub, not yet from the internet. There is no yearly list per tax year yet.

The scripts print their messages in German. Text recognition is set to German and English. If this guide and the German one differ, the German one applies.

## Setup

Requirements: a Linux server with systemd, nftables, Docker 28 or later and a current Docker Compose, signed in to your Tailscale network, about 7 GB of space for the programs and up to 4.4 GB of memory (importing 50 documents at once used about 2.3 GB). You also need an empty drive for the data (such as an extra volume from your provider) and a second computer in your own network that helps with unlocking.

Run all commands in the project folder: `git clone https://github.com/henemm/paperless-steuerarchiv.git && cd paperless-steuerarchiv`

1. **Second computer:** Install the key service [Tang](https://github.com/latchset/tang) (Debian, Ubuntu: `apt install tang`, then `systemctl enable --now tangd.socket`), make it reachable for the server only, and back up its keys (`/var/db/tang` or `/var/lib/tang`). If they are deleted, only the emergency passphrase will help. `tang-show-keys <port>` shows the fingerprint there.
2. **Encrypt the drive:** On the server, run `sudo apt install clevis clevis-luks`, look up the name of the empty drive with `lsblk`, then
   `sudo scripts/laufwerk-anlegen.sh /dev/<drive> http://<second computer>:<port> <fingerprint>`
   You choose an emergency passphrase in this step. Keep it in your password manager.
3. **Prepare the data folder,** without sudo: `scripts/einrichten.sh /srv/archiv`
4. Edit `/srv/archiv/konfiguration/archiv.conf`: `ARCHIV_PORT` is a free port, `ARCHIV_URL` the future address `https://<server>.<your-network>.ts.net:<port>`. `tailscale status --json | jq -r .Self.DNSName` shows the name (leave out the trailing dot). Template: [archiv.conf.example](archiv.conf.example).
5. **Start:** `sudo scripts/dienst.sh einrichten`. Run it again after every new version.
6. **Create the admin account** before other devices can connect: `sudo docker exec -it steuerarchiv-webserver-1 createsuperuser`. As long as there is no account, anyone who reaches the address can create it. It is for maintenance only; for daily use, set up the [everyday accounts](#everyday-account-and-second-factor) next.
7. **Share it** as described in the next section. Until then the archive is reachable only on the server itself.

To stop and start it by hand: `sudo systemctl stop steuerarchiv` and `sudo systemctl start steuerarchiv`. Stopping also locks the drive, unless it is still in use, for example by a terminal in that folder. Check with `systemctl status steuerarchiv`. A [shared drive](#share-the-drive-with-other-services) always stays unlocked.

### Share it with your own devices

The archive is reachable only inside your own Tailscale network, never from the internet.

1. In the Tailscale admin console, under “DNS”, turn on MagicDNS and “HTTPS Certificates”. The server's name will then appear in public certificate logs. That does not make it reachable.
2. Under “Access controls”, define who may open the archive. This example allows only the owner of the network:

   ```json
   "hosts":  { "archiv": "<Tailscale address of the server>" },
   "grants": [ { "src": ["autogroup:owner"], "dst": ["archiv"], "ip": ["tcp:<port>"] } ],
   "tests":  [ { "src": "<your login>",   "accept": ["archiv:<port>"] },
               { "src": "<someone else>", "deny":   ["archiv:<port>"] } ]
   ```

   Rules add up: as long as another rule allows everything (`"src": ["*"], "dst": ["*"]`, the default in new networks), this one restricts nothing. The second test reveals that. For `<someone else>`, use another account or, if you are on your own, a tag such as `tag:server`. All of the owner's devices without a tag count as the owner too, so servers that should not open the archive need one. Before you remove the general rule, create rules for everything else you use, including your own access to the server.
3. On the server, run `sudo tailscale serve --bg --https=<port> http://127.0.0.1:<port>` with the port from `archiv.conf`. This survives restarts. Never use `tailscale funnel`: it opens the archive to the whole internet. `tailscale serve status` must show “tailnet only”.
4. Open the address from `ARCHIV_URL` in your browser and sign in.
5. **Check from outside:** From another network, for example over your mobile phone and without Tailscale, run `nmap -Pn -p- <public address>` and for IPv6 `nmap -6 -Pn -p- <public IPv6 address>`, once before step 3 and once after it. No port may have been added.

To undo this: `sudo tailscale serve --https=<port> off`.

### After a restart

The startup service gets help from the second computer, unlocks the drive and only then starts Paperless. The second computer cannot open the drive on its own, and the finished key never travels over the network.

If the second computer does not answer, the archive stays locked and nothing is written. The server itself starts normally. The attempt is repeated every minute. If you want to be notified after 15 minutes, place an executable program at `/etc/steuerarchiv/melden`: it is given the problem once, as a sentence, which it can send by mail, for example. `journalctl -u steuerarchiv` shows the reason too.

If the second computer is lost, use the emergency passphrase (for a shared drive, see the next section): `sudo cryptsetup open "$(. /etc/steuerarchiv/laufwerk.conf; echo "$ARCHIV_LAUFWERK")" archiv`, then `sudo systemctl start steuerarchiv`. This lasts until the next stop or restart. To make unlocking automatic again, enroll a new second computer (`<drive>` is the value from `/etc/steuerarchiv/laufwerk.conf`):

1. `sudo clevis luks list -d <drive>` shows the number of the old entry.
2. `sudo clevis luks bind -d <drive> tang '{"url":"http://<new computer>:<port>","thp":"<fingerprint>"}'` asks for the emergency passphrase.
3. `sudo clevis luks unbind -d <drive> -s <old number>` removes the old one. This matters after a theft, because otherwise the old computer keeps helping to unlock the drive.

If the drive moves to a new server, do not encrypt it again. All you need is the empty folder, locked with `sudo chattr +i /srv/archiv`, and the file `/etc/steuerarchiv/laufwerk.conf` with two lines, `ARCHIV_LAUFWERK=/dev/disk/by-uuid/<ID from sudo cryptsetup luksUUID>` and `ARCHIV_DATEN=/srv/archiv`. Then unlock it, mount it with `sudo mount /dev/mapper/archiv /srv/archiv` and run `sudo scripts/dienst.sh einrichten`.

If a power failure interrupts the encryption, the script will consider the drive in use the next time. After any other interruption it cleans up by itself.

Encryption protects the drive and copies of it whenever the second computer cannot be reached. It does not protect against someone who breaks into the running server.

### Share the drive with other services

If the encrypted drive holds several services, one of them, or a separate service for all of them, unlocks it. The archive then uses only its own volume, for example an LVM logical volume, and never locks the drive. This replaces steps 1 and 2 under “Setup”:

1. **Create the volume:** `sudo lvcreate -L <size> -n archiv <group>`, then `sudo mkfs.ext4 -m 0 /dev/mapper/<group>-archiv`. LVM doubles hyphens within names; `ls /dev/mapper` shows the exact name. The archive rejects a volume that is not on an encrypted drive.
2. **Mount it:** `sudo mkdir -p /srv/archiv && sudo chattr +i /srv/archiv`, then `sudo mount -o nodev,nosuid /dev/mapper/<group>-archiv /srv/archiv` and `sudo chown "$(id -un):" /srv/archiv && sudo chmod 700 /srv/archiv`. The locked empty folder prevents anything from being written unencrypted while the volume is missing.
3. **Enter it** in `/etc/steuerarchiv/laufwerk.conf`; create the folder first with `sudo mkdir -p /etc/steuerarchiv`:

   ```
   ARCHIV_LAUFWERK=/dev/disk/by-uuid/<ID from sudo cryptsetup luksUUID>
   ARCHIV_DATEN=/srv/archiv
   ARCHIV_GERAET=/dev/mapper/<group>-archiv
   ARCHIV_OEFFNET_SELBST=nein
   ```

4. **Set the order** in `/etc/systemd/system/steuerarchiv.service.d/laufwerk.conf`, creating this folder first with `sudo mkdir -p` as well, then `sudo systemctl daemon-reload`:

   ```
   [Unit]
   Wants=<service that unlocks the drive>.service
   After=<service that unlocks the drive>.service
   ```

Continue with step 3 under “Setup”.

- **Stopping** only unmounts the archive's volume. The drive stays unlocked and the other services keep running. Likewise, the archive is not affected when they stop, as long as the drive stays unlocked.
- **Not unlocked yet:** the archive tries again every minute and notifies you once after 15 minutes, as above. Unlocking is up to the other service, so that one should keep trying too.
- **Emergency passphrase:** `sudo cryptsetup open <drive> <name>` with the name the other service uses, with LVM then `sudo vgchange -ay <group>`, then `sudo systemctl start steuerarchiv`.
- **Changing it:** only change the last two lines in `laufwerk.conf` while the archive is stopped.
- **Restoring:** mount the empty volume first, as in step 2; on a new server, do steps 3 and 4 as well.

## On the phone

Search, view and upload documents on an iPhone with the free, open-source app [Swift Paperless](https://github.com/paulgessinger/swift-paperless), no custom app needed. It is reachable only while Tailscale is on. Choose not to share usage data on first start. Step-by-step guide (German): [ANLEITUNG-TELEFON.md](ANLEITUNG-TELEFON.md).

## Organising

`sudo scripts/ordnung.sh einrichten` sets up a scheme for house and tax documents in the running archive. The names are German:

- **Tags:** "Haus" (house) and "Steuer" (tax) for the area; a document can have both, such as a tradesman's invoice. "für Steuerberater" (for the tax adviser) and "erledigt" (done) are only ever assigned by hand.
- **Document types:** Rechnung (invoice), Vertrag (contract), Bescheid (official notice), Bescheinigung (certificate), Steuererklärung (tax return), Wartungsprotokoll (maintenance report), Sonstiges (other).
- **Fields:** Steuerjahr (tax year), Steuerkategorie (tax category), Betrag (amount), Lohnanteil (labour share), Zahlungsdatum (payment date), Zahlungsart (payment method), Frist (deadline), geprüft (checked). Every new document gets them empty and with "geprüft: no". If you like, [Claude](#tax-fields-of-new-documents) suggests the values. Also "Hinweis an Claude" and "Antwort von Claude": [what you want to tell Claude about a document](#hints-for-claude). "Person" only exists once you [enter your household](#person).
- **Views:** ready-made searches. "Fristen – nächste 60 Tage" (deadlines, next 60 days) shows documents with a deadline within 60 days, and missed ones for another 30 days, until they carry the tag "erledigt". "Eingang – bitte prüfen" (inbox, please check) shows what is new. Also "Steuer 2026" (tax 2026), "Für den Steuerberater" (for the tax adviser), "Ohne Absender oder Art" (no correspondent or type), "Rückfragen von Claude" (questions from Claude) and "Handwerker ohne Lohnanteil" (tradesmen without a labour share). Every [everyday account](#everyday-account-and-second-factor) sees the first two on the start page and all of them in the sidebar. What you hide there stays hidden.

The tax year in the view is fixed: change it once the return has been filed, in the web interface through the view's filter.

Over time Paperless suggests area and document type by itself. It learns only from the documents you have filed, on the server and without any AI service. Until there are enough of them, you file by hand or leave it to [Claude](#relay-to-claude).

If it is not sure enough about the correspondent, the field stays empty instead of wrong. When you open such a document in the inbox, the assumed correspondent is shown as a suggestion below the field, and one click accepts it. Once the document has left the inbox, or if there is no inbox because Claude was never set up, the "Suggest" button fetches the suggestions. The interface shows what the learning suggests even when Claude is switched on or currently unreachable: for this, the command above sets every everyday and administrator account to both sources once, unless you chose only the learning there; you can change that in your settings. In an archive that has been running for a while, and after adding an administrator account, run it once more.

The tax categories are pigeonholes and say nothing about how something is treated for tax.

Everything can be adjusted in the web interface. Apart from that one-time switch, running the command again changes nothing that exists, including the lists of choices. It does add whatever is missing by name: anything deleted or renamed is created again.

## Document date

Paperless takes the first valid date in the recognised text as the document date, also for spreadsheets and office files. Only if there is none does the file's creation date apply to these, otherwise the day of import. A date in the future is skipped. The date is set on import, so settle both **before the first import** in `archiv.conf` and apply with `sudo systemctl reload steuerarchiv`:

- **Excluded dates:** `ARCHIV_IGNORIERTE_DATEN`, for example birthdays that appear above the invoice date on many documents.
- **Date in the file name:** `ARCHIV_DATEINAME_DATUM=YMD`, only if most names carry a date as YYYY-MM-DD. A name with `14.03.25` would then give the year 2014. `scripts/datum.sh namen <list>` counts the spellings in a list of file names, also on a Mac, names no file and says whether switching it on fits. `find <folder> -type f` produces such a list, for example.

After the import, `scripts/datum.sh importtag` shows how many documents only carry the day of arrival as their date, and gives their numbers. That day never becomes a tax year. Enter the right date there yourself.

## Importing

`sudo scripts/importieren.sh <folder>` sends every file in a folder, including subfolders, to the running archive as a copy. The originals are only read, never changed, moved or deleted. Single documents can also simply be dragged into the web interface in the browser.

If the documents are on another computer, including a Mac, clone the project there and give the server's SSH destination: `scripts/importieren.sh --server <SSH destination> <folder>`. The user on the server needs access to Docker, so root or a member of the `docker` group. The copies go through the SSH connection straight onto the encrypted drive.

- **Synchronised folders are refused,** such as those from iCloud, Syncthing, Dropbox or Nextcloud: files may be missing there or changing at that moment. On a Mac this always includes "Desktop" and "Documents". Copy the documents to an ordinary folder first, for example `~/Belege`.
- **All or nothing during transfer:** Paperless only starts once every file has arrived complete and with the right checksum.
- **Result per file,** in German: "eingelesen" (imported), "schon vorhanden" (already there) or "gescheitert" (failed) with the reason. Damaged files and formats Paperless does not know fail, for example. You can repeat the import as often as you like.
- **Scanned pages** are read even if the same PDF also contains real text, such as an attachment behind a digital cover letter, a filled-in form, or a document that is signed or protected against changes. For this every document gets a second, searchable version, which takes additional space. The original stays untouched; a signature is only valid there. If a scanned page already carries some real text, such as a stamped page number, its image is not read.
- **Duplicates** are recognised by content, not by name: the same file never enters the archive twice, not even if it is in the bin there. A new scan of the same paper, however, is a different file.
- **The bin** keeps deleted documents for 365 days. For that long the same file counts as present; to get it back, restore it from the bin.
- **Signing in with a browser** lasts 14 days; the app on the phone is not affected. There is no drop folder: files put into `eingang` in the data folder are not read.
- **Skipped** are hidden files and links to other places.

### Copy folders from a Mac regularly

On a Mac, `scripts/uebernehmen.sh` transfers new files from folders you name every hour and after every login, including folders in iCloud. It only goes one way: the originals are only read, and what you delete on the Mac stays in the archive. If the Mac is asleep or switched off, it catches up when it wakes or after the next login.

1. **Prepare:** clone the project on the Mac, not into "Documents" or "Desktop". The SSH connection to the server must work without any input; the user there needs the same access as above.
2. **Settings** go into `~/Library/Application Support/steuerarchiv/uebernahme.conf`:
   ```
   SERVER=<SSH destination>
   ORDNER=~/Documents/Papers 20[0-9][0-9]
   AUSLASSEN=<term>
   ```
   `ORDNER` (folder) and `AUSLASSEN` (leave out) may appear several times. Write both without quotation marks. A pattern made of `*` and ranges such as `[0-9]` only works in the last part of the path. With `20[0-9][0-9]` a new folder for the year is included by itself. `AUSLASSEN` holds back every file whose path contains the term, regardless of upper and lower case. If the container of your archive has a different name than usual, or files should go to a trial archive first, add `CONTAINER=<name>`. Without this line it is `steuerarchiv-webserver-1`. If no container of that name is running on the server, the transfer stops before it reads anything.
3. **Check the list:** `scripts/uebernehmen.sh liste` shows every file, what would happen to it and which archive it would go to. Nothing is read, downloaded or transferred.
4. **Switch on:** `scripts/uebernehmen.sh einrichten`. The first run starts immediately. macOS then asks for access to "Documents" and for notifications; allow both. Only a small program of its own called "Steuerarchiv" gets this permission.

- **Files stored only in iCloud** are downloaded by the Mac for this. If that fails, the file is reported and follows with the next run.
- **Files changed just now** wait until they have been unchanged for ten minutes, so nothing half saved ends up in the archive.
- **Excel spreadsheets** (`.xlsx`) arrive with all sheets, including hidden ones, and can be found by their content. The text contains the results, not the formulas. The original remains available unchanged, and there is an additional PDF for viewing.
- **Other formats,** such as Word or the older `.xls`, stay out and are reported once.
- **Changed files** are added as a new document, the earlier version stays in the archive.
- **Changed spreadsheets** become a new version of the same document. The search only knows the latest one, earlier ones remain available on the document. A copy used as a template, for the new year for example, becomes a document of its own as soon as it differs from the one it was copied from. If you change the original first after copying, both become documents of their own, and the shared earlier state remains as a separate document. A renamed spreadsheet also continues its document if a transfer ran between renaming and changing it; otherwise it becomes a document of its own. If you restore exactly an earlier state, the version transferred last remains the latest in the archive until you change something again.
- **Problems** appear as a notification on the Mac, the same problem at most once a day. Details of the latest runs are in `~/Library/Logs/steuerarchiv-uebernahme.log`. What the archive rejects is sent again after a day, or with the next run after a change.
- **Without a connection to the server** nothing happens, the next run catches up. A notification only appears when no run has got through for three days.
- **Noticing when it stops:** after every run without problems the Mac writes the time (seconds since 1970) and the number of unsupported formats to `~/.local/state/steuerarchiv/uebernahme-ok-<container>`, so usually `uebernahme-ok-steuerarchiv-webserver-1`, on the server. Set up monitoring there that raises an alarm when the time is more than three days old. This also catches a Mac that is switched off and cannot notify you itself. If the file is missing, there has been no run without problems yet, and monitoring should stay silent.
- **Once by hand:** `scripts/uebernehmen.sh lauf`. **Stop it:** `scripts/uebernehmen.sh abschalten`.
- **Try it first:** `scripts/uebernehmen.sh vorbereiten` instead of `einrichten` creates the same program, but it does not run by itself. It only transfers when you run the command it prints. Running `einrichten` later adds the hourly run. The Mac keeps a separate record for each archive of what has already been transferred.

## Everyday account and second factor

For daily use, each person gets an account of their own. All of these accounts see and change the same things, so there are no documents that are hidden from the others.

1. **Rename the admin,** if you like: signed in as admin, rename your own account to “admin” under “Users & Groups”. Documents, permissions, second factor and the access for Claude stay, and the old name becomes free for an everyday account.
2. **Create it,** once per person: `sudo scripts/konten.sh alltag <name>`, for example with `anna`. The account uploads, searches, changes and deletes documents, including the trash, tags, fields and saved views. It has no access to users, settings, workflows, mail or logs. So that everyone sees the same, documents, tags, correspondents, document types, storage paths and saved views have no owner from then on, new ones as well as those that belonged to admin accounts or to an everyday account. The admin account still sees and can do everything. *It worked if* the command reports “neu: anna” and “Das Alltagskonto ist eingerichtet.”
3. **Set a password:** the account has none at first. Signed in as admin, edit it under “Users & Groups”. *It worked if* signing in with the new account shows the existing documents.
4. **Second factor,** for each account: signed in to it, open “My Profile” at the top right and set up two-factor authentication with a code app or your password manager. Put the ten recovery codes in the password manager; they are shown only then. They work when signing in with a browser; apps such as the one on the phone ask for the code from the code app. *It worked if* the next sign-in asks for the code.
5. **Move your devices:** sign in again on the phone with your own everyday account ([guide, in German](ANLEITUNG-TELEFON.md)). Then, as admin, generate a new API token under “My Profile” so the old one on the phone stops working. *It worked if* the phone shows the documents; the old token is no longer accepted.

If you set up the single shared account “alltag” earlier, create the accounts per person the same way: they take over everything, and “alltag” can then be set to inactive; generate a new API token for devices that used it.

When someone leaves, set their account to inactive under “Users & Groups”; the other accounts and the documents stay as they are.

The code is only asked for when signing in. Devices that are already signed in and access tokens, including those for Claude, keep working; for a lost device, remove it from your Tailscale network and generate a new token. If both the code app and the recovery codes are gone, the admin can turn off an account's second factor under “Users & Groups”. If it is the admin who is locked out, create a second admin account with `createsuperuser` as during setup, use it to turn the factor off, then delete it.

## Access for Claude

`sudo scripts/konten.sh einrichten` creates two accounts in the running archive that Claude can use through the Paperless API:

- **"claude-lesen"** (read) searches and reads all documents, including text, preview, notes and original. It changes nothing.
- **"claude-pflegen"** (maintain) can also set the tags and fields of a single document, except "geprüft" (checked): only a person sets or clears that. Nor does it change "Hinweis an Claude" (hint for Claude) and "Antwort von Claude" (reply from Claude). It must always send all fields of the document, because Paperless deletes missing ones; otherwise the call is refused. It cannot change links to other documents. The document's history then names this account.

Everything else is blocked for both: uploading, deleting, the bin, changing title, text, date, owner and permissions, rotating or removing pages, new versions, reprocessing, bulk editing, settings, signing in to the web interface. Paperless does not separate these by itself, so a small guard with a fixed list of what is allowed runs inside it ([sperre/apps.py](sperre/apps.py)). It does not affect other accounts.

- **Create an access key:** `sudo scripts/konten.sh schluessel lesen <new file>`, likewise with `pflegen`. The key is only in that file, never on the screen, and replaces the previous one. For the connection in the next section it stays in place, otherwise delete it once you have transferred the key.
- **Revoke:** `sudo scripts/konten.sh widerrufen lesen` or `pflegen`. This takes effect immediately.
- **New documents** are shared with both accounts by a workflow ("Neue Belege: für Claude sichtbar"). Claude only sees new tags, document types, correspondents and storage paths once you run `einrichten` again. That changes nothing about other accounts and existing permissions.
- **Your own workflows:** While there is an enabled one that reacts to changed documents or runs on a schedule and does more than send an email, "pflegen" is blocked. Otherwise setting a tag could trigger a deletion, for example.
- **New version of Paperless:** The guard is only valid for the version it was tested with; Paperless does not start with any other. When upgrading, change `VERSION` in `sperre/apps.py` and the image in `compose.yaml` together, and only roll it out once `tests/test_konten.sh` passes with it.

## Connect Claude

Claude can search the archive, read documents and, if you want, maintain tags and fields, in the app, in the browser and in Claude Code. For this, two access points based on [mcp-server-paperless](https://github.com/gardenbaum/mcp-server-paperless), pinned to version 0.6.3, run next to the archive, behind a sign-in through GitHub that admits exactly one account. Without the settings below, all of this stays off.

**Know this first:** Whatever Claude reads from the archive is sent to Anthropic. And because Claude comes from the internet, the sign-in has to be reachable there. The archive itself stays in your own network only.

| | lesen (read) | pflegen (maintain) |
|---|---|---|
| Search, read documents and details, download | yes | yes |
| Search the bank transactions | yes | no |
| Change existing tags and fields on documents | no | yes |
| Change title, date or text, upload, create tags, remove fields, delete | no | no |

1. **Prepare,** without sudo: `scripts/einrichten.sh /srv/archiv`, even if the archive is already running. It only adds what is missing.
2. **Create the keys,** after "Access for Claude": `sudo scripts/konten.sh schluessel lesen /srv/archiv/geheimnisse/archiv-lesen` and `sudo scripts/konten.sh schluessel pflegen /srv/archiv/geheimnisse/archiv-pflegen`. These two files stay where they are.
3. **Create a GitHub App** (GitHub, Settings, Developer settings) without permissions and without a webhook. It needs two addresses as "Callback URL": `<address>/lesen/auth/callback` and `<address>/pflegen/auth/callback`. The "Client secret" goes into the file `/srv/archiv/geheimnisse/github`, readable only by you (`install -m 600 /dev/null /srv/archiv/geheimnisse/github`, then paste it with an editor).
4. **Fill in** `/srv/archiv/konfiguration/archiv.conf`: `ARCHIV_CLAUDE_URL` (the public address), `ARCHIV_CLAUDE_PORT`, `ARCHIV_CLAUDE_KONTO` (the number of your GitHub account) and `ARCHIV_CLAUDE_APP` (the "Client ID"). If the lines are missing, copy them from [archiv.conf.example](archiv.conf.example).
5. **Switch on:** `sudo scripts/dienst.sh einrichten`. If the connection does not start, the command says so, and the archive runs anyway. Whether the GitHub settings are right only shows at the first sign-in.
6. **Make it reachable** with a web server that speaks https and forwards to `http://127.0.0.1:<ARCHIV_CLAUDE_PORT>`, leaving the name in the request (`Host`) unchanged. Only the path from `ARCHIV_CLAUDE_URL` is needed and, followed by that same path, `/.well-known/oauth-authorization-server` and `/.well-known/oauth-protected-resource`. Limit the number of requests per sender there. Never expose the port of the archive.
7. **Add it in Claude** as a custom connector: `<address>/lesen/mcp`. Add the second one, `<address>/pflegen/mcp`, only once you need it. Have Claude ask before every change and confirm each one.

- **Searching:** Claude also finds a word inside longer ones, so "rinne" finds "Dachrinne", just like the search field in the archive. This also brings more hits that do not fit. The MCP server does not offer this itself yet; [claude/starten.py](claude/starten.py) adds it at startup, and only for the tested version. With any other version the access points do not start: change `GEPRUEFT` there only once `tests/test_zugang.sh` passes with it.
- **Bank transactions:** With "lesen" you can also ask about payments once the [bank is connected](#bank-transactions): by recipient, payment reference, period, amount or the document that belongs to it, such as "How much went to the utility company this year?". This covers all transactions, including private ones and those without a document. As with documents, whatever Claude reads is sent to Anthropic.
  - **What Claude sees:** a copy with day, amount, name, payment reference and matched document. Account numbers are replaced by „[Konto]“ (account) where their form or the stored transactions give them away. Claude cannot reach the bank or its credentials.
  - **Who can do it:** only someone who signs in to Claude with the GitHub account you entered. Other accounts in the archive do not see the transactions.
  - **How much:** at most 50 transactions per answer, newest first. With many questions in a row, every transaction can still be reached. The program always calculates count and sums over all matches, incoming and outgoing separately, and with and without transfers between your own accounts.
  - **Limits:** Pending transactions are missing. The document is matched by rules and not confirmed by any person; it is still listed if you have undone the payment on the document.
- **Signing in:** Only confirm a sign-in that you have just started in Claude yourself. It lasts 30 days, then Claude asks again.
- **The archive draws the line:** Paperless refuses whatever an account may not do, even if Claude tries. Documents can contain text meant to talk Claude into something. With "lesen" that can never become a change.
- **Changing at the same time:** if someone changes the same document in the browser within the same second, one of the two changes can be lost.
- **Block immediately:** `sudo scripts/konten.sh widerrufen lesen` or `pflegen`, or revoke the app's access in the settings of your GitHub account.
- **Change a key:** delete the old file from step 2, create a new one, then run `sudo scripts/dienst.sh einrichten`. This is also needed after restoring a backup.
- **Switch off:** empty `ARCHIV_CLAUDE_URL` and run `sudo scripts/dienst.sh einrichten`.

## Relay to Claude

A small add-on next to the archive takes questions from Paperless and has the Claude Code program answer them, using your Claude subscription instead of a key billed per request. Claude only gets the text of the question, no tools and no access to the archive. Paperless itself stays without internet. This is how Claude files new documents:

- **Rules first:** Paperless fills in what its matching rules and built-in learning know. It leaves an uncertain correspondent empty.
- **Then Claude:** It reads the document without knowing those values and adds title and date. If its reading differs, a second pass checks both against the document, and that result counts. If the correspondent, type or tags change, that is noted on the document, in German, for example „Claude: Geändert: Art „Bescheid“ statt „Rechnung“.“ Claude sets title and date without a note; the old values are in the history of the document.
- **Inbox:** Every new document carries the tag "Eingang" (inbox). It is removed when the first pass confirms the result; only then does Paperless learn from the document. Whatever stays in the inbox is uncertain, and the note says why. File it yourself and remove the tag.
- **Limits:** Claude can only create new correspondents. When filing, it never sets "geprüft" (checked) or "für Steuerberater" (for the tax adviser). The "pflegen" account from "Access for Claude" can still set "für Steuerberater", but not "geprüft". Whatever you chose when uploading or have changed or cleared yourself in the meantime stays.
- **Outage:** If Claude cannot be reached, the document is still in the archive, and Paperless lists the task as failed. Every 15 minutes Paperless catches up on whatever is still open: every document in the inbox without a note starting with „Claude:“. This also survives a crash. To have Claude read a document again, delete that note and set "Eingang" if it is missing.

**Know this first:** The text of every new document is sent to Anthropic, along with the names of your correspondents, document types, areas and tax categories. If you use ["Person"](#person), the names in your household file are sent as well. When you open a document that is still in the inbox, the interface fetches suggestions once more by itself, again with the text of that document only. Paperless does not answer questions about the whole archive ("chat") this way. The relay only runs on x86-64 servers and needs up to 768 MB of memory.

1. **Sign in to Claude:** On the server, with Claude Code installed, start `scripts/ki_anmelden.py --aussen https://<your archive's address>/claude-anmelden/` and open the page it names; a phone works too. The page only listens on the server itself; for it to reach you, the web server in front of the archive must forward this path to `http://127.0.0.1:8790/`, with the same access restriction as the archive and without logging the path. Check this from another device: a request made on the server succeeds even when nobody else can get through. The page takes you to Claude to give your consent and accepts the code shown afterwards. The key is tried out and then stored in `/srv/archiv/geheimnisse/ki`, readable only by you. It is valid for one year; after that run the same command again, nothing else is needed.
2. **Fill in** `/srv/archiv/konfiguration/archiv.conf`: `ARCHIV_KI_MODELL`, preferably `sonnet`. When measured with made-up documents, `haiku` filled in a few wrong tax values, `sonnet` none: whatever it could not read reliably stayed empty. If the line is missing, copy it from [archiv.conf.example](archiv.conf.example).
3. **Switch on:** `sudo scripts/dienst.sh einrichten`. If the relay does not start, the command says so, and the archive runs anyway.
4. **Create inbox and workflow:** `sudo scripts/ordnung.sh einrichten`. Documents already in the archive stay as they are.

**Switch off:** empty `ARCHIV_KI_MODELL` and run `sudo scripts/dienst.sh einrichten`. New documents then still carry "Eingang", and Paperless only learns from them once you remove it after filing. If you do not want that, first file everything in the inbox and then delete the tag. If you delete it earlier, Paperless also learns from what was still uncertain. If you switch it on again, Claude also reads everything still unread in the inbox by then. Take out of the inbox beforehand what it should not read.

### Usage

The relay records one line per request: time, model, purpose (first pass, check, tax fields, hint, suggestions; written in German), input, input read from the cache and output in tokens, duration and whether it succeeded. If Claude names no usage for a failed request, the line says unknown rather than zero. It never contains content, titles, correspondents or keys. Summed up per day and per month, with the average per request:

```
scripts/verbrauch.py            # or: scripts/verbrauch.py <data folder> --tage 31
```

The log lives in `/srv/archiv/verbrauch`, that is on the encrypted drive, and only the owner of the archive can read it. Single lines are kept for the current month and the three before it, older months only as sums. The backup does not include the log: after a restore it starts afresh. If writing fails, the request is still answered. Only what goes through the relay is counted: conversations in the Claude app via "lesen" and "pflegen" are counted by the app itself, and rules use nothing.

### Tax fields of new documents

After filing, Claude reads the document a second time and fills in the tax fields. Before that, fixed rules look for amounts, dates and category in the text. Claude is given their values, checks them and adds what is missing. For the tax category clear-cut rules come first (such as "Zuwendungsbestätigung", a donation receipt), then your assignment list, then Claude. General words such as "Garten" (garden) or "Wartung" (maintenance) count last, and only if the document already has the tag "Steuer" (tax).

- **Betrag** (amount): gross total, without early-payment discount.
- **Lohnanteil** (labour share): first the one the document itself states. If it only states the net figure together with one clear VAT rate, the rules calculate the gross figure. If an invoice from tradespeople or household help states none, its items for labour and travel count, with the VAT rate of the invoice: if there is nothing else on it, that is the full amount, otherwise material and work done in the workshop are left out. This only applies if the items add up exactly to the total of the invoice and each of them is clear. If a labour item includes material, the field stays empty. Nothing is ever estimated. Several invoices in one document, part-payment invoices, overviews and quotes yield no labour share. Here the rules take precedence over Claude: Claude only looks for what they do not find, and a labour share from Claude only counts if the document states it and calls it gross or net. If the two disagree, the field stays empty. A note shows the items counted and the calculation or, for tradespeople and household help, the reason why the field stayed empty.
- **Zahlungsdatum** (payment date): only a day the document names as payment or debit, never the invoice date.
- **Frist** (deadline): the latest day given as a date for cancelling, objecting or handing something in. A payment due date is not a deadline; it remains in the text of the document.
- **Steuerjahr** (tax year): year of payment, otherwise the year the document is about, otherwise the year of issue. Without a recognisable date it stays empty.
- **Steuerkategorie** (tax category): if a clear-cut rule or the list finds one, the document also gets the tag "Steuer" if it is missing. This does not apply if you changed its tags yourself. Without "Steuer", tax year and tax category stay empty. Claude does not fill in "Sonstiges oder unklar" (other or unclear), that only appears in the note.

**Assignment list:** Some things the document itself does not say, for example that you use a program for work. Write them into `/srv/archiv/konfiguration/steuerfach/zuordnung.json`. The list applies from the next document on, without a restart, and is part of the backup. An entry names sender (`absender`), document type (`art`) and tax category (`fach`) exactly as they are called in the archive. With `produkte` (products) it only applies if one of these texts is on the document:

```json
[
  {"absender": "Musterverein", "art": "Rechnung", "fach": "Kinder"},
  {"absender": "Musterladen", "art": "Rechnung", "fach": "Arbeit", "produkte": ["Musterprogramm Plus"]}
]
```

Without the file only the rules and Claude apply. If two matching entries contradict each other, neither counts. If the file is faulty, Claude still reads on, and the note on the document says so.

**Updating existing documents:** New rules and list entries apply by themselves only to new documents. For the old ones there is a separate run, without Claude. The first command shows, by document number, what would change, the second one writes it:

```bash
sudo scripts/steuerfach.sh zeigen
sudo scripts/steuerfach.sh eintragen
```

Make a backup first; undoing it is only possible by hand or from the backup. The run writes the tax category, even in place of one from Claude, the tag "Steuer" and an empty tax year. The tax year stays empty if Claude left it open or the document has no date of its own. The old value is then noted on the document: „Steuerfach nachgetragen: …“. Checked documents, fields you changed or emptied and tags you chose yourself stay. A general word only fills an empty or unclear category on documents tagged "Steuer". If nothing fits, the document stays as it is. If the list is faulty, the run changes nothing.

**Removing payment due dates from "Frist":** Earlier versions also entered payment due dates there. This run takes them out without Claude; `zeigen` (show) first lists only document numbers and days:

```bash
sudo scripts/fristen.sh zeigen
sudo scripts/fristen.sh entfernen
```

Make a backup first here too. The day is then noted on the document: „Frist entfernt: 15.09.2025 ist ein Zahlungsziel.“ Checked documents, deadlines you entered yourself and everything that is not clearly a payment due date stay. If you have looked at a remaining document and it is one after all, give its number: `sudo scripts/fristen.sh entfernen 12 34`. The view "Fristen – nächste 60 Tage" is updated by `sudo scripts/ordnung.sh einrichten`, unless you changed its condition for "Frist" yourself.

All of these are suggestions until you set "geprüft" (checked). Whatever Claude cannot read with certainty stays empty. This and every difference from the rules is noted on the document, in German, for example „Claude, Steuerfelder: Betrag 1.143,00 €, die Regeln lesen 1.000,00 €; Frist offen, unsicher gelesen: 28.03.2025.“ Whatever you entered yourself stays; if Claude reads something else there, the note says so. Claude no longer changes a document you have already set to "geprüft" and only writes the note. If Claude cannot be reached, filing waits first until it can. If Claude only fails after that, the archive catches up on the fields later, even after a restart. If you take a document out of the inbox yourself during an outage, before Claude has filed it, its tax fields stay empty. If Claude still reports errors seven days after filing, the document says that the fields were not read. Every document that has been read carries a note „Claude, Steuerfelder: …“, if nothing else „gelesen, nichts Auffälliges“ (read, nothing unusual). Delete it and Claude reads the fields again.

### Person

The field "Person" says who in the household a document belongs to, or "gemeinsam" (shared). Write who lives there into `/srv/archiv/konfiguration/steuerfach/personen.json`; the file is part of the backup:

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

List every spelling under `namen` (names), first name first and without a comma; the archive derives "Beispiel, Tom" and "Tom und Erika Beispiel" by itself. If a document names someone who only resembles one of you, for example with another first name or a double surname, the rules find nobody; so include an academic title ("Dr. Erika Beispiel"). The same goes for a letter addressed to you that names a child, a patient or an insured person who is not in the file. Then only what Claude reads with certainty applies. An entry under `zuordnung` (assignment) names sender (`absender`), document type (`art`) or tax category (`fach`), alone or combined. The most precise one applies, one with a sender always before one without; if two equally precise ones contradict each other, neither counts. Then `sudo scripts/ordnung.sh einrichten` creates the field, empty on existing documents too. Without the file the field does not exist. If someone joins later, add them to the field's options in Paperless as well; until then "Person" stays empty on their documents and the note says so.

On new documents with the tag "Steuer" (tax) the field is filled like this:

1. **Assignment:** if an entry under `zuordnung` matches, it applies. If Claude reads someone else, the note says so.
2. **Rules and Claude:** otherwise fixed rules look for the names in the document, and Claude reads it independently, without knowing their result. If both arrive at the same person, that person is entered. If they differ, the field stays empty and the note gives both.
3. **Claude only:** if the rules find nobody, what Claude reads with certainty applies.

If nobody is found, the note says "Person unklar" (unclear). What you chose or emptied yourself stays, and so does a document with "geprüft: yes". If the file is faulty, "Person" stays empty and the note says so; Claude still fills in the other fields. With every new document, everyone available in the field "Person" is sent to Anthropic together with their spellings from the file. The entries under `zuordnung` are not sent.

**Filling in existing documents:** for documents with a tax category that are already in the archive there is a separate run. The same order applies as for new ones. `zeigen` (show) counts what the assignment decides and how many documents Claude would have to read, without asking Claude. Then fill in (`eintragen`) a few first by giving their numbers, and then all:

```bash
sudo scripts/personen.sh zeigen
sudo scripts/personen.sh eintragen 12 34
sudo scripts/personen.sh eintragen
```

Make a backup first; undoing it is only possible by hand or from the backup. The text of every document the assignment does not decide is sent to Anthropic once more, and each takes about as long as a new one; new documents have to wait meanwhile. Other fields do not change. The result is noted on the document, for example „Nachtrag: Person Tom.“ or „Nachtrag: Person offen, gelesen: Erika, die Regeln lesen Tom.“ Checked documents and what you chose or emptied yourself stay. If Claude cannot be reached three times in a row, the run stops and the next call continues there; if it keeps stopping at the same place, give the numbers of the documents after it. You can interrupt it at any time. What has been read and is still open is only read again if you give its number. If the file is missing or faulty, or someone in it is missing from the field's options, the run changes nothing. The output only gives document numbers, no names.

**Filling in the labour share:** for invoices in the category „Handwerker und Haushaltshilfe“ (tradespeople and household help) that are already in the archive there is a separate run with the same rules as for new ones. `zeigen` (show) counts for how many the rules find a labour share and why not for the others, without asking Claude. Then fill in (`eintragen`) a few first by giving their numbers, and then all:

```bash
sudo scripts/lohnanteil.sh zeigen
sudo scripts/lohnanteil.sh eintragen 12 34
sudo scripts/lohnanteil.sh eintragen
```

Make a backup first. The text of each of these documents is sent to Anthropic once more. Only an empty labour share is filled in, other fields do not change. Checked documents stay, and so does what you emptied yourself or Claude emptied after a hint from you. The result is noted on the document, for example „Nachtrag: Lohnanteil 238,00 € gerechnet aus 200,00 € netto und 19 % Mehrwertsteuer.“ (calculated from the net amount and the VAT rate), „Nachtrag: Lohnanteil 178,50 € ist der ganze Rechnungsbetrag, nur Arbeit und Fahrt: Arbeitszeit 120,00 € netto, Anfahrt 30,00 € netto.“ (the full amount, labour and travel only) or „Nachtrag: Lohnanteil offen, kein Lohnanteil genannt.“ (none stated). The view „Handwerker ohne Lohnanteil“ shows what stayed empty. If Claude cannot be reached three times in a row, the run stops and the next call continues there; if it keeps stopping at the same place, give the numbers of the documents after it. The output only gives document numbers, no amounts.

`sudo scripts/lohnanteil.sh zuruecknehmen` (take back) empties everything the run filled in and deletes its notes; with numbers after it, only on those documents. What you have changed or checked since stays. What was taken back is only filled in again if you give its number.

If an overview or a document containing several invoices has a labour share, it may be counted twice. `sudo scripts/lohnanteil.sh leeren 12` (empty) removes it, only with numbers, and the note keeps the old value: „Nachtrag: Lohnanteil geleert, vorher 1.300,50 €: mehrere Rechnungen in einem Beleg.“ (emptied, previously …: several invoices in one document). Single invoices, checked documents and what you entered by hand stay. `zuruecknehmen` puts the old value back.

### Hints for Claude

If a document is filed wrongly, or you know something it does not say, write it in your own words into the field "Hinweis an Claude" (hint for Claude), in the browser or in the phone app. For example: "This was the repair in the flat we let". After you save, Claude reads the document together with your hint, fills in the values and writes into the field "Antwort von Claude" (answer from Claude), in German, what it changed, what was there before and why. This usually takes less than a minute.

- **What Claude can change:** title, date, correspondent, type, tags except "für Steuerberater", and the tax fields. Your hint takes precedence over rules and the assignment list. Claude cannot delete anything or set "geprüft" (checked).
- **What stays:** A document with "geprüft: yes" stays exactly as it is, and the answer says so. Whatever you entered yourself stays as well, and so do the title, date, correspondent, type and tags you chose when uploading. The answer names what the hint would have put there.
- **Questions:** If a hint is ambiguous, Claude changes nothing and asks in its answer. The view "Rückfragen von Claude" (questions from Claude) shows these documents. Add to the hint and Claude carries on. If you clear it, the question disappears.
- **Once per hint:** The same hint only works once. If you change it, Claude reads the document again.
- **Who can give hints:** only people with an everyday account or the administrator account. Whatever Claude writes via "lesen" or "pflegen" does not count.
- **Outage:** If Claude cannot be reached, Paperless catches up on the hint within 15 minutes of it being back. While a document is still being filed, the hint waits.

What goes to Anthropic is the hint, the last answer, the text of the document, its current values and the names of your correspondents, document types, tags and tax categories, plus the choices of the field "Person" if it exists. Notes are not sent. Use them for anything Claude should not read.

## Bank transactions

Another add-on fetches the transactions of your accounts every morning, read-only, through the service [Enable Banking](https://enablebanking.com/). It sits next to the archive and has no way into it. It cannot make payments and does not ask for your balance. Every booked transaction is stored once, in `/srv/archiv/bank`, and stays there even if you disconnect.

**Know this first:** The transactions pass through the provider, which you allow to access your account at your bank. Depending on the bank, the consent is valid for up to 180 days; after that you confirm again. Many banks only hand out transactions older than about 90 days shortly after you confirm, so the add-on then immediately fetches everything it can get. The page shows the oldest day. If something is missing, confirming again helps.

1. **Create the key,** without sudo: `scripts/bank.sh schluessel`. The key stays on the encrypted drive. Its certificate, `/srv/archiv/konfiguration/bank-zertifikat.pem`, is not secret and is uploaded in the next step.
2. **Register an application:** Create an account with Enable Banking and register an application for "Production", with the certificate from step 1 and the redirect address `<address of the page>/rueckkehr`. You choose the address of the page yourself, such as `https://<server>.<your-network>.ts.net:<port>`; it does not have to be reachable from the internet. Then link every account you want there ("Activate by linking accounts"). Accounts that are not linked will be missing later.
3. **Fill in** `/srv/archiv/konfiguration/archiv.conf`: `ARCHIV_BANK_URL` (the address of the page, without a slash at the end), `ARCHIV_BANK_APP` (the "Application ID"), `ARCHIV_BANK_NAME` (the bank, spelled exactly as at Enable Banking) and `ARCHIV_BANK_LAND` (its country). If the lines are missing, copy them from [archiv.conf.example](archiv.conf.example).
4. **Switch on:** `sudo scripts/dienst.sh einrichten`. If the bank connection does not start, the command says so, and the archive runs anyway.
5. **Share the page,** as in "Share it with your own devices", with a port of its own: `sudo tailscale serve --bg --https=<port> http://127.0.0.1:<ARCHIV_BANK_PORT>`. The page has no sign-in of its own: whoever can open it can disconnect the bank. So allow the port in the access controls only for yourself, and never use `tailscale funnel`. Any other web server in front of it must pass on the name from the request (`Host`) unchanged, wait a good 200 seconds for an answer and must not log the path.
6. **Connect:** Open the page, choose „Mit der Bank verbinden“ (connect to the bank) and confirm at your bank. Renewing the consent and disconnecting are done there too. The page never shows transactions.

- **Messages** go to `/etc/steuerarchiv/melden`, each one once: 14 days before the consent ends, immediately when it has ended, and on the third day of any other problem. If only the recording of payments fails, a separate one follows on the third day. `journalctl -u steuerarchiv-bank` states the reason.
- **Monitoring:** As long as a bank is connected, `/var/lib/steuerarchiv/bank-ok` holds the time of the last complete fetch in seconds since 1970. Without a connection the file is missing. `sudo docker exec steuerarchiv-bank-1 python /app/bank.py stand` prints the current state without asking the provider: `GETRENNT` (not connected), `VERBUNDEN` (connected) or `BEENDET` (consent ended), followed by the end of the consent, also in seconds.
- **Fetch right away:** `sudo systemctl start steuerarchiv-bank`. Many banks only allow a few fetches a day.
- **Measure the matching:** `sudo scripts/abgleich.sh` counts for how many invoices and official notices a payment can be found. It uses fixed rules, without Claude. A match only counts as certain if the amount is equal and either the invoice or customer number is in the payment reference, or the whole name fits, the payment came no more than 60 days after the document and both occur only once, including the 45 days before and after. If the payment reference contains a different number of the same form or points to a partial amount, such as „Teil 2“ (part 2), „Abschlag“ (instalment) or „2. Rate“ (2nd instalment), the match is not certain, nor is it if the same amount came back later. Incoming money is never certain, not even refunds. Everything else counts as unclear, including early-payment discounts, instalments and combined payments. For comparison, the last column shows how often amount and period alone would already decide. Called like this, the command records nothing and prints only numbers.
- **Record payments:** `sudo scripts/abgleich.sh zeigen` lists what would be recorded for the certain matches and changes nothing. Then make a backup with `sudo systemctl start steuerarchiv-sicherung` and record them with `sudo scripts/abgleich.sh eintragen`. Only empty fields are filled:
  - **Zahlungsdatum** (payment date) is the booking day. If booking day and value date fall into two different years, it stays open and the note gives both days, because the tax year can depend on it.
  - **Zahlungsart** (payment method) comes from the transaction if it names a card, an online service or a direct debit. Otherwise it stays empty, because transfers and direct debits usually look the same in the transactions.
  - **Note:** Every changed document carries one, in German, for example „Bank: Zahlungsdatum 20.03.2031, Zahlungsart Karte eingetragen (Stufe 1, Rechnungsnummer).“ It never contains a name, an amount or an account number.
  - **What stays:** Checked documents and everything you entered or emptied yourself. If an existing value contradicts the payment found, the other field stays empty too, and the command names the document. The command never sets "geprüft" (checked). If only the name or the customer number fits, it waits until transactions from the 105 days after the document are there, so that a second matching payment would still be noticed.
  - **No longer certain:** If the money comes back after recording, or a second matching payment turns up, the command changes nothing but names the document so that you can check it.
  - **On its own:** After every successful morning fetch, recording runs without you, also for older documents whose payment has only now become certain. What you took back or emptied stays empty. What was added and what you should check appears only in the log: `journalctl -u steuerarchiv-bank`. This also renews the copy that [Claude can search](#connect-claude), in `/srv/archiv/lesekopie`. `sudo scripts/abgleich.sh kopie` renews only this copy and records nothing.
  - **Undo:** `sudo scripts/abgleich.sh zuruecknehmen` empties what was filled this way and removes the note. Whatever you have changed or checked since then stays. What you have undone is only recorded again if you give the number of the document. If you deleted the note yourself, the values stay, and the command only empties them once you give the number. Numbers work with all three: `sudo scripts/abgleich.sh eintragen 12 34`.
- **Backups:** The nightly backup includes the transactions.
- **Switch off:** first disconnect on the page, then empty `ARCHIV_BANK_URL` and run `sudo scripts/dienst.sh einrichten`. You can also disconnect [at the provider](https://enablebanking.com/data-sharing-consents/). The transactions so far stay, and Claude can keep searching them until you delete `/srv/archiv/lesekopie/umsaetze.json`.

## Backups

Every night at about 01:40 (the server's time zone) Paperless writes a full export, along with a dump of the database. [restic](https://restic.net/) sends both, encrypted, to a second computer. If the server was off at that time, the backup is made up for later.

1. **Destination:** On the second computer, set up [rest-server](https://github.com/restic/rest-server) with `--append-only --private-repos` and a separate login for the archive, reachable for the server only. Nothing can then be deleted or overwritten with this login. That only protects you as long as the server has no other way into the second computer, not even through a third one.
2. **Login:** Run `sudo apt install restic`, then create `/etc/steuerarchiv/sicherung.conf`, readable by root only (`sudo install -m 600 /dev/null /etc/steuerarchiv/sicherung.conf`), with three lines: `RESTIC_REPOSITORY=rest:http://<second computer>:<port>/<login>/`, `RESTIC_REST_USERNAME=<login>` and `RESTIC_REST_PASSWORD=<password>`.
3. **Turn it on:** `sudo scripts/dienst.sh einrichten`, then `sudo scripts/sicherung.sh einrichten`. You choose a backup password in this step. Keep it in your password manager: on the server it is stored only on the encrypted drive, and without it the backup is worthless.
4. **Practice restoring:** `sudo scripts/sicherung.sh probe` loads the latest backup into a second, isolated Paperless, compares every entry, every checksum and the search with the export, and deletes the copy again. For the duration this needs up to another 2.7 GB of memory and twice the space of the export. Repeat it after every new version and otherwise every few months.

Good to know:

- The export doubles the space your documents take up on the drive. A backup only runs if there is also free space equal to the size of the documents, because renamed documents are in the export twice for a while. The practice restore needs about twice that.
- All old backups are kept, nothing is cleaned up automatically. Unchanged files take up space at the destination only once.
- If the nightly backup fails, `/etc/steuerarchiv/melden` is given a sentence about it. `journalctl -u steuerarchiv-sicherung` states the reason, `/srv/archiv/sicherung/protokoll` has the details. They are not in the system log because they can contain file names.
- Before each export the backup compares every file with its checksum. If one is damaged or missing, `/etc/steuerarchiv/melden` is told once how many documents are affected and their numbers, never their titles, and again when another one is added. A missing file also makes the backup fail every night until the file is back. While the problem lasts they are also listed in `/var/lib/steuerarchiv/beschaedigt`. The earlier, intact version is in the older snapshots (`--stand`).
- If no backup runs at all, nothing will tell you. Have your monitoring check `/var/lib/steuerarchiv/sicherung-ok`: it holds the time of the last complete backup in seconds since 1970.

### Emergency: server or drive lost

You need the backup password and the login for the destination, both from your password manager, and this project in the version that made the backup: Paperless reliably imports only exports from its own version.

1. Encrypt a new drive as described under “Setup”, steps 1 and 2, or prepare an empty volume as described under “Share the drive with other services”, steps 1 to 4.
2. Install restic and create `/etc/steuerarchiv/sicherung.conf` as above.
3. `sudo scripts/sicherung.sh zurueckspielen` fetches the latest backup, imports it and compares it. If it is unusable or something is missing, `sudo scripts/sicherung.sh staende` lists all older ones, and `sudo scripts/sicherung.sh zurueckspielen --stand <ID>` fetches one of them. The command never overwrites an existing archive. If it stops partway, empty the folders `export`, `dokumente`, `daten` and `datenbank` under `/srv/archiv` before you try again.
4. `sudo scripts/dienst.sh einrichten`, then `sudo scripts/sicherung.sh einrichten`, so that backups run every night again. On a new server, then adjust `ARCHIV_URL` in `archiv.conf`, apply it with `sudo systemctl reload steuerarchiv` and share the archive again.

Accounts and passwords are the same as before. The export does not contain access keys for programs (API tokens), so create those again, the ones for Claude as described under "Connect Claude", change a key. Until then, the setup reports that the connection for Claude does not start.

## Just trying it out

With made-up documents, without an encrypted drive and without the startup service:

`scripts/einrichten.sh --ohne-laufwerk <other folder>`, then `docker compose --env-file <other folder>/konfiguration/archiv.conf up -d --wait`

Then open http://localhost:8000 and create the admin account. Safari cannot sign in there, because the archive only grants sessions over encrypted connections. Chrome and Firefox make an exception for localhost.

Never use the folder where the drive will be mounted later. If an archive is already running, the trial needs a different port and its own names: `ARCHIV_BRUECKE= docker compose -p probe --env-file …`.

What the template ensures:

- The port is reachable only on the server itself (127.0.0.1).
- Documents, database, search index and temporary images are in the data folder. If the drive is not mounted, none of these start, and nobody can write to the empty folder.
- Paperless cannot reach the internet or look up names there. AI features, external text recognition and mail retrieval are off.
- Two additional services read spreadsheets: [Tika](https://tika.apache.org/) the text and [Gotenberg](https://gotenberg.dev/) the PDF for viewing. They cannot reach the internet or the database and keep nothing. If they fail or do not start, the archive keeps running and only spreadsheets fail; the transfer from the Mac catches up on them later.
- When the archive is stopped, a document that is being read is finished first (up to five minutes). After a power failure or a crash of Docker in the middle of reading, it may be missing without any message: upload it again.
- Docker keeps no logs, because they contain file names. Paperless keeps its own under `daten/log`. If something does not start, `docker compose --env-file /srv/archiv/konfiguration/archiv.conf up --timeout 300` (without `-d`) shows the messages while the drive is mounted, for example while the startup service is still waiting for Paperless (up to 20 minutes). Afterwards run `sudo systemctl restart steuerarchiv`.

In regular operation the startup service adds a network block: Paperless cannot open connections to the server or to other devices, it can only answer. The sign-in for Claude, the relay and the bank connection may additionally reach the internet over encrypted connections and look up names there, but not your own network. The block is a separate table called `steuerarchiv` in nftables (`sudo nft list table inet steuerarchiv`), independent of ufw. If it cannot be set, nothing starts. If the `nftables` service is reloaded, the block comes back by itself; if you delete all rules by hand with `nft flush ruleset`, run `sudo systemctl reload steuerarchiv` afterwards. It is missing only when you try things out without the startup service: Paperless can then reach services on the server that its firewall allows from Docker networks, often the web server on ports 80 and 443.

Check it yourself, each time with a throwaway archive and made-up documents, a good two minutes each: `tests/test_archiv.sh` (search and isolation), `tests/test_start.sh` (a failed start names the reason), `tests/test_anhalten.sh` (no document is lost when stopping), `tests/test_laufwerk.sh` (nothing starts without the drive), `tests/test_ordnung.sh` (setting up the scheme), `tests/test_import.sh` (import, duplicates, damaged files), `tests/test_uebernahme.sh` (copying from a simulated Mac), `tests/test_tabellen.sh` (spreadsheets with several sheets, versions, failure of the conversion), `tests/test_scans.sh` (scanned pages in mixed, signed and protected PDFs, a good two minutes), `tests/test_datum.sh` (document date and counting the spellings), `tests/test_fassungen.sh` (which changed spreadsheet belongs to which document, without Docker, a few seconds), `tests/test_konten.sh` (what the accounts for Claude may and may not do, a good four minutes), `tests/test_alltag.sh` (what the everyday accounts may do, and the second factor), `tests/test_verbindung.sh` (who may sign in, a few seconds), `tests/test_zugang.sh` (what Claude can then do with the documents), `tests/test_vermittler.sh` (the relay to Claude with a stand-in program, half a minute), `tests/test_verbrauch.sh` (the usage log, a few seconds, without Docker), `tests/test_ki_anmelden.sh` (the page for signing in to Claude, a few seconds, without Docker), `tests/test_anbieter.sh` (the calls to the bank service, read-only, a few seconds, without Docker), `tests/test_bank.sh` (every transaction arrives exactly once, likewise), `tests/test_zustimmung.sh` (giving, renewing and withdrawing consent at the bank, likewise), `tests/test_bankseite.sh` (the page for it, likewise), `tests/test_bankdienst.sh` (the same page in the isolated container, half a minute), `tests/test_bankabruf.sh` (the daily fetch and its messages, a few seconds, without Docker), `tests/test_abgleich.sh` (which payment belongs to which document, likewise), `tests/test_lesekopie.sh` (what Claude sees of the transactions and how it searches them, likewise), `tests/test_zahlungen.sh` (recording payments and taking them back), `tests/test_einordnen.sh pruefen` and `ausfall` (filing new documents, also with a stand-in program), `tests/test_vorschlaege.sh` (suggesting tax fields, likewise), `tests/test_vorschlaege.sh person` (the field "Person") and `tests/test_vorschlaege.sh lohnanteil` (the labour share on new and existing documents), `tests/test_hinweis.sh` (hints for Claude and its answers, likewise, just under ten minutes). Without an archive, `tests/test_steuerfelder.sh` measures what the rules read on their own. `tests/messen_einordnen.sh haiku` measures with the real Claude how many documents are filed correctly and uses a little of your subscription; give a folder as second argument to measure your own documents. `tests/test_sicherung.sh sichern`, `beschaedigt`, `probe` and `ernstfall` run through backing up and restoring against a simulated destination and need restic. `tests/test_dienst.sh anlegen`, `ausfall`, `docker`, `netz`, `sicherung`, `umzug` and `geteilt` run through encryption, startup service, network block, nightly backup and a shared drive; this changes the computer and only runs on a throwaway machine.

## Contributing: set up the safety checks

Before every commit and push, the project is checked for secrets, for terms on a private blocklist, for binary files and for Claude Code session links. Once after cloning:

1. Install [gitleaks](https://github.com/gitleaks/gitleaks) 8.30 or later.
2. Turn on the checks: `git config core.hooksPath .githooks`
3. Create the blocklist outside the repository (it may be empty), one term per line, such as your own names, computer names and addresses. Terms also match inside longer words; with a leading `=` they match only as a whole word:
   `mkdir -p ~/.config/paperless-steuerarchiv && touch ~/.config/paperless-steuerarchiv/sperrliste.txt`

Check texts for issues and pull requests: `scripts/schutz.sh nachricht <file>`. Check the whole history: `scripts/schutz.sh historie`. Tests: `tests/test_schutz.sh`.

`--no-verify` bypasses the local checks. The check on GitHub therefore looks for secrets, binary files and session links again, but it does not know the private blocklist.

## License

Own code: [MIT](LICENSE). Paperless-ngx and the other components are only referenced and are covered by their own licenses.
