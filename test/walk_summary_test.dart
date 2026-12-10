import 'dart:io';

import 'package:birdsong_app/engine/weather.dart';
import 'package:birdsong_app/native/station_archive.dart';
import 'package:birdsong_app/native/station_feed.dart';
import 'package:birdsong_app/native/station_filter.dart';
import 'package:birdsong_app/native/walk_summary_sheet.dart';
import 'package:birdsong_app/settings.dart';
import 'package:birdsong_app/store/detection_store.dart';
import 'package:birdsong_app/store/journal_store.dart';
import 'package:birdsong_app/ui/paper_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('birdsong_summary_'));
  tearDown(() async => dir.delete(recursive: true));

  test('trackDistanceKm calculates Haversine trail length and ignores GPS jumps', () {
    final t = DateTime(2026, 12, 7, 7, 0);
    final track = [
      TrackPoint(at: t, lat: 51.1400, lon: -2.8100, accuracy: 8),
      TrackPoint(at: t.add(const Duration(minutes: 2)), lat: 51.1415, lon: -2.8100, accuracy: 8),
      TrackPoint(at: t.add(const Duration(minutes: 4)), lat: 51.1430, lon: -2.8100, accuracy: 8),
      // Wild 5 km GPS glitch should be discarded
      TrackPoint(at: t.add(const Duration(minutes: 5)), lat: 51.1900, lon: -2.8100, accuracy: 8),
    ];
    final km = trackDistanceKm(track);
    expect(km, isNotNull);
    expect(km!, closeTo(0.33, 0.05));
  });

  test('FieldNoteSummary.fromLocalSession aggregates lifers, BoCC5 highlights, Active Minutes, and plain text', () async {
    final start = DateTime(2026, 12, 7, 6, 30);
    final end = DateTime(2026, 12, 7, 7, 30);
    final session = Session(
      id: 1,
      uuid: 'ses-1',
      start: start,
      end: end,
      lat: 51.140,
      lon: -2.810,
      placeName: 'Ashcott',
      placeArea: 'RSPB Ham Wall',
      weather: {'temperatureC': 6, 'symbol': 'partlycloudy_day'},
    )..track.addAll([
        TrackPoint(at: start, lat: 51.1400, lon: -2.8100),
        TrackPoint(at: start.add(const Duration(minutes: 20)), lat: 51.1425, lon: -2.8100),
      ]);

    final dets = [
      Detection(id: 1, sessionUuid: session.uuid, model: 'm', sci: 'Apus apus', common: 'Common Swift', confidence: 0.9, at: start.add(const Duration(minutes: 2)), endAt: start.add(const Duration(minutes: 5))),
      Detection(id: 2, sessionUuid: session.uuid, model: 'm', sci: 'Turdus philomelos', common: 'Song Thrush', confidence: 0.85, at: start.add(const Duration(minutes: 10))),
      Detection(id: 3, sessionUuid: session.uuid, model: 'm', sci: 'Erithacus rubecula', common: 'European Robin', confidence: 0.95, at: start.add(const Duration(minutes: 20))),
      Detection(id: 4, sessionUuid: session.uuid, model: 'm', sci: 'Erithacus rubecula', common: 'European Robin', confidence: 0.92, at: start.add(const Duration(minutes: 20, seconds: 20))),
    ];

    final settings = await Settings.load(dir);
    final journal = await JournalStore.open(dir);
    for (final d in dets) {
      journal.recordLiveDetection(d, settings: settings);
    }
    await journal.saved;

    final summary = FieldNoteSummary.fromLocalSession(
      session: session,
      detections: dets,
      journal: journal,
      sessionNumber: 4,
    );

    expect(summary.subtitle, 'Ashcott – RSPB Ham Wall');
    expect(summary.isRemote, isFalse);
    expect(summary.sourceTag, '4');
    expect(summary.speciesCount, 3);
    expect(summary.totalVisits, 3);
    expect(summary.totalCalls, 4);
    expect(summary.speciesPerHour, closeTo(3.0, 0.05));
    expect(summary.totalActiveMinutes, 6); // mins 2,3,4,5 + 10 + 20
    expect(summary.newLifers.map((e) => e.sci), containsAll(['Apus apus', 'Turdus philomelos', 'Erithacus rubecula']));
    expect(summary.redListSpecies.map((e) => e.sci), ['Apus apus']);
    expect(summary.amberListSpecies.map((e) => e.sci), ['Turdus philomelos']);
    expect(summary.topSpecies.first.sci, 'Apus apus');
    expect(summary.dawnOnsetLabel, 'First birdsong at 06:32');

    final text = summary.toPlainText();
    expect(text, contains('Ashcott – RSPB Ham Wall'));
    expect(text, contains('BoCC5 Red (Common Swift)'));
    expect(text, contains('New lifetime species:'));
  });

  test('FieldNoteSummary.fromStationDay computes deduplicated events, raw hits, and dawn onset', () {
    final station = Station(id: 'st1', name: 'Garden', birdnetUrl: 'http://garden.local:8080');
    final calls = [
      StationCall(id: 1, at: DateTime(2026, 12, 7, 2, 10), sci: 'Pipistrellus pipistrellus', common: 'Common Pipistrelle', confidence: 0.85, modelType: 'bat'),
      StationCall(id: 2, at: DateTime(2026, 12, 7, 7, 18), sci: 'Turdus philomelos', common: 'Song Thrush', confidence: 0.9, sourceId: 'mic1'),
      StationCall(id: 3, at: DateTime(2026, 12, 7, 7, 18, 2), sci: 'Turdus philomelos', common: 'Song Thrush', confidence: 0.94, sourceId: 'mic2'),
      StationCall(id: 4, at: DateTime(2026, 12, 7, 8, 5), sci: 'Chloris chloris', common: 'European Greenfinch', confidence: 0.88, sourceId: 'mic1'),
    ];
    final species = speciesOfCalls(calls, filter: const StationFilterConfig());
    final summary = FieldNoteSummary.fromStationDay(
      station: station,
      dateLabel: 'Mon 7 Dec',
      species: species,
      calls: calls,
      stationPlace: (51.140, -2.810),
      placeName: 'Glastonbury',
      placeArea: 'Stockhill',
      isSingleDay: true,
    );

    expect(summary.isRemote, isTrue);
    expect(summary.sourceTag, 'Garden');
    expect(summary.speciesCount, 3);
    expect(summary.totalVisits, 3);
    expect(summary.whereText, 'Glastonbury – Stockhill · 51.140° N, 2.810° W');
    expect(summary.totalCalls, 3);
    expect(summary.rawCalls, 4);
    expect(summary.totalActiveMinutes, 3);
    expect(summary.hoursHeard, 3);
    expect(summary.dawnOnsetLabel, 'First birdsong at 07:18'); // ignores 02:10 bat
    expect(summary.redListSpecies.map((e) => e.sci), ['Chloris chloris']);
    expect(summary.amberListSpecies.map((e) => e.sci), ['Turdus philomelos']);
  });

  test('wmoWeatherSymbol and parseOpenMeteoHourly map historical hourly snapshots cleanly', () {
    expect(wmoWeatherSymbol(0, isDay: true), 'clearsky_day');
    expect(wmoWeatherSymbol(0, isDay: false), 'clearsky_night');
    expect(wmoWeatherSymbol(2, isDay: false), 'partlycloudy_night');
    expect(wmoWeatherSymbol(61, isDay: true), 'lightrain');
    expect(wmoWeatherSymbol(95, isDay: true), 'heavyrainshowersandthunder_day');

    final when = DateTime.utc(2026, 12, 5, 9, 20);
    final w = parseOpenMeteoHourly(
      {
        'hourly': {
          'time': ['2026-12-05T08:00', '2026-12-05T09:00', '2026-12-05T10:00'],
          'temperature_2m': [5.2, 6.8, 8.0],
          'precipitation': [0.0, 0.4, 0.0],
          'wind_speed_10m': [3.1, 4.2, 4.0],
          'wind_direction_10m': [210, 220, 230],
          'cloud_cover': [80, 65, 40],
          'relative_humidity_2m': [90, 86, 82],
          'pressure_msl': [1012.0, 1013.5, 1014.0],
          'weather_code': [3, 61, 2],
          'is_day': [1, 1, 1],
        },
      },
      when: when,
      rLat: 51.1,
      rLon: -2.8,
    );
    expect(w, isNotNull);
    expect(w!['kind'], 'historical');
    expect(w['temperatureC'], 6.8);
    expect(w['symbol'], 'lightrain');
    expect(w['cloudCoverPercent'], 65);
  });

  testWidgets('WalkSummarySheet renders snapshot, mini-map, nav, and top species cleanly', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    const summary = FieldNoteSummary(
      title: 'Summary',
      subtitle: 'Ashcott – RSPB Ham Wall',
      whenText: 'Mon 7 Dec.  06:30 ~ 1hr00',
      isRemote: false,
      sourceTag: '4',
      whereText: '51.140° N, 2.810° W',
      weatherText: '6°C, partly cloudy',
      weatherSymbol: 'partlycloudy_day',
      rarestSpecies: (sci: 'Apus apus', common: 'Common Swift'),
      mapCenter: (51.140, -2.810),
      mapTrack: [(51.140, -2.810), (51.142, -2.808)],
      distanceKm: 1.8,
      speciesCount: 3,
      totalVisits: 5,
      totalCalls: 12,
      rawCalls: 15,
      totalActiveMinutes: 9,
      speciesPerHour: 3.0,
      hoursHeard: 2,
      newLifers: [(sci: 'Apus apus', common: 'Common Swift')],
      redListSpecies: [(sci: 'Apus apus', common: 'Common Swift')],
      amberListSpecies: [(sci: 'Turdus philomelos', common: 'Song Thrush')],
      topSpecies: [
        SummarySpecies(sci: 'Apus apus', common: 'Common Swift', count: 6, activeMinutes: 5),
      ],
      timelineBins: [0, 3, 6, 3],
      timelineLabels: ['06:30', '07:00', '07:30'],
      dawnOnsetLabel: 'First birdsong at 06:32',
      peakLabel: 'Peak activity around 07:00',
    );

    String? openedSci;
    var openedMap = false;
    var openedFinds = false;
    var steppedPrev = false;
    var openedCal = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WalkSummarySheet(
            summary: summary,
            onOpenSpecies: (sci) => openedSci = sci,
            onOpenMap: () => openedMap = true,
            onOpenFinds: () => openedFinds = true,
            canStepPrev: true,
            onStepPrev: () => steppedPrev = true,
            onOpenCalendar: () => openedCal = true,
          ),
        ),
      ),
    );

    expect(find.text('Summary'), findsNothing);
    expect(find.text('BIRDSONGS.AI'), findsNothing);
    expect(find.text('Ashcott – RSPB Ham Wall'), findsOneWidget);
    expect(find.byIcon(Symbols.mic), findsOneWidget);
    expect(find.text('4'), findsOneWidget);
    expect(find.text('6°C'), findsOneWidget);
    expect(find.text('partly cloudy'), findsOneWidget);
    expect(find.text('Visits'), findsOneWidget);
    expect(find.text('Finds'), findsNothing);
    expect(find.text('Map'), findsNothing);
    expect(find.text('Share'), findsNothing);
    expect(find.text('Done'), findsNothing);
    expect(find.text('Export CSV'), findsNothing);
    expect(find.byIcon(Symbols.ios_share), findsOneWidget);
    expect(find.text('New lifetime species (1)'), findsOneWidget);
    expect(find.text('Conservation status'), findsOneWidget);
    expect(find.text('Most active species'), findsOneWidget);

    await tester.tap(find.text('Visits'));
    await tester.pump();
    expect(openedFinds, isTrue);

    await tester.tap(find.byTooltip('Earlier'));
    await tester.pump();
    expect(steppedPrev, isTrue);

    await tester.tap(find.byTooltip('Calendar'));
    await tester.pump();
    expect(openedCal, isTrue);

    await tester.tap(find.byType(FlutterMap), warnIfMissed: false);
    await tester.pump();
    expect(openedMap, isTrue);

    await tester.tap(find.text('Common Swift').first);
    await tester.pumpAndSettle();
    expect(openedSci, 'Apus apus');
  });

  testWidgets('FieldNoteSummary.fromJournal & WalkSummarySheet show discovery categories and hide Finds',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final entries = [
      JournalEntry(
        sci: 'Apus apus',
        common: 'Common Swift',
        firstSeenAt: DateTime(2026, 11, 10, 7, 0),
        lastSeenAt: DateTime(2026, 12, 1, 8, 0),
        count: 5,
        lat: 51.14,
        lon: -2.81,
        placeName: 'Ashcott',
      ),
      JournalEntry(
        sci: 'Strix aluco',
        common: 'Tawny Owl',
        firstSeenAt: DateTime(2026, 11, 20, 22, 0),
        lastSeenAt: DateTime(2026, 12, 6, 23, 30),
        count: 3,
        lat: 51.20,
        lon: -2.75,
        placeName: 'Stockhill',
      ),
      // Re-hearing an earlier lifer later should NOT override Latest find or Last discovery location.
      JournalEntry(
        sci: 'Erithacus rubecula',
        common: 'European Robin',
        firstSeenAt: DateTime(2026, 11, 5, 7, 30),
        lastSeenAt: DateTime(2026, 12, 9, 10, 0),
        count: 14,
        lat: 51.01,
        lon: -2.99,
        placeName: 'Back Garden',
      ),
    ];

    final summary = FieldNoteSummary.fromJournal(entries: entries, sessionCount: 12);
    expect(summary.isJournal, isTrue);
    expect(summary.sourceTag, '3');
    expect(summary.sessionCount, 12);
    expect(summary.encouragementText, isNull);
    expect(summary.subtitle, 'Hooray — 3 species discovered so far!');
    expect(summary.whereText, startsWith('Last discovery · Stockhill'));
    expect(summary.mapPoints.length, 3);
    expect(summary.redListSpecies, isEmpty);
    expect(summary.rarestSpecies, isNull);
    expect(summary.journalHighlights.any((h) => h.label == 'First find' && h.sci == 'Erithacus rubecula'), isTrue);
    expect(summary.journalHighlights.any((h) => h.label == 'Latest find' && h.sci == 'Strix aluco'), isTrue);
    final foundIds = [for (final c in summary.categoryBreakdown) if (c.count > 0) c.tag.id];
    expect(foundIds.indexOf('swallows_swifts'), lessThan(foundIds.indexOf('owls')));
    expect(summary.categoryBreakdown.any((c) => c.tag.id == 'owls' && c.count == 1), isTrue);
    expect(summary.categoryBreakdown.any((c) => c.count == 0), isTrue);

    final loadedRequests = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WalkSummarySheet(
            summary: summary,
            loadArt: (sci, common) async {
              loadedRequests.add(sci);
              return null;
            },
            onOpenMap: () {},
            onSelectCategory: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Summary'), findsNothing);
    expect(find.text('BIRDSONGS.AI'), findsNothing);
    expect(find.text('12'), findsOneWidget);
    expect(find.text('Sessions'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is RichText &&
            w.text.toPlainText().contains('Hooray – 3') &&
            w.text.toPlainText().contains('species discovered so far!'),
      ),
      findsOneWidget,
    );
    expect(loadedRequests, containsAll(['Erithacus rubecula', 'Strix aluco']));
    expect(find.text('1×'), findsWidgets);
    expect(find.text('Milestones & records'), findsOneWidget);
    expect(find.text('Finds'), findsNothing);
    expect(find.text('Map'), findsNothing);
    expect(find.text('Done'), findsNothing);
    expect(find.text('Share'), findsNothing);
    expect(find.byIcon(Symbols.ios_share), findsOneWidget);
    expect(find.text('Species categories'), findsOneWidget);
    expect(find.text('Still to find'), findsOneWidget);
  });

  test('screenshotPixelRatio exports 2x up to 4K and stays native at 4K+', () {
    // 1x 1080p desktop window -> 2.0 (3840×2160)
    expect(screenshotPixelRatio(const Size(1920, 1080), 1.0), 2.0);
    // 2x 1440×900 MacBook -> capped at 3840 / 1440 (~2.667), since 2x dpr = 4.0 > 4K
    expect(screenshotPixelRatio(const Size(1440, 900), 2.0), closeTo(3840.0 / 1440.0, 1e-6));
    // 3x phone (430×932) -> 4.12 (3840 / 932) instead of 6.0x (beyond 4K)
    expect(screenshotPixelRatio(const Size(430, 932), 3.0), closeTo(3840.0 / 932.0, 1e-6));
    // Native 4K display (3840×2160 @ 1x, or 1920×1080 @ 2x) -> stays native dpr
    expect(screenshotPixelRatio(const Size(3840, 2160), 1.0), 1.0);
    expect(screenshotPixelRatio(const Size(1920, 1080), 2.0), 2.0);
  });

  testWidgets('WalkSummarySheet caps Red & Amber conservation pills to 7 with Show more buttons',
      (tester) async {
    final red = [
      for (var i = 1; i <= 9; i++) (sci: 'Red $i', common: 'Red Bird $i'),
    ];
    final amber = [
      for (var i = 1; i <= 8; i++) (sci: 'Amber $i', common: 'Amber Bird $i'),
    ];
    final summary = FieldNoteSummary(
      title: 'Summary',
      subtitle: 'Ashcott',
      whenText: '8 Dec',
      speciesCount: 17,
      totalCalls: 40,
      rawCalls: 40,
      totalActiveMinutes: 30,
      hoursHeard: 1,
      redListSpecies: red,
      amberListSpecies: amber,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WalkSummarySheet(summary: summary),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Red Bird 7'), findsOneWidget);
    expect(find.text('Red Bird 8'), findsNothing);
    expect(find.text('Show 2 more'), findsOneWidget);

    expect(find.text('Amber Bird 7'), findsOneWidget);
    expect(find.text('Amber Bird 8'), findsNothing);
    expect(find.text('Show 1 more'), findsOneWidget);

    await tester.tap(find.text('Show 2 more'));
    await tester.pump();
    expect(find.text('Red Bird 9'), findsOneWidget);

    await tester.tap(find.text('Show 1 more'));
    await tester.pump();
    expect(find.text('Amber Bird 8'), findsOneWidget);
  });
}
