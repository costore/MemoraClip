import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

import '../../../app/theme/memora.dart';
import 'device_controller.dart';
import 'firmware_update_page.dart';
import 'upload_widgets.dart' show UploadCopy;

/// Initialization is independent of normal discovery and enrollment. Reuse
/// the scan, but keep this connection out of the dashboard and its database.
class ClipInitializationPage extends ConsumerStatefulWidget {
  const ClipInitializationPage({super.key});

  @override
  ConsumerState<ClipInitializationPage> createState() =>
      _ClipInitializationPageState();
}

class _ClipInitializationPageState
    extends ConsumerState<ClipInitializationPage> {
  late final DeviceController _controller;
  ClipInitialization? _session;
  bool _connecting = false;
  bool _failed = false;
  bool _scanOpen = false;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(deviceControllerProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_scan());
    });
  }

  Future<void> _scan() async {
    if (_connecting || _session != null) return;
    setState(() {
      _failed = false;
      _scanOpen = true;
    });
    await _controller.rescan();
  }

  @override
  void dispose() {
    if (_scanOpen) unawaited(_controller.stopScan());
    _session?.dispose();
    super.dispose();
  }

  String _name(ScanResult result) {
    final name = result.advertisementData.advName.trim();
    return name.isNotEmpty ? name : result.device.platformName.trim();
  }

  String _shortId(ScanResult result) {
    final id = result.device.remoteId.toString().replaceAll(RegExp('[:-]'), '');
    return id.length > 6 ? id.substring(id.length - 6) : id;
  }

  Set<String>? _known(AsyncValue<List<Device>> devices) {
    if (devices.hasError || !devices.hasValue) return null;
    return {
      for (final device in devices.requireValue) device.id,
      ..._controller.uploadLinks.keys,
    };
  }

  Future<void> _open(ScanResult result) async {
    if (_connecting || _session != null || _controller.upgrading) return;
    setState(() {
      _connecting = true;
      _failed = false;
      _scanOpen = false;
    });
    try {
      await _controller.stopScan();
      if (!mounted) return;
      final known = _known(ref.read(devicesListProvider));
      if (known == null || known.contains(result.device.remoteId.toString())) {
        return;
      }
      final session = await ClipInitialization.open(
          ref.read(bleClientProvider), result, _name(result));
      if (!mounted) {
        session.dispose();
        return;
      }
      _session = session;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    if (session != null) return FirmwareUpdatePage.initialize(session);
    final t = context.clipText;
    final state = ref.watch(deviceControllerProvider);
    final known = _known(ref.watch(devicesListProvider));
    final disabled = isBluetoothAdapterDisabled(state.adapterState) ||
        state.adapterState == BluetoothAdapterState.unauthorized;
    final results = [
      if (known != null && !disabled && !_connecting && _scanOpen)
        for (final result in state.results)
          if (!known.contains(result.device.remoteId.toString()) &&
              result.advertisementData.connectable &&
              _name(result).toLowerCase().contains('clip'))
            result,
    ]..sort((a, b) => b.rssi.compareTo(a.rssi));
    final scanning = state.isScanning && !disabled;
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
          backgroundColor: Colors.white,
          title: Text(t('设备初始化', 'Initialize Clip'))),
      body: SafeArea(
          top: false,
          child: Center(
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 530),
                  child: ListView(
                      padding: const EdgeInsets.fromLTRB(22, 12, 22, 30),
                      children: [
                        const Center(
                            child: ClipPortrait(size: 126, shadow: false)),
                        const SizedBox(height: 16),
                        Text(t('为新设备安装固件', 'Update your new Clip'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w700,
                                color: Memora.ink)),
                        const SizedBox(height: 10),
                        Text(
                            t('请将新 Clip 开机，接通电源并放在手机旁。手机会下载固件，通过蓝牙安装。',
                                'Keep your new Clip powered on and close by. Your phone downloads the firmware and installs it over Bluetooth.'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                fontSize: 15,
                                height: 1.45,
                                color: Memora.muted)),
                        const SizedBox(height: 22),
                        Row(children: [
                          Expanded(
                              child: Text(t('附近的新设备', 'Nearby Clips'),
                                  style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                      color: Memora.ink))),
                          if (scanning || _connecting)
                            const Padding(
                                padding: EdgeInsets.all(12),
                                child: CupertinoActivityIndicator())
                          else
                            TextButton(
                                onPressed: _scan,
                                child: Text(t('重新扫描', 'Rescan'))),
                        ]),
                        if (results.isEmpty)
                          Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Text(
                                  _connecting
                                      ? t('正在连接并读取固件版本…',
                                          'Connecting and reading firmware…')
                                      : _failed
                                          ? t('连接失败，请确认系统配对提示后重新扫描。',
                                              'Could not connect. Check the pairing prompt and scan again.')
                                          : disabled || state.error != null
                                              ? t('请开启蓝牙并允许 App 使用蓝牙，然后重新扫描。',
                                                  'Enable Bluetooth and allow access, then scan again.')
                                              : scanning
                                                  ? t('正在查找新设备…',
                                                      'Looking for new Clips…')
                                                  : t('没有找到尚未添加的 Clip。',
                                                      'No new Clips found.'),
                                  style: const TextStyle(
                                      fontSize: 15,
                                      height: 1.4,
                                      color: Memora.muted))),
                        for (final result in results) ...[
                          Material(
                              color: Memora.background,
                              borderRadius: BorderRadius.circular(16),
                              clipBehavior: Clip.antiAlias,
                              child: ListTile(
                                  leading: const Icon(CupertinoIcons.bluetooth,
                                      color: Memora.blue),
                                  title: Text(_name(result),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis),
                                  subtitle: Text(
                                      "${t('蓝牙', 'Bluetooth')} · ${_shortId(result)}",
                                      style: const TextStyle(
                                          fontSize: 13, color: Memora.muted)),
                                  trailing: const Icon(
                                      CupertinoIcons.chevron_right,
                                      size: 18),
                                  onTap: () => _open(result))),
                          const SizedBox(height: 8),
                        ],
                      ])))),
    );
  }
}
