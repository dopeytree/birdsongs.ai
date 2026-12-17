import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Plays the signature startup / splash birdsong clip (`assets/app/startup_bird.mp3`
/// or `assets/app/splash_cardinal_slot1.m4a`) cleanly on iOS, macOS, and Android.
class BirdChime {
  BirdChime._();

  static AudioPlayer? _player;
  static bool _configured = false;
  static int _playGen = 0;
  static DateTime _lastPlayed = DateTime.fromMillisecondsSinceEpoch(0);

  static Future<AudioPlayer> _ensurePlayer() async {
    final p = _player ??= AudioPlayer();
    if (!_configured) {
      _configured = true;
      if (Platform.isIOS || Platform.isAndroid) {
        await p
            .setAudioContext(AudioContext(
              iOS: AudioContextIOS(
                category: AVAudioSessionCategory.playback,
                options: const {AVAudioSessionOptions.mixWithOthers},
              ),
              android: AudioContextAndroid(audioFocus: AndroidAudioFocus.none),
            ))
            .catchError((Object _) {});
      }
    }
    return p;
  }

  static Future<File> _cachedAssetFile(String assetPath) async {
    final name = assetPath.split('/').last;
    final file = File('${Directory.systemTemp.path}/birdsongs_$name');
    final data = await rootBundle.load(assetPath);
    if (await file.exists() && await file.length() == data.lengthInBytes) {
      return file;
    }
    final part = File('${file.path}.part');
    await part.writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      flush: true,
    );
    return await part.rename(file.path);
  }

  static Future<void> _playAsset(String assetPath, double volume) async {
    final gen = ++_playGen;
    try {
      final file = await _cachedAssetFile(assetPath);
      if (gen != _playGen) return;
      final p = await _ensurePlayer();
      if (gen != _playGen) return;
      await p.setVolume(volume);
      await p.play(DeviceFileSource(file.path));
    } catch (e) {
      // Safe no-op in headless widget tests or if audio device is unavailable.
      debugPrint('bird chime ($assetPath): $e');
    }
  }

  /// Plays the birdsong chime unless [suppress] is true (e.g. while actively
  /// recording so the microphone never picks up the app's own chime).
  /// Coalesces calls within 1.5 s so rapid view/boot transitions don't double-play.
  static Future<void> play({bool suppress = false, bool force = false}) async {
    if (suppress) return;
    final now = DateTime.now();
    if (!force && now.difference(_lastPlayed) < const Duration(milliseconds: 1500)) return;
    _lastPlayed = now;
    await _playAsset('assets/app/startup_bird.mp3', 0.75);
  }

  /// Plays the synced startup birdsong clip (`assets/app/startup_bird.mp3`) on the splash screen.
  static Future<void> playSplashCardinal({bool suppress = false}) async {
    if (suppress) return;
    await _playAsset('assets/app/startup_bird.mp3', 0.82);
  }

  /// Stops any currently playing startup or splash birdsong clip.
  static Future<void> stop() async {
    _playGen++;
    try {
      await _player?.stop();
    } catch (e) {
      debugPrint('bird stop: $e');
    }
  }

  /// Plays a soft, warm two-call cuckoo wake-up tone when a timed meditative
  /// 1-hour Bird Watch finishes (called only after recording has stopped).
  static Future<void> playCuckoo() async {
    final gen = ++_playGen;
    try {
      final p = await _ensurePlayer();
      if (gen != _playGen) return;
      await p.setVolume(0.65);
      await p.play(BytesSource(_buildCuckooWav(), mimeType: 'audio/wav'));
    } catch (e) {
      debugPrint('bird cuckoo: $e');
    }
  }

  static Uint8List _buildCuckooWav() {
    const sampleRate = 44100;
    const totalMs = 1580;
    final totalSamples = (sampleRate * totalMs) ~/ 1000;
    final samples = Int16List(totalSamples);

    void addNote(int startMs, int durMs, double freqHz, double amp) {
      final start = (sampleRate * startMs) ~/ 1000;
      final len = (sampleRate * durMs) ~/ 1000;
      final fade = (len * 0.22).round().clamp(1, len ~/ 2);
      for (var i = 0; i < len && start + i < totalSamples; i++) {
        double env = 1.0;
        if (i < fade) {
          env = 0.5 * (1.0 - math.cos(math.pi * i / fade));
        } else if (i > len - fade) {
          env = 0.5 * (1.0 - math.cos(math.pi * (len - i) / fade));
        }
        final t = i / sampleRate;
        final w = 2.0 * math.pi * freqHz * t;
        final tone = math.sin(w) + 0.12 * math.sin(2.0 * w);
        final v = (samples[start + i] + (tone * env * amp * 32767.0).round()).clamp(-32767, 32767);
        samples[start + i] = v;
      }
    }

    // Two gentle descending cuckoo intervals ("cuck-oo ... cuck-oo").
    addNote(60, 180, 740.0, 0.36);
    addNote(310, 300, 587.33, 0.38);
    addNote(960, 180, 740.0, 0.34);
    addNote(1210, 330, 587.33, 0.36);

    final dataBytes = samples.length * 2;
    final header = ByteData(44);
    void writeAscii(int off, String s) {
      for (var i = 0; i < s.length; i++) {
        header.setUint8(off + i, s.codeUnitAt(i));
      }
    }

    writeAscii(0, 'RIFF');
    header.setUint32(4, 36 + dataBytes, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little); // PCM
    header.setUint16(22, 1, Endian.little); // Mono
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, sampleRate * 2, Endian.little);
    header.setUint16(32, 2, Endian.little);
    header.setUint16(34, 16, Endian.little);
    writeAscii(36, 'data');
    header.setUint32(40, dataBytes, Endian.little);

    final out = Uint8List(44 + dataBytes);
    out.setRange(0, 44, header.buffer.asUint8List());
    out.setRange(44, 44 + dataBytes, samples.buffer.asUint8List());
    return out;
  }
}
