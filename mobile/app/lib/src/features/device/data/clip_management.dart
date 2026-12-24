import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

import '../../../core/platform/clip_simulator_bridge.dart';
import '../../../core/db/clip_account.dart';
import '../../../core/platform/credential_store.dart';

import 'clip_tls.dart';
export 'clip_tls.dart' show ManagementError, ManagementJson;

/// The server marks this phone after authenticating its existing key.
/// Never infer the current phone from its position or the Bluetooth session.
class ClipLinkedPhones {
  const ClipLinkedPhones._(this.limit, this.entries);

  final int limit;
  final List<({DateTime linkedAt, bool current})> entries;

  static ClipLinkedPhones? fromStatus(ManagementJson grant, String device) {
    final rows = grant['linked_phones'];
    final count = grant['phone_count'];
    final limit = grant['phone_limit'];
    if (rows is! List ||
        count is! int ||
        count != rows.length ||
        limit is! int ||
        limit != 5 ||
        count > limit ||
        (count > 0 || grant['device'] != null) && grant['device'] != device) {
      return null;
    }
    final entries = <({DateTime linkedAt, bool current})>[];
    var currentCount = 0;
    var previous = 0;
    for (final row in rows) {
      if (row is! Map) return null;
      final seconds = row['linked_at'];
      final current = row['current'];
      if (seconds is! int ||
          seconds <= 0 ||
          seconds > 0xffffffff ||
          seconds < previous ||
          current is! bool) {
        return null;
      }
      previous = seconds;
      if (current) currentCount++;
      entries.add((
        linkedAt: DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
        current: current,
      ));
    }
    if (count > 0 && currentCount != 1) return null;
    return ClipLinkedPhones._(limit, List.unmodifiable(entries));
  }
}

class ClipTarget {
  // The signed grant identifies the device and service. Resolve a fresh
  // route each time a new UDP association opens.
  final String server;
  final int port;
  static const trust = 'dtls12-psk-aes128ccm';
  final String? accountId;
  const ClipTarget(this.server, this.port, {this.accountId, this.serviceName});
  final String? serviceName;

  List<int> get serviceId => server.startsWith('id:')
      ? ClipGrant.serviceBytes(server)!
      : InternetAddress(server).rawAddress;

  String get displayAddress {
    final host = serviceName ?? server;
    return port == 443 ? host : '$host:$port';
  }

  bool sameRoute(ClipTarget other) =>
      server == other.server &&
      port == other.port &&
      serviceName == other.serviceName &&
      other.accountId == accountId;

  bool get requiresNamedRoute =>
      server.startsWith('id:') ||
      serviceName != null &&
          (serviceName != ClipManagement._iosHost || port != 443);

  bool installedOn(ManagementJson status) {
    if (!matches(status['server'].toString(), status['port'] as int?)) {
      return false;
    }
    if (status.containsKey('host')) {
      return status['host'] == (serviceName ?? '');
    }
    // Compact grants on 1.4.11 can only resolve the default service.
    return !requiresNamedRoute &&
        (status['dns'] == true) == (serviceName != null);
  }

  Future<InternetAddress> resolvePeer(
      {Future<List<InternetAddress>> Function(String)? lookup}) async {
    final host = serviceName;
    if (host == null) return InternetAddress(server);
    final results = await (lookup ?? InternetAddress.lookup)(host);
    return results.firstWhere(publicRoute,
        orElse: () => throw const SocketException('Cloud route unavailable'));
  }

  @visibleForTesting
  static bool publicRoute(InternetAddress address) {
    if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
      return false;
    }
    final a = address.rawAddress;
    if (address.type == InternetAddressType.IPv6) {
      // Check embedded IPv4 destinations as well, including the well-known
      // NAT64 prefix on cellular networks.
      final mapped =
          a.take(10).every((n) => n == 0) && a[10] == 255 && a[11] == 255;
      final nat64 = a[0] == 0 &&
          a[1] == 0x64 &&
          a[2] == 0xff &&
          a[3] == 0x9b &&
          a.skip(4).take(8).every((n) => n == 0);
      if (mapped || nat64) return _publicV4(a.sublist(12));
      return a.take(12).any((n) => n != 0) && (a[0] & 0xfe) != 0xfc;
    }
    return _publicV4(a);
  }

  static bool _publicV4(List<int> a) =>
      a[0] != 0 &&
      a[0] != 10 &&
      a[0] != 127 &&
      a[0] < 224 &&
      !(a[0] == 100 && (a[1] & 0xc0) == 64) &&
      !(a[0] == 169 && a[1] == 254) &&
      !(a[0] == 172 && (a[1] & 0xf0) == 16) &&
      !(a[0] == 192 && a[1] == 168);

  // DNS grants report the four bytes as an ID, even if an existing
  // installation originally provisioned those bytes in dotted notation.
  bool matches(String identifier, int? value) =>
      port == value &&
      (server == identifier ||
          serviceName != null &&
              identifier.startsWith('id:') &&
              listEquals(serviceId, ClipGrant.serviceBytes(identifier)));

  factory ClipTarget.fromApi(ManagementJson map, {Uri? origin}) {
    final server = map['server'];
    final port = map['port'];
    if (server is! String ||
        ClipGrant.serviceBytes(server) == null ||
        port is! int ||
        port < 1 ||
        port > 65535 ||
        map['trust'] != trust ||
        map['permission'] != 'clip.upload') {
      throw const ManagementError('untrusted_target');
    }
    final id = map['account_id'];
    if (id != null &&
        (id is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(id))) {
      throw const ManagementError('untrusted_target');
    }
    // Use the host authenticated by TLS, never an address supplied by the
    // peripheral. The service ID stays stable across DNS changes.
    final host = origin?.host;
    final name =
        host != null && InternetAddress.tryParse(host) == null ? host : null;
    if (origin != null && origin.scheme != 'tls' ||
        server.startsWith('id:') && name == null ||
        name != null && !ClipGrant.validServiceName(name)) {
      throw const ManagementError('untrusted_target');
    }
    return ClipTarget(server, port,
        accountId: id as String?, serviceName: name);
  }
}

/// This client has no access to PaaS cookies, the app's normal authorization
/// interceptor, WebViews, logging middleware, or the BLE transport.
class ClipManagement {
  static const _iosHost = 'clip.costore.cc';
  static String get _api => const bool.hasEnvironment('CLIP_API_ORIGIN')
      ? const String.fromEnvironment('CLIP_API_ORIGIN')
      : ClipAccount.enabled
          ? 'tls://$_iosHost'
          : '';
  static const _ca = String.fromEnvironment('CLIP_TLS_CA_DER_BASE64');
  static const controllerAccount = 'memora-ios-controller';
  static const offlineTest = ClipAccount.offline;
  static bool get simulator => kDebugMode && ClipSimulatorBridge.installed;
  static bool get available => _api.isNotEmpty;
  final String account;
  final Uri api;
  final SecurityContext? context;

  factory ClipManagement.controller() =>
      ClipManagement.configured(controllerAccount);

  factory ClipManagement.configured(String account) {
    if (!available) throw const ManagementError('missing_server');
    return ClipManagement(account, parseOrigin(_api));
  }

  static Uri parseOrigin(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        !RegExp(r'^tls://[^/?#@:\s]+(?::[1-9][0-9]{0,4})?$').hasMatch(raw) ||
        uri.port > 65535 ||
        uri.host.isEmpty) {
      throw const ManagementError('missing_server');
    }
    return uri;
  }

  ClipManagement(this.account, this.api, {this.context}) {
    if (account.isEmpty ||
        api.scheme != 'tls' ||
        api.host.isEmpty ||
        api.userInfo.isNotEmpty ||
        api.hasQuery ||
        api.hasFragment ||
        api.path.isNotEmpty ||
        api.hasPort && (api.port < 1 || api.port > 65535)) {
      throw const ManagementError('missing_server');
    }
  }

  // Explicit and implicit default ports use one Keychain namespace.
  String get bindingOrigin =>
      Uri(scheme: 'tls', host: api.host, port: api.hasPort ? api.port : 443)
          .toString();

  // The build's private root is scoped to its host. A different endpoint
  // must pass platform certificate and hostname verification.
  static final SecurityContext? _trust = ClipTlsChannel.trustedContext(_ca);
  SecurityContext? get _context {
    if (context != null) return context;
    if (api.host == _iosHost && (!api.hasPort || api.port == 443)) return null;
    if (!available || api.host != parseOrigin(_api).host) return null;
    return _trust;
  }

  Future<ClipTlsChannel> connect() async {
    final token = await _controllerToken();
    try {
      return await ClipTlsChannel.open(api, token, context: _context);
    } on ManagementError {
      rethrow;
    } catch (_) {
      throw const ManagementError('tls_failed');
    }
  }

  Future<dynamic> command(String name, [ManagementJson args = const {}]) async {
    final conn = await connect();
    try {
      return await conn.call(name, args);
    } finally {
      conn.close();
    }
  }

  // One signing seed per installation. Versions, servers and BLE IDs never enter this key.
  static final _creating = <String, Future<String>>{};
  static const phoneKey = 'clip.phone.ed25519.v1';
  String get _controlKey => account == controllerAccount
      ? phoneKey
      : 'clip.phone.account.${sha256.convert(utf8.encode(account))}';

  Future<String> _controllerToken() {
    if (account == offlineTest) {
      throw const ManagementError('access_denied');
    }
    final key = _controlKey;
    return _creating.putIfAbsent(
        key,
        () => _loadOrCreate(key).whenComplete(() {
              _creating.remove(key);
            }));
  }

  static Future<String> _loadOrCreate(String key) async {
    try {
      final saved = await CredentialStore.read(key);
      if (saved != null) {
        if (RegExp(r'^[a-f0-9]{64}$').hasMatch(saved)) return saved;
        throw const ManagementError('keychain_failed');
      }
      final rng = Random.secure();
      final token = List.generate(
          32, (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      await CredentialStore.write(key, token);
      if (await CredentialStore.read(key) == token) return token;
    } catch (_) {
      // Platform channel errors must not escape with request arguments.
    }
    throw const ManagementError('keychain_failed');
  }

  @visibleForTesting
  Future<String> fingerprint() async =>
      ClipTlsChannel.phoneId(await _controllerToken());

  static String _device(String id) {
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(id)) {
      throw const ManagementError('invalid_device');
    }
    return id;
  }

  Future<ClipTarget> target() async {
    final target = ClipTarget.fromApi(await command('target') as ManagementJson,
        origin: api);
    if (target.accountId == null) throw const ManagementError('scope_changed');
    return target;
  }

  /// Idempotent, never uploads a file or issues/rotates an upload credential.
  Future<void> register(String id) async {
    final result = await command('register', {'device': _device(id)});
    if (result is! ManagementJson ||
        result['registered'] != true ||
        result['device'] != id ||
        result.containsKey('key')) {
      throw const ManagementError('invalid_response');
    }
  }

  Future<ManagementJson> status(String id) async =>
      await command('grant_status', {'device': _device(id)}) as ManagementJson;

  Future<String> routeProof(
      String id, String scope, String name, String nonce) async {
    if (name != api.host ||
        !ClipGrant.validServiceName(name) ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(scope) ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(nonce)) {
      throw const ManagementError('scope_changed');
    }
    final reply = await command('grant_route', {
      'device': _device(id),
      'scope_id': scope,
      'host': name,
      'nonce': nonce
    });
    if (reply is! ManagementJson ||
        reply['device'] != id ||
        reply['scope_id'] != scope ||
        reply['host'] != name ||
        reply['proof'] is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(reply['proof'] as String)) {
      throw const ManagementError('scope_changed');
    }
    return reply['proof'] as String;
  }

  Future<ManagementJson> liveStatus(String id, String scope) async {
    final st = await command('live_status', {'device': _device(id)});
    if (st is! ManagementJson ||
        st['scope_id'] != scope ||
        st['v'] != 1 ||
        st['allowed'] is! bool ||
        st['streaming'] is! bool ||
        (st['session'] != null &&
            (st['session'] is! String ||
                !RegExp(r'^\d{14}$').hasMatch(st['session'] as String)))) {
      throw const ManagementError('scope_changed');
    }
    const counters = [
      'received_frames',
      'missing_frames',
      'packets',
      'duplicates',
      'complete_batches',
      'last_frame'
    ];
    for (final k in counters) {
      if (st[k] is! int || st[k] < 0 || st[k] > 0xffffffff) {
        throw const ManagementError('invalid_response');
      }
    }
    return {
      for (final k in [
        'scope_id',
        'allowed',
        'streaming',
        'session',
        ...counters
      ])
        k: st[k]
    };
  }

  Future<void> allowLive(String id, String scope, bool enable) async {
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(scope)) {
      throw const ManagementError('scope_changed');
    }
    final st = await command('live_set',
        {'device': _device(id), 'scope_id': scope, 'allowed': enable});
    if (st is! ManagementJson || st['allowed'] != enable) {
      throw const ManagementError('invalid_response');
    }
  }

  Future<({String scope, ClipGrant secret})> issue(String id, ClipTarget target,
      {String? rotate}) async {
    final reply = await command('grant', {
      'permission': 'clip.upload',
      'server': target.server,
      'port': target.port,
      'device': _device(id),
      if (rotate != null) 'rotate_scope': rotate,
    }) as ManagementJson;
    try {
      final grant = ClipGrant.fromApi(reply,
          device: id, server: target.server, port: target.port);
      return (scope: reply['scope_id'] as String, secret: grant);
    } finally {
      reply.remove('key');
      reply.remove('renewal');
      reply.remove('handle');
    }
  }

  Future<String?> beginLink(String id, String scope) async {
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(scope)) {
      throw const ManagementError('scope_changed');
    }
    final result =
        await command('link_begin', {'device': _device(id), 'scope_id': scope});
    if (result is! ManagementJson) {
      throw const ManagementError('invalid_response');
    }
    if (result['linked'] == true) return null;
    final ticket = result['ticket'];
    if (ticket is! String || !RegExp(r'^[0-9a-f]{32}$').hasMatch(ticket)) {
      throw const ManagementError('invalid_response');
    }
    return ticket;
  }

  Future<bool> finishLink(String id, String ticket) async {
    try {
      final result = await command(
          'link_finish', {'device': _device(id), 'ticket': ticket});
      if (result is! ManagementJson || result['linked'] != true) {
        throw const ManagementError('invalid_response');
      }
      return true;
    } on ManagementError catch (error) {
      if (error.code == 'verification_pending') return false;
      rethrow;
    }
  }

  Future<bool> revoke(String id) async {
    final reply = await command('revoke', {'device': _device(id)});
    if (reply is! Map ||
        reply['revoked'] != true ||
        reply['released'] is! bool) {
      throw const ManagementError('revoke_failed');
    }
    return reply['released'] as bool;
  }

  Future<List<ManagementJson>> history(String id, {String? before}) async {
    if (before != null && !RegExp(r'^\d{14}$').hasMatch(before)) {
      throw const ManagementError('invalid_session');
    }
    final data = await command('list', {
      'device': _device(id),
      'include_live': true,
      'include_uploads': true,
      'grouped': true,
      if (before != null) 'before': before
    });
    return parseLibrary(data, before: before);
  }

  static List<ManagementJson> parseLibrary(Object? data, {String? before}) {
    if (data is! ManagementJson ||
        data['previews'] is! List ||
        data['recordings'] is! List) {
      throw const ManagementError('invalid_response');
    }
    final previews = parseHistory(data['previews']);
    final saved = parseHistory(data['recordings'], before: before);
    final sessions = <String>{};
    if (before != null && previews.isNotEmpty ||
        previews.any((r) => r['live'] != true) ||
        saved.any((r) => r['live'] == true) ||
        [...previews, ...saved]
            .any((r) => !sessions.add(r['session'] as String))) {
      throw const ManagementError('invalid_response');
    }
    bool active(ManagementJson r) =>
        r['streaming'] == true ||
        r['uploading'] == true && r['waiting'] != true;
    return [
      ...previews.where(active),
      ...previews.where((r) => !active(r)),
      ...saved,
    ];
  }

  static List<ManagementJson> parseHistory(Object? data, {String? before}) {
    if (data == null) return const [];
    if (data is! List || data.length > 20) {
      throw const ManagementError('invalid_response');
    }
    final list = <ManagementJson>[];
    var cursor = before;
    for (final rec in data) {
      if (rec is! ManagementJson) {
        throw const ManagementError('invalid_response');
      }
      final sid = rec['session'];
      final n = rec['files'];
      final bytes = rec['audio_bytes'];
      if (sid is! String ||
          !RegExp(r'^[0-9]{14}$').hasMatch(sid) ||
          cursor != null && sid.compareTo(cursor) >= 0 ||
          bytes is! int ||
          bytes < 0) {
        throw const ManagementError('invalid_response');
      }
      if (rec['live'] == true) {
        final ms = rec['duration_ms'];
        final missing = rec['missing_frames'];
        final time = rec['updated_at_ms'];
        final uploading = rec['uploading'] == true;
        // A verified upload may have only a manifest so far. Recorded files
        // use variable-rate Opus, unlike fixed 82-byte live packets.
        if (rec['streaming'] is! bool ||
            rec.containsKey('uploading') && !uploading ||
            rec.containsKey('waiting') &&
                (!uploading || rec['waiting'] != true) ||
            uploading && rec['streaming'] == true ||
            ms is! int ||
            ms < 0 ||
            ms > 134217727 ||
            (ms == 0) != (bytes == 0) ||
            bytes > 9999 * (64 << 20) ||
            !uploading && (ms % 20 != 0 || bytes != ms ~/ 20 * 82) ||
            missing is! int ||
            missing < 0 ||
            ms == 0 && missing != 0 ||
            time is! int ||
            time <= 0 ||
            rec.containsKey('files') ||
            rec.containsKey('committed_at') ||
            rec.containsKey('marks')) {
          throw const ManagementError('invalid_response');
        }
        list.add({
          'session': sid,
          'audio_bytes': bytes,
          'live': true,
          if (uploading) 'uploading': true,
          if (rec['waiting'] == true) 'waiting': true,
          'streaming': rec['streaming'],
          'duration_ms': ms,
          'missing_frames': missing,
          'updated_at_ms': time,
        });
        cursor = sid;
        continue;
      }
      final duration = rec['duration_ms'];
      if (bytes == 0 ||
          rec.containsKey('live') ||
          rec.containsKey('uploading') ||
          rec.containsKey('waiting') ||
          rec.containsKey('duration_ms') &&
              (duration is! int || duration <= 0 || duration > 134217727) ||
          n is! int ||
          n < 1 ||
          n > 9999 ||
          rec['committed_at'] is! int ||
          rec['marks'] is! bool) {
        throw const ManagementError('invalid_response');
      }
      list.add({
        for (final key in [
          'session',
          'files',
          'audio_bytes',
          'duration_ms',
          'committed_at',
          'marks',
          'persist_us'
        ])
          if (rec.containsKey(key)) key: rec[key]
      });
      cursor = sid;
    }
    return list;
  }

  Future<List<ManagementJson>> receipts(String id, String sid,
      {int start = 0}) async {
    if (!RegExp(r'^\d{14}$').hasMatch(sid)) {
      throw const ManagementError('invalid_session');
    }
    final data = await command(
            'receipts', {'device': _device(id), 'session': sid, 'start': start})
        as List;
    return data.cast<ManagementJson>();
  }
}
