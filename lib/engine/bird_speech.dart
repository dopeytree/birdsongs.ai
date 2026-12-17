import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:phonon_speech/phonon_speech.dart';

/// Lifecycle states for on-device Phonon TTS playback.
enum SpeechPhase {
  idle,
  downloading,
  compiling,
  ready,
  speaking,
  error,
}

/// Callback invoked by [SpeechDriver] when an utterance finishes or cancels.
typedef SpeakDoneCallback = void Function({
  required int requestId,
  required bool cancelled,
  String? error,
});

/// Platform abstraction over [PhononSpeech] so [BirdSpeech] is unit-testable.
abstract class SpeechDriver {
  Future<bool> isSupported();
  Future<bool> needsCompiling(String modelDir);
  Future<({List<String> voices, String voice})> load({
    required String modelDir,
    String? voice,
    String language = 'en',
    String computeUnit = 'ane',
    double temperature = 0.3,
  });
  Future<bool> speak({
    required String text,
    required int requestId,
    String? voice,
    double? temperature,
  });
  Future<void> stop();
  Future<void> dispose();
  void setOnSpeakDone(SpeakDoneCallback? handler);
}

/// Default production driver backed by the `phonon_speech` Darwin plugin.
class NativePhononSpeechDriver implements SpeechDriver {
  @override
  Future<bool> isSupported() => PhononSpeech.isSupported();

  @override
  Future<bool> needsCompiling(String modelDir) => PhononSpeech.needsCompiling(modelDir);

  @override
  Future<({List<String> voices, String voice})> load({
    required String modelDir,
    String? voice,
    String language = 'en',
    String computeUnit = 'ane',
    double temperature = 0.3,
  }) =>
      PhononSpeech.load(
        modelDir: modelDir,
        voice: voice,
        language: language,
        computeUnit: computeUnit,
        temperature: temperature,
      );

  @override
  Future<bool> speak({
    required String text,
    required int requestId,
    String? voice,
    double? temperature,
  }) =>
      PhononSpeech.speak(
        text: text,
        requestId: requestId,
        voice: voice,
        temperature: temperature,
      );

  @override
  Future<void> stop() => PhononSpeech.stop();

  @override
  Future<void> dispose() => PhononSpeech.dispose();

  @override
  void setOnSpeakDone(SpeakDoneCallback? handler) => PhononSpeech.setOnSpeakDone(handler);
}

/// Normalises whitespace so multi-line blurbs speak cleanly.
String formatTextForSpeech(String raw) => raw.replaceAll(RegExp(r'\s+'), ' ').trim();

/// Formats a Details cell (`label` + `value`) into natural spoken phrasing,
/// e.g. `('Family', 'Strigidae')` -> `'Family: Strigidae'`.
String formatDetailForSpeech(String label, String value) {
  var clean = formatTextForSpeech(value).replaceAll(' · ', ', ');
  clean = clean
      .replaceAllMapped(
        RegExp(r'(\d+(?:\.\d+)?)\s*[–-]\s*(\d+(?:\.\d+)?)\s*cm\b'),
        (m) => '${m[1]} to ${m[2]} centimetres',
      )
      .replaceAllMapped(RegExp(r'(\d+(?:\.\d+)?)\s*cm\b'), (m) => '${m[1]} centimetres')
      .replaceAllMapped(
        RegExp(r'(\d+(?:\.\d+)?)\s*[–-]\s*(\d+(?:\.\d+)?)\s*mm\b'),
        (m) => '${m[1]} to ${m[2]} millimetres',
      )
      .replaceAllMapped(RegExp(r'(\d+(?:\.\d+)?)\s*mm\b'), (m) => '${m[1]} millimetres')
      .replaceAllMapped(
        RegExp(r'(\d+(?:\.\d+)?)\s*[–-]\s*(\d+(?:\.\d+)?)\s*kg\b'),
        (m) => '${m[1]} to ${m[2]} kilograms',
      )
      .replaceAllMapped(RegExp(r'(\d+(?:\.\d+)?)\s*kg\b'), (m) => '${m[1]} kilograms')
      .replaceAllMapped(
        RegExp(r'(\d+(?:\.\d+)?)\s*[–-]\s*(\d+(?:\.\d+)?)\s*g\b'),
        (m) => '${m[1]} to ${m[2]} grams',
      )
      .replaceAllMapped(RegExp(r'(\d+(?:\.\d+)?)\s*g\b'), (m) => '${m[1]} grams')
      .replaceAllMapped(
        RegExp(r'\b1\s*min\b'),
        (_) => '1 minute',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s*min\b'),
        (m) => '${m[1]} minutes',
      )
      .replaceAllMapped(
        RegExp(r'(\d+)\s+of\s+24\s*h\b'),
        (m) => '${m[1]} of 24 hours',
      )
      .replaceAllMapped(
        RegExp(r'(\d+(?:\.\d+)?)\s*h\b'),
        (m) => '${m[1]} hours',
      );
  return '${label.trim()}: $clean';
}

/// Extracts a standard ZIP archive (Stored method 0 and Deflate method 8) into
/// [targetDir], rejecting path traversal entries and optionally stripping
/// [stripPrefix].
Future<void> extractZipToDirectory(
  File zipFile,
  Directory targetDir, {
  String? stripPrefix,
}) async {
  final fileLen = await zipFile.length();
  if (fileLen < 22) {
    throw const FormatException('ZIP archive is too small.');
  }

  final raf = await zipFile.open(mode: FileMode.read);
  try {
    final tailLen = fileLen < 65557 ? fileLen : 65557;
    await raf.setPosition(fileLen - tailLen);
    final tail = await raf.read(tailLen);

    var eocdOffset = -1;
    for (var i = tail.length - 22; i >= 0; i--) {
      if (tail[i] == 0x50 &&
          tail[i + 1] == 0x4b &&
          tail[i + 2] == 0x05 &&
          tail[i + 3] == 0x06) {
        eocdOffset = i;
        break;
      }
    }
    if (eocdOffset < 0) {
      throw const FormatException('Missing ZIP End of Central Directory record.');
    }

    final eocd = ByteData.sublistView(tail, eocdOffset);
    final cdSize = eocd.getUint32(12, Endian.little);
    final cdOffset = eocd.getUint32(16, Endian.little);
    if (cdOffset + cdSize > fileLen) {
      throw const FormatException('Invalid ZIP central directory bounds.');
    }

    await raf.setPosition(cdOffset);
    final cdBytes = await raf.read(cdSize);
    final cdView = ByteData.sublistView(cdBytes);

    await targetDir.create(recursive: true);
    final rootPath = targetDir.absolute.path;
    final rawDeflate = ZLibDecoder(raw: true);

    var pos = 0;
    while (pos + 46 <= cdBytes.length) {
      final sig = cdView.getUint32(pos, Endian.little);
      if (sig != 0x02014b50) break;

      final method = cdView.getUint16(pos + 10, Endian.little);
      final compSize = cdView.getUint32(pos + 20, Endian.little);
      final uncompSize = cdView.getUint32(pos + 24, Endian.little);
      final nameLen = cdView.getUint16(pos + 28, Endian.little);
      final extraLen = cdView.getUint16(pos + 30, Endian.little);
      final commentLen = cdView.getUint16(pos + 32, Endian.little);
      final localHeaderOffset = cdView.getUint32(pos + 42, Endian.little);

      final nameStart = pos + 46;
      if (nameStart + nameLen > cdBytes.length) {
        throw const FormatException('Truncated ZIP entry filename.');
      }
      var entryName = utf8.decode(
        Uint8List.sublistView(cdBytes, nameStart, nameStart + nameLen),
        allowMalformed: false,
      );
      pos = nameStart + nameLen + extraLen + commentLen;

      if (entryName.endsWith('/')) continue;
      if (stripPrefix != null && entryName.startsWith(stripPrefix)) {
        entryName = entryName.substring(stripPrefix.length);
      }
      if (entryName.isEmpty) continue;

      final segments = entryName.split('/');
      if (entryName.startsWith('/') ||
          entryName.contains('\\') ||
          entryName.contains(':') ||
          segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
        throw FormatException('Unsafe ZIP entry path: $entryName');
      }

      await raf.setPosition(localHeaderOffset);
      final localHdr = await raf.read(30);
      if (localHdr.length < 30) {
        throw const FormatException('Truncated ZIP local header.');
      }
      final localView = ByteData.sublistView(localHdr);
      if (localView.getUint32(0, Endian.little) != 0x04034b50) {
        throw FormatException('Invalid ZIP local header signature for $entryName');
      }
      final localNameLen = localView.getUint16(26, Endian.little);
      final localExtraLen = localView.getUint16(28, Endian.little);
      final dataOffset = localHeaderOffset + 30 + localNameLen + localExtraLen;
      if (dataOffset + compSize > fileLen) {
        throw FormatException('ZIP entry exceeds archive bounds: $entryName');
      }

      await raf.setPosition(dataOffset);
      final compBytes = await raf.read(compSize);

      final List<int> payload;
      if (method == 0) {
        payload = compBytes;
      } else if (method == 8) {
        payload = rawDeflate.convert(compBytes);
      } else {
        throw UnsupportedError('Unsupported ZIP compression method $method for $entryName');
      }

      if (payload.length != uncompSize) {
        throw FormatException('ZIP size mismatch for $entryName');
      }

      final outFile = File('$rootPath${Platform.pathSeparator}${segments.join(Platform.pathSeparator)}');
      await outFile.parent.create(recursive: true);
      await outFile.writeAsBytes(payload, flush: false);
    }
  } finally {
    await raf.close();
  }
}

/// Manages the on-device Phonon Core ML bundle, Laura voice projection asset,
/// and tap-to-speak playback state across BirdCard pop-ups.
class BirdSpeech extends ChangeNotifier {
  BirdSpeech(
    this.modelsDir, {
    SpeechDriver? driver,
    Future<ByteData> Function(String)? loadAsset,
    Future<void> Function(Directory targetDir, void Function(double) onProgress)? installBundleOverride,
  })  : _driver = driver ?? NativePhononSpeechDriver(),
        _loadAsset = loadAsset ?? ((key) => rootBundle.load(key)),
        _installBundleOverride = installBundleOverride {
    _driver.setOnSpeakDone(_handleSpeakDone);
  }

  static const bundleDirName = 'phonon-31m-en';
  static const int bundleZipBytes = 95743095;
  static const bundleZipUrl =
      'https://github.com/gradium-ai/xn-ptts/releases/download/v0.9.0/phonon-31m-en-coreml.zip';
  static const lauraAssetPath = 'assets/tts/laura.safetensors';
  static const voiceName = 'Laura';

  final Directory modelsDir;
  final SpeechDriver _driver;
  final Future<ByteData> Function(String) _loadAsset;
  final Future<void> Function(Directory targetDir, void Function(double) onProgress)? _installBundleOverride;

  SpeechPhase _phase = SpeechPhase.idle;
  String? _activeKey;
  double _downloadProgress = 0;
  String? _error;
  String? _noticeError;
  bool _noticeHeld = false;
  bool? _supported;
  bool _loaded = false;
  int _opSeq = 0;
  int _requestSeq = 0;
  int _activeRequestId = 0;
  Future<void>? _installInFlight;
  Future<void>? _loadInFlight;
  Future<bool>? _installTask;
  Future<bool>? _supportCheck;

  SpeechPhase get phase => _phase;
  String? get activeKey => _activeKey;
  double get downloadProgress => _downloadProgress;
  String? get error => _error;
  String? get noticeError => _noticeError;
  bool get noticeHeld => _noticeHeld;
  bool? get isSupportedCached => _supported;
  bool get isInstalling =>
      _installTask != null ||
      _installInFlight != null ||
      _phase == SpeechPhase.downloading ||
      _phase == SpeechPhase.compiling;

  Directory get bundleDir => Directory('${modelsDir.path}/$bundleDirName');

  bool get isInstalled =>
      File('${bundleDir.path}/bundle.json').existsSync() &&
      File('${bundleDir.path}/tokenizer.json').existsSync();

  /// Checks and caches whether this device supports Phonon Core ML speech.
  Future<bool> checkSupported() {
    final cached = _supported;
    if (cached != null) return Future.value(cached);
    final inFlight = _supportCheck;
    if (inFlight != null) return inFlight;

    final task = () async {
      bool ok;
      try {
        ok = await _driver.isSupported();
      } catch (_) {
        ok = false;
      }
      _supported = ok;
      notifyListeners();
      return ok;
    }();
    _supportCheck = task;
    return task.whenComplete(() {
      if (identical(_supportCheck, task)) _supportCheck = null;
    });
  }

  /// Dismisses a failed notice banner until the next install attempt.
  void dismissNoticeError() {
    _noticeError = null;
    _noticeHeld = true;
    notifyListeners();
  }

  /// Downloads and installs the Core ML bundle + Laura voice in the background,
  /// optionally pre-warming/compiling Core ML on first install.
  Future<bool> install({bool prewarm = false, bool fromNotice = false}) {
    final existing = _installTask;
    if (existing != null) return existing;

    final task = () async {
      final supported = await checkSupported();
      if (!supported) return false;

      _error = null;
      _noticeError = null;
      _noticeHeld = false;

      try {
        ByteData? lauraData;
        final lauraFile = File('${bundleDir.path}/voices/$voiceName.safetensors');
        if (!lauraFile.existsSync()) {
          lauraData = await _loadAsset(lauraAssetPath);
        }
        if (!isInstalled) {
          _phase = SpeechPhase.downloading;
          _downloadProgress = 0;
          notifyListeners();
          await _ensureBundleInstalled();
        }

        await _ensureLauraVoiceInstalled(preloaded: lauraData);

        if (prewarm && !_loaded) {
          await _ensureLoaded(showCompiling: true);
        }

        if (_activeKey == null) {
          _phase = SpeechPhase.ready;
          notifyListeners();
        }
        return true;
      } catch (e) {
        final msg = e.toString();
        _error = msg;
        if (fromNotice) _noticeError = msg;
        if (_activeKey == null) {
          _phase = SpeechPhase.error;
        }
        notifyListeners();
        return false;
      }
    }();

    _installTask = task;
    return task.whenComplete(() {
      if (identical(_installTask, task)) _installTask = null;
    });
  }

  /// Deletes the downloaded Core ML bundle and frees any loaded native model.
  Future<void> removeBundle() async {
    await stop();
    await _driver.dispose();
    _loaded = false;
    _loadInFlight = null;
    if (await bundleDir.exists()) {
      await bundleDir.delete(recursive: true);
    }
    _error = null;
    _noticeError = null;
    _downloadProgress = 0;
    _phase = SpeechPhase.idle;
    notifyListeners();
  }

  /// Speaks [text] tagged with [key], or stops if [key] is already active.
  Future<void> toggleSpeak({required String key, required String text}) async {
    final cleanText = formatTextForSpeech(text);
    if (cleanText.isEmpty) return;

    if (_activeKey == key &&
        (_phase == SpeechPhase.speaking ||
            _phase == SpeechPhase.downloading ||
            _phase == SpeechPhase.compiling)) {
      await stop();
      return;
    }

    final mySeq = ++_opSeq;
    _activeRequestId = 0;
    _activeKey = key;
    _error = null;
    notifyListeners();

    await _driver.stop();
    if (_opSeq != mySeq) return;

    try {
      final supported = await checkSupported();
      if (_opSeq != mySeq) return;
      if (!supported) {
        _setError('On-device speech requires Apple Silicon (macOS 15+ or iOS 18+).');
        return;
      }

      if (!isInstalled) {
        _phase = SpeechPhase.downloading;
        if (_installInFlight == null) _downloadProgress = 0;
        notifyListeners();
        await _ensureBundleInstalled();
        if (_opSeq != mySeq) return;
      }

      await _ensureLauraVoiceInstalled();
      if (_opSeq != mySeq) return;

      if (!_loaded) {
        await _ensureLoaded(showCompiling: false, onPhase: (p) {
          if (_opSeq == mySeq) {
            _phase = p;
            notifyListeners();
          }
        });
        if (_opSeq != mySeq) return;
      }

      final reqId = ++_requestSeq;
      _activeRequestId = reqId;
      _phase = SpeechPhase.speaking;
      notifyListeners();

      final started = await _driver.speak(
        text: cleanText,
        requestId: reqId,
        voice: voiceName,
        temperature: 0.3,
      );
      if (!started && _activeRequestId == reqId) {
        _activeRequestId = 0;
        _activeKey = null;
        _phase = SpeechPhase.ready;
        notifyListeners();
      }
    } catch (e) {
      if (_opSeq == mySeq) {
        _setError(e.toString());
      }
    }
  }

  Future<void> _ensureLoaded({
    required bool showCompiling,
    void Function(SpeechPhase phase)? onPhase,
  }) {
    if (_loaded) return Future.value();
    final existing = _loadInFlight;
    if (existing != null) return existing;

    final task = () async {
      final needsCompile = await _driver.needsCompiling(bundleDir.path);
      final targetPhase =
          (showCompiling || needsCompile) ? SpeechPhase.compiling : SpeechPhase.downloading;
      if (onPhase != null) {
        onPhase(targetPhase);
      } else {
        _phase = targetPhase;
        notifyListeners();
      }
      await _driver.load(
        modelDir: bundleDir.path,
        voice: voiceName,
        language: 'en',
        computeUnit: 'ane',
        temperature: 0.3,
      );
      _loaded = true;
    }();

    _loadInFlight = task;
    return task.whenComplete(() {
      if (identical(_loadInFlight, task)) _loadInFlight = null;
    });
  }

  Future<void> stop() async {
    ++_opSeq;
    _activeRequestId = 0;
    _activeKey = null;
    if (_phase != SpeechPhase.idle && _phase != SpeechPhase.error) {
      _phase = isInstalled ? SpeechPhase.ready : SpeechPhase.idle;
    }
    notifyListeners();
    await _driver.stop();
  }

  void _handleSpeakDone({
    required int requestId,
    required bool cancelled,
    String? error,
  }) {
    if (requestId != _activeRequestId) return;
    _activeRequestId = 0;
    _activeKey = null;
    if (error != null && error.isNotEmpty && !cancelled) {
      _phase = SpeechPhase.error;
      _error = error;
    } else {
      _phase = SpeechPhase.ready;
    }
    notifyListeners();
  }

  void _setError(String message) {
    _activeRequestId = 0;
    _activeKey = null;
    _phase = SpeechPhase.error;
    _error = message;
    notifyListeners();
  }

  Future<void> _ensureBundleInstalled() {
    if (isInstalled) return Future.value();
    final existing = _installInFlight;
    if (existing != null) return existing;

    final task = () async {
      final override = _installBundleOverride;
      if (override != null) {
        await override(bundleDir, (p) {
          _downloadProgress = p.clamp(0.0, 1.0).toDouble();
          if (_phase == SpeechPhase.downloading) notifyListeners();
        });
        _downloadProgress = 1.0;
        if (_phase == SpeechPhase.downloading) notifyListeners();
        return;
      }
      await modelsDir.create(recursive: true);
      final zipPart = File('${modelsDir.path}/$bundleDirName.zip.part');
      final stagingDir = Directory('${modelsDir.path}/$bundleDirName.staging');
      if (await stagingDir.exists()) {
        await stagingDir.delete(recursive: true);
      }

      final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
      try {
        final req = await client.getUrl(Uri.parse(bundleZipUrl));
        req.followRedirects = true;
        req.maxRedirects = 10;
        final res = await req.close().timeout(const Duration(seconds: 30));
        if (res.statusCode != 200) {
          throw HttpException('HTTP ${res.statusCode} downloading Phonon voice model');
        }
        final totalBytes = res.contentLength;
        final sink = zipPart.openWrite();
        var got = 0;
        var lastReport = 0;
        try {
          await for (final chunk in res.timeout(const Duration(seconds: 30))) {
            sink.add(chunk);
            got += chunk.length;
            if (totalBytes > 0 && got - lastReport > 256 * 1024) {
              lastReport = got;
              _downloadProgress = (got / totalBytes).clamp(0.0, 1.0).toDouble();
              if (_phase == SpeechPhase.downloading) notifyListeners();
            }
          }
        } finally {
          await sink.close();
        }
        _downloadProgress = 1.0;
        if (_phase == SpeechPhase.downloading) notifyListeners();

        await extractZipToDirectory(zipPart, stagingDir, stripPrefix: '$bundleDirName/');
        if (await bundleDir.exists()) {
          await bundleDir.delete(recursive: true);
        }
        await stagingDir.rename(bundleDir.path);
      } finally {
        client.close(force: true);
        if (await zipPart.exists()) {
          await zipPart.delete();
        }
        if (await stagingDir.exists()) {
          await stagingDir.delete(recursive: true);
        }
      }
    }();

    _installInFlight = task;
    return task.whenComplete(() {
      if (identical(_installInFlight, task)) {
        _installInFlight = null;
      }
    });
  }

  Future<void> _ensureLauraVoiceInstalled({ByteData? preloaded}) async {
    final data = preloaded ?? await _loadAsset(lauraAssetPath);
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    final outFile = File('${bundleDir.path}/voices/$voiceName.safetensors');
    if (outFile.existsSync() && outFile.lengthSync() == bytes.length) {
      return;
    }
    await outFile.parent.create(recursive: true);
    await outFile.writeAsBytes(bytes, flush: true);
  }

  @override
  void dispose() {
    _driver.setOnSpeakDone(null);
    unawaited(_driver.dispose());
    super.dispose();
  }
}
