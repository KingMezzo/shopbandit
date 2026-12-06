import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/constants.dart';
import '../providers.dart';
import '../core/items.dart';
import '../data/db.dart';
import '../push/push_service.dart';
import 'household_screen.dart' show confirm;
import 'widgets.dart';
import 'category_widgets.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  PushMode? _push;
  bool _accountBusy = false;

  @override
  void initState() {
    super.initState();
    PushService.instance
        .currentMode()
        .then((m) {
          if (mounted) setState(() => _push = m);
        })
        .catchError((_) {
          if (mounted) setState(() => _push = PushMode.off);
        });
  }

  Future<void> _resetPassword() async {
    final session = ref.read(sessionProvider);
    final t = context.t;
    if (!session.resetAvailable) return;
    try {
      await session.requestAccountPasswordReset();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(t.resetSent)));
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _logout({bool changeServer = false}) async {
    if (_accountBusy) return;
    setState(() => _accountBusy = true);
    final session = ref.read(sessionProvider);
    final t = context.t;
    final router = GoRouter.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      var discard = false;
      var confirmed = false;
      while (!confirmed) {
        final pending = await session.db.pendingCount();
        if (!mounted) return;
        if (pending == 0) {
          confirmed = await confirm(
            context,
            title: changeServer ? t.changeServer : t.logout,
            message: t.logoutMessage,
            action: t.logout,
          );
          if (!confirmed) return;
        } else {
          final choice = await showDialog<String>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(t.logout),
              content: Text(t.logoutPending),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(t.cancel),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, 'sync'),
                  child: Text(t.syncBeforeLogout),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, 'discard'),
                  child: Text(t.discardPending),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, 'keep'),
                  child: Text(t.logoutKeep),
                ),
              ],
            ),
          );
          if (choice == null || !mounted) return;
          if (choice == 'sync') {
            await session.sync?.resetBackoff();
            await session.sync?.sync(preserveRejected: true);
            continue; // Re-check the actual queue, including failed uploads.
          }
          if (choice == 'discard') {
            discard = await confirm(
              context,
              title: t.discardPending,
              message: t.discardPendingConfirm,
              action: t.discardPending,
            );
            if (!discard) continue;
          }
          confirmed = true;
        }
      }
      await session.logout(discardPending: discard);
      if (changeServer) router.go('/server');
      if (session.logoutCleanupWarning) {
        messenger.showSnackBar(SnackBar(content: Text(t.logoutCleanupWarning)));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(errorText(t, e))));
    } finally {
      if (mounted) setState(() => _accountBusy = false);
    }
  }

  Future<void> _togglePush(bool on) async {
    try {
      await _changePush(on);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _changePush(bool on) async {
    final t = context.t;
    final messenger = ScaffoldMessenger.of(context);
    if (!on) {
      await PushService.instance.disable();
      if (mounted) setState(() => _push = PushMode.off);
      return;
    }
    final distributors = await PushService.instance.distributors();
    String? chosen;
    if (distributors.length > 1 && mounted) {
      chosen = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text(t.chooseDistributor),
          children: [
            for (final d in distributors)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, d),
                child: Text(d),
              ),
          ],
        ),
      );
      if (chosen == null) return;
    }
    final mode = await PushService.instance.enable(distributor: chosen);
    if (!mounted) return;
    setState(() => _push = mode);
    if (mode == PushMode.polling) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(t.pushPollingHint),
          duration: const Duration(seconds: 6),
        ),
      );
    }
  }

  Future<void> _editName() async {
    final t = context.t;
    final session = ref.read(sessionProvider);
    final c = TextEditingController(text: session.user?.getStringValue('name'));
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.displayName),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(t.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, c.text),
            child: Text(t.save),
          ),
        ],
      ),
    );
    c.dispose();
    if (name == null || name.trim().isEmpty) return;
    try {
      await session.updateName(name);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final session = ref.watch(sessionProvider);
    final locale = ref.watch(localeProvider);
    final user = session.user;
    final verified = user?.getBoolValue('verified') ?? false;
    final pushLabel = switch (_push) {
      PushMode.unifiedPush => t.pushModeUnifiedPush,
      PushMode.polling => t.pushModePolling,
      _ => t.pushModeOff,
    };

    return Scaffold(
      appBar: GradientAppBar(title: Text(t.settings)),
      body: ListView(
        children: [
          _Section(t.account),
          ListTile(
            leading: const Icon(Icons.person_outline),
            title: Text(user?.getStringValue('name') ?? ''),
            subtitle: Text(user?.getStringValue('email') ?? ''),
            trailing: const Icon(Icons.edit_outlined),
            onTap: _editName,
          ),
          if (!verified)
            ListTile(
              leading: const Icon(Icons.mark_email_unread_outlined),
              title: Text(t.emailNotVerified),
              subtitle: Text(t.resendVerification),
              onTap: () async {
                final messenger = ScaffoldMessenger.of(context);
                try {
                  await session.resendVerification();
                  messenger.showSnackBar(
                    SnackBar(content: Text(t.verificationSent)),
                  );
                } catch (e) {
                  if (context.mounted) showError(context, e);
                }
              },
            ),
          ListTile(
            leading: const Icon(Icons.lock_reset),
            title: Text(t.resetPassword),
            subtitle: Text(
              session.resetBusy
                  ? t.resetSending
                  : session.resetAvailable
                  ? t.resetAccountHint
                  : t.resetCooldown,
            ),
            onTap: session.resetAvailable && !_accountBusy
                ? _resetPassword
                : null,
          ),
          _Section(t.notifications),
          SwitchListTile(
            secondary: const Icon(Icons.notifications_outlined),
            title: Text(t.notifyOnAdd),
            subtitle: Text(pushLabel),
            value: _push != null && _push != PushMode.off,
            onChanged: _push == null ? null : _togglePush,
          ),
          _Section(t.list),
          ListTile(
            leading: const Icon(Icons.inventory_2_outlined),
            title: Text(t.manageCatalog),
            subtitle: Text(t.manageCatalogHint),
            onTap: () => context.push('/settings/catalog'),
          ),
          ListTile(
            leading: const Icon(Icons.category_outlined),
            title: Text(t.manageCategories),
            subtitle: Text(t.manageCategoriesHint),
            onTap: () => context.push('/settings/categories'),
          ),
          _Section(t.language),
          RadioGroup<String>(
            groupValue: locale?.languageCode ?? 'system',
            onChanged: (v) =>
                ref.read(localeProvider.notifier).set(v == 'system' ? null : v),
            child: Column(
              children: [
                RadioListTile(value: 'system', title: Text(t.languageSystem)),
                const RadioListTile(value: 'de', title: Text('Deutsch')),
                const RadioListTile(value: 'en', title: Text('English')),
              ],
            ),
          ),
          _Section(t.server),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: Text(session.serverUrl ?? ''),
            subtitle: Text(t.changeServerHint),
            onTap: _accountBusy ? null : () => _logout(changeServer: true),
          ),
          ListTile(
            leading: const Icon(Icons.logout),
            title: Text(t.logout),
            onTap: _accountBusy ? null : _logout,
          ),
          _Section(t.about),
          AboutListTile(
            icon: const Icon(Icons.info_outline),
            applicationName: AppInfo.name,
            applicationLegalese: 'GPL-3.0 · ${AppInfo.sourceUrl}',
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Semantics(
        header: true,
        child: Text(
          title,
          style: Theme.of(context).textTheme.labelLarge
              ?.copyWith(color: Theme.of(context).colorScheme.primary),
        ),
      ),
    );
  }
}

/// Lists all catalog items; swipe or tap the bin to remove one.
class CatalogScreen extends ConsumerStatefulWidget {
  const CatalogScreen({super.key});

  @override
  ConsumerState<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends ConsumerState<CatalogScreen> {
  String _query = '';
  String? _filter;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final all = ref.watch(catalogProvider).value ?? const <CatalogItem>[];
    final categories =
        ref.watch(categoriesProvider).value ?? const <Category>[];
    final byId = {for (final c in categories) c.id: c};
    final activeFilter = byId.containsKey(_filter) ? _filter : null;
    final items = all
        .where(
          (c) =>
              normalizeItemName(c.name).contains(_query) &&
              (activeFilter == null || c.category == activeFilter),
        )
        .toList();
    final repo = ref.watch(sessionProvider.select((s) => s.repo));
    return Scaffold(
      appBar: GradientAppBar(title: Text(t.manageCatalog)),
      body: all.isEmpty
          ? EmptyState(
              title: t.catalogEmptyTitle,
              message: t.catalogEmptyMessage,
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      TextField(
                        decoration: InputDecoration(
                          labelText: t.searchProducts,
                          prefixIcon: const Icon(Icons.search),
                        ),
                        onChanged: (v) =>
                            setState(() => _query = normalizeItemName(v)),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        key: ValueKey(activeFilter),
                        initialValue: activeFilter ?? '',
                        isExpanded: true,
                        decoration: InputDecoration(labelText: t.category),
                        items: [
                          DropdownMenuItem(
                            value: '',
                            child: Text(t.allCategories),
                          ),
                          for (final c in categories)
                            DropdownMenuItem(
                              value: c.id,
                              child: Text(
                                categoryName(c, t),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) =>
                            setState(() => _filter = v == '' ? null : v),
                      ),
                    ],
                  ),
                ),
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(t.noProductsFound),
                  ),
                Expanded(
                  child: ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (context, i) {
                      final c = items[i];
                      return ListTile(
                        title: Text(c.name),
                        leading: byId[c.category] == null
                            ? const Icon(Icons.category_outlined)
                            : CategoryBadge(category: byId[c.category]!),
                        subtitle: Text(
                          '${byId[c.category] == null ? t.categoryOther : categoryName(byId[c.category]!, t)} · ${t.boughtTimes(c.purchaseCount)}',
                        ),
                        onTap: () => editProductCategory(context, c),
                        trailing: IconButton(
                          tooltip: t.deleteNamed(c.name),
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            final ok = await confirm(
                              context,
                              title: t.deleteNamed(c.name),
                              message: t.deleteCatalogMessage,
                              action: t.delete,
                            );
                            if (ok) await repo?.deleteCatalogItem(c.id);
                          },
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
