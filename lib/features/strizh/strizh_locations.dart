import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/features/strizh/strizh_api.dart';
import 'package:hiddify/features/strizh/strizh_connected.dart';
import 'package:hiddify/features/strizh/strizh_geo.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Выбор страны подключения. Премиум-страны помечены короной; free-пользователь по премиум-стране
/// получает Premium-окно (вход/покупка). Каталог берётся с бэкенда (/locations).
Future<void> showStrizhLocations(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => const _LocationsSheet(),
  );
}

class _LocationsSheet extends ConsumerStatefulWidget {
  const _LocationsSheet();

  @override
  ConsumerState<_LocationsSheet> createState() => _LocationsSheetState();
}

class _LocationsSheetState extends ConsumerState<_LocationsSheet> {
  final _api = StrizhApi();
  List<Map<String, dynamic>>? _locs;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final l = await _api.locations();
    if (mounted) setState(() => _locs = l);
  }

  bool get _isFree {
    final p = ref.read(activeProfileProvider).valueOrNull;
    if (p == null) return true;
    return p.name.toLowerCase().contains('free');
  }

  Future<void> _tap(Map<String, dynamic> loc) async {
    final premium = loc['premium'] == true;
    Navigator.of(context).pop();
    if (premium && _isFree) {
      showStrizhPremiumSheet(context);
      return;
    }
    // Доступная локация: если ещё не подключены — подключаемся.
    final s = ref.read(connectionNotifierProvider).valueOrNull;
    final connected = s is Connected || s is HotReloading;
    if (!connected) {
      try {
        await ref.read(connectionNotifierProvider.notifier).toggleConnection();
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = ref.watch(translationsProvider).requireValue;
    final locs = _locs;
    final free = _isFree;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t.strizh.locationsTitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
            ),
            const Gap(14),
            if (locs == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 36),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (locs.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: Text(
                  t.strizh.locationsEmpty,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              )
            else
              ...locs.map((loc) => _row(theme, t, loc, free)),
          ],
        ),
      ),
    );
  }

  Widget _row(ThemeData theme, Translations t, Map<String, dynamic> loc, bool free) {
    final cc = (loc['code'] as String? ?? '').toUpperCase();
    final premium = loc['premium'] == true;
    final locked = premium && free;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _tap(loc),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(
              children: [
                if (cc.isNotEmpty)
                  IPCountryFlag(countryCode: cc, size: 26, radius: 6)
                else
                  Icon(Icons.public_rounded, size: 22, color: theme.colorScheme.primary),
                const Gap(12),
                Expanded(
                  child: Text(
                    strizhCountryName(cc),
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                if (premium) ...[
                  Icon(Icons.workspace_premium_rounded, size: 18, color: theme.colorScheme.primary),
                  const Gap(6),
                  Text(
                    t.strizh.tagPremium,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ] else
                  Text(
                    t.strizh.tagFree,
                    style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                const Gap(8),
                Icon(
                  locked ? Icons.lock_rounded : Icons.chevron_right_rounded,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
