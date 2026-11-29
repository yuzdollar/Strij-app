import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/profile/notifier/profile_notifier.dart';
import 'package:hiddify/features/strizh/strizh_account.dart';
import 'package:hiddify/features/strizh/strizh_api.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Вход по подписке ПРЯМО в приложении (из Premium-окна / экрана «подключено»),
/// чтобы free-пользователь мог залогиниться в премиум, не уходя в Happ/на сайт.
/// email → код → JWT → sub_id премиума → подставляем /sub как активный профиль и подключаем.
Future<void> showStrizhSignIn(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
      child: const _SignInSheet(),
    ),
  );
}

class _SignInSheet extends ConsumerStatefulWidget {
  const _SignInSheet();

  @override
  ConsumerState<_SignInSheet> createState() => _SignInSheetState();
}

class _SignInSheetState extends ConsumerState<_SignInSheet> {
  final _api = StrizhApi();
  final _email = TextEditingController();
  final _code = TextEditingController();
  bool _codeStep = false;
  bool _loading = false;
  String? _error;
  int _resendIn = 0;
  Timer? _resendTimer;

  @override
  void dispose() {
    _resendTimer?.cancel();
    _email.dispose();
    _code.dispose();
    super.dispose();
  }

  Translations get _t => ref.read(translationsProvider).requireValue;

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

  /// Повторная отправка кода (с кулдауном, без блокировки всей формы).
  Future<void> _resend() async {
    if (_resendIn > 0 || _loading) return;
    _startResendCooldown(); // гасим кнопку сразу — от даблтапа
    try {
      await _api.requestCode(_email.text.trim());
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

  Future<void> _go(Future<void> Function() action) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await action();
    } on StrizhException catch (e) {
      if (mounted) setState(() => _error = strizhErrorText(_t, e));
    } catch (_) {
      if (mounted) setState(() => _error = _t.strizh.errNetwork);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _send() => _go(() async {
        final e = _email.text.trim();
        if (!e.contains('@') || !e.contains('.')) throw StrizhException(_t.strizh.errEmail);
        await _api.requestCode(e);
        if (mounted) {
          setState(() => _codeStep = true);
          _startResendCooldown();
        }
      });

  Future<void> _verify() => _go(() async {
        final code = _code.text.trim();
        if (code.length < 4) throw StrizhException(_t.strizh.errCode);
        final email = _email.text.trim();
        final jwt = await _api.verify(email, code);
        final subId = await _api.premiumSubId(jwt);
        if (subId == null) throw StrizhException(_t.strizh.errNoSub);
        // Запоминаем вход ДО подстановки профиля (после неё виджет может быть уничтожен → ref недоступен).
        await ref.read(strizhAccountProvider.notifier).signIn(email);
        await ref.read(addProfileNotifierProvider.notifier).addManual(
              url: StrizhApi.subUrl(subId),
              userOverride: UserOverride(name: 'Strizh VPN'),
            );
        if (ref.read(addProfileNotifierProvider).hasError) {
          throw StrizhException(_t.strizh.errApplySub);
        }
        // Подключаемся только если VPN ещё НЕ запущен; иначе переподключение на новый профиль
        // сделает слушатель смены активного профиля, а наш toggle устроил бы гонку и ронял
        // gRPC-канал («Unexpected failure», errorCode 10).
        final status = ref.read(connectionNotifierProvider).valueOrNull;
        if (status == null || status.isDisconnected) {
          try {
            await ref.read(connectionNotifierProvider.notifier).toggleConnection();
          } catch (_) {/* авто-коннект не удался — покажется кнопка подключения */}
        }
        if (mounted) Navigator.of(context).pop();
      });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = ref.watch(translationsProvider).requireValue;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t.strizh.signInTitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
            ),
            const Gap(6),
            Text(
              _codeStep ? t.strizh.codeSentTo(to: _email.text.trim()) : t.strizh.signInHint,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const Gap(16),
            if (_error != null) ...[
              Container(
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: theme.colorScheme.errorContainer.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _error!,
                  style: TextStyle(color: theme.colorScheme.onErrorContainer, fontSize: 13),
                ),
              ),
              const Gap(12),
            ],
            if (!_codeStep)
              TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: t.strizh.email,
                  hintText: t.strizh.emailHint,
                  border: const OutlineInputBorder(),
                ),
              )
            else
              TextField(
                controller: _code,
                keyboardType: TextInputType.number,
                autofocus: true,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 22, letterSpacing: 6, fontWeight: FontWeight.bold),
                decoration: const InputDecoration(hintText: '000000', border: OutlineInputBorder()),
              ),
            const Gap(14),
            FilledButton(
              onPressed: _loading ? null : (_codeStep ? _verify : _send),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              child: _loading
                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(
                      _codeStep ? t.strizh.loginAndConnect : t.strizh.getCode,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                    ),
            ),
            if (_codeStep)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: _loading ? null : () => setState(() => _codeStep = false),
                    child: Text(t.strizh.changeEmail),
                  ),
                  TextButton(
                    onPressed: (_loading || _resendIn > 0) ? null : _resend,
                    child: Text(_resendIn > 0 ? t.strizh.resendIn(s: _resendIn) : t.strizh.resendCode),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
