# Unabhängiger Review: Accountseiten und Logout

## Nachprüfung Docker/Funnel vor v1.1.1-rc.1

Der unabhängige Reviewer hat zusätzlich `server/deploy/Caddyfile.docker`, den zugehörigen Test-/CI-Diff, die konkrete Installationsanleitung und die Versionsänderung geprüft. Ergebnis nach Korrekturschleife: **keine offenen Critical-, High-, Medium- oder Low-Befunde** in dieser Anpassung.

Bestätigt sind der ausschließliche Listener `:80`, der Upstream `pocketbase:8090`, die unveränderte öffentliche Positivliste samt Admin-/ID-Alias-Sperre und Sicherheitsheader sowie das Nichtvertrauen angelieferter IP-Header. Der vorhandene SSH-Adminweg zu Hostport 18082 wird nicht durch eine neue Superuser-IP-Liste eingeschränkt; die Gateway-Besonderheit ist dokumentiert. Caddy bleibt hinter dem unveränderten TLS-Funnel auf Hostport 18083, ohne eigenen Port-443-Listener. Produktive Compose-/SMTP-/Funnel-Einstellungen bleiben unverändert.

Zwei Low-Befunde wurden nachgeprüft und geschlossen: uneindeutige native Portbeispiele in der Dokumentation sind klar von Docker abgegrenzt; SSE-Testschleifen melden ein unerwartetes Streamende ausdrücklich statt bis zum Gesamttimeout zu laufen. Die erfolgreiche Docker-Integration wurde anhand des Protokolls und der Assertions geprüft; der Reviewer führte keinen eigenen zusätzlichen Komplettlauf aus. Registrierung/Anmeldung, echte Listen-/Katalogänderungen und Kategorien, ein zugestelltes SSE-Ereignis, Mailabläufe, Adminsperren und gefälschte IP-Header wurden vom Developer lokal in einem eigenen Docker-Bridge-Netz getestet. Der native Regressionstest blieb ebenfalls grün. Ergänzend bestanden 15 Node- und 8 Python-Tests sowie Actionlint.

Verbleibende Betriebsgrenze: Die echte öffentliche Besucher-IP ist hinter der vorhandenen Funnel-/Docker-Kette nicht verifiziert. Rate-Limits können mehrere Besucher gemeinsam betreffen; die Limits werden nicht abgeschaltet oder durch ungesicherte Header umgangen. Tatsächlicher SSH-Zugriff, Firewall und Funnel-TLS müssen bei einer später ausdrücklich freigegebenen Installation geprüft werden. Keine produktiven Systeme wurden angesprochen.

Die folgenden Abschnitte dokumentieren den vorherigen Phase-2-Review.

Stand: 6. Dezember 2026, Branch `feature/account-pages`. Prüfung der lokalen Änderungen; keine produktiven Systeme angesprochen. Developer und Reviewer arbeiteten getrennt. Der Reviewer änderte keinen Produktivcode. Der Developer korrigierte die Befunde; anschließend prüfte der Reviewer den korrigierten Code und die tatsächlichen Testprotokolle erneut.

## Ergebnis

Im nachgeprüften Stand meldet der unabhängige Reviewer **keine offenen Critical-, High- oder Medium-Befunde**. Die ursprünglich niedrige Dokumentationsabweichung bei Testzahlen wurde anschließend ebenfalls korrigiert. Diese Bewertung ist keine Aussage über die unverändert laufende Raspberry-Pi-Installation.

| Schwere | Befund | Behebung und Nachweis |
|---|---|---|
| Critical | Kein Befund | Keine kritischen Probleme im geprüften Änderungsumfang festgestellt. |
| High | Der native Reset-Callback verwendet einen vor dem Hook geladenen Record. Ersetzen von `e.record` allein konnte eine zwischenzeitliche Profil-/Haushaltsänderung wieder überschreiben. | `server/pb_hooks/account_pages.pb.js`: erneuter Tokenlookup in einer Transaktion und Aktualisierung des ursprünglichen Record-Pointers über `setRaw` aus dem frischen Datensatz. Native Passwortvalidierung, Tokenrotation, Lifecycle und Antwortverhalten bleiben erhalten. `000_account_stale.pb.js` und `account-integration.py` erzwingen den Ablauf und prüfen erhaltene Werte. Negativkontrolle scheitert beim alten Image gezielt; korrigiertes Image besteht. **Nachreview: geschlossen.** |
| High | Pushfehler konnten Logout verhindern; Auth-Clear bestätigte keine dauerhafte Löschung; ausstehende Änderungen wurden entfernt. | Zentraler Ablauf in `app/lib/auth/session.dart`, abwartbarer `durable_auth_store.dart`, dauerhafter Logout-Marker, transaktionale kontogebundene Archive in `data/db.dart`, Warnung und gesonderte Verwerfbestätigung. Tests für Lösch-/Pushfehler, Neustart, Identitätstrennung und echte API-Wiederherstellung. **Geschlossen.** |
| Medium | Späte Auth-, Sync- oder Push-Antworten konnten nach Sessionende weiterwirken. Legacy-Pushsitzungen ohne Epoch-Wert ließen sich nach Upgrade nicht aktivieren. | Retirierte Auth-Stores, Session- und Push-Generationen, eindeutige Push-Instanzen und Prüfungen nach asynchronen Schritten. Einheitlicher Legacy-Default. `session_test.dart` und `push_race_test.dart` prüfen verzögerte Antworten und weiterhin funktionierende aktuelle Registrierungen. **Geschlossen.** |
| Medium | Öffentliche Adminpfade waren in bisherigen Proxybeispielen nicht umfassend gesperrt; native Dienstvorlage lauschte an allen Interfaces. Reset-/Verification-Prefix-Limits waren unwirksam. | Caddy-Positivliste statt allgemeiner API-Freigabe, Loopback-Bindung der nativen Vorlage, Aktionstags für alle vier Mailaktionen einschließlich Collection-ID-Aliasen. Reale Caddy- und Rate-Limit-Tests. Bestehende Installationen müssen bewusst manuell angepasst werden. **In den gelieferten Vorlagen geschlossen.** |
| Low | Eine Passwort-Feldvalidierung wurde als verbrauchter Link behandelt; UI-Maximum stimmte nicht mit PocketBase überein. | Maximum 255; nur bekannte Feldnamen werden auf lokale Texte abgebildet. Eingabefehler erhalten den Link, Servertexte werden nicht dargestellt. Node-Regressionen. **Geschlossen.** |
| Low | Dokumentation enthielt zwischenzeitlich ältere Testzahlen/Imagebezeichnungen. | `ACCOUNT_PAGES.md` wurde nach dem finalen Lauf aktualisiert. **Geschlossen.** |

## Geprüfte Schutzmaßnahmen

- Öffentliche Caddy-Routen erlauben ausschließlich Accountseiten, lokale Assets und benötigte Benutzerfunktionen. Dashboard, Superuser-Name/-ID-Aliase und privilegierte APIs bleiben öffentlich gesperrt. Ports und Dienste bleiben bestehen.
- Die Seiten übertragen Tokens im Fragment, entfernen die sichtbare URL sofort und verwenden nur Arbeitsspeicher sowie erforderliche POST-Bodies. Keine Analytics, Drittanbieterressourcen oder Browser-Speicher. CSP, `no-store`, `no-referrer`, Frame-Verbot und weitere Header sind vorhanden.
- Die letzte Push-Loghärtung wurde ebenfalls unabhängig lesend bestätigt: nur interne Endpoint-ID, kein Transportfehlertext und keine Capability-URL. Die Dokumentation mit 14 Node-Tests und 77 Flutter-Tests plus zwei API-Integrationstests wurde nachgeprüft.
- Kein dynamisches HTML aus Link- oder Serverinhalten, kein Redirect-Ziel aus Eingaben. Bestätigungen benötigen eine bewusste Benutzeraktion. API-Aufrufe senden keine Cookies und folgen keinen Redirects.
- Passwort-Reset und E-Mail-Verifizierung verwenden die bestehenden PocketBase-Endpunkte. Transaktionale erneute Prüfung verhindert parallele Mehrfachverwendung. Alte Auth-/Reset-Token sind nach Passwortänderung ungültig.
- Generische Antworten vermeiden eine Kontoexistenz-Auskunft, soweit PocketBase dies unterstützt. App-Wiederholungsschutz ergänzt unveränderte serverseitige Produktionslimits.
- Archive enthalten keine Authentifizierungsdaten. Wiederherstellung ist nur nach erfolgreicher passender Online-Anmeldung möglich; andere Server, Konten oder Haushalte erhalten keinen Zugriff. Fehlgeschlagene Archivierung erhält aktive Daten durch Rollback.

## Art der Nachprüfung und Grenzen

Der Reviewer reproduzierte das ursprüngliche High-Problem unabhängig am alten lokalen Image. Frühere komplette Nachprüfläufe scheiterten an einer inzwischen korrigierten Header-Testfixture. Den grünen Abschlusslauf gegen das korrigierte Image prüfte der Reviewer anhand des aktuellen Codes, der konkreten Assertions und des vom Developer ausgeführten Protokolls; ein zusätzlicher eigener grüner Komplettlauf wird nicht behauptet.

Die tatsächlich ausgeführten Prüfungen und manuellen Installationsschritte stehen in [ACCOUNT_PAGES.md](ACCOUNT_PAGES.md). Der Neustarttest öffnet dieselbe SQLite-Datei in einer neuen AppSession; er startet keinen echten Android-Prozess. Android-Systemzustellung, reale SMTP-Zustellung, öffentliche TLS-Zertifikate sowie installierte Proxy-/Firewallregeln bleiben Prüfungen auf dem Zielgerät nach einer gesonderten Deploymentfreigabe.

Offline lässt sich die sofortige Entfernung eines entfernten Push-Endpunkts nicht garantieren. Die App unterdrückt lokale Anzeigen und behält kontogebundene Bereinigungsreferenzen, ohne einen Auth-Token dafür aufzubewahren. Lokale Einkaufsdaten und Archive bleiben im bestehenden privaten App-Datenbereich; sie erhalten keine zusätzliche Datenbankverschlüsselung. Accountseiten erwarten die API an der Domainwurzel; ein Betrieb hinter einem URL-Unterpfad benötigt gesonderte Routinganpassungen.

Weder Push, Merge, Release noch produktive Konfigurations- oder Datenbankänderungen wurden vorgenommen.
