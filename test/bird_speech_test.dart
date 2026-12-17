import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:birdsong_app/engine/bird_speech.dart';
import 'package:birdsong_app/engine/model_manager.dart';
import 'package:birdsong_app/engine/model_updates.dart';
import 'package:birdsong_app/settings.dart';
import 'package:birdsong_app/ui/home_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSpeechDriver implements SpeechDriver {
  bool supported = true;
  bool needsCompile = false;
  int loadCalls = 0;
  int stopCalls = 0;
  final List<({String text, int requestId, String? voice, double? temperature})> spoken = [];
  SpeakDoneCallback? onDone;

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<bool> needsCompiling(String modelDir) async => needsCompile;

  @override
  Future<({List<String> voices, String voice})> load({
    required String modelDir,
    String? voice,
    String language = 'en',
    String computeUnit = 'ane',
    double temperature = 0.3,
  }) async {
    loadCalls += 1;
    return (voices: [voice ?? 'Laura'], voice: voice ?? 'Laura');
  }

  @override
  Future<bool> speak({
    required String text,
    required int requestId,
    String? voice,
    double? temperature,
  }) async {
    spoken.add((
      text: text,
      requestId: requestId,
      voice: voice,
      temperature: temperature,
    ));
    return true;
  }

  @override
  Future<void> stop() async {
    stopCalls += 1;
  }

  @override
  Future<void> dispose() async {}

  @override
  void setOnSpeakDone(SpeakDoneCallback? handler) {
    onDone = handler;
  }
}

Uint8List _buildTestZip(List<({String name, List<int> data, bool deflate})> entries) {
  final rawDeflate = ZLibEncoder(raw: true);
  final out = BytesBuilder(copy: false);
  final cd = BytesBuilder(copy: false);

  for (final entry in entries) {
    final nameBytes = utf8.encode(entry.name);
    final raw = Uint8List.fromList(entry.data);
    final payload = entry.deflate ? Uint8List.fromList(rawDeflate.convert(raw)) : raw;
    final method = entry.deflate ? 8 : 0;
    final localOffset = out.length;

    final lfh = ByteData(30);
    lfh.setUint32(0, 0x04034b50, Endian.little);
    lfh.setUint16(4, 20, Endian.little);
    lfh.setUint16(8, method, Endian.little);
    lfh.setUint32(18, payload.length, Endian.little);
    lfh.setUint32(22, raw.length, Endian.little);
    lfh.setUint16(26, nameBytes.length, Endian.little);
    out.add(lfh.buffer.asUint8List());
    out.add(nameBytes);
    out.add(payload);

    final cdfh = ByteData(46);
    cdfh.setUint32(0, 0x02014b50, Endian.little);
    cdfh.setUint16(4, 20, Endian.little);
    cdfh.setUint16(6, 20, Endian.little);
    cdfh.setUint16(10, method, Endian.little);
    cdfh.setUint32(20, payload.length, Endian.little);
    cdfh.setUint32(24, raw.length, Endian.little);
    cdfh.setUint16(28, nameBytes.length, Endian.little);
    cdfh.setUint32(42, localOffset, Endian.little);
    cd.add(cdfh.buffer.asUint8List());
    cd.add(nameBytes);
  }

  final cdOffset = out.length;
  final cdBytes = cd.toBytes();
  out.add(cdBytes);

  final eocd = ByteData(22);
  eocd.setUint32(0, 0x06054b50, Endian.little);
  eocd.setUint16(8, entries.length, Endian.little);
  eocd.setUint16(10, entries.length, Endian.little);
  eocd.setUint32(12, cdBytes.length, Endian.little);
  eocd.setUint32(16, cdOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());

  return out.toBytes();
}

void main() {
  test('formatDetailForSpeech formats taxonomy, units, and bullets naturally', () {
    expect(formatDetailForSpeech('Family', 'Strigidae'), 'Family: Strigidae');
    expect(
      formatDetailForSpeech('Wingspan', '94–104 cm'),
      'Wingspan: 94 to 104 centimetres',
    );
    expect(formatDetailForSpeech('Weight', '450 g'), 'Weight: 450 grams');
    expect(formatDetailForSpeech('Weight', '1.2 kg'), 'Weight: 1.2 kilograms');
    expect(formatDetailForSpeech('Active minutes', '1 min'), 'Active minutes: 1 minute');
    expect(formatDetailForSpeech('Active minutes', '12 min'), 'Active minutes: 12 minutes');
    expect(formatDetailForSpeech('Hours heard', '6 of 24 h'), 'Hours heard: 6 of 24 hours');
    expect(
      formatDetailForSpeech('Conservation status', 'Amber · Schedule 1'),
      'Conservation status: Amber, Schedule 1',
    );
  });

  test('extractZipToDirectory extracts stored and deflated entries with prefix stripping', () async {
    final tmp = await Directory.systemTemp.createTemp('bird_speech_zip_');
    addTearDown(() => tmp.delete(recursive: true));

    final zipFile = File('${tmp.path}/bundle.zip');
    await zipFile.writeAsBytes(
      _buildTestZip([
        (name: 'phonon-31m-en/', data: const [], deflate: false),
        (name: 'phonon-31m-en/bundle.json', data: utf8.encode('{"built":1}'), deflate: false),
        (
          name: 'phonon-31m-en/sub/tokenizer.json',
          data: utf8.encode('{"vocab":["a","b","c"],"repeated":"hello world hello world"}'),
          deflate: true,
        ),
      ]),
    );

    final outDir = Directory('${tmp.path}/out');
    await extractZipToDirectory(zipFile, outDir, stripPrefix: 'phonon-31m-en/');

    expect(await File('${outDir.path}/bundle.json').readAsString(), '{"built":1}');
    expect(
      await File('${outDir.path}/sub/tokenizer.json').readAsString(),
      '{"vocab":["a","b","c"],"repeated":"hello world hello world"}',
    );
  });

  test('extractZipToDirectory rejects path traversal entries', () async {
    final tmp = await Directory.systemTemp.createTemp('bird_speech_evil_');
    addTearDown(() => tmp.delete(recursive: true));

    final zipFile = File('${tmp.path}/evil.zip');
    await zipFile.writeAsBytes(
      _buildTestZip([
        (name: 'phonon-31m-en/../../outside.txt', data: utf8.encode('nope'), deflate: false),
      ]),
    );

    await expectLater(
      extractZipToDirectory(zipFile, Directory('${tmp.path}/out'), stripPrefix: 'phonon-31m-en/'),
      throwsFormatException,
    );
  });

  test('BirdSpeech toggleSpeak installs Laura voice, speaks, toggles off, and handles completion', () async {
    final tmp = await Directory.systemTemp.createTemp('bird_speech_state_');
    addTearDown(() => tmp.delete(recursive: true));

    final bundleDir = Directory('${tmp.path}/${BirdSpeech.bundleDirName}');
    await bundleDir.create(recursive: true);
    await File('${bundleDir.path}/bundle.json').writeAsString('{}');
    await File('${bundleDir.path}/tokenizer.json').writeAsString('{}');

    final driver = _FakeSpeechDriver();
    final speech = BirdSpeech(
      tmp,
      driver: driver,
      loadAsset: (_) async => ByteData.sublistView(Uint8List.fromList([1, 2, 3, 4])),
    );
    addTearDown(speech.dispose);

    expect(speech.isInstalled, isTrue);

    await speech.toggleSpeak(key: 'detail:Family', text: 'Family: Strigidae');
    expect(speech.phase, SpeechPhase.speaking);
    expect(speech.activeKey, 'detail:Family');
    expect(driver.loadCalls, 1);
    expect(driver.spoken.length, 1);
    expect(driver.spoken.single.text, 'Family: Strigidae');
    expect(driver.spoken.single.voice, 'Laura');
    expect(await File('${bundleDir.path}/voices/Laura.safetensors').readAsBytes(), [1, 2, 3, 4]);

    // Tapping the same active section toggles playback off.
    await speech.toggleSpeak(key: 'detail:Family', text: 'Family: Strigidae');
    expect(speech.activeKey, isNull);
    expect(speech.phase, SpeechPhase.ready);

    // Speaking again and completing via driver callback clears activeKey.
    await speech.toggleSpeak(key: 'name', text: 'Tawny Owl');
    expect(speech.activeKey, 'name');
    final reqId = driver.spoken.last.requestId;
    driver.onDone?.call(requestId: reqId, cancelled: false);
    expect(speech.activeKey, isNull);
    expect(speech.phase, SpeechPhase.ready);
  });

  test('BirdSpeech install(prewarm: true), noticeError, and removeBundle', () async {
    final tmp = await Directory.systemTemp.createTemp('bird_speech_install_');
    addTearDown(() => tmp.delete(recursive: true));

    final driver = _FakeSpeechDriver();
    var shouldFail = false;
    final speech = BirdSpeech(
      tmp,
      driver: driver,
      loadAsset: (_) async => ByteData.sublistView(Uint8List.fromList([7, 8, 9])),
      installBundleOverride: (targetDir, onProgress) async {
        if (shouldFail) throw const HttpException('simulated failure');
        onProgress(0.5);
        await targetDir.create(recursive: true);
        await File('${targetDir.path}/bundle.json').writeAsString('{}');
        await File('${targetDir.path}/tokenizer.json').writeAsString('{}');
      },
    );
    addTearDown(speech.dispose);

    shouldFail = true;
    final failedOk = await speech.install(prewarm: true, fromNotice: true);
    expect(failedOk, isFalse);
    expect(speech.phase, SpeechPhase.error);
    expect(speech.noticeError, isNotNull);
    speech.dismissNoticeError();
    expect(speech.noticeError, isNull);
    expect(speech.noticeHeld, isTrue);

    shouldFail = false;
    final ok = await speech.install(prewarm: true);
    expect(ok, isTrue);
    expect(speech.isInstalled, isTrue);
    expect(speech.phase, SpeechPhase.ready);
    expect(driver.loadCalls, 1);
    expect(
      await File('${speech.bundleDir.path}/voices/Laura.safetensors').readAsBytes(),
      [7, 8, 9],
    );

    await speech.removeBundle();
    expect(speech.isInstalled, isFalse);
    expect(speech.phase, SpeechPhase.idle);
  });

  test('Settings.voiceOfferSkipped round-trips through JSON', () async {
    final tmp = await Directory.systemTemp.createTemp('bird_speech_settings_');
    addTearDown(() => tmp.delete(recursive: true));

    final s1 = await Settings.load(tmp);
    expect(s1.voiceOfferSkipped, isFalse);
    s1.update((x) => x.voiceOfferSkipped = true);
    await s1.saved;

    final s2 = await Settings.load(tmp);
    expect(s2.voiceOfferSkipped, isTrue);
  });

  testWidgets('ModelNotice prompts existing onboarded users for Laura voice with Download and Skip', (tester) async {
    late Directory tmp;
    late Settings settings;
    late ModelManager models;
    late ModelUpdates updates;
    late BirdSpeech speech;
    final driver = _FakeSpeechDriver();

    await tester.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('bird_speech_notice_');
      settings = await Settings.load(tmp);
      settings.onboarded = true;
      models = ModelManager(Directory('${tmp.path}/models'));
      updates = ModelUpdates(settings, models);
      speech = BirdSpeech(
        models.dir,
        driver: driver,
        loadAsset: (_) async => ByteData.sublistView(Uint8List.fromList([5, 6])),
        installBundleOverride: (targetDir, onProgress) async {
          onProgress(0.4);
          targetDir.createSync(recursive: true);
          File('${targetDir.path}/bundle.json').writeAsStringSync('{}');
          File('${targetDir.path}/tokenizer.json').writeAsStringSync('{}');
        },
      );
      await speech.checkSupported();
    });
    addTearDown(() async {
      speech.dispose();
      await tester.runAsync(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ModelNotice.parts(
            updates: updates,
            models: models,
            speech: speech,
            settings: settings,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text("Laura's offline voice is ready to download (96 MB)."), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);

    await tester.tap(find.text('Skip'));
    await tester.pump();

    expect(settings.voiceOfferSkipped, isTrue);
    expect(find.text("Laura's offline voice is ready to download (96 MB)."), findsNothing);

    // Re-enable offer and verify Download installs and clears the prompt.
    settings.update((x) => x.voiceOfferSkipped = false);
    await tester.pump();
    expect(find.text('Download'), findsOneWidget);

    await tester.tap(find.text('Download'));
    for (var i = 0; i < 30 && speech.isInstalling; i++) {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    await tester.pump();

    expect(speech.isInstalled, isTrue);
    expect(speech.phase, SpeechPhase.ready);
    expect(find.text("Laura's offline voice is ready to download (96 MB)."), findsNothing);
    await tester.runAsync(() => settings.saved);
  });

  test('BirdSpeech.install fails before bundle download when Laura voice asset is missing', () async {
    final tmp = await Directory.systemTemp.createTemp('bird_speech_missing_laura_');
    addTearDown(() => tmp.delete(recursive: true));

    var bundleDownloadCalls = 0;
    final speech = BirdSpeech(
      tmp,
      driver: _FakeSpeechDriver(),
      loadAsset: (_) => Future<ByteData>.error(StateError('missing asset')),
      installBundleOverride: (targetDir, onProgress) async {
        bundleDownloadCalls += 1;
      },
    );
    addTearDown(speech.dispose);

    final ok = await speech.install(prewarm: true, fromNotice: true);
    expect(ok, isFalse);
    expect(bundleDownloadCalls, 0);
    expect(speech.phase, SpeechPhase.error);
  });
}
