import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/app_info/app_info_provider.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/features/common/general_pref_tiles.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/profile/overview/profiles_notifier.dart';
import 'package:hiddify/features/strizh/strizh_account.dart';
import 'package:hiddify/features/strizh/strizh_signin.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

enum ConfigOptionSection {
  warp,
  fragment;

  static final _warpKey = GlobalKey(debugLabel: "warp-section-key");
  static final _fragmentKey = GlobalKey(debugLabel: "fragment-section-key");

  GlobalKey get key => switch (this) {
    ConfigOptionSection.warp => _warpKey,
    ConfigOptionSection.fragment => _fragmentKey,
  };
}

/// Strizh: экран настроек по макету — только Язык / Тема / Аккаунт + версия внизу.
/// Назад — стрелка в AppBar (→ домой). Технические разделы Hiddify (роутинг, DNS, inbound…)
/// видны только в скрытом «режиме разработчика» (7 тапов по версии на странице About).
class SettingsPage extends HookConsumerWidget {
  SettingsPage({super.key, String? section})
    : section = section != null ? ConfigOptionSection.values.byName(section) : null;

  final ConfigOptionSection? section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final devMode = ref.watch(Preferences.developerMode);
    final version = ref.watch(appInfoProvider).requireValue.presentVersion;
    final account = ref.watch(strizhAccountProvider).valueOrNull;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: () => context.goNamed('home'),
        ),
        title: Text(t.pages.settings.title),
      ),
      body: ListView(
        children: [
          const Gap(4),
          // Язык
          const LocalePrefTile(),
          // Тема
          const ThemeModePrefTile(),
          // Аккаунт — показывает состояние входа: почта + «Выйти», либо «Войти» (вход прямо в приложении).
          ListTile(
            leading: const Icon(Icons.person_rounded),
            title: Text(t.strizh.account),
            subtitle: account != null
                ? Text(account, maxLines: 1, overflow: TextOverflow.ellipsis)
                : null,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (account == null)
                  Text(t.strizh.signIn, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                const Gap(4),
                const Icon(Icons.chevron_right_rounded),
              ],
            ),
            onTap: () => account != null
                ? _showAccountSheet(context, ref, account, t)
                : showStrizhSignIn(context),
          ),

          // Технические разделы — только в режиме разработчика.
          if (devMode) ...[
            const Divider(height: 24),
            SettingsSection(
              title: t.pages.settings.general.title,
              icon: Icons.layers_rounded,
              namedLocation: context.namedLocation('general'),
            ),
            SettingsSection(
              title: t.pages.settings.routing.title,
              icon: Icons.route_rounded,
              namedLocation: context.namedLocation('routingOptions'),
            ),
            SettingsSection(
              title: t.pages.settings.dns.title,
              icon: Icons.dns_rounded,
              namedLocation: context.namedLocation('dnsOptions'),
            ),
            SettingsSection(
              title: t.pages.settings.inbound.title,
              icon: Icons.input_rounded,
              namedLocation: context.namedLocation('inboundOptions'),
            ),
            SettingsSection(
              title: t.pages.settings.tlsTricks.title,
              icon: Icons.content_cut_rounded,
              namedLocation: context.namedLocation('tlsTricks'),
            ),
            SettingsSection(
              title: t.pages.logs.title,
              icon: Icons.description_rounded,
              namedLocation: context.namedLocation('logs'),
            ),
          ],

          const Gap(28),
          // Нажатие по версии на странице About включает режим разработчика (7 тапов).
          Center(
            child: GestureDetector(
              onTap: () => context.go(context.namedLocation('about')),
              child: Text(
                'Strizh · v$version',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            ),
          ),
          const Gap(24),
        ],
      ),
    );
  }
}

Future<void> _openAccountSite() async {
  try {
    await launchUrl(Uri.parse('https://strizhvpn.com/account'), mode: LaunchMode.externalApplication);
  } catch (_) {}
}

/// Лист аккаунта (когда вошли): почта + «Открыть на сайте» + «Выйти» (чистит вход, отключает VPN,
/// удаляет премиум-профиль → возврат к бесплатному/стартовому экрану).
void _showAccountSheet(BuildContext context, WidgetRef ref, String email, Translations t) {
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(t.strizh.account, textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              const Gap(6),
              Text(email, textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              const Gap(16),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _openAccountSite();
                },
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: Text(t.strizh.accountOnSite),
                style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
              ),
              const Gap(10),
              FilledButton.icon(
                onPressed: () async {
                  Navigator.of(ctx).pop();
                  final prof = ref.read(activeProfileProvider).valueOrNull;
                  await ref.read(strizhAccountProvider.notifier).signOut();
                  if (prof != null) {
                    try {
                      await ref.read(profilesNotifierProvider.notifier).deleteProfile(prof);
                    } catch (_) {}
                  }
                },
                icon: const Icon(Icons.logout_rounded, size: 18),
                label: Text(t.strizh.signOut),
                style: FilledButton.styleFrom(
                  backgroundColor: theme.colorScheme.errorContainer,
                  foregroundColor: theme.colorScheme.onErrorContainer,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
              const Gap(8),
              Text(
                t.strizh.signOutHint,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class SettingsSection extends HookConsumerWidget {
  const SettingsSection({
    super.key,
    required this.title,
    required this.icon,
    this.subtitle,
    required this.namedLocation,
  });

  final String title;
  final Widget? subtitle;
  final IconData icon;
  final String namedLocation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: subtitle,
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => context.go(namedLocation),
    );
  }
}
