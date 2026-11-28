import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/proxy/active/ip_widget.dart';
import 'package:hiddify/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:hiddify/features/strizh/strizh_api.dart';
import 'package:hiddify/features/strizh/strizh_connected.dart';
import 'package:hiddify/features/strizh/strizh_geo.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Выбор страны подключения. Премиум-страны помечены короной; free-пользователь по премиум-стране
/// получает Premium-окно (вход/покупка). Каталог берётся с бэкенда (/locations). Тап по доступной
/// стране РЕАЛЬНО переключает выходной узел (changeProxy по совпадению страны), не просто вкл/выкл.
///
/// [parentRef] — ref родительского экрана (живёт после закрытия листа), используется для действий
/// (подключение/переключение) уже ПОСЛЕ pop; собственный ref листа — только для построения UI.
Future<void> showStrizhLocations(BuildContext context, WidgetRef parentRef) {
  final rootCtx = context;
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => _LocationsSheet(parentRef: parentRef, rootCtx: rootCtx),
  );
}

class _LocationsSheet extends ConsumerStatefulWidget {
  const _LocationsSheet({required this.parentRef, required this.rootCtx});

  final WidgetRef parentRef;
  final BuildContext rootCtx;

  @override
  ConsumerState<_LocationsSheet> createState() => _LocationsSheetState();
}

class _LocationsSheetState extends ConsumerState<_LocationsSheet> {
  final _api = StrizhApi();
  List<Map<String, dynamic>>? _locs;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _error = false;
      _locs = null;
    });
    final l = await _api.locations();
    if (!mounted) return;
    setState(() {
      if (l.isEmpty) {
        // Пусто может быть и ошибкой сети, и реально пустым каталогом — различаем для кнопки «Повторить».
        _locs = [];
        _error = true;
      } else {
        _locs = l;
      }
    });
  }

  bool get _isFree {
    final p = widget.parentRef.read(activeProfileProvider).valueOrNull;
    if (p == null) return true;
    return p.name.toLowerCase().contains('free');
  }

  Future<void> _tap(Map<String, dynamic> loc) async {
    final premium = loc['premium'] == true;
    final code = (loc['code'] as String? ?? '').toUpperCase();
    Navigator.of(context).pop();
    if (premium && _isFree) {
      showStrizhPremiumSheet(widget.rootCtx);
      return;
    }
    final ref = widget.parentRef; // родительский ref — живёт после закрытия листа
    final cs = ref.read(connectionNotifierProvider).valueOrNull;
    final connected = cs is Connected || cs is HotReloading;
    if (!connected) {
      try {
        await ref.read(connectionNotifierProvider.notifier).toggleConnection();
      } catch (_) {}
    }
    await _selectCountry(ref, code);
  }

  /// Выбирает выходной узел нужной страны в активной группе прокси. Группа появляется не сразу после
  /// коннекта, поэтому пробуем несколько раз.
  Future<void> _selectCountry(WidgetRef ref, String code) async {
    if (code.isEmpty) return;
    for (var i = 0; i < 12; i++) {
      final g = ref.read(proxiesOverviewNotifierProvider).valueOrNull;
      if (g != null) {
        for (final it in g.items) {
          final tagCc = it.tag.toUpperCase();
          final geoCc = (it.ipinfo.countryCode).toUpperCase();
          if (tagCc == code || geoCc == code) {
            try {
              await ref.read(proxiesOverviewNotifierProvider.notifier).changeProxy(g.tag, it.tag);
            } catch (_) {}
            return;
          }
        }
      }
      await Future.delayed(const Duration(milliseconds: 400));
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
            else if (_error)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Column(
                  children: [
                    Text(
                      t.strizh.errNetwork,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    const Gap(12),
                    OutlinedButton(onPressed: _load, child: Text(t.strizh.retry)),
                  ],
                ),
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
    final name = (loc['name'] as String?)?.trim();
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
                    (name != null && name.isNotEmpty) ? name : strizhCountryName(cc),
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
