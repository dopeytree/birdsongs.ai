import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:birdsong_app/engine/bird_speech.dart';
import 'package:birdsong_app/native/bird_card.dart';
import 'package:birdsong_app/native/plate_library.dart';
import 'package:birdsong_app/store/detection_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestCardSource implements CardSource {
  @override
  String get sci => 'Strix aluco';
  @override
  String get common => 'Tawny Owl';
  @override
  List<(String, String)> get rows => const [];
  @override
  Future<List<(String, String)>> moreRows() async => const [('Family', 'Strigidae')];
  @override
  Future<({List<int> hours, String label})?> hours() async => null;
  @override
  Future<List<({DateTime day, int count})>?> trend() async => null;
  @override
  Future<List<CardRecording>> recordings() async => const [];
}

class _SpySpeechDriver implements SpeechDriver {
  final List<String> spokenTexts = [];
  SpeakDoneCallback? onDone;

  @override
  Future<bool> isSupported() async => true;

  @override
  Future<bool> needsCompiling(String modelDir) async => false;

  @override
  Future<({List<String> voices, String voice})> load({
    required String modelDir,
    String? voice,
    String language = 'en',
    String computeUnit = 'ane',
    double temperature = 0.3,
  }) async =>
      (voices: ['Laura'], voice: 'Laura');

  @override
  Future<bool> speak({
    required String text,
    required int requestId,
    String? voice,
    double? temperature,
  }) async {
    spokenTexts.add(text);
    onDone?.call(requestId: requestId, cancelled: false);
    return true;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}

  @override
  void setOnSpeakDone(SpeakDoneCallback? handler) {
    onDone = handler;
  }
}

Detection heard(int id, String sci, DateTime at, double c) =>
    Detection(id: id, model: 'm', sci: sci, common: sci, confidence: c, at: at);

void main() {
  final now = DateTime(2026, 11, 20, 21, 0);

  test('times read as the page writes them', () {
    expect(whenHeard(DateTime(2026, 11, 20, 7, 4), now: now), 'today at 07:04');
    expect(whenHeard(DateTime(2026, 3, 2, 18, 30), now: now), '2 March 2026, 18:30');
    expect(dayLabel(DateTime(2026, 11, 20)), '20 Nov');
    expect(inHundred(.873), '87 in 100');
    expect(inHundred(double.nan), '—');
    expect(inHundred(double.infinity), '—');
  });

  test('a summary gives its second and third sentences', () {
    const t = 'The Eurasian wren (Troglodytes troglodytes) is a very small bird. It is the only wren found '
        'in Eurasia. In Britain it is often just called the wren. It feeds on insects.';
    expect(blurbFrom(t), 'It is the only wren found in Eurasia. In Britain it is often just called the wren.');
    expect(blurbFrom('Only one sentence here.'), 'Only one sentence here.');
  });

  test('the facts of one species, newest first', () {
    final ds = [
      heard(1, 'Turdus merula', DateTime(2026, 11, 20, 7, 0), .6),
      heard(2, 'Erithacus rubecula', DateTime(2026, 11, 20, 7, 5), .9),
      heard(3, 'Turdus merula', DateTime(2026, 11, 20, 8, 15), .8),
    ];
    final ever = [heard(9, 'Turdus merula', DateTime(2026, 11, 1, 6, 0), .5), ...ds];
    final f = BirdFacts.of('Turdus merula', 'Blackbird', ds, ever, now: now);
    expect(f.count, 2);
    expect(f.latest.first.id, 3);
    expect(f.maxConfidence, .8);
    expect(f.avgConfidence, closeTo(.7, 1e-9));
    expect(f.daysKnown, 19);
    expect(f.hours[7], 1);
    expect(f.hours[8], 1);
    final trend = f.trend(today: now);
    expect(trend.length, 30);
    expect(trend.last.count, 2);
    expect(f.rows.first, ('Heard', '2 calls'));
    expect(f.rows.map((r) => r.$1), contains('Known at this station'));
  });

  test('LocalCard keys recordings by uuid and withoutDeleted refreshes facts and latest top 4', () async {
    final dets = [
      for (var i = 1; i <= 5; i++)
        Detection(
          id: 99, // identical local IDs across synced devices
          uuid: 'uuid-$i',
          model: 'm',
          sci: 'Erithacus rubecula',
          common: 'European Robin',
          confidence: 0.8 + i * 0.01,
          at: DateTime(2026, 11, 20, 8, i),
        ),
    ];
    final facts = BirdFacts.of('Erithacus rubecula', 'European Robin', dets, dets, now: now);
    final card = LocalCard(facts, clipOf: (_) => null, spectrogramOf: (_) => null);
    final initial = await card.recordings();
    expect(initial.map((r) => r.key).toList(), ['uuid-5', 'uuid-4', 'uuid-3', 'uuid-2']);

    final refreshed = facts.withoutDeleted({'uuid-5'});
    expect(refreshed.count, 4);
    final nextRecs = await LocalCard(refreshed, clipOf: (_) => null, spectrogramOf: (_) => null).recordings();
    expect(nextRecs.map((r) => r.key).toList(), ['uuid-4', 'uuid-3', 'uuid-2', 'uuid-1']);
  });

  testWidgets('BirdCard speaks common name, Latin name, description, and Details cells on tap', (tester) async {
    late Directory tmp;
    late PlateLibrary lib;
    late _SpySpeechDriver driver;
    late BirdSpeech speech;

    await tester.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('bird_card_speech_');
      final platesDir = Directory('${tmp.path}/plates');
      await platesDir.create(recursive: true);
      await File('${platesDir.path}/found.json').writeAsString(jsonEncode({'Strix aluco': <Object>[]}));
      await File('${platesDir.path}/wiki.json').writeAsString(jsonEncode({
        'Strix aluco': {
          't': DateTime.now().millisecondsSinceEpoch,
          'text': 'A stocky owl of broadleaf woods.',
          'url': 'https://en.wikipedia.org/wiki/Tawny_owl',
        },
      }));
      final bundleDir = Directory('${tmp.path}/${BirdSpeech.bundleDirName}');
      await bundleDir.create(recursive: true);
      await File('${bundleDir.path}/bundle.json').writeAsString('{}');
      await File('${bundleDir.path}/tokenizer.json').writeAsString('{}');
      await Directory('${bundleDir.path}/voices').create(recursive: true);
      await File('${bundleDir.path}/voices/Laura.safetensors').writeAsBytes([1, 2, 3, 4]);

      lib = await PlateLibrary.open(dataDir: tmp, cacheDir: tmp);
      await lib.blurb('Strix aluco');
      driver = _SpySpeechDriver();
      speech = BirdSpeech(
        tmp,
        driver: driver,
        loadAsset: (_) async => ByteData.sublistView(Uint8List.fromList([1, 2, 3, 4])),
      );
    });
    addTearDown(() async {
      speech.dispose();
      await tester.runAsync(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
    });

    await tester.pumpWidget(
      MaterialApp(
        home: BirdCard(
          lib: lib,
          style: PlateStyle.cutout,
          source: _TestCardSource(),
          art: null,
          speech: speech,
          onChosen: (_) {},
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    Future<void> tapAndWait(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    await tapAndWait(find.text('Tawny Owl'));
    await tapAndWait(find.text('Strix aluco'));
    await tapAndWait(find.text('A stocky owl of broadleaf woods.'));
    await tapAndWait(find.text('Strigidae'));

    expect(driver.spokenTexts, [
      'Tawny Owl',
      'Strix aluco',
      'A stocky owl of broadleaf woods.',
      'Family: Strigidae',
    ]);
  });
}
