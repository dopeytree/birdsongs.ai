import 'dart:io';

import 'package:flutter/services.dart';

/// On-device Phonon TTS, Apple Speech STT, and Apple Foundation Models bridge.
class PhononSpeech {
  static const _channel = MethodChannel('uk.co.edstone.birdsong/phonon_speech');

  static void Function({required int requestId, required bool cancelled, String? error})? _onSpeakDone;
  static void Function({required String text, required bool isFinal})? _onTranscript;
  static void Function(String message)? _onListenError;
  static bool _handlerRegistered = false;

  /// Supported on iOS 18+ and macOS 15+ on Apple Silicon.
  static bool get supported => Platform.isIOS || Platform.isMacOS;

  static void _ensureHandler() {
    if (_handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments as Map? ?? const {};
      switch (call.method) {
        case 'onSpeakDone':
          final requestId = (args['requestId'] as num?)?.toInt();
          if (requestId == null) return;
          final cancelled = args['cancelled'] == true;
          final error = args['error'] as String?;
          _onSpeakDone?.call(requestId: requestId, cancelled: cancelled, error: error);
        case 'onTranscript':
          final text = (args['text'] as String?) ?? '';
          final isFinal = args['isFinal'] == true;
          _onTranscript?.call(text: text, isFinal: isFinal);
        case 'onListenError':
          final message = (args['message'] as String?) ?? 'Speech recognition failed.';
          _onListenError?.call(message);
      }
    });
  }

  static Future<bool> isSupported() async {
    if (!supported) return false;
    final ok = await _channel.invokeMethod<bool>('isSupported');
    return ok ?? false;
  }

  static Future<bool> needsCompiling(String modelDir) async {
    if (!supported) return false;
    final res = await _channel.invokeMethod<bool>('needsCompiling', {'modelDir': modelDir});
    return res ?? false;
  }

  static Future<({List<String> voices, String voice})> load({
    required String modelDir,
    String? voice,
    String language = 'en',
    String computeUnit = 'ane',
    double temperature = 0.3,
  }) async {
    final res = await _channel.invokeMapMethod<String, dynamic>('load', {
      'modelDir': modelDir,
      if (voice != null) 'voice': voice,
      'language': language,
      'computeUnit': computeUnit,
      'temperature': temperature,
    });
    final voices = (res?['voices'] as List?)?.whereType<String>().toList() ?? const <String>[];
    final activeVoice = (res?['voice'] as String?) ?? '';
    return (voices: voices, voice: activeVoice);
  }

  static Future<bool> speak({
    required String text,
    required int requestId,
    String? voice,
    double? temperature,
  }) async {
    if (!supported) return false;
    final ok = await _channel.invokeMethod<bool>('speak', {
      'text': text,
      'requestId': requestId,
      if (voice != null) 'voice': voice,
      if (temperature != null) 'temperature': temperature,
    });
    return ok ?? false;
  }

  static Future<void> stop() async {
    if (!supported) return;
    await _channel.invokeMethod<bool>('stop');
  }

  static Future<void> dispose() async {
    if (!supported) return;
    await _channel.invokeMethod<bool>('dispose');
  }

  static Future<bool> startListening({
    String locale = 'en-GB',
    List<String> contextualStrings = const [],
  }) async {
    if (!supported) return false;
    _ensureHandler();
    final ok = await _channel.invokeMethod<bool>('startListening', {
      'locale': locale,
      if (contextualStrings.isNotEmpty) 'contextualStrings': contextualStrings,
    });
    return ok ?? false;
  }

  static Future<void> stopListening() async {
    if (!supported) return;
    await _channel.invokeMethod<bool>('stopListening');
  }

  static Future<bool> canGenerateReply() async {
    if (!supported) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('canGenerateReply');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> generateReply({
    required String systemPrompt,
    required String prompt,
  }) async {
    if (!supported) return null;
    try {
      final res = await _channel.invokeMethod<String>('generateReply', {
        'systemPrompt': systemPrompt,
        'prompt': prompt,
      });
      final trimmed = res?.trim();
      return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    } catch (_) {
      return null;
    }
  }

  static void setOnSpeakDone(
    void Function({required int requestId, required bool cancelled, String? error})? handler,
  ) {
    _onSpeakDone = handler;
    _ensureHandler();
  }

  static void setOnTranscript(
    void Function({required String text, required bool isFinal})? handler,
  ) {
    _onTranscript = handler;
    _ensureHandler();
  }

  static void setOnListenError(void Function(String message)? handler) {
    _onListenError = handler;
    _ensureHandler();
  }
}
