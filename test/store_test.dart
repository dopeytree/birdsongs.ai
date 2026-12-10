import 'dart:convert';
import 'dart:io';

import 'package:birdsong_app/store/detection_store.dart';
import 'package:birdsong_app/ui/format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;

  setUp(() async => root = await Directory.systemTemp.createTemp('birdsong_store_'));
  tearDown(() async => root.delete(recursive: true));

  test('a session is one folder: session.json and detections.jsonl', () async {
    final store = await DetectionStore.open(root);
    final t0 = DateTime(2026, 11, 18, 22, 19);
    final ses = await store.startSession(
        at: t0, settings: {'confidenceThreshold': 0.65}, models: [{'id': 'bnl-v3-10k'}]);
    final d = await store.add(
        model: 'bnl-v3-10k',
        sci: 'Strix aluco',
        common: 'Tawny Owl',
        confidence: 0.91,
        at: t0.add(const Duration(minutes: 2)),
        windowSeconds: 3,
        scores: [(sci: 'Strix aluco', confidence: 0.91), (sci: 'Asio otus', confidence: 0.02)]);
    d.confidence = 0.95;
    await store.save(d);
    ses.weather = {'temperatureC': 8.2, 'symbol': 'lightrain'};
    await store.endSession(ses, at: t0.add(const Duration(minutes: 13)));

    final folders = await store.sessionsDir.list().where((e) => e is Directory).toList();
    expect(folders, hasLength(1));
    final dir = folders.single.path;
    final j = jsonDecode(await File('$dir/session.json').readAsString()) as Map<String, dynamic>;
    expect(j['schemaVersion'], sessionSchemaVersion);
    expect(j['uuid'], ses.uuid);
    expect(j['startTime'], t0.toUtc().toIso8601String());
    expect(j['stopReason'], 'manual');
    expect(j['summary'], {'detections': 1, 'species': 1});
    expect(j['settings'], {'confidenceThreshold': 0.65});

    final lines = await File('$dir/detections.jsonl').readAsLines();
    expect(lines, hasLength(1), reason: 'an update rewrites its line, never adds one');
    final line = jsonDecode(lines.single) as Map<String, dynamic>;
    expect(line['scientificName'], 'Strix aluco');
    expect(line['confidence'], 0.95);
    expect(line['scores'], hasLength(2));
    expect(line['windowSeconds'], 3);

    // Opened again, everything comes back.
    final again = await DetectionStore.open(root);
    expect(again.sessions.single.uuid, ses.uuid);
    expect(again.sessions.single.weather?['temperatureC'], 8.2);
    expect(again.all.single.confidence, 0.95);
    expect(again.all.single.scores.last.sci, 'Asio otus');
    expect(again.sessions.single.contains(again.all.single.at), isTrue);
  });

  test('a session that heard nothing for under a minute leaves no folder', () async {
    final store = await DetectionStore.open(root);
    final ses = await store.startSession(at: DateTime(2026, 11, 18, 7));
    await store.endSession(ses, at: DateTime(2026, 11, 18, 7, 0, 20));
    expect(store.sessions, isEmpty);
    expect(await store.sessionsDir.list().toList(), isEmpty);
  });

  test('the old single-file logs move into session folders, clips too', () async {
    final legacy = Directory('${root.path}/detections');
    await Directory('${legacy.path}/clips').create(recursive: true);
    final a = DateTime(2026, 11, 18, 6, 0);
    final b = DateTime(2026, 11, 18, 9, 0); // over 30 min later: its own session
    final old = [
      {'id': 4, 'model': 'm', 'sci': 'Turdus merula', 'common': 'Blackbird', 'confidence': 0.7, 'at': a.toIso8601String(), 'clip': true},
      {'id': 4, 'model': 'm', 'sci': 'Turdus merula', 'common': 'Blackbird', 'confidence': 0.9, 'at': a.toIso8601String(), 'clip': true},
      {'id': 5, 'model': 'm', 'sci': 'Erithacus rubecula', 'common': 'Robin', 'confidence': 0.8, 'at': b.toIso8601String(), 'clip': false},
    ];
    await File('${legacy.path}/detections.jsonl')
        .writeAsString(old.map((j) => '${jsonEncode(j)}\n').join());
    await File('${legacy.path}/clips/4.wav').writeAsBytes([1, 2, 3]);

    final store = await DetectionStore.open(root);
    expect(store.sessions, hasLength(2));
    expect(store.all, hasLength(2), reason: 'repeated lines for one detection become one');
    final blackbird = store.all.firstWhere((d) => d.sci == 'Turdus merula');
    expect(blackbird.confidence, 0.9);
    expect(blackbird.hasClip, isTrue);
    expect(await store.clipFile(blackbird.id).readAsBytes(), [1, 2, 3]);
    expect(await File('${legacy.path}/detections.jsonl.migrated').exists(), isTrue);
    expect(await File('${legacy.path}/detections.jsonl').exists(), isFalse);

    // And it happens once only.
    final again = await DetectionStore.open(root);
    expect(again.sessions, hasLength(2));
    expect(again.all, hasLength(2));
  });

  test('a migration stopped part way is not repeated', () async {
    final legacy = Directory('${root.path}/detections');
    await legacy.create(recursive: true);
    final line = jsonEncode({'id': 1, 'model': 'm', 'sci': 'Strix aluco', 'common': 'Tawny Owl',
        'confidence': 0.9, 'at': DateTime(2026, 11, 18, 22).toIso8601String(), 'clip': false});
    await File('${legacy.path}/detections.jsonl').writeAsString('$line\n');
    await DetectionStore.open(root);
    // As if the app was killed before the old log was renamed.
    await File('${legacy.path}/detections.jsonl.migrated').rename('${legacy.path}/detections.jsonl');
    final again = await DetectionStore.open(root);
    expect(again.sessions, hasLength(1));
    expect(again.all, hasLength(1));
  });

  test('a session cut off by a quit is closed at its last call, or dropped if empty', () async {
    final store = await DetectionStore.open(root);
    final heard = await store.startSession(at: DateTime(2026, 11, 19, 6));
    await store.add(model: 'm', sci: 'Turdus merula', common: 'Blackbird', confidence: 0.8,
        at: DateTime(2026, 11, 19, 6, 5));
    await store.flush();
    // The app stops; a second session had just begun and heard nothing.
    final empty = Session(id: 99, start: DateTime(2026, 11, 19, 7));
    await Directory('${store.sessionsDir.path}/${empty.folderName}').create();
    await File('${store.sessionsDir.path}/${empty.folderName}/session.json')
        .writeAsString(jsonEncode(empty.toJson(const [])));
    final again = await DetectionStore.open(root);
    expect(again.sessions, hasLength(1));
    expect(again.sessions.single.uuid, heard.uuid);
    expect(again.sessions.single.stopReason, 'interrupted');
    expect(again.sessions.single.end, DateTime(2026, 11, 19, 6, 5));
  });

  test('weather reads as a few words', () {
    expect(weatherWords({'temperatureC': 8.4, 'symbol': 'lightrainshowers_day'}),
        '8°C, light rain showers');
    expect(weatherWords({'temperatureC': -1.6, 'symbol': 'clearsky_night'}), '-2°C, clear');
    expect(weatherWords(null), '');
  });

  test('the trail and where each bird was heard come back after a restart', () async {
    final store = await DetectionStore.open(root);
    final t0 = DateTime(2026, 11, 20, 7, 10);
    final ses = await store.startSession(at: t0);
    store.addTrackPoint(ses, TrackPoint(at: t0, lat: 51.1268, lon: -2.7405, accuracy: 8));
    store.addTrackPoint(
        ses, TrackPoint(at: t0.add(const Duration(seconds: 30)), lat: 51.1290, lon: -2.7392));
    await store.add(
        model: 'm',
        sci: 'Erithacus rubecula',
        common: 'Robin',
        confidence: 0.94,
        at: t0.add(const Duration(minutes: 2)),
        lat: 51.1280,
        lon: -2.7398);
    await store.endSession(ses, at: t0.add(const Duration(minutes: 10)));

    final dir = store.dirOf(ses).path;
    final track = await File('$dir/track.jsonl').readAsLines();
    expect(track, hasLength(2));
    expect(jsonDecode(track.first), containsPair('accuracy', 8.0));
    final line = jsonDecode((await File('$dir/detections.jsonl').readAsLines()).single) as Map;
    expect(line['latitude'], 51.1280);
    expect(line['longitude'], -2.7398);

    final again = await DetectionStore.open(root);
    expect(again.sessions.single.track.map((p) => p.lat), [51.1268, 51.1290]);
    expect(again.all.single.hasPlace, isTrue);
  });

  test('sessions split at the species limit make one walk on the map', () async {
    final store = await DetectionStore.open(root);
    final t0 = DateTime(2026, 11, 20, 7, 0);
    final a = await store.startSession(at: t0);
    await store.add(model: 'm', sci: 'A a', common: 'A', confidence: 0.9, at: t0.add(const Duration(minutes: 5)), lat: 51.0, lon: -2.0);
    final split = t0.add(const Duration(minutes: 30));
    await store.endSession(a, at: split.subtract(const Duration(milliseconds: 1)), reason: 'speciesLimit');
    final b = await store.startSession(at: split);
    store.addTrackPoint(b, TrackPoint(at: split, lat: 51.01, lon: -2.01));
    await store.add(model: 'm', sci: 'B b', common: 'B', confidence: 0.8, at: split.add(const Duration(minutes: 1)));
    await store.endSession(b, at: split.add(const Duration(minutes: 20)));
    // A separate outing later the same day.
    final c = await store.startSession(at: t0.add(const Duration(hours: 3)));
    await store.add(model: 'm', sci: 'C c', common: 'C', confidence: 0.8, at: c.start.add(const Duration(minutes: 1)));
    await store.endSession(c, at: c.start.add(const Duration(minutes: 20)));

    expect(store.walkOf(a), [a, b]);
    expect(store.walkOf(b), [a, b]);
    expect(store.walkOf(c), [c]);
  });

  test('forPlate falls back to session detections when session used other models', () async {
    final store = await DetectionStore.open(root);
    final t0 = DateTime(2026, 12, 3, 19, 23);
    // Walk recorded on another device (Mac) with UK models only.
    final remoteSes = await store.startSession(
      at: t0,
      models: const [{'id': 'plus-v3-uk'}, {'id': 'v3-preview-uk'}],
    );
    await store.add(
      model: 'plus-v3-uk',
      sci: 'Tyto alba',
      common: 'Western Barn Owl',
      confidence: 0.92,
      at: t0.add(const Duration(seconds: 30)),
      session: remoteSes,
    );
    await store.add(
      model: 'v3-preview-uk',
      sci: 'Tyto alba',
      common: 'Western Barn Owl',
      confidence: 0.90,
      at: t0.add(const Duration(seconds: 35)),
      session: remoteSes,
    );
    await store.endSession(remoteSes, at: t0.add(const Duration(seconds: 49)));

    // Walk where bnl-v3-10k DID run alongside plus-v3-uk, but only plus-v3-uk detected a bird.
    final t1 = DateTime(2026, 12, 3, 20, 0);
    final mixedSes = await store.startSession(
      at: t1,
      models: const [{'id': 'bnl-v3-10k'}, {'id': 'plus-v3-uk'}],
    );
    await store.add(
      model: 'plus-v3-uk',
      sci: 'Strix aluco',
      common: 'Tawny Owl',
      confidence: 0.88,
      at: t1.add(const Duration(seconds: 10)),
      session: mixedSes,
    );
    await store.endSession(mixedSes, at: t1.add(const Duration(seconds: 30)));

    // Remote session with a manual sighting still keeps other model detections visible when
    // the active plateModel was not used in that session.
    await store.add(
      model: 'manual',
      sci: 'Pica pica',
      common: 'Eurasian Magpie',
      confidence: 1.0,
      at: t0.add(const Duration(seconds: 40)),
      source: 'manual',
      session: remoteSes,
    );

    // Current device's plateModel is bnl-v3-10k: remoteSes falls back to its own detections;
    // mixedSes strictly filters to bnl-v3-10k (returning empty).
    expect(store.forPlate('bnl-v3-10k', session: remoteSes).length, 3);
    expect(store.forPlate('bnl-v3-10k', session: mixedSes), isEmpty);
    expect(store.forPlate('bnl-v3-10k').map((d) => d.sci).toList(), ['Tyto alba', 'Tyto alba', 'Pica pica']);
    expect(store.forPlate('all', session: remoteSes).length, 3);
    expect(store.forPlate('all', session: mixedSes).length, 1);
  });

  test('deleteSpeciesFromSession removes only that species from the target session', () async {
    final store = await DetectionStore.open(root);
    final ses1 = await store.startSession(at: DateTime(2026, 12, 5, 8, 0));
    await store.add(
      model: 'm',
      sci: 'Turdus merula',
      common: 'Blackbird',
      confidence: 0.9,
      at: DateTime(2026, 12, 5, 8, 5),
      session: ses1,
    );
    await store.add(
      model: 'm',
      sci: 'Turdus merula',
      common: 'Blackbird',
      confidence: 0.88,
      at: DateTime(2026, 12, 5, 8, 6),
      session: ses1,
    );
    await store.add(
      model: 'm',
      sci: 'Erithacus rubecula',
      common: 'Robin',
      confidence: 0.92,
      at: DateTime(2026, 12, 5, 8, 10),
      session: ses1,
    );
    await store.endSession(ses1, at: DateTime(2026, 12, 5, 8, 20));

    final ses2 = await store.startSession(at: DateTime(2026, 12, 6, 8, 0));
    await store.add(
      model: 'm',
      sci: 'Turdus merula',
      common: 'Blackbird',
      confidence: 0.91,
      at: DateTime(2026, 12, 6, 8, 2),
      session: ses2,
    );
    await store.endSession(ses2, at: DateTime(2026, 12, 6, 8, 10));

    final removed = await store.deleteSpeciesFromSession(ses1, 'Turdus merula');
    expect(removed, 2);
    expect(store.inSession(ses1).map((d) => d.sci), ['Erithacus rubecula']);
    expect(store.inSession(ses2).map((d) => d.sci), ['Turdus merula']);
  });
}
