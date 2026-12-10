import 'dart:io';

import 'package:flutter/services.dart';

/// Shares or saves a PNG picture of the plate (captured without the app's own
/// buttons over it), encodes AAC clips, and manages iCloud Drive paths on
/// iOS and macOS.
class PlateShare {
  static const _channel = MethodChannel('uk.co.edstone.birdsong/plate_share');

  /// iPhone, iPad and Mac for now.
  static bool get supported => Platform.isIOS || Platform.isMacOS;

  /// Saves [png] of the plate to Photos. Returns 'saved', 'denied' (not
  /// allowed in Settings) or 'failed'.
  static Future<String> saveToPhotos({Uint8List? png}) async =>
      await _channel.invokeMethod<String>('save', {if (png != null) 'png': png}) ?? 'failed';

  /// [from] is where the button is, in logical pixels from the window's top
  /// left: the sheet points at it on iPad and Mac. [png] is the PNG bytes of
  /// the plate. Returns false if there was no plate to share.
  static Future<bool> share({String? text, Rect? from, Uint8List? png}) async {
    final ok = await _channel.invokeMethod<bool>('share', {
      'text': text,
      if (png != null) 'png': png,
      if (from != null) ...{
        'x': from.left,
        'y': from.top,
        'w': from.width,
        'h': from.height,
      },
    });
    return ok ?? false;
  }

  /// Shares plain text (e.g. a map pin name, coordinates & link) via the
  /// native iOS/macOS share sheet without taking a plate screenshot.
  static Future<bool> shareText(String text, {Rect? from}) async {
    if (!supported) return false;
    final ok = await _channel.invokeMethod<bool>('shareText', {
      'text': text,
      if (from != null) ...{
        'x': from.left,
        'y': from.top,
        'w': from.width,
        'h': from.height,
      },
    });
    return ok ?? false;
  }

  /// Shares a local file (e.g. exported CSV or JSON) via the native
  /// iOS/macOS share sheet.
  static Future<bool> shareFile(String path, {Rect? from}) async {
    if (!supported) return false;
    final ok = await _channel.invokeMethod<bool>('shareFile', {
      'path': path,
      if (from != null) ...{
        'x': from.left,
        'y': from.top,
        'w': from.width,
        'h': from.height,
      },
    });
    return ok ?? false;
  }

  /// Encodes a WAV audio file at [inputPath] into an AAC (.m4a) file at
  /// [outputPath] using Apple's AVFoundation at [bitrate] bps (default 128 kbps).
  /// Returns true on success.
  static Future<bool> encodeAac(String inputPath, String outputPath, {int bitrate = 128000}) async {
    if (!supported) return false;
    final ok = await _channel.invokeMethod<bool>('encodeAac', {
      'inputPath': inputPath,
      'outputPath': outputPath,
      'bitrate': bitrate,
    });
    return ok ?? false;
  }

  /// Decodes an audio file (.m4a, .wav, .mp3) at [inputPath] into mono 16-bit
  /// little-endian PCM bytes at [sampleRate] Hz (default 48000) via AVFoundation.
  /// Returns null on failure or unsupported platforms.
  static Future<Uint8List?> decodePcm(String inputPath, {int sampleRate = 48000}) async {
    if (!supported) return null;
    return await _channel.invokeMethod<Uint8List>('decodePcm', {
      'inputPath': inputPath,
      'sampleRate': sampleRate,
    });
  }

  /// Returns the local filesystem path to the app's iCloud Documents folder,
  /// or null if iCloud Drive is unavailable or not signed in.
  static Future<String?> icloudContainerPath({String? containerId}) async {
    if (!supported) return null;
    return await _channel.invokeMethod<String>('icloudContainerPath', {
      if (containerId != null) 'containerId': containerId,
    });
  }

  /// Triggers downloading a cloud-only ubiquitous item at [path].
  static Future<bool> icloudStartDownload(String path) async {
    if (!supported) return false;
    final ok = await _channel.invokeMethod<bool>('icloudStartDownload', {'path': path});
    return ok ?? false;
  }

  /// Runs an iCloud metadata query on iOS/macOS to discover newly uploaded
  /// remote files/folders and trigger downloads for any undownloaded items.
  /// Returns the number of remote items currently pending download.
  static Future<int> icloudRefreshContainer({String? containerId}) async {
    if (!supported) return 0;
    final res = await _channel.invokeMapMethod<String, dynamic>('icloudRefreshContainer', {
      if (containerId != null) 'containerId': containerId,
    });
    return (res?['pending'] as num?)?.toInt() ?? 0;
  }

  /// Requests local notification permission on iOS and macOS.
  static Future<bool> requestNotificationPermission() async {
    if (!supported) return false;
    final ok = await _channel.invokeMethod<bool>('requestNotificationPermission');
    return ok ?? false;
  }

  /// Posts a local notification on iOS and macOS (including foreground banners).
  static Future<bool> showNotification({
    required String title,
    required String body,
    String? id,
    String? sci,
  }) async {
    if (!supported) return false;
    final ok = await _channel.invokeMethod<bool>('showNotification', {
      'title': title,
      'body': body,
      if (id != null) 'id': id,
      if (sci != null) 'sci': sci,
    });
    return ok ?? false;
  }

  /// Registers [handler] to receive the scientific name when an OS species
  /// notification is tapped (including any pending cold-launch tap).
  static void setNotificationTapHandler(void Function(String sci)? handler) {
    if (handler == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onNotificationTap') {
        final sci = (call.arguments as Map?)?['sci'] as String?;
        if (sci != null && sci.trim().isNotEmpty) {
          handler(sci.trim());
        }
      }
    });
    if (supported) {
      _channel.invokeMethod<String>('consumePendingNotification').then((sci) {
        if (sci != null && sci.trim().isNotEmpty) {
          handler(sci.trim());
        }
      }).catchError((_) {});
    }
  }
}
