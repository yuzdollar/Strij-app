import 'package:dartx/dartx.dart';
import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/app_info/app_info_provider.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/model/proxy_entity.dart';
import 'package:hiddify/features/strizh/strizh_connected.dart';
import 'package:hiddify/features/strizh/strizh_geo.dart';
import 'package:hiddify/features/strizh/strizh_onboarding.dart';
import 'package:hiddify/gen/assets.gen.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class HomePage extends HookConsumerWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final t = ref.watch(translationsProvider).requireValue;
    // final hasAnyProfile = ref.watch(hasAnyProfileProvider);
    final activeProfile = ref.watch(activeProfileProvider);
    // Страна сервера для карты: гео выходного IP, иначе тег выбранного сервера (remark = ISO-код,
    // напр. «DE» — резолвится сразу, до гео), иначе гео из ipInfo. «Липкая» (общая с чипом).
    final activeProxy = ref.watch(activeProxyNotifierProvider).valueOrNull;
    final proxyCc = (activeProxy?.ipinfo.countryCode ?? '').toUpperCase();
    final tag = (activeProxy?.name ?? '').toUpperCase();
    final tagCc = tag.length == 2 ? tag : '';
    final exitCc = (ref.watch(ipInfoNotifierProvider).valueOrNull?.countryCode ?? '').toUpperCase();
    final liveCc = proxyCc.isNotEmpty ? proxyCc : (tagCc.isNotEmpty ? tagCc : exitCc);
    if (liveCc.isNotEmpty) lastConnectedCountry = liveCc;
    // Зум к стране — только пока VPN подключён; иначе карта показывает весь мир.
    final connStatus = ref.watch(connectionNotifierProvider).valueOrNull;
    final isConnected = connStatus?.isRunning ?? false;
    final focus = isConnected ? countryCentroids[lastConnectedCountry] : null;

    return Scaffold(
      appBar: AppBar(
        // leading: (RootScaffold.stateKey.currentState?.hasDrawer ?? false) && showDrawerButton(context)
        //     ? DrawerButton(
        //         onPressed: () {
        //           RootScaffold.stateKey.currentState?.openDrawer();
        //         },
        //       )
        //     : null,
        title: Row(
          children: [
            Assets.images.logo.svg(
              height: 24,
              colorFilter: const ColorFilter.mode(AppTheme.brandBlue, BlendMode.srcIn),
            ),
            const Gap(8),
            // Strizh: только название, без бейджа версии «5.9.8 dev» (выглядел как бета).
            Text(t.common.appTitle),
          ],
        ),
        actions: [
          // Strizh: «+» (импорт ключа/профиля) убран — подписку заводит вход в приложении.
          // В AppBar только шестерёнка настроек (по макету).
          IconButton(
            tooltip: t.pages.settings.title,
            icon: Icon(Icons.settings_rounded, color: theme.colorScheme.onSurfaceVariant),
            onPressed: () => context.goNamed('settings'),
          ),
          const Gap(8),
        ],
      ),
      // The sky and the map are drawn once into their own layer: a ripple or a label changing on
      // the page no longer redraws the whole map image under it.
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Strizh: ДИНАМИЧЕСКАЯ карта мира. Отключено — виден весь мир (cover); подключено —
          // карта плавно подъезжает и приближается к стране сервера, свечение страны в центре
          // (всегда в кадре — чинит кейс с США, которая раньше обрезалась за краем). Слой свой,
          // чтобы анимации контента не перерисовывали карту.
          Positioned.fill(
            child: RepaintBoundary(
              child: LayoutBuilder(
                builder: (context, c) {
                  final dark = theme.brightness == Brightness.dark;
                  final w = c.maxWidth;
                  final h = c.maxHeight;
                  const imgAspect = 2.111; // 2550x1208, равнопрямоугольная
                  // «мировой» размер = cover (карта покрывает весь экран)
                  final coverH = (h >= w / imgAspect) ? h : w / imgAspect;
                  final coverW = coverH * imgAspect;
                  const zoom = 2.4;
                  final zoomed = focus != null;
                  final imgW = zoomed ? coverW * zoom : coverW;
                  final imgH = zoomed ? coverH * zoom : coverH;
                  final fx = zoomed ? (focus!.$2 + 180) / 360 : 0.5; // долгота → доля ширины
                  final fy = zoomed ? (90 - focus!.$1) / 180 : 0.5; // широта → доля высоты
                  // сдвигаем карту так, чтобы точка страны оказалась в центре экрана
                  final left = w / 2 - fx * imgW;
                  final top = h / 2 - fy * imgH;
                  const dur = Duration(milliseconds: 900);
                  const curve = Curves.easeInOutCubic;
                  return Stack(
                    children: [
                      // мягкое синее свечение к центру (фон за картой)
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              center: const Alignment(0, -.25),
                              radius: .9,
                              colors: [
                                AppTheme.brandBlue.withValues(alpha: dark ? .10 : .06),
                                AppTheme.brandBlue.withValues(alpha: 0),
                              ],
                              stops: const [0, 1],
                            ),
                          ),
                        ),
                      ),
                      // сама карта — анимированный пан/зум
                      AnimatedPositioned(
                        duration: dur,
                        curve: curve,
                        left: left,
                        top: top,
                        width: imgW,
                        height: imgH,
                        child: Image.asset(
                          'assets/images/world_map.png',
                          fit: BoxFit.fill, // размер уже задан с нужным соотношением сторон
                          // Подключено (zoomed) — карта ярче, чтобы страна сервера реально читалась;
                          // мировой вид — еле заметный фон.
                          opacity: AlwaysStoppedAnimation(zoomed ? (dark ? 0.16 : 0.10) : (dark ? 0.09 : 0.06)),
                          color: dark ? Colors.white.withValues(alpha: .28) : Colors.black54,
                          colorBlendMode: BlendMode.srcIn,
                        ),
                      ),
                      // свечение страны — в центре экрана (куда наведена карта); гаснет при отключении
                      Positioned.fill(
                        child: IgnorePointer(
                          child: AnimatedOpacity(
                            duration: const Duration(milliseconds: 500),
                            opacity: zoomed ? 1 : 0,
                            child: Center(
                              child: Container(
                                width: 190,
                                height: 190,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: RadialGradient(
                                  colors: [
                                    AppTheme.brandBlue.withValues(alpha: .45),
                                    AppTheme.brandBlue.withValues(alpha: .12),
                                    AppTheme.brandBlue.withValues(alpha: 0),
                                  ],
                                  stops: const [0, .45, 1],
                                ),
                              ),
                            ),
                          ),
                        ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
          Stack(
            alignment: Alignment.center,
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: 600, // Set the maximum width here
                  ),
                  // The page does not move under the finger: no bounce (iOS) or stretch (Android) when it
                  // fits the screen. It still scrolls, without them, when it does not (a small screen or a
                  // large font).
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
                    child: CustomScrollView(
                      physics: const ClampingScrollPhysics(),
                      slivers: [
                        // switch (activeProfile) {
                        // AsyncData(value: final profile?) =>
                        // Strizh: нет активного профиля -> экран входа (free/premium);
                        // есть -> стандартная плитка профиля + кнопка подключения.
                        switch (activeProfile) {
                          // Strizh: активный профиль -> экран «подключено» по макету
                          // (кнопка-стриж + пинг + локация + трафик + Premium);
                          // нет профиля -> экран входа.
                          AsyncData(value: final profile?) => SliverFillRemaining(
                            hasScrollBody: false,
                            child: StrizhConnectedBody(profile: profile),
                          ),
                          // Пока профиль грузится — спиннер, а не экран входа (иначе мигает «Начать бесплатно»).
                          AsyncLoading() => const SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(child: CircularProgressIndicator()),
                          ),
                          _ => const SliverFillRemaining(
                            hasScrollBody: false,
                            child: StrizhOnboarding(),
                          ),
                        },
                        // AsyncData() => switch (hasAnyProfile) {
                        //     AsyncData(value: true) => const EmptyActiveProfileHomeBody(),
                        //     _ => const EmptyProfilesHomeBody(),
                        //   },
                        // AsyncError(:final error) => SliverErrorBodyPlaceholder(t.presentShortError(error)),
                        // _ => const SliverToBoxAdapter(),
                        // },
                      ],
                    ),
                  ),
                ),
              ),
              // Strizh: «Quick settings» и подсказка локального прокси убраны (по макету).
            ],
          ),
        ],
      ),
    );
  }
}

class AppVersionLabel extends HookConsumerWidget {
  const AppVersionLabel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final theme = Theme.of(context);

    final version = ref.watch(appInfoProvider).requireValue.presentVersion;
    if (version.isBlank) return const SizedBox();

    return Semantics(
      label: t.common.version,
      button: false,
      child: Container(
        decoration: BoxDecoration(color: theme.colorScheme.secondaryContainer, borderRadius: BorderRadius.circular(4)),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        child: Text(
          version,
          textDirection: TextDirection.ltr,
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSecondaryContainer),
        ),
      ),
    );
  }
}
