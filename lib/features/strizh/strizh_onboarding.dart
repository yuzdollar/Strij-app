import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/theme/app_theme.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/profile/notifier/profile_notifier.dart';
import 'package:hiddify/features/strizh/strizh_account.dart';
import 'package:hiddify/features/strizh/strizh_api.dart';
import 'package:hiddify/gen/assets.gen.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

enum _Step { choose, email, code }

/// Экран «вошёл — подключился» для Strizh (дизайн по макету). Показывается, когда активного профиля нет.
/// Free: одна кнопка (hwid → /free/connect). Premium: email → код (/auth/verify → /subscriptions/config).
/// После успеха подставляет подписку /sub/{sub_id} как активный профиль и подключает.
class StrizhOnboarding extends ConsumerStatefulWidget {
  const StrizhOnboarding({super.key});

  @override
  ConsumerState<StrizhOnboarding> createState() => _StrizhOnboardingState();
}

class _StrizhOnboardingState extends ConsumerState<StrizhOnboarding> {
  final _api = StrizhApi();
  final _emailCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();

  _Step _step = _Step.choose;
  bool _loading = false;
  String? _error;
  // Антиспам повторной отправки кода: сколько секунд до следующей возможности.
  int _resendIn = 0;
  Timer? _resendTimer;
  // Переводы (slang). Выставляются в build до любого взаимодействия.
  late Translations _t;

  @override
  void dispose() {
    _resendTimer?.cancel();
    _emailCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  void _startResendCooldown([int seconds = 45]) {
    _resendTimer?.cancel();
    if (!mounted) return;
    setState(() => _resendIn = seconds);
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _resendIn--;
        if (_resendIn <= 0) timer.cancel();
      });
    });
  }

  /// Повторная отправка кода на тот же email (с кулдауном, без блокировки всей формы).
  Future<void> _resend() async {
    if (_resendIn > 0 || _loading) return;
    _startResendCooldown(); // гасим кнопку сразу — от даблтапа
    try {
      await _api.requestCode(_emailCtrl.text.trim());
      if (mounted) setState(() => _error = null); // свежий код ушёл — убираем старую ошибку
    } on StrizhException catch (e) {
      _resendTimer?.cancel();
      if (mounted) setState(() {
        _resendIn = 0; // неудача — даём повторить сразу
        _error = strizhErrorText(_t, e);
      });
    } catch (_) {
      _resendTimer?.cancel();
      if (mounted) setState(() {
        _resendIn = 0;
        _error = _t.strizh.errNetwork;
      });
    }
  }

  void _setBusy(bool v, [String? err]) {
    if (!mounted) return;
    setState(() {
      _loading = v;
      _error = err;
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    _setBusy(true);
    try {
      await action();
    } on StrizhException catch (e) {
      _setBusy(false, strizhErrorText(_t, e));
      return;
    } catch (_) {
      _setBusy(false, _t.strizh.errNetwork);
      return;
    }
    _setBusy(false);
  }

  /// Подставляет подписку /sub/{subId} как активный профиль и подключает.
  Future<void> _activate(String subId, String name) async {
    await ref.read(addProfileNotifierProvider.notifier).addManual(
          url: StrizhApi.subUrl(subId),
          userOverride: UserOverride(name: name),
        );
    if (ref.read(addProfileNotifierProvider).hasError) {
      throw StrizhException(_t.strizh.errApplySub);
    }
    // Подключаемся только если VPN ещё НЕ запущен. Если уже запущен, переподключение на новый
    // профиль выполнит слушатель смены активного профиля (connection_notifier.reconnect) — наш
    // toggle тут устроил бы гонку и ронял gRPC-канал («Unexpected failure», errorCode 10).
    final status = ref.read(connectionNotifierProvider).valueOrNull;
    if (status == null || status.isDisconnected) {
      try {
        await ref.read(connectionNotifierProvider.notifier).toggleConnection();
      } catch (_) {/* не удалось авто-коннект — покажется большая кнопка подключения */}
    }
  }

  Future<void> _free() => _run(() async {
        final subId = await _api.freeConnect();
        await _activate(subId, 'Strizh Free');
      });

  Future<void> _sendCode() => _run(() async {
        final email = _emailCtrl.text.trim();
        if (!email.contains('@') || !email.contains('.')) {
          throw StrizhException(_t.strizh.errEmail);
        }
        await _api.requestCode(email);
        if (mounted) {
          setState(() => _step = _Step.code);
          _startResendCooldown();
        }
      });

  Future<void> _verify() => _run(() async {
        final email = _emailCtrl.text.trim();
        final code = _codeCtrl.text.trim();
        if (code.length < 4) throw StrizhException(_t.strizh.errCode);
        final jwt = await _api.verify(email, code);
        final subId = await _api.premiumSubId(jwt);
        if (subId == null) {
          throw StrizhException(_t.strizh.errNoSub);
        }
        // Запоминаем вход ДО подстановки профиля (после неё виджет уничтожается → ref недоступен).
        await ref.read(strizhAccountProvider.notifier).signIn(email);
        await _activate(subId, 'Strizh VPN');
      });

  Future<void> _openSite() async {
    try {
      await launchUrl(Uri.parse('https://strizhvpn.com/buy'), mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    _t = ref.watch(translationsProvider).requireValue;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 28),
      child: Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Assets.images.logo.svg(
                  height: 76,
                  colorFilter: const ColorFilter.mode(AppTheme.brandBlue, BlendMode.srcIn),
                ),
                const SizedBox(height: 18),
                Text(
                  'Strizh',
                  style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w900, letterSpacing: .5),
                ),
                const SizedBox(height: 6),
                Text(
                  _t.strizh.tagline,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 30),
                if (_error != null) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(_error!, style: TextStyle(color: theme.colorScheme.onErrorContainer, fontSize: 13)),
                  ),
                  const SizedBox(height: 16),
                ],
                // Форма остаётся на экране при загрузке — спиннер крутится в самой кнопке
                // (а не прячет поля, как раньше).
                ..._body(theme),
              ],
            ),
          ),
        ),
      ),
    );
  }

  ButtonStyle get _filledStyle => FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5),
      );

  ButtonStyle get _outlinedStyle => OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5),
      );

  /// Главная кнопка шага: при загрузке — спиннер внутри и неактивна (поля остаются видимыми).
  Widget _primaryButton(String label, VoidCallback onPressed) => SizedBox(
        width: double.infinity,
        child: FilledButton(
          onPressed: _loading ? null : onPressed,
          style: _filledStyle,
          child: _loading
              ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(label),
        ),
      );

  List<Widget> _body(ThemeData theme) {
    switch (_step) {
      case _Step.choose:
        return [
          _primaryButton(_t.strizh.startFree, _free),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: _loading ? null : () => setState(() => _step = _Step.email),
              style: _outlinedStyle,
              child: Text(_t.strizh.loginOrRegister),
            ),
          ),
          const SizedBox(height: 18),
          TextButton(
            onPressed: _loading ? null : _openSite,
            child: Text(
              _t.strizh.accountOnSite,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        ];
      case _Step.email:
        return [
          TextField(
            controller: _emailCtrl,
            keyboardType: TextInputType.emailAddress,
            autofocus: true,
            enabled: !_loading,
            decoration: InputDecoration(
              labelText: _t.strizh.email,
              hintText: _t.strizh.emailHint,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          _primaryButton(_t.strizh.getCode, _sendCode),
          TextButton(
            onPressed: _loading ? null : () => setState(() => _step = _Step.choose),
            child: Text(_t.strizh.back),
          ),
        ];
      case _Step.code:
        return [
          Text(
            _t.strizh.codeSentTo(to: _emailCtrl.text.trim()),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _codeCtrl,
            keyboardType: TextInputType.number,
            autofocus: true,
            enabled: !_loading,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 24, letterSpacing: 8, fontWeight: FontWeight.bold),
            decoration: const InputDecoration(hintText: '000000', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          _primaryButton(_t.strizh.loginAndConnect, _verify),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton(
                onPressed: _loading ? null : () => setState(() => _step = _Step.email),
                child: Text(_t.strizh.changeEmail),
              ),
              TextButton(
                onPressed: (_loading || _resendIn > 0) ? null : _resend,
                child: Text(_resendIn > 0 ? _t.strizh.resendIn(s: _resendIn) : _t.strizh.resendCode),
              ),
            ],
          ),
        ];
    }
  }
}
