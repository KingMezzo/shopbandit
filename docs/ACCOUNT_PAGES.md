# Accountseiten und sichere Abmeldung

## CI-Korrektur: deterministische Hook-Reihenfolge

Der Regressionstest für gleichzeitig geänderte Profil-/Haushaltsdaten darf sich nicht auf den Dateinamen `000_account_stale.pb.js` verlassen: [PocketBase 0.40.5](https://github.com/pocketbase/pocketbase/blob/v0.40.5/plugins/jsvm/jsvm.go) führt die Hookdateien durch Iteration einer Go-Map aus. Dadurch konnte die Teständerung erst nach dem transaktionalen Neuladen erfolgen und die unveränderte Sicherheitsassertion im CI fehlschlagen.

Der Testaufbau liest jetzt den unveränderten Account-Hook aus dem tatsächlich getesteten Image und stellt ihm die Fixture in derselben Loaderdatei voran. Diese Datei wird nur vor dem Start in den Wegwerfcontainer kopiert. Damit ist die Registrierungsreihenfolge innerhalb des Tests fest; das Produktivimage enthält weiterhin keine Fixture. Tokenprüfung, parallele Einmalverwendung und die Assertion auf erhaltenen Profilnamen und Haushalt bleiben unverändert.

Die simulierte Änderung wird nur beim ersten sequenziellen Reset vorgenommen. Die spätere Parallelprüfung darf keine erneuten Fixture-Schreibvorgänge ausführen, die selbst einen alten Passwort-/Token-Key-Stand zurückschreiben könnten. Eine Negativkontrolle mit dem früheren Record-Pointer-Fehler im Wegwerfimage wird von derselben unveränderten Assertion weiterhin abgewiesen. Es wurde kein Produktiv-Hook verändert.

Lokal nach Korrektur geprüft: fünf vollständige Integrationsläufe mit frischen PocketBase-Prozessen (dreimal native Caddy-Variante, zweimal Docker-Caddy) bestanden. Alle Prüfungen für Profil-/Haushaltserhalt, Tokeninvalidierung und parallele Einmalverwendung blieben aktiv. Zusätzlich bestanden 15 Node- und 8 Python-Tests. Die Negativkontrolle schlug wie erwartet an der ursprünglichen Sicherheitsassertion fehl. Ein neuer GitHub-Lauf wurde ohne Push nicht gestartet.

## Docker auf dem vorhandenen Raspberry Pi: v1.1.1-rc.1

Vorgesehene Testversion: **`v1.1.1-rc.1`**, Android **`1.1.1+7`**. Es wurde kein Tag, Release oder Push erstellt. Für diese Installation ist **`server/deploy/Caddyfile.docker`** zu verwenden; die spätere native Caddy-Vorlage mit eigenem HTTPS-Listener gilt hier nicht.

Die lokale Debug-APK wurde erfolgreich neu gebaut; `aapt dump badging` bestätigt `versionName='1.1.1'` und `versionCode='7'`. Die vorhandene Workmanager-Warnung zur künftigen Kotlin-Gradle-Migration bleibt bestehen; sie verhindert den aktuellen Build nicht.

Die unveränderte Zieltopologie lautet:

```text
https://homecloud.tail25ac71.ts.net:8443
  → vorhandener Tailscale Funnel → 127.0.0.1:18083
  → Caddy-Container :80 → pocketbase:8090
SSH-Tunnel → 127.0.0.1:18082 → PocketBase :8090 (Administration)
```

Die neue Datei enthält keinen Port-443-Listener, keine automatische Zertifikatsausstellung und keine ntfy- oder sonstigen Dienste. Die Positivliste und Sicherheitsheader entsprechen der geprüften Account-Konfiguration. Der externe TLS-Abschluss bleibt beim bestehenden Funnel. Caddy setzt upstream `X-Forwarded-Proto: https`; es folgt daraus keine Listener- oder Funnel-Umstellung.

### Proxy-IP und bestehender SSH-Adminzugang

Caddy vertraut keinen angelieferten `X-Real-IP`, `X-Forwarded-For` oder `Forwarded`-Werten. Es ersetzt beide IP-Header durch den tatsächlich beobachteten Peer und entfernt `Forwarded`. Keine pauschale `trusted_proxies private_ranges`-Freigabe ergänzen. Das entspricht dem defensiven Vertrauensmodell der [Caddy-Dokumentation](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy). Der vorhandene [Funnel](https://tailscale.com/kb/1223/funnel) bleibt unverändert; eine verifizierte ursprüngliche Besucher-IP wird hier nicht vorausgesetzt.

Bei der Host-Loopback-Weiterleitung kann Caddy nur die Docker-Gateway-/Proxy-IP sehen. Die PocketBase-Limits gelten dann gemeinsam für mehrere Besucher. Das ist eine bewusste Einschränkung, keine Abschaltung der Limits. Die isolierten Tests bestätigen, dass gefälschte IP-Header kein neues Anfragekontingent schaffen.

`SHOPBANDIT_TRUSTED_PROXY_HEADER=X-Real-IP` ist nur bei entsprechend abgeschottetem PocketBase-Netz sinnvoll: PB-Hostport ausschließlich `127.0.0.1:18082`, Caddy-Hostport ausschließlich `127.0.0.1:18083`, gemeinsames privates Compose-Netz ohne untrusted Mitbenutzer. Falls dieser Header bisher nicht gesetzt ist, akzeptiert PocketBase weiterhin die Verbindungs-IP von Caddy; auch das ergibt gemeinsame Limits. Vorhandene produktive Einstellungen werden durch diese Änderung nicht automatisch überschrieben.

**Die Superuser-IP-Liste nicht durch `127.0.0.1,::1` ersetzen.** Das ist die frühere Empfehlung für eine native Installation. Ein SSH-Tunnel zum Docker-Hostport kann PocketBase als Gateway-IP erreichen. Eine solche Einschränkung könnte den funktionierenden Adminzugang sperren. Die vorhandene Liste und Einstellung bleiben unverändert. Falls später eine Anpassung nötig wird: tatsächliche Quell-IP im privaten Dashboard prüfen, nur den benötigten konkreten Peer nach bewusster Freigabe berücksichtigen und SSH-Zugang testen. Keine breiten Docker-Netze freigeben. Im öffentlichen Caddy gibt es keinerlei IP-Ausnahme für Adminrouten, auch nicht für vermeintliche Loopback-/Gateway-Adressen.

### Manuelle Compose-Installation nach gesonderter Freigabe

Diese Schritte sind eine Anleitung und wurden nicht auf dem Pi ausgeführt. Die vorhandene Compose-Datei bleibt maßgeblich; keine neue Compose-Datei über das bestehende Projekt legen.

1. In `/mnt/ssd/projects/shopbandit/server` bisherigen Image-Digest, Compose-Datei, Caddyfile, Umgebungsdatei und einen konsistenten PocketBase-Backup sichern. Vorhandene SMTP-Werte, Superuser-IP-Liste, Volumes, Netzwerke und Funnel-Einstellungen beibehalten.
2. Den separat freigegebenen Quellstand übertragen. Das vorhandene Serverimage wie bisher aktualisieren; für einen lokalen ARM64-Testbuild ist `docker build -t shopbandit-server:1.1.1-rc.1 .` möglich. Keine vorhandenen Volumes ersetzen oder löschen.
3. Die neue `deploy/Caddyfile.docker` zunächst als separate Datei auf den Pi übertragen. Im vorhandenen Caddy-Service nur den vorhandenen Config-Bind-Mount nach Prüfung auf diese Datei richten. Die relevanten Ausschnitte der bestehenden Konfiguration müssen weiterhin so aussehen (andere Einträge beibehalten):

   ```yaml
   services:
     pocketbase:
       ports:
         - "127.0.0.1:18082:8090"
       # Vorhandenes Image, env_file, Datenvolume und Netz beibehalten.
     caddy:
       ports:
         - "127.0.0.1:18083:80"
       volumes:
         - ./deploy/Caddyfile.docker:/etc/caddy/Caddyfile:ro
       # Vorhandenes Caddy-Image und gemeinsames Netz beibehalten.
   ```

4. Die öffentliche PocketBase-App-URL muss `https://homecloud.tail25ac71.ts.net:8443` sein, damit Mails einschließlich Port auf den Funnel zeigen. Nur bei einer tatsächlich abweichenden URL diese einzelne Einstellung nach Prüfung anpassen; SMTP nicht neu konfigurieren. Die Account-Migration und Webseiten müssen gemeinsam im Serverimage vorhanden sein.
5. Zuerst eine getrennte Testinstanz mit Datenbankkopie prüfen. Die neue Datei im vorhandenen Docker-Netz mit dem vorhandenen Caddy-Image validieren: `caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile` im entsprechend vorbereiteten Testcontainer. Auf dem Host funktioniert `pocketbase` als Upstream nicht; die Namensauflösung gehört zum Compose-Netz.
6. Nach eigener Deploymentfreigabe ausschließlich PocketBase und Caddy gezielt aktualisieren, kein pauschales `docker compose down` und kein `down -v`. Bei geändertem Bind-Mount den Caddy-Container gezielt neu erzeugen; ein Reload allein übernimmt keinen neuen Mount. Bei unverändertem Mount genügt nach Validierung `docker compose exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile`. Andere Anwendungen und Funnel nicht neu konfigurieren.
7. SSH-Adminzugang vor und nach der Umstellung prüfen: `ssh -L 127.0.0.1:18082:127.0.0.1:18082 pi@DEIN-RASPBERRY-PI`, dann lokal `http://127.0.0.1:18082/_/`. Falls der lokale Port belegt ist, nur die linke lokale Portnummer ändern. Öffentlich müssen `/_/`, Superuser-Routen samt ID-Aliasen, Settings, Logs und sonstige Adminpfade 404 liefern.
8. Über die vorhandene Funnel-URL Login, Registrierung, Einkaufsliste, Kategorien, Live-Updates und beide Mailabläufe prüfen. Bei Problemen ausschließlich die gesicherte Caddyfile beziehungsweise das passende Serverimage/Backup wiederherstellen, Ports und Funnel unverändert lassen. Keine Admin-Freigabe als Rollback-Abkürzung einbauen.

### Lokaler Docker-Nachweis und CI

```sh
python3 server/scripts/test-account-pages.py --image shopbandit-account:phase2-fixed --docker-caddy
```

Der Test erzeugt ein eigenes Docker-Bridge-Netz mit getrennten PocketBase- und Caddy-Containern, verwendet exakt `:80` und `pocketbase:8090` und veröffentlicht keine Hostports. Er prüft echte Registrierung/Anmeldung, Kategorie-/Katalog-/Listenzugriff einschließlich Schreiben, ein tatsächlich zugestelltes Realtime-SSE-Ereignis, Verifizierung/Reset, ungültige und mehrfach verwendete Links, Sicherheitsheader, IP-Spoofing und öffentliche Adminsperren. Testnetz und Wegwerfcontainer werden anschließend entfernt. Der bisherige native Caddy-Test bleibt zusätzlich bestehen; beide Varianten sind in GitHub CI für Pull Requests enthalten. Die tatsächliche Funnel-Installation und SSH-IP-Erkennung bleiben manuelle Zielprüfungen, nicht behauptete Ergebnisse dieses Labortests.

Tatsächlich lokal ausgeführt für die Docker-Anpassung: beide Account-/Caddy-Integrationsvarianten bestanden, 15 Node-Tests bestanden, 8 Python-Tests einschließlich `v1.1.1-rc.1`/`1.1.1+7` bestanden, Actionlint und `git diff --check` ohne Befund. Der unabhängige Security-Reviewer hat nach Nachprüfung keine offenen Critical-/High-/Medium-/Low-Befunde gemeldet; Details im Security-Bericht. Es wurden weder vorhandene Compose-Dateien noch SMTP-, Superuser-IP- oder Funnel-Einstellungen geändert. Der zusätzliche CI-Lauf ist lokal validiert; ohne Push wurde dafür kein neuer GitHub-Workflow gestartet.

Die folgenden Abschnitte beschreiben allgemeine beziehungsweise native Installationsbeispiele mit PocketBase `127.0.0.1:8090` und ntfy `127.0.0.1:8091`. Für die vorhandene Docker-/Funnel-Installation gelten ausschließlich die oben dokumentierten Hostports **18082 und 18083**. Diese Anleitung verändert keine produktiven Dateien.

## Komponenten und Dateien

- `server/pb_public/account/{verify-email,reset-password}/index.html`: responsive Accountseiten; gemeinsame lokale `account.css` und `account.js`, Deutsch/Englisch, Hell/Dunkel.
- `server/pb_hooks/account_pages.pb.js`: Security-Header und transaktionale, einmalige Bestätigung von Links. Parallele Bestätigungen verbrauchen einen Token höchstens einmal.
- `server/pb_hooks/shopbandit.js`: Push-Transportfehler protokollieren nur die interne Endpoint-ID; Fehlertexte können geheime Endpoint-URLs enthalten und werden nicht ausgegeben.
- `server/pb_migrations/1796600000_account_pages.js`: Benutzer-Mailtemplates mit öffentlichen Fragment-Links; keine Dashboardlinks.
- `server/pb_hooks/main.pb.js`, `server/.env.example`: wirksame Limits für Reset/Verifizierung auch bei Collection-ID-Alias; optionale Superuser-IP-Liste.
- `server/Dockerfile`: nimmt öffentliche Accountdateien ins Image auf.
- `server/deploy/Caddyfile`: öffentliche Positivliste für Accountseiten und bestehende App-API; alles andere bleibt gesperrt.
- `server/scripts/account-ui.test.cjs`, `account-integration.py`, `test-account-pages.py`, `account-tools.Dockerfile`, `test_hooks/account_fixture.js`: lokale Tests. Die Fixture wird ausschließlich in neue Wegwerfcontainer kopiert und niemals in das Produktivimage aufgenommen.
- `server/scripts/test_hooks/000_account_stale.pb.js`: deterministische Regression für Profil-/Haushaltsänderungen zwischen Tokenlookup und Reset-Speichern, ausschließlich in Wegwerfcontainern.
- `server/deploy/shopbandit-pocketbase.service`: native PocketBase-Vorlage auf Loopback gehärtet; Dienstname und Port bleiben erhalten. `docs/SERVER.md` verweist auf die sichere Caddy-Vorlage.
- `server/scripts/test-category-upgrade.py`: berücksichtigt die zusätzliche Account-Migration beim bestehenden Upgrade-Test.
- `.github/workflows/ci.yml`: Accounttests bei Pull Requests, bestehende Flutter-/Serverprüfungen bleiben aktiv. Fehlerdiagnose veröffentlicht keine unbereinigten PocketBase-Logs.
- Flutter: Session-Persistenz, Logout, Push und Account-Einstellungen einschließlich Übersetzungen und neuer Tests; Details siehe Diff und Abschlussbericht.

Die Flutter-Dateien sind `app/lib/auth/{session,durable_auth_store}.dart`, `data/{db,sync_service}.dart`, `push/{push_service,notifications}.dart`, `ui/{settings_screen,auth_screens,widgets}.dart`, `main.dart` und `app/lib/l10n/{app_de.arb,app_en.arb,app_localizations.dart,app_localizations_de.dart,app_localizations_en.dart}`. Tests: `app/test/{account_fakes,session_test,account_widget_test,push_race_test,account_session_integration_test}.dart`. Der unabhängige Review ist in [SECURITY_REVIEW_ACCOUNT_PAGES.md](SECURITY_REVIEW_ACCOUNT_PAGES.md) dokumentiert.

Die lokale Datenbank wird von Version 2 auf 3 erweitert. Die zusätzliche, bewusst nicht über Haushalts-Provider sichtbare Tabelle `session_archives` speichert versionierte vollständige Arbeitsstände samt Outbox ohne Anmeldedaten. Archivieren und Entfernen der aktiven Daten sowie Wiederherstellung und Archivlöschung sind jeweils atomar. Die Identität umfasst vollständige Server-Basis-URL, Benutzer-ID und Haushalt. Nur eine erfolgreiche passende Online-Anmeldung darf das Archiv wiederherstellen. `clearAll()` löscht diese Archive nicht. Scheitert Archivierung, bleiben die aktiven Daten erhalten und die App meldet eine unvollständige Bereinigung. Verwerfen ist eine gesondert bestätigte Aktion.

## PocketBase und E-Mails

PocketBase bleibt bei **0.40.5**. Bestehende Benutzer, Haushalte und Daten werden nicht zurückgesetzt. Die neue Migration aktualisiert die beiden Mailtemplates der Collection `users`. Individuell angepasste Templates deshalb vorher exportieren/sichern. `SHOPBANDIT_PUBLIC_URL` muss die eigene öffentliche HTTPS-Basis-URL ohne abschließenden Schrägstrich sein. SMTP-Host, Port, Authentifizierung, TLS und Absender müssen zum eigenen Mailserver passen.

Neue Links:

- `{APP_URL}/account/verify-email/#token={TOKEN}`
- `{APP_URL}/account/reset-password/#token={TOKEN}`

Die Mails enthalten beide Sprachen, die Seiten wählen die Browsersprache und erlauben den Wechsel zwischen Deutsch und Englisch. Token werden nur im Fragment übertragen, nach dem Laden aus der URL entfernt und im erforderlichen POST-Body an die API gesendet. Keine Analytics, fremden Schriften, Browser-Speicher oder Drittanbieterrequests. Eine Verifizierung benötigt eine ausdrückliche Bestätigung; Linkscanner lösen keinen POST aus.

Die bestehenden Tokenlaufzeiten bleiben erhalten (PocketBase-Standard: Reset 30 Minuten, Verifizierung 24 Stunden). Ein Reset invalidiert alte Auth- und Reset-Tokens; anschließend erneut anmelden. Eine reine Reset-Anforderung ändert Passwort und Sitzung noch nicht. PocketBase bestätigt Anforderungen mit 204 auch bei unbekannter Adresse und bei der internen Wiederholungssperre. Die UI verspricht deshalb keine garantierte Mailzustellung.

Die App verwendet für den Menüpunkt den E-Mail-Reset. Ein direkter Passwortwechsel würde `oldPassword` und ein Benutzer-Update benötigen und ist ein anderer Ablauf.

## Caddy und Adminzugriff

`server/deploy/Caddyfile` als Vorlage prüfen, nicht ungeprüft über die bestehende Konfiguration kopieren. `SHOPBANDIT_DOMAIN` und `SHOPBANDIT_PUSH_DOMAIN` mit den eigenen Domains setzen oder die Platzhalter ersetzen. Beide bestehenden Ports bleiben erhalten. Nur die beiden Accountseiten, deren lokale Assets, Health, Realtime und die benötigten App-API-Routen werden weitergeleitet. `/_/`, Superuser-Namen und -ID-Aliase, Settings, Logs, Backups, SQL und sonstige API-Routen werden öffentlich mit 404 abgewiesen. Unbekannte neue APIs müssen bewusst in die Positivliste aufgenommen werden.

Caddy setzt `X-Real-IP` selbst. PocketBase darf ausschließlich vom vertrauenswürdigen Proxy beziehungsweise über lokale SSH-Weiterleitung erreichbar sein; dessen Port niemals öffentlich freigeben. `SHOPBANDIT_TRUSTED_PROXY_HEADER=X-Real-IP` gilt nur bei dieser Netztrennung. Eine vorgelagerte CDN-/Proxy-Kette benötigt eine eigene geprüfte Trusted-Proxy-Konfiguration. Der öffentliche Host erhält keine Ausnahmen für Administration.

Nur für eine native Loopback-Installation: `SHOPBANDIT_SUPERUSER_IPS=127.0.0.1,::1` kann bei passendem lokalen SSH-Zugang verwendet werden. Diese Empfehlung nicht auf Docker übertragen; dort die bestehende Einschränkung und den oben beschriebenen Gateway-/SSH-Peer berücksichtigen. Ein leerer Wert lässt die bisherige Einstellung unverändert. Bestehende Administrationswege vorher überprüfen.

Adminzugriff bei Bedarf über einen SSH-Tunnel, dessen lokalen Port nur an Loopback binden:

```sh
ssh -L 127.0.0.1:18090:127.0.0.1:8090 pi@DEIN-RASPBERRY-PI
```

Das Dashboard dann lokal unter `http://127.0.0.1:18090/_/` verwenden. Den Tunnel danach schließen. Installations- und Superuser-Tokens sowie Mailinhalte nie in Tickets, Screenshots oder öffentliche Buildlogs kopieren.

## Manuelle Installation auf dem Raspberry Pi

1. Vorherigen Image-Tag beziehungsweise Image-Digest, Compose-Dateien, Umgebungsdatei, Mailtemplates und Caddy-Konfiguration sichern. Konsistenten PocketBase-Backup mit `server/scripts/backup.sh` erstellen und Wiederherstellung prüfen.
2. Nach gesonderter Freigabe den geprüften Commit auf den Pi übertragen. ARM64 wie bisher verwenden. Das Image dort lokal mit `docker build -t shopbandit-server:account-pages server` bauen oder ein separat freigegebenes ARM64-Image verwenden. Kein Update von PocketBase oder ntfy erforderlich.
3. Öffentliche HTTPS-URL und SMTP-Einstellungen in der lokalen Umgebungsdatei bewusst prüfen. Gewünschten Image-Tag in der vorhandenen Compose-Konfiguration setzen. Kein Portmapping auf `0.0.0.0` hinzufügen.
4. Zunächst in einer separaten Testinstanz mit Datenbankkopie prüfen. Die Migration läuft beim neuen PocketBase-Start automatisch und setzt die beiden Templates. Bei Betrieb ohne Docker auch `pb_public` neben `pb_hooks`, `pb_migrations` und Binary übertragen; Arbeitsverzeichnis des Dienstes muss stimmen.
   Bei vorhandener nativer Installation ausdrücklich die bestehende systemd-Unit prüfen: Die neue Vorlage bindet nur an `127.0.0.1:8090`. Frühere Vorlagen verwendeten `0.0.0.0:8090`; diese Änderung wird nicht automatisch auf dem Pi übernommen. Einen noch extern erreichbaren Port vor Freigabe mit Loopback-Bindung beziehungsweise Firewall schließen.
5. Geprüfte Caddy-Routen übernehmen. Vor dem Reload mit `caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile` validieren. Erst danach nach eigener Freigabe PocketBase aktualisieren und Caddy neu laden.
6. Die untenstehenden externen Sicherheits- und Funktionstests ausführen. Die Android-App separat aus dem geprüften Stand installieren. Kein automatischer Push oder Deployment gehört zu diesen Änderungen.

## Backup und Rollback

Vor dem Update muss ein konsistenter vollständiger `pb_data`-Snapshot vorliegen. Zusätzlich Caddy-Konfiguration, Umgebungsdatei und bisherige Templates sichern. Ohne vorhandene und geprüfte Sicherung nicht umstellen.

Bei Problemen zuerst Zugriff begrenzen, PocketBase stoppen und vorheriges Serverimage samt passender gesicherter Datenbank wiederherstellen (Details in `docs/SERVER.md`). Nicht bei laufendem Prozess Datenbankdateien überschreiben. Änderungen seit dem Backup separat sichern und einen möglichen Verlust ausdrücklich berücksichtigen. Neue Templates nicht mit einem Image ohne Accountdateien kombinieren.

Der Migration-Down-Pfad verwendet Standard-Dashboardtemplates. Da das Dashboard öffentlich gesperrt bleibt, ist für einen sicheren Rollback die gemeinsam gesicherte Version von Image, Datenbank und Templates vorzuziehen. Die öffentliche Adminsperre nicht entfernen, um alte Links wieder nutzbar zu machen; stattdessen neue Accountlinks anfordern. Die ursprüngliche Caddy-Datei nur übernehmen, wenn sie den Adminzugriff ebenfalls sicher sperrt.

Bei Android schützt die neue lokale Datenbanksicherung ausstehende Änderungen. Vor einem Downgrade keine Appdaten löschen oder die App deinstallieren; ein Downgrade muss die neue Archivversion unterstützen. Bei einem erzwungenen Sessionende erneut mit demselben Konto anmelden, um passende Änderungen wiederherzustellen. Ein anderer Server oder Haushalt erhält darauf keinen Zugriff.

## Tests vor und nach dem Deployment

Automatisiert, nur lokal und mit Wegwerfdaten:

```sh
node --test server/scripts/account-ui.test.cjs
docker build -t shopbandit-account:test server
python3 server/scripts/test-account-pages.py --image shopbandit-account:test
```

Die Integration startet eine neue PocketBase-Instanz mit lokalem SMTP-Empfänger ausschließlich im Arbeitsspeicher sowie echten Caddy-Routen. Sie prüft gültige, ungültige, abgelaufene, wiederverwendete und parallele Links, Mailtemplates, alte Auth-Tokens, Rate-Limits, IP-Header-Spoofing, öffentliche App-Routen, Adminsperren, Sicherheitsheader und Tokenfreiheit der PocketBase-Aktivitätslogs. Sie berührt keine bestehenden Container, Volumes oder produktiven Dienste. Produktionslimits werden nicht zum Bestehen der Tests deaktiviert.

Nach einer später manuell freigegebenen Installation von außerhalb des Heimnetzes prüfen:

- Beide Accountseiten laden über HTTPS; CSP, `no-store`, `no-referrer`, `nosniff`, Frame-Verbot und HSTS sind vorhanden.
- `/_/`, `/api/settings` und `/api/collections/_superusers/auth-with-password` liefern 404. Auch der Superuser-Collection-ID-Alias ist gesperrt. PocketBase-Port 8090 ist extern nicht erreichbar.
- Eine neue Testmail aus Login und Account-Einstellungen zeigt dieselben sicheren Accountseiten. Verifizierung, Passwortregeln, Erfolgsmeldung und erneute Anmeldung funktionieren.
- Alter Link wird abgewiesen. Kein Token erscheint nach Verarbeitung in der URL, in Referrern, Browser-Speichern, Logs oder Analytics. Keine fremden Netzwerkziele werden aufgerufen.
- Einkaufslisten, Kategorien, Haushalte, Live-Updates und Benachrichtigungen funktionieren weiter. Offline-Änderung anlegen, abmelden und erneut anmelden: Änderung bleibt geschützt.

Ohne Netz kann die App weitere lokale Push-Anzeigen verhindern, aber die sofortige Löschung des entfernten Push-Endpunkts nicht garantieren. Ein alter Distributor kann bis zur Bereinigung weiterhin Metadaten empfangen. SMTP-Zustellung, reale Domain/TLS-Konfiguration und ein echter Android-Systemtest bleiben Prüfungen auf der jeweiligen Installation.

## Vorheriger Phase-2-Prüfstand vom 6. Dezember 2026 (vor Docker-Anpassung)

| Prüfung | Ergebnis |
|---|---|
| `node --test server/scripts/account-ui.test.cjs` | 14/14 bestanden; Fragmententfernung, kein GET-Consume, Passwortregeln, sichere Requests, DE/EN, Unicode, Offline/429, Pagehide-Cleanup, Eingabefehler verbrauchen keinen gültigen Link, native Loopback-Bindung und sichere Push-Fehlerlogs |
| `python server/scripts/test-account-pages.py --image shopbandit-account:phase2-fixed` | Bestanden gegen echte Wegwerf-PocketBase/SMTP/Caddy-Instanzen; einschließlich aller vier Account-Limits, Alias- und Parallelfällen sowie erhaltener zwischenzeitlicher Profil-/Haushaltsänderung |
| Negativkontrolle des Reset-Regressionstests | Dasselbe Skript scheitert gegen das alte lokale Image gezielt an der überschriebenen Profil-/Haushaltsänderung; keine Erwartung wurde für den Fix abgeschwächt |
| Bestehender Server-Smoke-Test | Bestanden; Haushalte, Isolation, Einladungen, Push-Endpunktvalidierung |
| Bestehender Kategorie-API-Test | Bestanden; 159 API-Requests, 12 parallele Race-Runden, Haushaltisolation und Löschkonsistenz |
| Bestehender Produktions-Rate-Limit-Test | Bestanden; Registrierung, Authentifizierung und Einladungen |
| `test-category-upgrade.py --image shopbandit-account:phase2` | Gefüllte v1-Datenbankkopie migriert und nach Neustart ohne Datenverlust geprüft; der spätere Hook-Fix ändert die Migration nicht |
| Flutter-Gesamtsuite | 77 Tests bestanden; die zwei ohne Test-URL ausgelassenen Netzwerkintegrationstests wurden zusätzlich einzeln gegen lokale PocketBase ausgeführt |
| `pocketbase_sync_integration_test.dart` | Bestanden: zwei Geräte, Offline-Outbox, manuelle Kategorien, Realtime und Löschkonflikte mit echter API |
| `account_session_integration_test.dart` | Bestanden: echte Anmeldung, Offline-Abmeldung, Datei-Neustart und passende Online-Wiederherstellung; kein Android-Emulator |
| Flutter-Analyse und Drift-Codegenerierung | `flutter analyze --no-pub --fatal-infos` ohne Befund; `dart run build_runner build` erfolgreich |
| Android-Debug-APK | Lokal erfolgreich gebaut. Bestehende Warnung des Workmanager-Plugins zur künftigen Kotlin-Gradle-Migration; keine Abhängigkeiten aktualisiert |
| `rhysd/actionlint:1.7.7`, Python-Tests, Kategorie-Generator und `git diff --check` | Bestanden; 7 Python-Tests und 792 geprüfte Namen/Synonyme |
| Finale Serverimages `linux/amd64` und `linux/arm64` | Beide lokal mit korrigiertem Hook erfolgreich gebaut; kein Upload |

Die Serverregressionen liefen in neuen getrennten Containern mit unveränderten Produktionslimits. Auf diesem Windows-Checkout wurde der vorhandene Smoke-Test über Python mit normalisierten Zeilenumbrüchen an Bash übergeben. Die Integration benötigt Docker und lädt bei Bedarf das gepinnte Caddy-Testimage. Ein echter Raspberry Pi, ein Android-Gerät, produktive SMTP-Zustellung und öffentliche TLS-Zertifikate wurden dabei nicht angesprochen.
