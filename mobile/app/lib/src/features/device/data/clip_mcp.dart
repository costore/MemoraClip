import 'clip_management.dart';

class ClipMcpStatus {
  const ClipMcpStatus._(this.url, this.deviceCount, this.expires);
  final Uri? url;
  final int deviceCount;
  final DateTime? expires;
  bool get enabled => url != null;
  bool get connected => expires != null;
}

class ClipMcpApproval {
  ClipMcpApproval._(
      this._owner, this._ticket, this.code, this.deviceCount, this.seconds)
      : _clock = Stopwatch()..start();
  final ClipMcp _owner;
  final String _ticket;
  final String code;
  final int deviceCount;
  final int seconds;
  final Stopwatch _clock;
  bool _used = false;
}

/// The QR has no address, OAuth token or phone key. Only the user's existing
/// authenticated Clip connection can preview or decide on this pending request.
class ClipMcp {
  ClipMcp(this._api);
  final ClipManagement _api;

  Future<ManagementJson> _request(String name,
      [ManagementJson args = const {}]) async {
    final reply = await _api.command(name, args);
    if (reply is! ManagementJson) {
      throw const ManagementError('invalid_response');
    }
    return reply;
  }

  Future<ClipMcpStatus> status() async {
    final data = await _request('mcp_status');
    if (data['enabled'] == false && data['connected'] == false) {
      return const ClipMcpStatus._(null, 0, null);
    }
    final count = data['device_count'];
    final connected = data['connected'];
    final expiry = data['expires_at'];
    final raw = data['url'];
    final url = raw is String ? Uri.tryParse(raw) : null;
    if (data['enabled'] != true ||
        connected is! bool ||
        url == null ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.path != '/mcp' ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment ||
        count is! int ||
        count < 0 ||
        connected && (expiry is! int || expiry <= 0 || expiry > 0xffffffff)) {
      throw const ManagementError('invalid_response');
    }
    return ClipMcpStatus._(
        url,
        count,
        connected
            ? DateTime.fromMillisecondsSinceEpoch((expiry as int) * 1000)
            : null);
  }

  Future<ClipMcpApproval> preview(String qr, ClipMcpStatus status) async {
    const prefix = 'clip-mcp:v1:';
    if (qr.length != prefix.length + 64 ||
        !qr.startsWith(prefix) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(qr.substring(prefix.length))) {
      throw const ManagementError('invalid_qr');
    }
    final ticket = qr.substring(prefix.length);
    final data = await _request('mcp_preview', {'ticket': ticket});
    final count = data['device_count'];
    final seconds = data['expires_in'];
    final code = data['code'];
    if (data['client'] != 'ChatGPT' ||
        data['scope'] != 'recordings.read' ||
        !status.enabled ||
        data['url'] != status.url.toString() ||
        count is! int ||
        count < 1 ||
        seconds is! int ||
        seconds < 1 ||
        seconds > 180 ||
        code is! String ||
        !RegExp(r'^[0-9]{6}$').hasMatch(code)) {
      throw const ManagementError('invalid_response');
    }
    return ClipMcpApproval._(this, ticket, code, count, seconds);
  }

  Future<void> decide(ClipMcpApproval approval, {required bool allow}) async {
    if (approval._owner != this ||
        approval._used ||
        approval._clock.elapsed.inSeconds >= approval.seconds) {
      throw const ManagementError('expired_request');
    }
    approval._used = true;
    final data = await _request(
        'mcp_decide', {'ticket': approval._ticket, 'allow': allow});
    if (data['allowed'] != allow) {
      throw const ManagementError('invalid_response');
    }
  }

  Future<void> disconnect() async {
    final data = await _request('mcp_disconnect');
    if (data['connected'] != false) {
      throw const ManagementError('invalid_response');
    }
  }
}
