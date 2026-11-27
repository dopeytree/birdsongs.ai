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
}
