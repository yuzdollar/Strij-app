import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/locale_preferences.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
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
      // null = ошибка загрузки → экран «ошибка сети + Повторить»; список (в т.ч. пустой) = успех.
      if (l == null) {
        _locs = [];
        _error = true;
      } else {
        _locs = l;
        _error = false;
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
    // Всё ниже — на родительском ref (лист уже закрыт). Показываем тост, т.к. переключение идёт
    // несколько секунд в фоне, а главный экран пока показывает старую страну.
    final ref = widget.parentRef;
    final t = ref.read(translationsProvider).requireValue;
    final ru = ref.read(localePreferencesProvider) == AppLocale.ru;
    final notif = ref.read(inAppNotificationControllerProvider);
    notif.showInfoToast(t.strizh.switchingTo(country: strizhCountryName(code, ru: ru)));
    final cs = ref.read(connectionNotifierProvider).valueOrNull;
    // Подключаемся ТОЛЬКО если VPN реально отключён. Waiting/NoAvailableProxies/HotReloading —
    // это «запущен» (isRunning): toggleConnection там ОТКЛЮЧИЛ бы туннель вместо смены узла.
    if (cs == null || cs.isDisconnected) {
      try {
        await ref.read(connectionNotifierProvider.notifier).toggleConnection();
      } catch (_) {}
    }
    final ok = await _selectCountry(ref, code);
    if (!ok) notif.showErrorToast(t.pages.proxies.switchFailed);
  }

  /// ISO-код страны из тега узла. Тег ядра может нести скрытый суффикс через «§»
  /// (напр. «DE§0») — берём часть до «§». Для подписи/сопоставления, НЕ для changeProxy
  /// (туда идёт сырой тег, который знает ядро).
  String _ccFromTag(String tag) => tag.split('§').first.trim().toUpperCase();

  /// Выбирает выходной узел нужной страны в активной группе прокси. Если у страны НЕСКОЛЬКО узлов
  /// (мультинода — напр. 2 IP в Нидерландах), пингуем их и цепляем быстрейший ИЗ НИХ; если узел один
  /// — цепляем сразу (пинг не нужен). Группа появляется не сразу после коннекта, поэтому ждём её.
  /// true — узел страны закреплён; false — страна не нашлась.
  Future<bool> _selectCountry(WidgetRef ref, String code) async {
    if (code.isEmpty) return false;

    // 1) дождаться группы, где есть хотя бы один узел нужной страны; собрать ТЕГИ этих узлов
    // (сырой тег знает ядро — его и шлём в changeProxy; сопоставляем по ISO-коду из тега/geo).
    String? groupTag;
    final tags = <String>[];
    for (var i = 0; i < 12; i++) {
      final g = ref.read(proxiesOverviewNotifierProvider).valueOrNull;
      if (g != null) {
        tags.clear();
        for (final it in g.items) {
          if (it.isGroup) continue;
          final tagCc = _ccFromTag(it.tag);
          final geoCc = (it.ipinfo.countryCode).toUpperCase();
          if (tagCc == code || geoCc == code) tags.add(it.tag);
        }
        if (tags.isNotEmpty) {
          groupTag = g.tag;
          break;
        }
      }
      await Future.delayed(const Duration(milliseconds: 400));
    }
    if (groupTag == null || tags.isEmpty) return false;

    // Один узел страны — пинг не нужен, цепляем сразу.
    if (tags.length == 1) {
      try {
        await ref.read(proxiesOverviewNotifierProvider.notifier).changeProxy(groupTag, tags.first);
      } catch (_) {}
      return true;
    }

    // Несколько IP одной страны — пингуем ТОЛЬКО узлы этой страны (не всю флотилию) и берём
    // быстрейший из них. urlTestProxies(tags) мерит адресно → меньше нагрузки и быстрее результат.
    final wanted = tags.toSet();
    try {
      await ref.read(proxiesOverviewNotifierProvider.notifier).urlTestProxies(tags);
    } catch (_) {}
    for (var i = 0; i < 14; i++) {
      final g = ref.read(proxiesOverviewNotifierProvider).valueOrNull;
      if (g != null) {
        String? bestTag;
        var bestDelay = 1 << 30;
        for (final it in g.items) {
          if (it.isGroup || !wanted.contains(it.tag)) continue;
          final d = it.urlTestDelay;
          if (d > 0 && d < 65000 && d < bestDelay) {
            bestDelay = d;
            bestTag = it.tag;
          }
        }
        if (bestTag != null) {
          try {
            await ref.read(proxiesOverviewNotifierProvider.notifier).changeProxy(g.tag, bestTag);
          } catch (_) {}
          return true;
        }
      }
      await Future.delayed(const Duration(milliseconds: 450));
    }

    // Пинг так и не пришёл — перечитываем группу СВЕЖЕЙ и цепляем первый узел страны. Матч по КОДУ
    // страны (как в фазе 1), НЕ по старым тегам: autoDispose мог пере-смонтироваться и сменить теги/
    // группу. Пустую/ещё-не-подъехавшую группу не считаем провалом (несколько коротких повторов) —
    // иначе на транзиентном null/ремаунте вылетало бы ложное «switch failed». false только если
    // осевшая непустая группа реально не содержит узлов этой страны (честный провал).
    for (var i = 0; i < 4; i++) {
      final gf = ref.read(proxiesOverviewNotifierProvider).valueOrNull;
      if (gf != null) {
        for (final it in gf.items) {
          if (it.isGroup) continue;
          final tagCc = _ccFromTag(it.tag);
          final geoCc = (it.ipinfo.countryCode).toUpperCase();
          if (tagCc == code || geoCc == code) {
            try {
              await ref.read(proxiesOverviewNotifierProvider.notifier).changeProxy(gf.tag, it.tag);
            } catch (_) {}
            return true;
          }
        }
        // группа осела (есть хотя бы один реальный узел), но нужной страны в ней нет — честный провал
        if (gf.items.any((e) => !e.isGroup)) return false;
      }
      await Future.delayed(const Duration(milliseconds: 400));
    }
    return false;
  }

  /// «Автоматически (быстрейший)»: подключаемся (если ещё нет), гоняем пинг по всем узлам
  /// подписки и ЗАКРЕПЛЯЕМ узел с наименьшей задержкой. Дальше остаёмся на нём — авто-переизбора
  /// нет (changeProxy пинит конкретный сервер), пока пользователь сам не сменит локацию.
  Future<void> _tapAuto() async {
    Navigator.of(context).pop();
    final ref = widget.parentRef;
    final t = ref.read(translationsProvider).requireValue;
    final ru = ref.read(localePreferencesProvider) == AppLocale.ru;
    final notif = ref.read(inAppNotificationControllerProvider);
    notif.showInfoToast(t.strizh.findingFastest);
    final cs = ref.read(connectionNotifierProvider).valueOrNull;
    // Подключаемся ТОЛЬКО если VPN реально отключён (см. _tap) — иначе смена узла, а не дисконнект.
    if (cs == null || cs.isDisconnected) {
      try {
        await ref.read(connectionNotifierProvider.notifier).toggleConnection();
      } catch (_) {}
    }
    final cc = await _selectAuto(ref);
    if (cc != null) {
      notif.showInfoToast(t.strizh.switchingTo(country: strizhCountryName(cc, ru: ru)));
    } else {
      notif.showErrorToast(t.pages.proxies.switchFailed);
    }
  }

  /// Авто-выбор: ждём группу, гоняем пинг, закрепляем узел с наименьшей задержкой. Возвращаем код
  /// выбранной страны (тег узла = ISO-код) или null. ВАЖНО: нотифаер читаем свежим на каждом вызове
  /// (провайдер autoDispose мог пере-смонтироваться за время цикла — кэшировать ссылку нельзя).
  Future<String?> _selectAuto(WidgetRef ref) async {
    // 1) дождаться появления группы с реальными узлами
    String? groupTag;
    for (var i = 0; i < 12; i++) {
      final g = ref.read(proxiesOverviewNotifierProvider).valueOrNull;
      if (g != null && g.items.any((e) => !e.isGroup)) {
        groupTag = g.tag;
        break;
      }
      await Future.delayed(const Duration(milliseconds: 400));
    }
    if (groupTag == null) return null;
    // 2) замерить пинг по узлам
    try {
      await ref.read(proxiesOverviewNotifierProvider.notifier).urlTest(groupTag);
    } catch (_) {}
    // 3) дождаться результатов и закрепить самый быстрый
    for (var i = 0; i < 16; i++) {
      final g = ref.read(proxiesOverviewNotifierProvider).valueOrNull;
      if (g != null) {
        String? bestTag;
        var bestDelay = 1 << 30;
        for (final it in g.items) {
          if (it.isGroup) continue;
          final d = it.urlTestDelay;
          if (d > 0 && d < 65000 && d < bestDelay) {
            bestDelay = d;
            bestTag = it.tag;
          }
        }
        if (bestTag != null) {
          try {
            await ref.read(proxiesOverviewNotifierProvider.notifier).changeProxy(g.tag, bestTag);
          } catch (_) {}
          return _ccFromTag(bestTag); // для подписи — чистый ISO-код, не сырой тег
        }
      }
      await Future.delayed(const Duration(milliseconds: 450));
    }
    // 4) пинг так и не пришёл — закрепляем первый доступный узел (Авто всегда куда-то приводит).
    final g = ref.read(proxiesOverviewNotifierProvider).valueOrNull;
    if (g != null) {
      for (final it in g.items) {
        if (it.isGroup) continue;
        try {
          await ref.read(proxiesOverviewNotifierProvider.notifier).changeProxy(g.tag, it.tag);
        } catch (_) {}
        return _ccFromTag(it.tag);
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = ref.watch(translationsProvider).requireValue;
    final ru = ref.watch(localePreferencesProvider) == AppLocale.ru;
    final locs = _locs;
    final free = _isFree;

    return SafeArea(
      // Ограничиваем высоту листа и делаем список прокручиваемым — иначе при многих странах
      // (растёт флот RU/TM) нижние строки уезжают за экран и до них не дотянуться.
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.82),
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
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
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
                      else ...[
                        _autoRow(theme, t),
                        ...locs.map((loc) => _row(theme, t, loc, free, ru)),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Строка «Автоматически (быстрейший)» — не премиум-замок: выбирает лучшее из того, что доступно.
  Widget _autoRow(ThemeData theme, Translations t) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: theme.colorScheme.primaryContainer.withValues(alpha: .45),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _tapAuto,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Icon(Icons.bolt_rounded, size: 26, color: theme.colorScheme.primary),
                const Gap(12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t.strizh.autoFastest,
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        t.strizh.autoFastestHint,
                        style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(ThemeData theme, Translations t, Map<String, dynamic> loc, bool free, bool ru) {
    final cc = (loc['code'] as String? ?? '').toUpperCase();
    final premium = loc['premium'] == true;
    final locked = premium && free;
    // Текущая выбранная страна (липкая, общая с чипом) — отмечаем галочкой.
    final selected = cc.isNotEmpty && cc == lastConnectedCountry.toUpperCase() && !locked;
    // Название — ЛОКАЛИЗОВАННОЕ (а не русское `name` с бэкенда): на языке интерфейса.
    final name = strizhCountryName(cc, ru: ru);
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
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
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
                // Трейлинг = только состояние: выбранная страна (галочка) / премиум-замок у free.
                // Обычная доступная страна — без шеврона (тап по строке переключает сразу).
                if (selected)
                  Semantics(
                    label: t.connection.connected,
                    child: Icon(Icons.check_circle_rounded, size: 18, color: theme.colorScheme.primary),
                  )
                else if (locked)
                  Semantics(
                    label: t.strizh.tagPremium,
                    child: Icon(Icons.lock_rounded, size: 18, color: theme.colorScheme.onSurfaceVariant),
                  )
                else
                  const SizedBox(width: 18),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
