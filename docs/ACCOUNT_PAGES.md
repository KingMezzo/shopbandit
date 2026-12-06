# Accountseiten und sichere Abmeldung

Diese Anleitung bereitet eine manuelle Installation vor. Sie führt keine Änderungen auf dem Raspberry Pi aus. Dienste und Ports bleiben PocketBase `127.0.0.1:8090` und ntfy `127.0.0.1:8091`.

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

Zusätzlicher Schutz: `SHOPBANDIT_SUPERUSER_IPS=127.0.0.1,::1` ausdrücklich konfigurieren, wenn die Administration über lokale SSH-Weiterleitung erfolgt. Ein leerer Wert lässt die bisherige Einstellung unverändert. Bestehende Administrationswege vorher überprüfen.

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

## Tatsächlich lokal geprüft am 6. Dezember 2026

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
