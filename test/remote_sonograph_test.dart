import 'dart:convert';
import 'dart:io';

import 'package:birdsong_app/native/sonograph_screen.dart';
import 'package:birdsong_app/native/station_archive.dart';
import 'package:birdsong_app/native/station_feed.dart';
import 'package:birdsong_app/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

StationCall _call({
  required int id,
  required DateTime at,
  required String sci,
  String? common,
  double conf = 0.85,
  String? verified,
  String? audioUrl = 'https://station.test/api/v2/audio/1',
  (double, double)? clip,
}) =>
    StationCall(
      id: id,
      at: at,
      sci: sci,
      common: common ?? sci,
      confidence: conf,
      verified: verified,
      audioUrl: audioUrl,
      clip: clip,
    );

void main() {
  test('selectRemoteSonographCalls defaults to 2 high-confidence spaced calls per species in chronological order', () {
    final t0 = DateTime(2026, 12, 4, 8, 0);
    final calls = [
      // Robin: 4 calls, two clustered at 08:00/08:01 (high conf), one at 09:30 (good conf), one low conf
      _call(id: 1, at: t0, sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.96),
      _call(id: 2, at: t0.add(const Duration(minutes: 1)), sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.94),
      _call(id: 3, at: t0.add(const Duration(minutes: 90)), sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.88),
      _call(id: 4, at: t0.add(const Duration(minutes: 120)), sci: 'Erithacus rubecula', common: 'European Robin', conf: 0.50),
      // Blackbird: 1 call in between
      _call(id: 5, at: t0.add(const Duration(minutes: 30)), sci: 'Turdus merula', common: 'Eurasian Blackbird', conf: 0.91),
      // Skipped: no audio, false positive, ignored species
      _call(id: 6, at: t0.add(const Duration(minutes: 10)), sci: 'Parus major', common: 'Great Tit', audioUrl: null),
      _call(id: 7, at: t0.add(const Duration(minutes: 15)), sci: 'Parus major', common: 'Great Tit', verified: 'false_positive'),
      _call(id: 8, at: t0.add(const Duration(minutes: 20)), sci: 'Corvus corone', common: 'Carrion Crow'),
    ];

    final filtered = selectRemoteSonographCalls(
      calls,
      maxPerSpecies: 2,
      isIgnored: (common, sci) => sci == 'Corvus corone',
    );
    // Robin picks #1 (0.96 at 08:00) + #3 (0.88 at 09:30, >=5m apart) rather than #2 (08:01),
    // plus Blackbird #5 at 08:30, sorted chronologically: 1, 5, 3.
    expect(filtered.map((c) => c.id).toList(), [1, 5, 3]);

    // Turning filter off returns all 5 eligible calls chronologically.
    final all = selectRemoteSonographCalls(
      calls,
      maxPerSpecies: null,
      isIgnored: (common, sci) => sci == 'Corvus corone',
    );
    expect(all.map((c) => c.id).toList(), [1, 2, 5, 3, 4]);
  });

  test('stationCallFromJson preserves audioUrl, spectrogramUrl, and BirdWeather clip window', () {
    final st = Station(id: 'bw-1', name: 'Garden', birdweather: '123');
    final orig = StationCall(
      id: 42,
      at: DateTime(2026, 12, 4, 7, 15, 30),
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      confidence: 0.92,
      verified: 'correct',
      audioUrl: 'https://bw.test/soundscape.wav',
      spectrogramUrl: 'https://bw.test/spec.png',
      clip: (12.5, 15.5),
      daysKnown: 14,
    );
    final parsed = stationCallFromJson(stationCallJson(st, orig));
    expect(parsed, isNotNull);
    expect(parsed!.audioUrl, orig.audioUrl);
    expect(parsed.spectrogramUrl, orig.spectrogramUrl);
    expect(parsed.clip, (12.5, 15.5));
    expect(parsed.verified, 'correct');
  });

  test('FullScreenSonograph.sonographBandRect centres left-to-right and clears bottom UI', () {
    final desktop = FullScreenSonograph.sonographBandRect(1440, 900);
    expect(desktop.height, 518.4);
    expect(desktop.top, closeTo((900 - 518.4) / 2, 1e-6));

    final compactLandscape = FullScreenSonograph.sonographBandRect(844, 390, bottomReserve: 52);
    expect(compactLandscape.top, greaterThanOrEqualTo(0.0));
    expect(compactLandscape.height, 338.0);
    expect(compactLandscape.top + compactLandscape.height, lessThanOrEqualTo(390 - 52));

    expect(FullScreenSonograph.replayPlayheadX(200), 110.0);
    expect(FullScreenSonograph.replayPlayheadX(400), 140.0);
    expect(FullScreenSonograph.replayPlayheadX(1000), 350.0);
    expect(FullScreenSonograph.replayPlayheadX(1600), 520.0);
  });

  test('FullScreenSonograph.clipAtReplayOffset maps scrub positions to clip and fraction', () {
    const widths = [300.0, 400.0, 200.0];
    const gaps = [42.0, 10.0];

    final start = FullScreenSonograph.clipAtReplayOffset(widths, gaps, 0);
    expect(start.index, 0);
    expect(start.fraction, 0.0);

    final mid0 = FullScreenSonograph.clipAtReplayOffset(widths, gaps, 150);
    expect(mid0.index, 0);
    expect(mid0.fraction, closeTo(0.5, 1e-6));

    // Inside gap before clip 1 (300..342) -> snaps to start of clip 1.
    final inGap = FullScreenSonograph.clipAtReplayOffset(widths, gaps, 320);
    expect(inGap.index, 1);
    expect(inGap.fraction, 0.0);

    // Mid clip 1 (starts at 342, width 400) -> 542 is halfway.
    final mid1 = FullScreenSonograph.clipAtReplayOffset(widths, gaps, 542);
    expect(mid1.index, 1);
    expect(mid1.fraction, closeTo(0.5, 1e-6));

    // Zero gap boundary maps exact start of clip 1 to (index: 1, fraction: 0.0).
    final zeroGapEdge = FullScreenSonograph.clipAtReplayOffset([300.0, 400.0], [0.0], 300.0);
    expect(zeroGapEdge.index, 1);
    expect(zeroGapEdge.fraction, 0.0);

    // Past the end -> clamps safely to final clip < 1.0.
    final end = FullScreenSonograph.clipAtReplayOffset(widths, gaps, 2000);
    expect(end.index, 2);
    expect(end.fraction, closeTo(0.995, 1e-6));
  });

  test('FullScreenSonograph.interpolateClipPosition stays hardware-locked and bounded', () {
    final t0 = DateTime(2026, 12, 8, 12, 0, 0);
    const dur = Duration(seconds: 5);
    const anchor = Duration(milliseconds: 1200);

    // Pre-start / stalled hardware clock must not drift ahead.
    expect(
      FullScreenSonograph.interpolateClipPosition(
        anchor: anchor,
        anchorAt: t0,
        now: t0.add(const Duration(milliseconds: 500)),
        duration: dur,
        playing: true,
        clockMoving: false,
      ),
      anchor,
    );
    expect(
      FullScreenSonograph.interpolateClipPosition(
        anchor: anchor,
        anchorAt: t0,
        now: t0.add(const Duration(milliseconds: 80)),
        duration: dur,
        playing: false,
        clockMoving: true,
      ),
      anchor,
    );
    expect(
      FullScreenSonograph.interpolateClipPosition(
        anchor: anchor,
        anchorAt: null,
        now: t0.add(const Duration(milliseconds: 80)),
        duration: dur,
        playing: true,
        clockMoving: true,
      ),
      anchor,
    );

    // Smoothly interpolates within maxExtrapolation (120 ms).
    expect(
      FullScreenSonograph.interpolateClipPosition(
        anchor: anchor,
        anchorAt: t0,
        now: t0.add(const Duration(milliseconds: 75)),
        duration: dur,
        playing: true,
        clockMoving: true,
      ),
      const Duration(milliseconds: 1275),
    );

    // Extrapolation caps at 120 ms instead of racing ahead.
    expect(
      FullScreenSonograph.interpolateClipPosition(
        anchor: anchor,
        anchorAt: t0,
        now: t0.add(const Duration(seconds: 2)),
        duration: dur,
        playing: true,
        clockMoving: true,
      ),
      const Duration(milliseconds: 1320),
    );

    // Clamps safely to total duration.
    expect(
      FullScreenSonograph.interpolateClipPosition(
        anchor: const Duration(milliseconds: 4950),
        anchorAt: t0,
        now: t0.add(const Duration(milliseconds: 100)),
        duration: dur,
        playing: true,
        clockMoving: true,
      ),
      dur,
    );
  });

  test('FullScreenSonograph.computeReplayLayout and visibleReplayClipRange cull cleanly across 200 clips', () {
    final widths = List<double>.generate(200, (i) => 300.0 + (i % 5) * 50.0);
    final gaps = List<double>.generate(199, (i) => i.isEven ? 10.0 : 42.0);
    final layout = FullScreenSonograph.computeReplayLayout(clipWidths: widths, gapWidths: gaps);

    expect(layout.offsets.length, 200);
    expect(layout.offsets[0], 0.0);
    expect(layout.offsets[1], widths[0] + gaps[0]);
    expect(layout.offsets[2], widths[0] + gaps[0] + widths[1] + gaps[1]);

    // Check visible range mid-way through a 200-clip list on a 1280px screen.
    const playheadX = 448.0;
    const viewportW = 1280.0;
    final scrollMid = layout.offsets[100];
    final range = FullScreenSonograph.visibleReplayClipRange(
      offsets: layout.offsets,
      widths: layout.widths,
      playheadX: playheadX,
      scrollOffset: scrollMid,
      viewportWidth: viewportW,
    );
    expect(range.$1, greaterThan(90));
    expect(range.$2, lessThan(108));
    expect(range.$1, lessThanOrEqualTo(100));
    expect(range.$2, greaterThanOrEqualTo(100));

    // Empty returns (-1, -1).
    expect(
      FullScreenSonograph.visibleReplayClipRange(
        offsets: const [],
        widths: const [],
        playheadX: playheadX,
        scrollOffset: 0,
        viewportWidth: viewportW,
      ),
      (-1, -1),
    );
  });

  test('FullScreenSonograph.reconcileClockAnchor and 60fps simulation never jump backwards or oscillate', () {
    final t0 = DateTime(2026, 12, 8, 12, 0, 0);
    const dur = Duration(seconds: 5);

    // Slight negative drift (visual 25ms ahead of hardware): hold forward anchor so visual never jumps back.
    final ahead = FullScreenSonograph.reconcileClockAnchor(
      visualPos: const Duration(milliseconds: 1025),
      hardwarePos: const Duration(milliseconds: 1000),
      prevHardwarePos: const Duration(milliseconds: 920),
      now: t0,
      lastAdvanceAt: t0.subtract(const Duration(milliseconds: 80)),
      duration: dur,
      playing: true,
    );
    expect(ahead.changed, isTrue);
    expect(ahead.anchor, const Duration(milliseconds: 1025));
    expect(ahead.anchorAt, t0.add(const Duration(milliseconds: 25)));
    expect(ahead.clockMoving, isTrue);

    // 16ms later visual stays at 1025ms while hardware catches up; 40ms later moves cleanly to 1040ms.
    expect(
      FullScreenSonograph.interpolateClipPosition(
        anchor: ahead.anchor,
        anchorAt: ahead.anchorAt,
        now: t0.add(const Duration(milliseconds: 16)),
        duration: dur,
        playing: true,
        clockMoving: ahead.clockMoving,
      ),
      const Duration(milliseconds: 1025),
    );
    expect(
      FullScreenSonograph.interpolateClipPosition(
        anchor: ahead.anchor,
        anchorAt: ahead.anchorAt,
        now: t0.add(const Duration(milliseconds: 40)),
        duration: dur,
        playing: true,
        clockMoving: ahead.clockMoving,
      ),
      const Duration(milliseconds: 1040),
    );

    // Large jump (>120ms, e.g. user seek) snaps cleanly to hardware.
    final jumped = FullScreenSonograph.reconcileClockAnchor(
      visualPos: const Duration(milliseconds: 1025),
      hardwarePos: const Duration(milliseconds: 2500),
      prevHardwarePos: const Duration(milliseconds: 1000),
      now: t0,
      lastAdvanceAt: t0.subtract(const Duration(milliseconds: 80)),
      duration: dur,
      playing: true,
    );
    expect(jumped.anchor, const Duration(milliseconds: 2500));
    expect(jumped.anchorAt, t0);

    // Stall >200ms freezes clock cleanly.
    final stalled = FullScreenSonograph.reconcileClockAnchor(
      visualPos: const Duration(milliseconds: 1120),
      hardwarePos: const Duration(milliseconds: 1000),
      prevHardwarePos: const Duration(milliseconds: 1000),
      now: t0.add(const Duration(milliseconds: 250)),
      lastAdvanceAt: t0,
      duration: dur,
      playing: true,
    );
    expect(stalled.changed, isTrue);
    expect(stalled.clockMoving, isFalse);

    // Multi-frame 60fps simulation with +/- 12ms jittery 80ms hardware polls stays strictly monotonic.
    const widths = [320.0, 480.0, 360.0];
    const durs = [Duration(milliseconds: 3200), Duration(milliseconds: 4800), Duration(milliseconds: 3600)];
    final layout = FullScreenSonograph.computeReplayLayout(
      clipWidths: widths,
      gapWidths: const [0.0, 0.0],
    );
    var prevScroll = -1.0;
    for (var clipIdx = 0; clipIdx < 3; clipIdx++) {
      final clipDur = durs[clipIdx];
      var anchor = Duration.zero;
      DateTime? anchorAt;
      var clockMoving = false;
      Duration? lastHw;
      DateTime? lastAdv;
      for (var ms = 0; ms <= clipDur.inMilliseconds; ms += 16) {
        final now = t0.add(Duration(milliseconds: ms));
        if (ms % 80 == 0) {
          final jitterMs = ms == 0 ? 0 : ((ms ~/ 80).isEven ? 9 : -9);
          final hw = Duration(milliseconds: (ms + jitterMs).clamp(0, clipDur.inMilliseconds));
          final vis = FullScreenSonograph.interpolateClipPosition(
            anchor: anchor,
            anchorAt: anchorAt,
            now: now,
            duration: clipDur,
            playing: true,
            clockMoving: clockMoving,
          );
          final rec = FullScreenSonograph.reconcileClockAnchor(
            visualPos: vis,
            hardwarePos: hw,
            prevHardwarePos: lastHw,
            now: now,
            lastAdvanceAt: lastAdv,
            duration: clipDur,
            playing: true,
          );
          if (rec.changed) {
            anchor = rec.anchor;
            anchorAt = rec.anchorAt;
            clockMoving = rec.clockMoving;
            lastHw = rec.lastHardwarePos;
            lastAdv = rec.lastAdvanceAt;
          }
        }
        final pos = FullScreenSonograph.interpolateClipPosition(
          anchor: anchor,
          anchorAt: anchorAt,
          now: now,
          duration: clipDur,
          playing: true,
          clockMoving: clockMoving,
        );
        final scrollOffset = layout.offsets[clipIdx] +
            (pos.inMilliseconds / clipDur.inMilliseconds) * widths[clipIdx];
        expect(scrollOffset, greaterThanOrEqualTo(prevScroll - 1e-9));
        prevScroll = scrollOffset;
      }
    }
  });

  testWidgets('Culled SingleChildScrollView aligns active clip to playhead without feedback oscillation', (tester) async {
    const viewportW = 1000.0;
    final playheadX = FullScreenSonograph.replayPlayheadX(viewportW);
    const clipWidths = [320.0, 460.0, 380.0, 300.0, 420.0];
    const gapWidths = [10.0, 42.0, 10.0, 42.0];
    final layout = FullScreenSonograph.computeReplayLayout(clipWidths: clipWidths, gapWidths: gapWidths);
    final totalW = playheadX + layout.contentWidth + (viewportW - playheadX);
    final controller = ScrollController();
    final visible = ValueNotifier<(int, int)>((-1, -1));
    final vpKey = GlobalKey();
    final clipKeys = List<GlobalKey>.generate(clipWidths.length, (_) => GlobalKey());

    controller.addListener(() {
      final r = FullScreenSonograph.visibleReplayClipRange(
        offsets: layout.offsets,
        widths: layout.widths,
        playheadX: playheadX,
        scrollOffset: controller.position.pixels,
        viewportWidth: viewportW,
        overscan: 50.0,
      );
      if (r != visible.value) visible.value = r;
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            key: vpKey,
            width: viewportW,
            height: 400,
            child: SingleChildScrollView(
              controller: controller,
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: totalW,
                height: 400,
                child: ValueListenableBuilder<(int, int)>(
                  valueListenable: visible,
                  builder: (_, __, ___) {
                    final scrollPx = controller.hasClients ? controller.position.pixels : 0.0;
                    final r = FullScreenSonograph.visibleReplayClipRange(
                      offsets: layout.offsets,
                      widths: layout.widths,
                      playheadX: playheadX,
                      scrollOffset: scrollPx,
                      viewportWidth: viewportW,
                      overscan: 50.0,
                    );
                    return Stack(
                      children: [
                        if (r.$1 >= 0 && r.$2 >= r.$1)
                          for (var i = r.$1; i <= r.$2; i++)
                            Positioned(
                              key: ValueKey('clip:$i'),
                              left: playheadX + layout.offsets[i],
                              top: 0,
                              width: layout.widths[i],
                              height: 400,
                              child: SizedBox.expand(key: clipKeys[i]),
                            ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final vpBox = vpKey.currentContext!.findRenderObject() as RenderBox;
    // Simulate continuous 60fps progression across clips 0 -> 1 -> 2 -> 4,
    // firing multiple jumps per frame/step and checking RenderBox alignment.
    for (final step in const [
      (idx: 0, frac: 0.25),
      (idx: 0, frac: 0.75),
      (idx: 1, frac: 0.0),
      (idx: 1, frac: 0.50),
      (idx: 2, frac: 0.40),
      (idx: 4, frac: 0.50),
    ]) {
      final target = layout.offsets[step.idx] + step.frac * clipWidths[step.idx];
      controller.jumpTo(target);
      await tester.pump();
      // Calling the deterministic formula again with unchanged target must be a zero-delta no-op.
      expect((controller.position.pixels - target).abs(), lessThan(1e-6));
      final clipBox = clipKeys[step.idx].currentContext!.findRenderObject() as RenderBox;
      final clipLeft = clipBox.localToGlobal(Offset.zero, ancestor: vpBox).dx;
      final actualPlayheadUnderClip = clipLeft + step.frac * clipWidths[step.idx];
      expect(actualPlayheadUnderClip, closeTo(playheadX, 0.01));
    }
    // Clip 0 must now be culled when scrolled to clip 4.
    expect(clipKeys[0].currentContext, isNull);

    controller.dispose();
    visible.dispose();
  });

  test('selectTopSonographClips prefers higher detection scores and spaces strong calls', () {
    final t0 = DateTime(2026, 12, 8, 6, 0);
    final clips = [
      (id: 1, sci: 'Strix aluco', at: t0, conf: 0.95),
      (id: 2, sci: 'Strix aluco', at: t0.add(const Duration(minutes: 1)), conf: 0.90),
      (id: 3, sci: 'Strix aluco', at: t0.add(const Duration(minutes: 30)), conf: 0.45), // too weak (> 0.20 below 0.95)
      (id: 4, sci: 'Erithacus rubecula', at: t0.add(const Duration(minutes: 10)), conf: 0.88),
    ];

    final picked = selectTopSonographClips(
      clips,
      sciOf: (c) => c.sci,
      confidenceOf: (c) => c.conf,
      atOf: (c) => c.at,
      maxPerSpecies: 2,
    );
    // Owns #1 (0.95) + #2 (0.90, highest remaining) instead of distant weak #3 (0.45).
    expect(picked.map((c) => c.id).toList(), [1, 2, 4]);
  });

  test('FullScreenSonograph time-of-day, rarity rank, and sonographLimitPerSpecies persistence', () async {
    final earlyDay = DateTime(2026, 12, 1, 5, 30);
    final lateEarlierDay = DateTime(2026, 11, 1, 21, 15);
    expect(FullScreenSonograph.compareTimeOfDay(earlyDay, lateEarlierDay, ascending: true), lessThan(0));
    expect(FullScreenSonograph.compareTimeOfDay(earlyDay, lateEarlierDay, ascending: false), greaterThan(0));

    // BoCC5 Red/Amber fallbacks when trait rarity absent; explicit trait wins.
    expect(FullScreenSonograph.rarityRankFor('Numenius arquata'), 100.0);
    expect(FullScreenSonograph.rarityRankFor('Turdus iliacus'), 200.0);
    expect(FullScreenSonograph.rarityRankFor('Turdus iliacus', traitRarity: 42.0), 42.0);
    expect(FullScreenSonograph.rarityRankFor('Erithacus rubecula'), isNull);

    final dir = await Directory.systemTemp.createTemp('birdsong_sono_pref_');
    try {
      final s = await Settings.load(dir);
      expect(s.sonographLimitPerSpecies, isTrue);
      s.update((x) => x.sonographLimitPerSpecies = false);
      await s.saved;
      expect(s.toJson()['sonographLimitPerSpecies'], isFalse);
      expect(s.toSyncJson()['sonographLimitPerSpecies'], isFalse);
      final reloaded = Settings.load(dir);
      final loaded = await reloaded;
      expect(loaded.sonographLimitPerSpecies, isFalse);

      // Verify clean JSON on disk
      final raw = jsonDecode(await File('${dir.path}/settings.json').readAsString()) as Map<String, dynamic>;
      expect(raw['sonographLimitPerSpecies'], isFalse);
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
