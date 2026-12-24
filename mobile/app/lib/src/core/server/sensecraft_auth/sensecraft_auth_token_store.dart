import 'package:flutter/foundation.dart';
import '../../platform/credential_store.dart';

/// Persisted token pair issued by the **SenseCraft unified auth** service.
///
/// This is intentionally separate from [AuthTokenStore]:
/// - [AuthTokenStore] holds the **business** JWT used by every business API
///   call (recordings / llm / asr / oss). Its lifecycle is owned by the
///   business backend and must not be confused with the SenseCraft token.
/// - [SenseCraftAuthTokenStore] holds the **SenseCraft** access /
///   refresh tokens. Their only consumers are the SenseCraft auth API
///   itself (refresh, change password, sign out, getUserOrgInfo) and the
///   business "external login" exchange endpoint.
///
/// [changeNotifier] bumps on every [saveTokens] / [clear] so the router (or
/// other widgets) can rerun their redirect logic when the SC session is
/// implicitly invalidated by background refresh failures, not only by
/// explicit user actions that already touch [authSessionProvider].
///
/// When [AuthBackend] is `selfHosted`, this store stays empty.
class SenseCraftAuthTokenStore {
  static const _kToken = 'sensecraft_auth_token';
  static const _kRefreshToken = 'sensecraft_auth_refresh_token';

  static String? _cached;
  static String? _cachedRefresh;

  /// Reactive ping; consumers may subscribe via `Listenable.merge` etc.
  static final ValueNotifier<int> changeNotifier = ValueNotifier<int>(0);

  /// Preload during bootstrap so the first network call doesn't await disk.
  static Future<void> init() async {
    _cached = await load();
    _cachedRefresh = await loadRefreshToken();
    // No notify here — bootstrap callers that care can read [cached] directly.
  }

  static String? get cached => _cached;
  static String? get refreshTokenCached => _cachedRefresh;

  static Future<String?> load() async {
    final t = await CredentialStore.read(_kToken, legacy: true);
    return (t == null || t.trim().isEmpty) ? null : t;
  }

  static Future<String?> loadRefreshToken() async {
    final t = await CredentialStore.read(_kRefreshToken, legacy: true);
    return (t == null || t.trim().isEmpty) ? null : t;
  }

  static Future<void> saveTokens({
    required String accessToken,
    String? refreshToken,
  }) async {
    final t = accessToken.trim();
    _cached = t.isEmpty ? null : t;
    if (refreshToken != null) {
      final rt = refreshToken.trim();
      _cachedRefresh = rt.isEmpty ? null : rt;
    }
    await CredentialStore.write(_kToken, _cached, legacy: true);
    await CredentialStore.write(_kRefreshToken, _cachedRefresh, legacy: true);
    _bump();
  }

  static Future<void> clear() async {
    _cached = null;
    _cachedRefresh = null;
    await CredentialStore.write(_kToken, null, legacy: true);
    await CredentialStore.write(_kRefreshToken, null, legacy: true);
    _bump();
  }

  static void _bump() {
    changeNotifier.value++;
  }
}
