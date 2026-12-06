import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:shopbandit/app.dart';
import 'package:shopbandit/auth/session.dart';
import 'package:shopbandit/l10n/app_localizations.dart';
import 'package:shopbandit/l10n/app_localizations_de.dart';
import 'package:shopbandit/l10n/app_localizations_en.dart';
import 'package:shopbandit/providers.dart';
import 'package:shopbandit/ui/auth_screens.dart';
import 'package:shopbandit/ui/settings_screen.dart';
import 'package:shopbandit/ui/theme.dart';

import 'account_fakes.dart';

Widget accountApp(AccountHarness h, Locale locale) => ProviderScope(
  overrides: [sessionProvider.overrideWith((ref) => h.session)],
  child: MaterialApp(
    locale: locale,
    theme: buildTheme(Brightness.light),
    darkTheme: buildTheme(Brightness.dark),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: const SettingsScreen(),
  ),
);

Future<void> closeWidgetHarness(WidgetTester tester, AccountHarness h) async {
  // ProviderScope owns/disposes the notifier. Native DB close runs in real async
  // after its widget subscribers have been removed.
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
  await tester.runAsync(h.session.db.close);
}

Future<void> openLogout(WidgetTester tester, String settingsLabel) async {
  await tester.tap(find.byTooltip(settingsLabel));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    find.byIcon(Icons.logout),
    300,
    scrollable: find.byType(Scrollable).last,
  );
  await tester.ensureVisible(find.byIcon(Icons.logout));
  await tester.pumpAndSettle();
  await tester.tap(find.byIcon(Icons.logout));
  await tester.pumpAndSettle();
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  for (final language in ['de', 'en']) {
    testWidgets(
      '$language account reset uses current email and displays translated success and cooldown',
      (tester) async {
        final requests = <http.Request>[];
        final h = await createAccountHarness(
          request: (r) async {
            requests.add(r);
            return http.Response('', 204);
          },
        );
        final t = language == 'de'
            ? AppLocalizationsDe()
            : AppLocalizationsEn();
        await tester.pumpWidget(accountApp(h, Locale(language)));
        await tester.pumpAndSettle();
        expect(find.text(t.resetPassword), findsOneWidget);
        expect(find.text(t.resetAccountHint), findsOneWidget);
        await tester.tap(find.text(t.resetPassword));
        await tester.pumpAndSettle();
        expect(requests, hasLength(1));
        expect(
          requests.single.url.path,
          '/api/collections/users/request-password-reset',
        );
        expect(jsonDecode(requests.single.body), {'email': accountEmail});
        expect(find.text(t.resetSent), findsOneWidget);
        expect(find.text(t.resetCooldown), findsOneWidget);
        final tile = tester.widget<ListTile>(
          find.ancestor(
            of: find.text(t.resetPassword),
            matching: find.byType(ListTile),
          ),
        );
        expect(tile.onTap, isNull);
        expect(h.session.loggedIn, isTrue);
        await closeWidgetHarness(tester, h);
      },
    );

    testWidgets(
      '$language account reset shows safe translated network failure',
      (tester) async {
        final h = await createAccountHarness(
          request: (_) async =>
              throw http.ClientException('do-not-show-secret-token'),
        );
        final t = language == 'de'
            ? AppLocalizationsDe()
            : AppLocalizationsEn();
        await tester.pumpWidget(accountApp(h, Locale(language)));
        await tester.pumpAndSettle();
        await tester.tap(find.text(t.resetPassword));
        await tester.pumpAndSettle();
        expect(find.text(t.errorOffline), findsOneWidget);
        expect(find.textContaining('do-not-show-secret-token'), findsNothing);
        expect(h.session.loggedIn, isTrue);
        await closeWidgetHarness(tester, h);
      },
    );
  }

  testWidgets(
    'confirmed logout routes to login even if notification cleanup fails and protected routes stay closed',
    (tester) async {
      final h = await createAccountHarness();
      h.session.cleanupNotifications = (_) async =>
          throw StateError('push unavailable');
      await h.session.prefs.setString(Prefs.locale, 'en');
      final t = AppLocalizationsEn();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sessionProvider.overrideWith((ref) => h.session)],
          child: const ShopBanditApp(),
        ),
      );
      await tester.pumpAndSettle();
      await openLogout(tester, t.settings);
      await tester.tap(find.widgetWithText(FilledButton, t.logout));
      await tester.pumpAndSettle();
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(h.session.loggedIn, isFalse);
      expect(h.secure.values[authStorageKey], isNull);
      final router = GoRouter.of(tester.element(find.byType(LoginScreen)));
      router.go('/settings');
      await tester.pumpAndSettle();
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.byType(SettingsScreen), findsNothing);
      await closeWidgetHarness(tester, h);
    },
  );

  testWidgets(
    'offline changes require an informed choice, cancel preserves session, keep logs out safely',
    (tester) async {
      final h = await createAccountHarness();
      await h.session.repo!.addItem('Offline Milch', quantity: '2');
      final pending = await h.session.db.pendingCount();
      await h.session.prefs.setString(Prefs.locale, 'de');
      final t = AppLocalizationsDe();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sessionProvider.overrideWith((ref) => h.session)],
          child: const ShopBanditApp(),
        ),
      );
      await tester.pumpAndSettle();
      await openLogout(tester, t.settings);
      expect(find.text(t.logoutPending), findsOneWidget);
      expect(find.text(t.logoutKeep), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, t.cancel));
      await tester.pumpAndSettle();
      expect(h.session.loggedIn, isTrue);
      expect(await h.session.db.pendingCount(), pending);
      await tester.tap(find.byIcon(Icons.logout));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, t.logoutKeep));
      await tester.pumpAndSettle();
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(await h.session.db.pendingCount(), 0);
      expect(
        await h.session.db.customSelect('SELECT * FROM session_archives').get(),
        hasLength(1),
      );
      await h.session.db.activateIdentity(
        accountServer,
        accountUser,
        accountHousehold,
        restore: true,
      );
      expect(await h.session.db.pendingCount(), pending);
      expect(
        (await h.session.db.select(h.session.db.catalogItems).getSingle()).name,
        'Offline Milch',
      );
      await closeWidgetHarness(tester, h);
    },
  );
}
