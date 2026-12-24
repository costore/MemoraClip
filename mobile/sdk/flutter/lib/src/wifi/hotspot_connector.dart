import '../at/at_transport.dart';
import '../models/wifi_hotspot_info.dart';

/// Compatibility surface for older SDK callers. The phone never joins a
/// Clip access point or changes the phone's routing.
class WifiHotspotConnector {
  final AtTransport at;
  WifiHotspotConnector({required this.at});

  Never _disabled() =>
      throw UnsupportedError('Configure STA networks on the Clip');
  Future<WifiHotspotInfo> queryStatus() async => _disabled();
  Future<WifiHotspotInfo> enable() async => _disabled();
  Future<void> disable() async {}
  Future<bool> connectToHotspot(WifiHotspotInfo info) async => _disabled();
  Future<void> disconnectFromHotspot(WifiHotspotInfo info) async {}
  Future<void> forceWifiUsage(bool force) async {
    if (force) _disabled();
  }
}
