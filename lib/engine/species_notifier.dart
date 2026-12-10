import 'package:plate_share/plate_share.dart';

import '../settings.dart';

typedef PermissionRequester = Future<bool> Function();
typedef NotificationDeliverer = Future<bool> Function({
  required String title,
  required String body,
  String? id,
  String? sci,
});

/// Posts a local notification when a brand-new lifetime species is detected.
class SpeciesNotifier {
  SpeciesNotifier(
    this.settings, {
    PermissionRequester? requestPermission,
    NotificationDeliverer? deliver,
  })  : _requestPermission = requestPermission ?? PlateShare.requestNotificationPermission,
        _deliver = deliver ?? PlateShare.showNotification;

  static const notificationTitle = 'Birdsongs.ai';

  static String formatBody(String common) => 'Aye lovely a ${common.trim()}! ❤️‍🔥';

  final Settings settings;
  final PermissionRequester _requestPermission;
  final NotificationDeliverer _deliver;

  bool _permissionAsked = false;
  final Set<String> _notifiedSci = {};
  int _testSeq = 0;

  Future<bool> ensurePermission({bool force = false}) async {
    if (!settings.notifyNewSpecies && !settings.notifyAllSpecies) return false;
    if (_permissionAsked && !force) return true;
    _permissionAsked = true;
    return _requestPermission();
  }

  Future<bool> notifyNewSpecies({
    required String sci,
    required String common,
  }) async {
    if (!settings.notifyNewSpecies) return false;
    final key = sci.trim();
    if (key.isEmpty || !_notifiedSci.add(key)) return false;
    final label = common.trim().isEmpty ? key : common.trim();
    return _deliver(
      title: notificationTitle,
      body: formatBody(label),
      id: 'new-species-$key',
      sci: key,
    );
  }

  /// Test mode helper: delivers a notification for any detected species without
  /// per-session deduplication, using a fresh identifier each time.
  Future<bool> notifyAnySpecies({
    required String sci,
    required String common,
  }) async {
    if (!settings.notifyAllSpecies) return false;
    final key = sci.trim();
    if (key.isEmpty) return false;
    final label = common.trim().isEmpty ? key : common.trim();
    return _deliver(
      title: notificationTitle,
      body: formatBody(label),
      id: 'species-$key-${DateTime.now().millisecondsSinceEpoch}-${_testSeq++}',
      sci: key,
    );
  }

  /// Sends a one-off sample notification immediately so the user can verify
  /// OS notification permissions and banner delivery on Mac or iPhone.
  Future<bool> sendTestNotification() async {
    final granted = await _requestPermission();
    if (!granted) return false;
    return _deliver(
      title: notificationTitle,
      body: formatBody('Northern Cardinal'),
      id: 'test-species-${DateTime.now().millisecondsSinceEpoch}-${_testSeq++}',
      sci: 'Cardinalis cardinalis',
    );
  }
}
