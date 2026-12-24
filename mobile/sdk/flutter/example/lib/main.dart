import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

void main() {
  SdkLog.bind((level, message, error, stack) {
    final prefix = switch (level) {
      SdkLogLevel.debug => '[D]',
      SdkLogLevel.info => '[I]',
      SdkLogLevel.warning => '[W]',
      SdkLogLevel.error => '[E]',
    };
    // ignore: avoid_print
    print('$prefix $message');
  });

  runApp(const SenseCraftVoiceDemoApp());
}

class SenseCraftVoiceDemoApp extends StatelessWidget {
  const SenseCraftVoiceDemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SenseCraft Voice SDK Demo',
      theme: ThemeData(
        colorSchemeSeed: Colors.deepPurple,
        useMaterial3: true,
      ),
      home: const DemoPage(),
    );
  }
}

class DemoPage extends StatefulWidget {
  const DemoPage({super.key});

  @override
  State<DemoPage> createState() => _DemoPageState();
}

class _DemoPageState extends State<DemoPage> {
  final SenseCraftVoiceClient _sdk = SenseCraftVoiceClient();
  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<int>? _batterySub;
  StreamSubscription<OtaProgress>? _otaSub;

  final List<ScanResult> _devices = <ScanResult>[];
  bool _scanning = false;
  bool _busy = false;
  SenseCraftVoiceConnection? _conn;
  AtTransport? _at;
  RecordingSession? _session;
  OtaSession? _otaSession;
  String _log = '';
  int? _battery;
  String? _activeSession;
  String? _lastStoppedSession;

  @override
  void initState() {
    super.initState();
    _scanSub = _sdk.scanResults.listen((results) {
      final byId = <String, ScanResult>{};
      for (final r in results) {
        byId[r.device.remoteId.str] = r;
      }
      setState(() {
        _devices
          ..clear()
          ..addAll(byId.values);
      });
    });
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _batterySub?.cancel();
    _otaSub?.cancel();
    unawaited(_otaSession?.dispose());
    final conn = _conn;
    if (conn != null) {
      unawaited(_sdk.disconnect(conn));
    }
    super.dispose();
  }

  void _appendLog(String line) {
    setState(() {
      _log = '$line\n$_log';
      if (_log.length > 6000) {
        _log = _log.substring(0, 6000);
      }
    });
  }

  Future<T?> _runBusy<T>(String label, Future<T> Function() fn) async {
    if (_busy) {
      _appendLog('Busy — wait for $label to finish');
      return null;
    }
    setState(() => _busy = true);
    try {
      return await fn();
    } catch (e, st) {
      _appendLog('$label failed (${e.runtimeType})');
      SdkLog.e(label, e, st);
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startScan() async {
    await _runBusy('scan', () async {
      setState(() {
        _scanning = true;
        _devices.clear();
      });
      try {
        await _sdk.startScan(
          timeout: const Duration(seconds: 12),
          filterByService: false,
        );
      } finally {
        if (mounted) setState(() => _scanning = false);
      }
    });
  }

  Future<void> _connect(ScanResult result) async {
    await _runBusy('connect', () async {
      _appendLog('Connecting to ${result.device.platformName}...');
      await _sdk.stopScan();
      final conn = await _sdk.connect(result);
      final at = conn.createAtTransport();
      await _batterySub?.cancel();
      _batterySub = conn.batteryLevelStream?.listen((pct) {
        setState(() => _battery = pct);
      });
      final session = RecordingSession(connection: conn, at: at);
      setState(() {
        _conn = conn;
        _at = at;
        _session = session;
      });
      _appendLog('Connected. MTU=${conn.mtu.mtu}');
    });
  }

  Future<void> _sendVersion() async {
    final at = _at;
    if (at == null) return;
    await _runBusy('AT+VERSION', () async {
      final reply = await at.send('AT+VERSION');
      _appendLog('Firmware: ${reply["firmware"]}');
    });
  }

  Future<void> _startRecording() async {
    final s = _session;
    if (s == null) return;
    await _runBusy('record start', () async {
      final info = await s.start();
      setState(() => _activeSession = info.sessionId);
      _appendLog('REC START -> session=${info.sessionId} mode=${info.mode}');
    });
  }

  Future<void> _stopRecording() async {
    final s = _session;
    if (s == null) return;
    await _runBusy('record stop', () async {
      final info = await s.stop();
      final sid = info.sessionId ?? _activeSession;
      setState(() {
        _activeSession = null;
        _lastStoppedSession = sid;
      });
      _appendLog(
        'REC STOP -> session=$sid '
        'dur=${info.durationSeconds}s files=${info.fileCount}',
      );
    });
  }

  Future<void> _showStatus() async {
    final s = _session;
    if (s == null) return;
    await _runBusy('GSTAT', () async {
      final st = await s.getStatus();
      _appendLog(
        'STATUS state=${st.state} rec=${st.isRecording} '
        'session=${st.sessionId} battery=${st.batteryPercent}',
      );
    });
  }

  Future<void> _uploadStatus() async {
    final at = _at;
    if (at == null) return;
    await _runBusy('Upload status', () async {
      final status = await ClipUploadControl(at).status();
      _appendLog(
          'STA ${status["wifi"] == true}, DTLS ${status["verified"] == true}, '
          'pending ${status["queued"]}, persisted ${status["persisted"] == true}');
    });
  }

  Future<void> _pickAndOta() async {
    final conn = _conn;
    if (conn == null) {
      _appendLog('OTA: connect to a device first');
      return;
    }
    final pick = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip', 'bin'],
    );
    if (pick == null || pick.files.single.path == null) return;
    final path = pick.files.single.path!;

    final recording = _session;
    if (recording == null || _activeSession != null) return;
    await _runBusy('OTA', () async {
      final st = await recording.getStatus();
      if (st.state != 'idle' ||
          st.isRecording ||
          st.isCharging != true && (st.batteryPercent ?? 0) < 50) {
        _appendLog('OTA requires an idle, charged Clip.');
        return;
      }
      await _otaSub?.cancel();
      await _otaSession?.dispose();
      _otaSession = OtaSession(deviceId: conn.device.remoteId.str);
      _otaSub = _otaSession!.events.listen((p) {
        final pct =
            p.progress >= 0 ? '${(p.progress * 100).toStringAsFixed(0)}%' : '—';
        _appendLog('OTA ${p.phase.name} $pct — ${p.message}');
      });
      final ok = await _otaSession!.upgrade(File(path));
      if (ok) {
        _appendLog('Reconnect and verify the new version.');
      } else {
        _appendLog('OTA failed');
      }
    });
  }

  Future<void> _disconnect() async {
    final conn = _conn;
    if (conn == null) return;
    await _otaSub?.cancel();
    await _otaSession?.dispose();
    _otaSession = null;
    await _sdk.disconnect(conn);
    await _batterySub?.cancel();
    setState(() {
      _conn = null;
      _at = null;
      _session = null;
      _battery = null;
      _activeSession = null;
    });
    _appendLog('Disconnected.');
  }

  @override
  Widget build(BuildContext context) {
    final connected = _conn != null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('SenseCraft Voice SDK Demo'),
        actions: [
          if (_battery != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Center(child: Text('Battery: $_battery%')),
            ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _scanning || _busy ? null : _startScan,
                  icon: const Icon(Icons.search),
                  label: Text(_scanning ? 'Scanning...' : 'Scan'),
                ),
                OutlinedButton.icon(
                  onPressed: connected && !_busy ? _sendVersion : null,
                  icon: const Icon(Icons.send),
                  label: const Text('Version'),
                ),
                OutlinedButton.icon(
                  onPressed: connected && !_busy ? _showStatus : null,
                  icon: const Icon(Icons.info_outline),
                  label: const Text('Status'),
                ),
                FilledButton.tonalIcon(
                  onPressed: connected && !_busy && _activeSession == null
                      ? _startRecording
                      : null,
                  icon: const Icon(Icons.fiber_manual_record),
                  label: const Text('Record'),
                ),
                FilledButton.tonalIcon(
                  onPressed: connected && !_busy && _activeSession != null
                      ? _stopRecording
                      : null,
                  icon: const Icon(Icons.stop),
                  label: Text(_activeSession == null
                      ? 'Stop'
                      : 'Stop (${_activeSession!})'),
                ),
                OutlinedButton.icon(
                  onPressed: connected && !_busy ? _uploadStatus : null,
                  icon: const Icon(Icons.cloud_outlined),
                  label: const Text('Upload status'),
                ),
                OutlinedButton.icon(
                  onPressed: connected && !_busy ? _pickAndOta : null,
                  icon: const Icon(Icons.system_update),
                  label: const Text('OTA'),
                ),
                OutlinedButton.icon(
                  onPressed: connected && !_busy ? _disconnect : null,
                  icon: const Icon(Icons.link_off),
                  label: const Text('Disconnect'),
                ),
              ],
            ),
            if (_lastStoppedSession != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Last session: $_lastStoppedSession',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            const SizedBox(height: 12),
            Expanded(
              flex: 2,
              child: Card(
                child: ListView.separated(
                  itemBuilder: (_, i) {
                    final r = _devices[i];
                    final name = r.device.platformName.isEmpty
                        ? '(unnamed)'
                        : r.device.platformName;
                    return ListTile(
                      title: Text(name),
                      subtitle: Text(
                        '${r.device.remoteId.str}  rssi=${r.rssi}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _busy ? null : () => _connect(r),
                    );
                  },
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemCount: _devices.length,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              flex: 3,
              child: Card(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    _log.isEmpty ? '(log)' : _log,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
