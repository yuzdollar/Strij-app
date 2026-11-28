import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _kEmail = 'strizh_email';

/// Email аккаунта, под которым вошли в приложении (null = не вошли). Переживает перезапуск
/// (SharedPreferences). Экран настроек «Аккаунт» показывает это состояние (вход/выход).
class StrizhAccountNotifier extends AsyncNotifier<String?> {
  @override
  Future<String?> build() async {
    try {
      final p = await SharedPreferences.getInstance();
      return p.getString(_kEmail);
    } catch (_) {
      return null;
    }
  }

  Future<void> signIn(String email) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kEmail, email);
    } catch (_) {}
    state = AsyncData(email);
  }

  Future<void> signOut() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_kEmail);
    } catch (_) {}
    state = const AsyncData(null);
  }
}

final strizhAccountProvider =
    AsyncNotifierProvider<StrizhAccountNotifier, String?>(StrizhAccountNotifier.new);
