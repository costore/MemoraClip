import 'dart:convert';

import '../../platform/credential_store.dart';

/// Persisted API auth token (JWT).
///
/// Used by [ServerAuthProvider] to attach `Authorization: Bearer <token>` to requests.
class AuthTokenStore {
  static const _kToken = 'auth_api_token';
  static const _kRefreshToken = 'auth_refresh_token';

  static String? _cached;
  static String? _cachedRefresh;

  static Future<void> init() async {
    _cached = await load();
    _cachedRefresh = await loadRefreshToken();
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

  static Future<void> save(String token) async {
    await saveTokens(accessToken: token, refreshToken: _cachedRefresh);
  }

  static Future<void> saveTokens({required String accessToken, String? refreshToken}) async {
    final t = accessToken.trim();
    _cached = t.isEmpty ? null : t;
    final rt = (refreshToken ?? '').trim();
    _cachedRefresh = rt.isEmpty ? null : rt;
    await CredentialStore.write(_kToken, _cached, legacy: true);
    await CredentialStore.write(_kRefreshToken, _cachedRefresh, legacy: true);
  }

  static Future<void> clear() async {
    _cached = null;
    _cachedRefresh = null;
    await CredentialStore.write(_kToken, null, legacy: true);
    await CredentialStore.write(_kRefreshToken, null, legacy: true);
  }

  /// One-shot bootstrap cleanup: if the cached token is a SenseCraft JWT
  /// (numeric `jti` / has `payload` claim) it cannot be verified by the
  /// business backend (signed with a different `jwt_key`, expects string `jti`).
  /// Leaving it in [AuthTokenStore] causes every business request to fail with
  /// `code 2008 — json: cannot unmarshal number into …Claims.jti of type string`.
  /// We just clear it so the SC redirect flow re-runs `external/sensecraft/login`
  /// on next session.
  static Future<void> purgeIfNotBusinessJwt() async {
    final tok = _cached;
    if (tok == null || tok.trim().isEmpty) return;
    if (_looksLikeBusinessJwt(tok)) return;
    await clear();
  }

  /// Heuristic JWT-shape check. Business JWTs (see go-example `pkg/util/token`)
  /// embed `id: <int64>` + `name: <string>` custom claims and use a string
  /// `jti` (UUID). SenseCraft JWTs carry `payload: <string>` and a numeric
  /// `jti`. We treat anything not matching the business shape as **not** a
  /// business JWT so it is purged on bootstrap.
  static bool _looksLikeBusinessJwt(String token) {
    final parts = token.split('.');
    if (parts.length != 3) return false;
    try {
      final raw = base64Url.decode(base64Url.normalize(parts[1]));
      final payload = jsonDecode(utf8.decode(raw));
      if (payload is! Map) return false;
      final m = payload.cast<String, dynamic>();
      if (m.containsKey('payload')) return false;
      final jti = m['jti'];
      if (jti is num) return false;
      return m['id'] is num || m['name'] is String;
    } catch (_) {
      return false;
    }
  }
}

