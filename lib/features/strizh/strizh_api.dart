import 'package:android_id/android_id.dart';
import 'package:dio/dio.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

/// Клиент бэкенда Strizh.
///
/// Поток «вошёл — подключился»:
///  - free: hwid -> POST /free/connect -> sub_id
///  - premium: email -> /auth/request-code -> код -> /auth/verify -> JWT ->
///             GET /subscriptions/config -> sub_id
/// Дальше приложение подставляет подписку [subUrl]`(sub_id)` как активный профиль;
/// движок Hiddify сам коннектит, рисует трафик и авто-обновляет. JWT после этого не нужен.
///
/// TM-доступность: `api.strizhvpn.com` режется из Туркменистана. Поэтому есть зеркало
/// `sapi.melangewood.com` (nginx на TM-достижимом edge → тот же backend). Запросы идут по
/// [_bases] по очереди: при сетевой ошибке на основном — повтор на зеркале. [subUrl] (ссылку
/// отдаём ядру Hiddify) строим на том хосте, который реально ответил ([_working]).
class StrizhApi {
  static const String _primary = 'https://api.strizhvpn.com';
  static const String _mirror = 'https://sapi.melangewood.com';

  /// Порядок баз: в TM (часовой пояс UTC+5) сначала зеркало, иначе — основной.
  static List<String> get _bases =>
      DateTime.now().timeZoneOffset.inHours == 5 ? [_mirror, _primary] : [_primary, _mirror];

  /// Хост, который последним ответил успешно — его же используем для ссылки-подписки.
  static String _working = _bases.first;

  static String subUrl(String subId) => '$_working/sub/$subId';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 40),
      sendTimeout: const Duration(seconds: 20),
      headers: {'Content-Type': 'application/json'},
      validateStatus: (s) => s != null && s < 500,
    ),
  );

  /// Пробует базы по очереди (сначала [_working]); на СЕТЕВОЙ ошибке переходит к следующей.
  /// Ответ сервера (в т.ч. 4xx) считается успехом соединения и возвращается сразу.
  Future<Response> _send(String method, String path, {Object? data, Options? options}) async {
    final order = <String>[_working, ..._bases.where((b) => b != _working)];
    for (final b in order) {
      try {
        final r = await _dio.request(
          '$b$path',
          data: data,
          options: (options ?? Options()).copyWith(method: method),
        );
        _working = b;
        return r;
      } on DioException catch (e) {
        const net = {
          DioExceptionType.connectionError,
          DioExceptionType.connectionTimeout,
          DioExceptionType.receiveTimeout,
          DioExceptionType.sendTimeout,
          DioExceptionType.unknown,
        };
        if (net.contains(e.type)) {
          continue; // основной не ответил — пробуем зеркало
        }
        rethrow;
      }
    }
    throw StrizhException('Network error', StrizhErrorKind.network);
  }

  /// Идентификатор устройства для free-учёта. СТАБИЛЬНЫЙ: Android ANDROID_ID переживает
  /// переустановку приложения (иначе лимит сбрасывался «удалил-поставил»). Фолбэк — случайный
  /// UUID в локальном хранилище (если ANDROID_ID недоступен).
  Future<String> hwid() async {
    try {
      final aid = await const AndroidId().getId();
      if (aid != null && aid.length >= 8) return 'aid-$aid';
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString('strizh_hwid');
    if (id == null || id.isEmpty) {
      id = const Uuid().v4();
      await prefs.setString('strizh_hwid', id);
    }
    return id;
  }

  /// Остаток бесплатного времени на сегодня (сервер — источник правды).
  /// {used_seconds, limit_seconds, remaining_seconds} или null при ошибке.
  Future<Map<String, dynamic>?> freeQuota() async {
    final hw = await hwid();
    try {
      final r = await _send('GET', '/free/quota?hwid=${Uri.encodeQueryComponent(hw)}');
      if (r.statusCode == 200 && r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return null;
  }

  /// Отправить накопленные секунды использования; сервер списывает и возвращает
  /// {remaining_seconds, stop}. null при ошибке сети (тогда приложение считает локально дальше).
  Future<Map<String, dynamic>?> freeHeartbeat(int seconds) async {
    final hw = await hwid();
    try {
      final r = await _send('POST', '/free/heartbeat', data: {'hwid': hw, 'seconds': seconds});
      if (r.statusCode == 200 && r.data is Map) return Map<String, dynamic>.from(r.data as Map);
    } catch (_) {}
    return null;
  }

  /// Free: по hwid получаем sub_id бесплатной подписки (30 мин/день).
  Future<String> freeConnect() async {
    final hw = await hwid();
    final r = await _send('POST', '/free/connect', data: {'hwid': hw, 'os': 'android', 'model': 'strizh'});
    final data = r.data;
    if (r.statusCode == 200 && data is Map && data['sub_id'] != null) {
      return data['sub_id'] as String;
    }
    if (r.statusCode == 403) {
      throw StrizhException('Daily free limit reached', StrizhErrorKind.freeLimit);
    }
    throw StrizhException(_msg(r, 'Could not get free access'), StrizhErrorKind.freeFailed);
  }

  /// Каталог локаций для экрана выбора страны: [{code, premium}].
  /// null = ошибка загрузки (показать «ошибка сети + повтор»); пустой список = каталог реально
  /// пуст (показать «пока нет локаций»). Так эти два состояния не путаются в UI.
  Future<List<Map<String, dynamic>>?> locations() async {
    try {
      final r = await _send('GET', '/locations');
      if (r.statusCode == 200 && r.data is List) {
        return (r.data as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (_) {}
    return null;
  }

  /// Premium шаг 1: отправить код на email.
  Future<void> requestCode(String email) async {
    final r = await _send('POST', '/auth/request-code', data: {'email': email});
    if (r.statusCode == 200) return;
    throw StrizhException(_msg(r, 'Could not send the code'), StrizhErrorKind.sendCodeFailed);
  }

  /// Premium шаг 2: подтвердить код -> JWT.
  Future<String> verify(String email, String code) async {
    final r = await _send('POST', '/auth/verify', data: {'email': email, 'code': code});
    final data = r.data;
    if (r.statusCode == 200 && data is Map && data['access_token'] != null) {
      return data['access_token'] as String;
    }
    throw StrizhException(_msg(r, 'Invalid or expired code'), StrizhErrorKind.badCode);
  }

  /// Premium шаг 3: по JWT получить sub_id активной подписки (null = подписки нет).
  Future<String?> premiumSubId(String jwt) async {
    final r = await _send('GET', '/subscriptions/config', options: Options(headers: {'Authorization': 'Bearer $jwt'}));
    final data = r.data;
    if (r.statusCode == 200 && data is Map && data['sub_id'] != null) {
      return data['sub_id'] as String;
    }
    if (r.statusCode == 404) return null; // активной подписки нет — надо купить
    throw StrizhException(_msg(r, 'Could not get configuration'), StrizhErrorKind.configFailed);
  }

  String _msg(Response r, String fallback) {
    try {
      final d = r.data;
      if (d is Map && d['detail'] != null) return d['detail'].toString();
    } catch (_) {}
    return fallback;
  }
}

/// Вид ошибки бэкенда — чтобы текст локализовать на языке приложения (а не показывать
/// `detail` сервера, который на русском). [generic] — сообщение уже локализовано на клиенте
/// (валидация email/кода и т.п.) и показывается как есть.
enum StrizhErrorKind { generic, network, freeLimit, freeFailed, sendCodeFailed, badCode, configFailed }

class StrizhException implements Exception {
  StrizhException(this.message, [this.kind = StrizhErrorKind.generic]);
  final String message;
  final StrizhErrorKind kind;
  @override
  String toString() => message;
}

/// Локализованный текст ошибки для показа пользователю. Для известных видов берём перевод
/// (на языке интерфейса); для [generic] — уже готовое сообщение исключения; для прочего — сеть.
String strizhErrorText(Translations t, Object e) {
  if (e is StrizhException) {
    switch (e.kind) {
      case StrizhErrorKind.generic:
        return e.message;
      case StrizhErrorKind.network:
        return t.strizh.errNetwork;
      case StrizhErrorKind.freeLimit:
        return t.strizh.errFreeLimit;
      case StrizhErrorKind.freeFailed:
        return t.strizh.errFreeFailed;
      case StrizhErrorKind.sendCodeFailed:
        return t.strizh.errSendCode;
      case StrizhErrorKind.badCode:
        return t.strizh.errBadCode;
      case StrizhErrorKind.configFailed:
        return t.strizh.errConfig;
    }
  }
  return t.strizh.errNetwork;
}
