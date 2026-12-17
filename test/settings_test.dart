import 'dart:convert';
import 'dart:io';

import 'package:birdsong_app/engine/labels.dart';
import 'package:birdsong_app/settings.dart';
import 'package:birdsong_app/ui/plate_buttons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';

void main() {
  late Directory root;

  setUp(() async => root = await Directory.systemTemp.createTemp('birdsong_settings_'));
  tearDown(() async => root.delete(recursive: true));

  Future<Settings> loadWith(Map<String, dynamic> j) async {
    await File('${root.path}/settings.json').writeAsString(jsonEncode(j));
    return Settings.load(root);
  }

  test('the plate modes run a to c', () {
    expect([for (var i = 1; i <= plateModes.length; i++) plateLetter(i)].join(), 'abc');
    expect(plateModes.map((m) => m.key).toList(),
        ['time', 'spotlight', 'equal']);
  });

  test('a mode is kept by its key (and old latest/top map to spotlight)', () async {
    final s = await loadWith({'plateView': 'top'});
    expect(plateModes[s.plateMode - 1].key, 'spotlight');
    expect(s.toJson()['plateView'], 'spotlight');
  });

  test('a number saved in the first order finds the same mode', () async {
    // 2 was recent ramblings; it is a now.
    expect(plateLetter((await loadWith({'plateMode': 2})).plateMode), 'a');
    // 6 was latest; maps to spotlight (b).
    expect(plateLetter((await loadWith({'plateMode': 6})).plateMode), 'b');
    // 3 was equal (no pecking order); it is c now.
    expect(plateLetter((await loadWith({'plateMode': 3})).plateMode), 'c');
  });

  test('an old single station becomes the first saved station', () async {
    final s = await loadWith({'mode': 'station', 'birdnetUrl': 'https://birdnet.example.net'});
    expect(s.stations.length, 1);
    expect(s.station!.name, 'BirdNET-Go');
    expect(s.birdnetBase, 'https://birdnet.example.net');
    expect(s.stationDigits, '');
    // a BirdWeather number set as well was the one in use, and still is
    final both = await loadWith({'birdnetUrl': 'http://10.0.0.2:8080', 'birdweatherStation': '1234'});
    expect(both.stations.length, 2);
    expect(both.stationDigits, '1234');
    expect(both.birdnetUrl, '');
  });

  test('the station button goes to the last station, then steps between stations', () async {
    final s = await loadWith({'mode': 'listen'});
    s.putStation(Station.fromInput('Garden', 'http://192.168.1.50:8080'));
    s.putStation(Station.fromInput('Allotment', 'https://app.birdweather.com/stations/1234'));
    s.update((x) => x.mode = AppMode.listen);
    s.nextStation();
    expect(s.mode, AppMode.station);
    expect(s.station!.name, 'Allotment');   // the one last shown
    s.nextStation();
    expect(s.station!.name, 'Garden');
    s.nextStation();
    expect(s.station!.name, 'Allotment');
    // and it is all saved
    await s.saved;
    final again = await Settings.load(root);
    expect(again.stations.map((x) => x.name), ['Garden', 'Allotment']);
    expect(again.station!.name, 'Allotment');
  });

  test('a station is read from a number, a BirdWeather page or an address', () {
    expect(Station.fromInput('', '1234').kind, 'BirdWeather 1234');
    expect(Station.fromInput('', '#1234').kind, 'BirdWeather 1234');
    expect(Station.fromInput('', '# 1234').birdweather, '1234');
    expect(Station.fromInput('', 'https://app.birdweather.com/stations/987').birdweather, '987');
    expect(Station.fromInput('', 'https://app.birdweather.com/stations/#987').birdweather, '987');
    final b = Station.fromInput('', 'http://192.168.1.50:8080');
    expect(b.kind, 'BirdNET-Go');
    expect(b.name, 'BirdNET-Go');
    expect(Station.fromInput('Garden', '1234').name, 'Garden');
  });

  test('sonograph mode defaults to unfiltered, migrates legacy keys, and persists', () async {
    final d = await loadWith({});
    expect(d.songScribbleMode, 'scope_unfiltered');
    expect((await loadWith({'songScribble': false})).songScribbleMode, 'off');
    expect((await loadWith({'songScribbleMode': 'off'})).songScribbleMode, 'off');
    expect((await loadWith({'soundScopeMode': 'scope'})).songScribbleMode, 'scope_unfiltered');
    expect((await loadWith({'sonographMode': 'scope_sharp'})).songScribbleMode, 'scope_unfiltered');
    final w = await loadWith({'sonographMode': 'wave'});
    expect(w.songScribbleMode, 'wave');
    expect(w.songScribble, isTrue);
    expect(w.toJson()['sonographMode'], 'wave');
  });

  test('ignored species defaults filter non-bird sounds and persist custom entries', () async {
    final s = await loadWith({});
    expect(s.isIgnoredSpecies('Human vocal'), isTrue);
    expect(s.isIgnoredSpecies('Humans'), isTrue);
    expect(s.isIgnoredSpecies('Domestic Dog'), isTrue);
    expect(s.isIgnoredSpecies('Engine'), isTrue);
    expect(s.isIgnoredSpecies('Domestic sounds'), isTrue);
    expect(s.isIgnoredSpecies('Home sounds'), isTrue);
    expect(s.isIgnoredSpecies('Harbor Seal'), isTrue);
    expect(s.isIgnoredSpecies('Domestic Cat', 'Felis catus'), isTrue);
    expect(s.isIgnoredSpecies('European Robin', 'Erithacus rubecula'), isFalse);
    final custom = await loadWith({'defaults': 3, 'ignoredSpecies': ['Gull'], 'animalsOnly': false});
    expect(custom.animalsOnly, isTrue);
    expect(custom.isIgnoredSpecies('Herring Gull'), isTrue);
    expect(custom.isIgnoredSpecies('Human vocal'), isFalse);
    // Non-animal sound classes with a scientific label are always filtered out
    // regardless of custom ignoredSpecies or stored animalsOnly: false.
    expect(custom.isIgnoredSpecies('Music', 'Music'), isTrue);
    expect(custom.isIgnoredSpecies('Siren', 'Siren'), isTrue);
    expect(custom.isIgnoredSpecies('Motor vehicle', 'Motor vehicle'), isTrue);
    expect(custom.isIgnoredSpecies('Human', 'Homo sapiens'), isTrue);
    expect(custom.isIgnoredSpecies('European Robin', 'Erithacus rubecula'), isFalse);
    expect(custom.toJson()['ignoredSpecies'], ['Gull']);
    expect(custom.nativeAllNameTickets, isFalse);
    expect((await loadWith({'nativeAllNameTickets': true})).toJson()['nativeAllNameTickets'], isTrue);

    // Migrating v2 settings adds Domestic Cat automatically.
    final migrated = await loadWith({'defaults': 2, 'ignoredSpecies': ['Human']});
    expect(migrated.isIgnoredSpecies('Domestic Cat', 'Felis catus'), isTrue);
    expect(migrated.toJson()['defaults'], 3);
  });

  test('taxonomic class ignore toggles filter mammals, amphibians, and insects via CSV & fallback', () async {
    final parsed = parseLabels(
      'sci_name,com_name,class\n'
      'Myotis daubentonii,Daubenton Bat,Mammalia\n'
      'Erithacus rubecula,European Robin,Aves\n',
    );
    expect(parsed.first.taxonClass, 'mammalia');
    expect(taxonClassOf('Myotis daubentonii'), 'mammalia');
    expect(taxonClassOf('Erithacus rubecula'), 'aves');

    final s = await loadWith({});
    expect(s.isIgnoredSpecies('Common Pipistrelle', 'Pipistrellus pipistrellus'), isFalse);
    expect(s.isIgnoredSpecies('Common Frog', 'Rana temporaria'), isFalse);
    expect(s.isIgnoredSpecies('Field Cricket', 'Gryllus campestris'), isFalse);

    s.update((x) {
      x.ignoreMammals = true;
      x.ignoreAmphibians = true;
      x.ignoreInsects = true;
    });
    expect(s.isIgnoredSpecies('Common Pipistrelle', 'Pipistrellus pipistrellus'), isTrue);
    expect(s.isIgnoredSpecies('Daubenton Bat', 'Myotis daubentonii'), isTrue);
    expect(s.isIgnoredSpecies('Common Frog', 'Rana temporaria'), isTrue);
    expect(s.isIgnoredSpecies('Field Cricket', 'Gryllus campestris'), isTrue);
    expect(s.isIgnoredSpecies('European Robin', 'Erithacus rubecula'), isFalse);

    final json = s.toJson();
    expect((json['ignoreMammals'], json['ignoreAmphibians'], json['ignoreInsects']), (true, true, true));
    final syncJson = s.toSyncJson();
    expect((syncJson['ignoreMammals'], syncJson['ignoreAmphibians'], syncJson['ignoreInsects']), (true, true, true));

    final target = await loadWith({
      'syncUpdatedAt': 10,
      'ignoreMammals': false,
      'ignoreAmphibians': false,
      'ignoreInsects': false,
    });
    syncJson['updatedAt'] = s.syncUpdatedAt + 100;
    expect(target.mergeFromSyncJson(syncJson), isTrue);
    expect((target.ignoreMammals, target.ignoreAmphibians, target.ignoreInsects), (true, true, true));
  });

  test('removing the station on show moves to the next, or back here', () async {
    final s = await loadWith({});
    s.putStation(Station.fromInput('A', '1'));
    s.putStation(Station.fromInput('B', '2'));
    s.removeStation(s.station!.id);
    expect(s.station!.name, 'A');
    s.removeStation(s.station!.id);
    expect(s.mode, AppMode.listen);
    expect(s.stations, isEmpty);
  });

  test('heading title and date switches default on and persist', () async {
    final defaults = await loadWith({});
    expect((defaults.nativeShowTitle, defaults.nativeShowDate), (true, true));
    final s = await loadWith({'nativeShowTitle': false});
    expect((s.nativeShowTitle, s.nativeShowDate), (false, true));
    expect(s.toJson()['nativeShowTitle'], isFalse);
  });

  test('the Flutter plate marks the latest below and fits one screen, unless told otherwise', () async {
    final s = await loadWith({});
    expect(s.nativeMarkAt, 'below');
    expect(s.nativeFit, isTrue);
    expect(s.nativeIndexFolded, isTrue);
    // a first run opens on recent ramblings
    expect(plateModes[s.plateMode - 1].key, 'time');
    expect(s.nativeTotals, isFalse);
    expect((await loadWith({'nativeTotals': true})).toJson()['nativeTotals'], isTrue);
    expect((await loadWith({'nativeIndexFolded': false})).toJson()['nativeIndexFolded'], isFalse);
    final t = await loadWith({'nativeMarkAt': 'fade', 'nativeFit': false});
    expect(t.toJson()['nativeMarkAt'], 'fade');
    expect(t.toJson()['nativeFit'], isFalse);
    // a value this version does not know falls back
    expect((await loadWith({'nativeMarkAt': 'sideways'})).nativeMarkAt, 'below');
  });

  test("a station's past days: as answered, else yes on a computer", () async {
    final s = await loadWith({
      'stations': [
        {'id': 'a', 'name': 'Garden', 'birdnetUrl': 'http://garden.local'},
        {'id': 'b', 'name': 'Wood', 'birdweather': '1234'},
      ],
      'stationKeepPast': {'a': false},
    });
    expect(s.keepPastOf(s.stations[0]), isFalse);
    // the tests run on a computer, which doesn't ask
    expect(s.keepPastOf(s.stations[1]), isTrue);
    expect(s.toJson()['stationKeepPast'], {'a': false});
  });

  test('codexServerUrl normalizes, persists, and syncs via iCloud JSON', () async {
    final s = await loadWith({'codexServerUrl': ' 192.168.1.50:8090/ '});
    expect(s.codexServerUrl, '192.168.1.50:8090/');
    expect(s.codexServerBase, 'http://192.168.1.50:8090');
    expect(s.toJson()['codexServerUrl'], '192.168.1.50:8090/');
    expect(s.toSyncJson()['codexServerUrl'], '192.168.1.50:8090/');

    final other = await loadWith({});
    expect(other.codexServerBase, '');
    final merged = other.mergeFromSyncJson({
      'updatedAt': DateTime.now().millisecondsSinceEpoch + 1000,
      'codexServerUrl': 'https://codex.local:8090///',
    });
    expect(merged, isTrue);
    expect(other.codexServerBase, 'https://codex.local:8090');
  });

  test('verticalSourcePill defaults true, persists, and syncs via iCloud JSON', () async {
    final defaults = await loadWith({});
    expect(defaults.verticalSourcePill, isTrue);
    expect(defaults.notifyAllSpecies, isFalse);
    expect(defaults.menuLatestBirdSource, 'blend');
    expect(defaults.humanVoicePrivacy, isTrue);

    final disabled = await loadWith({
      'verticalSourcePill': false,
      'notifyAllSpecies': true,
      'menuLatestBirdSource': 'remote',
      'humanVoicePrivacy': false,
    });
    expect(disabled.verticalSourcePill, isFalse);
    expect(disabled.notifyAllSpecies, isTrue);
    expect(disabled.menuLatestBirdSource, 'remote');
    expect(disabled.humanVoicePrivacy, isFalse);
    expect(disabled.toJson()['verticalSourcePill'], isFalse);
    expect(disabled.toJson()['notifyAllSpecies'], isTrue);
    expect(disabled.toJson()['menuLatestBirdSource'], 'remote');
    expect(disabled.toJson()['humanVoicePrivacy'], isFalse);
    expect(disabled.toSyncJson()['verticalSourcePill'], isFalse);
    expect(disabled.toSyncJson()['menuLatestBirdSource'], 'remote');
    expect(disabled.toSyncJson()['humanVoicePrivacy'], isFalse);
    expect(disabled.toSyncJson().containsKey('notifyAllSpecies'), isFalse);

    final merged = defaults.mergeFromSyncJson({
      'updatedAt': DateTime.now().millisecondsSinceEpoch + 1000,
      'verticalSourcePill': false,
    });
    expect(merged, isTrue);
    expect(defaults.verticalSourcePill, isFalse);
  });

  testWidgets('SourcePill(vertical: true) stacks upright sensors above mic and handles taps', (tester) async {
    var listened = 0;
    var remoted = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SourcePill(
              vertical: true,
              listen: true,
              stationName: 'Garden',
              onListen: () => listened++,
              onRemote: () => remoted++,
            ),
          ),
        ),
      ),
    );

    final sensorsFinder = find.byIcon(Symbols.sensors);
    final micFinder = find.byIcon(Symbols.mic);
    expect(sensorsFinder, findsOneWidget);
    expect(micFinder, findsOneWidget);
    expect(tester.getTopLeft(sensorsFinder).dy, lessThan(tester.getTopLeft(micFinder).dy));

    await tester.tap(sensorsFinder);
    expect(remoted, 1);
    await tester.tap(micFinder);
    expect(listened, 1);
  });

  test('Station filter preferences persist and sync via iCloud JSON while omitting defaults', () async {
    final s = await loadWith({});
    final def = Station.fromInput('Garden', 'http://192.168.1.50:8080');
    expect(def.dedupSources, isTrue);
    expect(def.dedupWindowSeconds, 12);
    expect(def.weightingMode, 'activeMinutes');
    expect(def.manualBatCap, 50);
    expect(def.toJson().containsKey('dedupSources'), isFalse);

    final custom = def.copyWith(
      dedupSources: false,
      dedupWindowSeconds: 15,
      weightingMode: 'manualCap',
      manualBatCap: 75,
    );
    s.putStation(custom);
    await s.saved;

    final reloaded = await Settings.load(root);
    expect(reloaded.station!.dedupSources, isFalse);
    expect(reloaded.station!.dedupWindowSeconds, 15);
    expect(reloaded.station!.weightingMode, 'manualCap');
    expect(reloaded.station!.manualBatCap, 75);
    expect((reloaded.toSyncJson()['stations'] as List).first['manualBatCap'], 75);
  });

  test('verifierName persists and syncs via iCloud JSON', () async {
    final s = await loadWith({});
    s.update((x) => x.verifierName = 'Ed Stone');
    await s.saved;

    final reloaded = await Settings.load(root);
    expect(reloaded.verifierName, 'Ed Stone');
    expect(reloaded.toSyncJson()['verifierName'], 'Ed Stone');

    final peer = await loadWith({});
    final changed = peer.mergeFromSyncJson({
      'updatedAt': DateTime.now().millisecondsSinceEpoch + 1000,
      'verifierName': 'E.S.',
    });
    expect(changed, isTrue);
    expect(peer.verifierName, 'E.S.');
  });

  test('equalSort accepts visits and persists/syncs it', () async {
    final s = await loadWith({});
    s.update((x) {
      x.equalSort = 'visits';
      x.equalSortAsc = false;
    });
    await s.saved;

    final reloaded = await Settings.load(root);
    expect(reloaded.equalSort, 'visits');
    expect(reloaded.equalSortAsc, isFalse);

    final peer = await loadWith({});
    final changed = peer.mergeFromSyncJson({
      'updatedAt': DateTime.now().millisecondsSinceEpoch + 2000,
      'equalSort': 'visits',
      'equalSortAsc': false,
    });
    expect(changed, isTrue);
    expect(peer.equalSort, 'visits');
  });

  test('starredSpecies toggles, persists to disk, and syncs via iCloud JSON', () async {
    final s = await loadWith({});
    expect(s.isStarred('Erithacus rubecula'), isFalse);

    s.toggleStarred('Erithacus rubecula');
    s.toggleStarred('Tyto alba');
    expect(s.isStarred('Erithacus rubecula'), isTrue);
    expect(s.isStarred('Tyto alba'), isTrue);
    await s.saved;

    final reloaded = await Settings.load(root);
    expect(reloaded.isStarred('Erithacus rubecula'), isTrue);
    expect(reloaded.isStarred('Tyto alba'), isTrue);
    expect(reloaded.toJson()['starredSpecies'], ['Erithacus rubecula', 'Tyto alba']);

    reloaded.toggleStarred('Erithacus rubecula');
    expect(reloaded.isStarred('Erithacus rubecula'), isFalse);
    await reloaded.saved;

    final peerRoot = Directory('${root.path}/peer')..createSync();
    await File('${peerRoot.path}/settings.json').writeAsString('{}');
    final peer = await Settings.load(peerRoot);
    final changed = peer.mergeFromSyncJson({
      'updatedAt': DateTime.now().millisecondsSinceEpoch + 3000,
      'starredSpecies': ['Tyto alba', 'Falco peregrinus'],
    });
    expect(changed, isTrue);
    expect(peer.starredSpecies, {'Tyto alba', 'Falco peregrinus'});
  });

  test('nativeAnimatedPlates defaults to all, persists, syncs, and rejects invalid values', () async {
    final d = await loadWith({});
    expect(d.nativeAnimatedPlates, 'all');

    d.update((x) => x.nativeAnimatedPlates = 'center');
    await d.saved;

    final reloaded = await Settings.load(root);
    expect(reloaded.nativeAnimatedPlates, 'center');
    expect(reloaded.toJson()['nativeAnimatedPlates'], 'center');
    expect(reloaded.toSyncJson()['nativeAnimatedPlates'], 'center');

    final invalid = await loadWith({'nativeAnimatedPlates': 'bogus'});
    expect(invalid.nativeAnimatedPlates, 'all');

    final peerRoot = Directory('${root.path}/peer_anim')..createSync();
    await File('${peerRoot.path}/settings.json').writeAsString('{}');
    final peer = await Settings.load(peerRoot);
    final changed = peer.mergeFromSyncJson({
      'updatedAt': DateTime.now().millisecondsSinceEpoch + 4000,
      'nativeAnimatedPlates': 'off',
    });
    expect(changed, isTrue);
    expect(peer.nativeAnimatedPlates, 'off');
  });

  test('nativeCollageScale defaults to 0.30, persists, syncs, and clamps bounds', () async {
    final d = await loadWith({});
    expect(d.nativeCollageScale, 0.30);

    d.update((x) => x.nativeCollageScale = 0.45);
    await d.saved;

    final reloaded = await Settings.load(root);
    expect(reloaded.nativeCollageScale, 0.45);
    expect(reloaded.toJson()['nativeCollageScale'], 0.45);
    expect(reloaded.toSyncJson()['nativeCollageScale'], 0.45);

    expect((await loadWith({'nativeCollageScale': -0.2})).nativeCollageScale, 0.0);
    expect((await loadWith({'nativeCollageScale': 1.5})).nativeCollageScale, 0.60);

    final peerRoot = Directory('${root.path}/peer_scale')..createSync();
    await File('${peerRoot.path}/settings.json').writeAsString('{}');
    final peer = await Settings.load(peerRoot);
    final changed = peer.mergeFromSyncJson({
      'updatedAt': DateTime.now().millisecondsSinceEpoch + 5000,
      'nativeCollageScale': 0.25,
    });
    expect(changed, isTrue);
    expect(peer.nativeCollageScale, 0.25);
  });
}
