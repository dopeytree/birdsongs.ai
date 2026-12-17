import 'package:birdsong_app/native/station_archive.dart';
import 'package:birdsong_app/native/station_feed.dart';
import 'package:birdsong_app/settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final day = DateTime(2026, 11, 20);

  test("a station's times: a bare time is on the day asked for", () {
    expect(stationTime('07:42:10', day), DateTime(2026, 11, 20, 7, 42, 10));
    expect(stationTime('2026-11-19 18:05:00', day), DateTime(2026, 11, 19, 18, 5));
    expect(stationTime('', day), isNull);
    expect(stationTime(null, day), isNull);
  });

  test('BirdNET-Go rows, whichever names its version uses, most heard first', () {
    final rows = birdnetRows([
      {'scientific_name': 'Turdus merula', 'common_name': 'Blackbird', 'count': 3, 'last_heard': '07:42:10'},
      {'scientificName': 'Erithacus rubecula', 'commonName': 'Robin', 'total': 9, 'max_confidence': .91,
       'days_since_first_seen': 40, 'hourly_counts': List.filled(24, 1)},
      {'scientific_name': '', 'count': 5},
      {'scientific_name': 'Parus major', 'count': 0},
    ], day);
    expect(rows.map((r) => r.common), ['Robin', 'Blackbird']);
    expect(rows.first.maxConf, .91);
    expect(rows.first.daysKnown, 40);
    expect(rows.first.hourly, hasLength(24));
    expect(rows.last.last, DateTime(2026, 11, 20, 7, 42, 10));
    // wrapped in an object, as some versions answer
    expect(birdnetRows({'data': [{'scientific_name': 'Pica pica', 'count': 1}]}, day).single.sci, 'Pica pica');
  });

  test("a day in words, with the year only when it isn't this one", () {
    expect(dayWords(DateTime(DateTime.now().year, 11, 1)).endsWith('1 Nov'), isTrue);
    expect(dayWords(DateTime(2024, 3, 3)), 'Sun 3 Mar 2024');
  });

  test("a day's weather from BirdNET-Go: nearest midday, or the latest today", () {
    final j = {
      'data': [
        {'time': '08:00:00', 'temperature': 4.2, 'weather_main': 'Clear', 'weather_desc': 'clear sky'},
        {'time': '12:10:00', 'temperature': 9.6, 'weather_main': 'Clouds', 'weather_desc': 'few clouds'},
        {'time': '18:00:00', 'temperature': 6.0, 'weather_main': 'Rain', 'weather_desc': 'light rain'},
      ]
    };
    expect(dayWeather(j, today: false), {'temperatureC': 9.6, 'symbol': 'partlycloudy_day'});
    expect(dayWeather(j, today: true), {'temperatureC': 6.0, 'symbol': 'lightrain'});
    expect(dayWeather({'data': []}, today: false), isNull);
    expect(dayWeather({'message': 'no data'}, today: false), isNull);

    // early-morning bare times and ISO timestamps
    final early = {
      'data': [
        {'time': '00:00:00', 'temperature': 3.1, 'weather_main': 'Clear', 'weather_desc': 'clear sky'},
        {'time': '03:00:00', 'temperature': 2.0, 'weather_main': 'Rain', 'weather_desc': 'light rain'},
        {'time': '01:45:00', 'temperature': 2.4, 'weather_main': 'Clouds', 'weather_desc': 'overcast clouds'},
      ]
    };
    expect(dayWeather(early, today: true), {'temperatureC': 2.0, 'symbol': 'lightrain'});
    expect(
      dayWeather({
        'data': [
          {'time': '2026-12-08T00:30:00', 'temperature': 4.0, 'weather_main': 'Clear', 'weather_desc': 'clear sky'},
          {'time': '2026-12-08T01:45:00', 'temperature': 3.5, 'weather_main': 'Clouds', 'weather_desc': 'overcast clouds'},
        ]
      }, today: true),
      {'temperatureC': 3.5, 'symbol': 'cloudy'},
    );
    expect(
      dayWeather({
        'data': [
          {'time': '2026-12-08T01:45:00Z', 'temperature': 5.5, 'weather_main': 'Clear', 'weather_desc': 'clear sky'},
        ]
      }, today: true),
      {'temperatureC': 5.5, 'symbol': 'clearsky_day'},
    );
  });

  test('resolveDayWeather carries over yesterday latest reading when today has no weather yet', () async {
    final now = DateTime(2026, 12, 8, 1, 45);
    final yesterday = {
      'data': [
        {'time': '12:00:00', 'temperature': 11.2, 'weather_main': 'Clear', 'weather_desc': 'clear sky'},
        {'time': '23:00:00', 'temperature': 6.0, 'weather_main': 'Clouds', 'weather_desc': 'overcast clouds'},
      ]
    };

    // Today returns empty at 01:45 AM -> falls back to yesterday's 23:00 reading.
    final askedEmpty = <String>[];
    final emptyFallback = await resolveDayWeather((d) async {
      askedEmpty.add(ymd(d));
      return ymd(d) == '2026-12-08' ? {'data': []} : yesterday;
    }, DateTime(2026, 12, 8), now: now);
    expect(askedEmpty, ['2026-12-08', '2026-12-07']);
    expect(emptyFallback, {'temperatureC': 6.0, 'symbol': 'cloudy'});

    // Today throws (e.g. 404) at 01:45 AM -> falls back to yesterday's 23:00 reading.
    final errorFallback = await resolveDayWeather((d) async {
      if (ymd(d) == '2026-12-08') throw Exception('404');
      return yesterday;
    }, DateTime(2026, 12, 8), now: now);
    expect(errorFallback, {'temperatureC': 6.0, 'symbol': 'cloudy'});

    // Today has an updated reading (e.g. 02:00 AM) -> uses today without asking yesterday.
    final askedUpdated = <String>[];
    final updated = await resolveDayWeather((d) async {
      askedUpdated.add(ymd(d));
      return {
        'data': [
          {'time': '02:00:00', 'temperature': 4.8, 'weather_main': 'Rain', 'weather_desc': 'light rain'},
        ]
      };
    }, DateTime(2026, 12, 8), now: now);
    expect(askedUpdated, ['2026-12-08']);
    expect(updated, {'temperatureC': 4.8, 'symbol': 'lightrain'});

    // Past day with empty data stays null (never copies an earlier day).
    final askedPast = <String>[];
    final pastEmpty = await resolveDayWeather((d) async {
      askedPast.add(ymd(d));
      return ymd(d) == '2026-12-06' ? {'data': []} : yesterday;
    }, DateTime(2026, 12, 6), now: now);
    expect(askedPast, ['2026-12-06']);
    expect(pastEmpty, isNull);
  });

  test('day and night: an hour counts by its middle, between sunrise and sunset', () {
    const sun = (7.5, 16.25);
    expect(inLight(7, Light.day, sun), isTrue); // 07:30 is sunrise
    expect(inLight(6, Light.day, sun), isFalse);
    expect(inLight(6, Light.night, sun), isTrue);
    expect(inLight(16, Light.day, sun), isFalse); // 16:30 is after sunset
    expect(inLight(3, Light.all, sun), isTrue);
  });

  test('a plate by the day or the night: counted again, the unheard dropped', () {
    final owl = List.filled(24, 0)..[2] = 5..[22] = 1;
    final robin = List.filled(24, 0)..[8] = 4..[12] = 6..[23] = 1;
    final rows = [
      StationSpecies(sci: 'Erithacus rubecula', common: 'Robin', count: 11, hourly: robin),
      StationSpecies(sci: 'Strix aluco', common: 'Tawny Owl', count: 6),
    ];
    const sun = (7.5, 16.25);
    final day = byLight(rows, {'Strix aluco': owl}, Light.day, sun);
    expect([for (final r in day) (r.common, r.count)], [('Robin', 10)]);
    final night = byLight(rows, {'Strix aluco': owl}, Light.night, sun);
    expect([for (final r in night) (r.common, r.count)], [('Tawny Owl', 6), ('Robin', 1)]);
    expect(byLight(rows, const {}, Light.all, sun), same(rows));
  });

  test("calls by hour from BirdNET-Go's succession or its daily lists, added up", () {
    final h = <String, List<int>>{};
    addHours(h, [
      {'scientificName': 'Turdus merula', 'counts': List.filled(24, 1)},
    ]);
    addHours(h, {
      '2026-11-20': [
        {'scientific_name': 'Turdus merula', 'hourly_counts': List.filled(24, 2)},
      ],
      '2026-11-21': [
        {'scientific_name': 'Pica pica', 'hourly_counts': List.filled(24, 1)},
      ],
    });
    expect(h['Turdus merula']![5], 3);
    expect(h['Pica pica']![0], 1);
    addHours(h, {'data': {'2026-11-22': [{'scientific_name': 'Pica pica', 'hourly_counts': List.filled(24, 1)}]}});
    expect(h['Pica pica']![0], 2);
  });

  test("sunrise and sunset: BirdNET-Go's, or worked out", () {
    expect(sunFrom({'sunrise': '2026-11-21T07:36:00Z', 'sunset': '2026-11-21T16:05:00Z'}), (7.6, 16 + 5 / 60));
    expect(sunFrom({'sunrise': 'x'}), isNull);
    // Glastonbury, 21 Nov: about 07:40 and 16:15 GMT
    final (rise, set) = sunHours(DateTime(2026, 11, 21), 51.15, -2.71, Duration.zero)!;
    expect(rise, closeTo(7.67, .15));
    expect(set, closeTo(16.25, .15));
    // midsummer at the North Cape: the sun doesn't set
    expect(sunHours(DateTime(2026, 6, 21), 71.2, 25.8, const Duration(hours: 2)), isNull);
  });

  test('Span.next cycles Hour -> Today -> Week -> Month -> All -> Hour, and Custom -> Hour', () {
    expect(Span.values.first, Span.hour);
    expect(Span.values[1], Span.today);
    expect(Span.hour.next, Span.today);
    expect(Span.today.next, Span.week);
    expect(Span.week.next, Span.month);
    expect(Span.month.next, Span.all);
    expect(Span.all.next, Span.hour);
    expect(Span.custom.next, Span.hour);
  });

  test('StationFeed stepDay steps by days, weeks, calendar months, or custom span length', () {
    final now = DateTime(2026, 6, 15, 12, 0);
    final today = DateTime(now.year, now.month, now.day);
    final feed = StationFeed(
      Station(id: 's1', name: 'Garden', birdnetUrl: 'http://localhost:8080'),
      autoLoad: false,
      clock: () => now,
    );
    addTearDown(feed.dispose);

    // Default is Hour; switch to Today to test day stepping.
    expect(feed.span, Span.hour);
    feed.setSpan(Span.today);

    // Today / single-day mode: steps by 1 day.
    expect(feed.span, Span.today);
    expect(feed.canStepBack, isTrue);
    expect(feed.canStepOn, isFalse);
    feed.stepDay(-1);
    expect(feed.day, DateTime(today.year, today.month, today.day - 1));
    expect(feed.range, (DateTime(today.year, today.month, today.day - 1), DateTime(today.year, today.month, today.day - 1)));
    expect(feed.canStepOn, isTrue);
    feed.stepDay(1);
    expect(feed.day, isNull);
    expect(feed.range, (today, today));

    // Week mode: steps by 7-day windows.
    feed.setSpan(Span.week);
    expect(feed.range, (DateTime(today.year, today.month, today.day - 6), today));
    expect(feed.canStepOn, isFalse);
    feed.stepDay(-1);
    expect(feed.range, (DateTime(today.year, today.month, today.day - 13), DateTime(today.year, today.month, today.day - 7)));
    expect(feed.canStepOn, isTrue);
    feed.stepDay(1);
    expect(feed.rangeEnd, isNull);
    expect(feed.range, (DateTime(today.year, today.month, today.day - 6), today));

    // Month mode: steps into full calendar months backwards and back to rolling Month.
    feed.setSpan(Span.month);
    expect(feed.range, (DateTime(today.year, today.month, today.day - 29), today));
    expect(feed.canStepOn, isFalse);
    feed.stepDay(-1);
    final prevMonthEnd = DateTime(today.year, today.month, 0);
    final prevMonthStart = DateTime(prevMonthEnd.year, prevMonthEnd.month, 1);
    expect(feed.range, (prevMonthStart, prevMonthEnd));
    expect(feed.canStepOn, isTrue);
    feed.stepDay(-1);
    final olderMonthEnd = DateTime(prevMonthEnd.year, prevMonthEnd.month, 0);
    final olderMonthStart = DateTime(olderMonthEnd.year, olderMonthEnd.month, 1);
    expect(feed.range, (olderMonthStart, olderMonthEnd));
    feed.stepDay(1);
    expect(feed.range, (prevMonthStart, prevMonthEnd));
    feed.stepDay(1);
    expect(feed.rangeEnd, isNull);
    expect(feed.range, (DateTime(today.year, today.month, today.day - 29), today));

    // Custom mode: steps by custom range duration.
    final customStart = DateTime(today.year, today.month, today.day - 4);
    feed.setCustomRange(customStart, today);
    expect(feed.span, Span.custom);
    expect(feed.range, (customStart, today));
    expect(feed.canStepOn, isFalse);
    feed.stepDay(-1);
    expect(feed.range, (DateTime(today.year, today.month, today.day - 9), DateTime(today.year, today.month, today.day - 5)));
    expect(feed.canStepOn, isTrue);
    feed.stepDay(1);
    expect(feed.range, (customStart, today));

    // Custom mode keeps calendar midnights across the March spring-forward boundary.
    final dstFeed = StationFeed(
      Station(id: 's1', name: 'Garden', birdnetUrl: 'http://localhost:8080'),
      autoLoad: false,
      clock: () => DateTime(2026, 4, 2, 12, 0),
    );
    addTearDown(dstFeed.dispose);
    dstFeed.setCustomRange(DateTime(2026, 3, 27), DateTime(2026, 4, 2));
    dstFeed.stepDay(-1);
    expect(dstFeed.range, (DateTime(2026, 3, 20), DateTime(2026, 3, 26)));

    // All mode: cannot step.
    feed.setSpan(Span.all);
    expect(feed.canStepBack, isFalse);
    expect(feed.canStepOn, isFalse);
  });

  test('mergeArchivedVisits keeps full summary counts while attaching archived visits and bats', () {
    final summary = [
      StationSpecies(sci: 'Turdus merula', common: 'Blackbird', count: 140, daysKnown: 60),
      StationSpecies(sci: 'Erithacus rubecula', common: 'Robin', count: 45, daysKnown: 40),
    ];
    final archived = [
      StationSpecies(
        sci: 'Turdus merula',
        common: 'Blackbird',
        count: 32,
        visits: 11,
        activeMinutes: 24,
        last: DateTime(2026, 11, 20, 9, 15),
      ),
      StationSpecies(
        sci: 'Pipistrellus pipistrellus',
        common: 'Common pipistrelle',
        count: 18,
        visits: 6,
        activeMinutes: 12,
        isBat: true,
      ),
    ];
    final merged = mergeArchivedVisits(summary, archived);
    expect(merged.map((r) => r.sci), ['Turdus merula', 'Erithacus rubecula', 'Pipistrellus pipistrellus']);
    expect(merged.first.count, 140);
    expect(merged.first.visits, 11);
    expect(merged.first.activeMinutes, 24);
    expect(merged.first.daysKnown, 60);
    expect(merged[1].visits, 0);
    expect(merged.last.isBat, isTrue);
    expect(merged.last.visits, 6);
  });

  test('stationCallJson and speciesOfCalls preserve BirdWeather bwSpeciesId across archive', () {
    final st = Station(id: 'bw1', name: 'BW', birdweather: '1234');
    final call = StationCall(
      id: 99,
      at: DateTime.utc(2026, 12, 7, 8, 30),
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      confidence: 0.87,
      bwSpeciesId: '42',
    );
    final json = stationCallJson(st, call);
    final restored = stationCallFromJson(json);
    expect(restored, isNotNull);
    expect(restored!.bwSpeciesId, '42');
    final species = speciesOfCalls([restored]);
    expect(species.single.bwId, '42');
  });

  test('StationFeed Span.hour navigates hour by hour and formats labels', () {
    var now = DateTime(2026, 6, 15, 12, 0);
    final feed = StationFeed(
      Station(id: 's1', name: 'Garden', birdnetUrl: 'http://localhost:8080'),
      autoLoad: false,
      clock: () => now,
    );
    addTearDown(feed.dispose);

    feed.setSpan(Span.hour);
    expect(feed.hourEnd, isNull);
    expect(feed.hourWindow, (DateTime(2026, 6, 15, 11, 0), DateTime(2026, 6, 15, 12, 0)));
    expect(feed.canStepBack, isTrue);
    expect(feed.canStepOn, isFalse);
    expect(feed.showing, 'Last hour');
    expect(feed.dates, '11:00 – 12:00');

    // Step backwards 1 hour: 10:00 – 11:00.
    feed.stepDay(-1);
    expect(feed.hourEnd, DateTime(2026, 6, 15, 11, 0));
    expect(feed.canStepOn, isTrue);
    expect(feed.dates, '10:00 – 11:00');
    expect(feed.showing, '10:00 – 11:00');

    // Step backwards again: 09:00 – 10:00.
    feed.stepDay(-1);
    expect(feed.hourEnd, DateTime(2026, 6, 15, 10, 0));
    expect(feed.dates, '09:00 – 10:00');

    // Step forward hour by hour back to live at 12:00.
    feed.stepDay(1);
    expect(feed.hourEnd, DateTime(2026, 6, 15, 11, 0));
    expect(feed.canStepOn, isTrue);

    feed.stepDay(1);
    expect(feed.hourEnd, isNull);
    expect(feed.canStepOn, isFalse);

    // If the clock advances slightly while viewing a past hour, stepping forward snaps to live.
    feed.stepDay(-1);
    expect(feed.hourEnd, DateTime(2026, 6, 15, 11, 0));
    now = DateTime(2026, 6, 15, 12, 10);
    feed.stepDay(1);
    expect(feed.hourEnd, isNull);
    expect(feed.canStepOn, isFalse);

    // Midnight-crossing hour window: 23:30 – 00:30.
    now = DateTime(2026, 6, 15, 0, 30);
    feed.setSpan(Span.hour);
    expect(feed.range, (DateTime(2026, 6, 14), DateTime(2026, 6, 15)));
    expect(feed.dates, 'Yesterday 23:30 – 00:30');

    // Stepping further back into yesterday shows Yesterday, HH:mm – HH:mm.
    feed.stepDay(-1);
    expect(feed.dates, 'Yesterday, 22:30 – 23:30');

    // Respects station `since` boundary in canStepBack.
    feed.since = DateTime(2026, 6, 14, 22, 30);
    expect(feed.canStepBack, isFalse);
    feed.since = DateTime(2026, 6, 14, 22, 29);
    expect(feed.canStepBack, isTrue);
  });

  test('callsInWindow uses half-open (start, end] boundaries without double counting', () {
    final t10 = DateTime(2026, 6, 15, 10, 0);
    final t11 = DateTime(2026, 6, 15, 11, 0);
    final t12 = DateTime(2026, 6, 15, 12, 0);
    final calls = [
      StationCall(id: 1, at: t10, sci: 'Erithacus rubecula', common: 'Robin', confidence: 0.9),
      StationCall(id: 2, at: DateTime(2026, 6, 15, 10, 30), sci: 'Turdus merula', common: 'Blackbird', confidence: 0.9),
      StationCall(id: 3, at: t11, sci: 'Parus major', common: 'Great Tit', confidence: 0.9),
      StationCall(id: 4, at: DateTime(2026, 6, 15, 11, 45), sci: 'Cyanistes caeruleus', common: 'Blue Tit', confidence: 0.9),
      StationCall(id: 5, at: t12, sci: 'Troglodytes troglodytes', common: 'Wren', confidence: 0.9),
    ];
    final h1 = callsInWindow(calls, t10, t11);
    final h2 = callsInWindow(calls, t11, t12);
    expect(h1.map((c) => c.id), [2, 3]);
    expect(h2.map((c) => c.id), [4, 5]);
  });
}
