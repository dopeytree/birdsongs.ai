import 'dart:io';
import 'dart:math' as math;

import 'package:birdsong_app/native/collage_view.dart';
import 'package:birdsong_app/native/plate_library.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;
  late File heroStatic;
  late File heroAnim;
  late File sideStatic;
  late File sideAnim;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('anim_plates_test_');
    heroStatic = File('${tempDir.path}/hero_static.webp')..writeAsBytesSync([1]);
    heroAnim = File('${tempDir.path}/hero_anim.webp')..writeAsBytesSync([2]);
    sideStatic = File('${tempDir.path}/side_static.webp')..writeAsBytesSync([3]);
    sideAnim = File('${tempDir.path}/side_anim.webp')..writeAsBytesSync([4]);
  });

  tearDown(() async => tempDir.delete(recursive: true));

  Widget buildCollage({required String animatedPlates, bool disableAnimations = false}) {
    final birds = [
      CollageBird('Bubo bubo', 'Eurasian Eagle-Owl', 12, DateTime(2026, 12, 11, 10, 0)),
      CollageBird('Pica pica', 'Eurasian Magpie', 2, DateTime(2026, 12, 11, 9, 0)),
    ];
    final art = <String, PlateArt?>{
      'Bubo bubo': PlateArt(
        heroStatic,
        const PlateCandidate('hero', ready: true, credit: 'test'),
        1.0,
        animatedFile: heroAnim,
      ),
      'Pica pica': PlateArt(
        sideStatic,
        const PlateCandidate('side', ready: true, credit: 'test'),
        1.0,
        animatedFile: sideAnim,
      ),
    };
    return MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: Scaffold(
          body: CollageView(
            birds: birds,
            art: art,
            size: const Size(800, 600),
            sizeBy: 'calls',
            markAt: 'below',
            newest: 'Bubo bubo',
            live: const {},
            animatedPlates: animatedPlates,
            onOpen: (_) {},
          ),
        ),
      ),
    );
  }

  List<String> animatedPlatePaths(WidgetTester tester) => [
        for (final w in tester.widgetList<OrganicAnimatedPlate>(find.byType(OrganicAnimatedPlate)))
          w.art.animatedFile!.path,
      ];

  List<String> staticImagePaths(WidgetTester tester) {
    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    return [
      for (final img in images)
        if (img.image is FileImage)
          (img.image as FileImage).file.path
        else if (img.image is ResizeImage && (img.image as ResizeImage).imageProvider is FileImage)
          ((img.image as ResizeImage).imageProvider as FileImage).file.path,
    ];
  }

  testWidgets('animatedPlates=all mounts OrganicAnimatedPlate for all available species', (tester) async {
    await tester.pumpWidget(buildCollage(animatedPlates: 'all'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(animatedPlatePaths(tester), unorderedEquals([heroAnim.path, sideAnim.path]));
    expect(staticImagePaths(tester), unorderedEquals([heroStatic.path, sideStatic.path]));
  });

  testWidgets('animatedPlates=center uses OrganicAnimatedPlate only for largest centred bird', (tester) async {
    await tester.pumpWidget(buildCollage(animatedPlates: 'center'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(animatedPlatePaths(tester), [heroAnim.path]);
    expect(staticImagePaths(tester), unorderedEquals([heroStatic.path, sideStatic.path]));
  });

  testWidgets('animatedPlates=off uses normal still plates for all species', (tester) async {
    await tester.pumpWidget(buildCollage(animatedPlates: 'off'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(animatedPlatePaths(tester), isEmpty);
    expect(staticImagePaths(tester), unorderedEquals([heroStatic.path, sideStatic.path]));
  });

  testWidgets('MediaQuery.disableAnimations falls back to normal still plates', (tester) async {
    await tester.pumpWidget(buildCollage(animatedPlates: 'all', disableAnimations: true));
    await tester.pump(const Duration(milliseconds: 50));
    expect(animatedPlatePaths(tester), isEmpty);
    expect(staticImagePaths(tester), unorderedEquals([heroStatic.path, sideStatic.path]));
  });

  test('OrganicPauseSchedule staggers initial slots and varies consecutive pauses', () {
    final schedule = OrganicPauseSchedule(
      pauseMin: const Duration(milliseconds: 4000),
      pauseMax: const Duration(milliseconds: 14000),
      minDelta: const Duration(milliseconds: 2400),
      random: math.Random(123),
    );

    final d0 = schedule.nextInitialDelay(0);
    final d1 = schedule.nextInitialDelay(1);
    final d2 = schedule.nextInitialDelay(2);
    expect(d0.inMilliseconds, inInclusiveRange(400, 1400));
    expect(d1.inMilliseconds, inInclusiveRange(3000, 5200));
    expect(d2.inMilliseconds, inInclusiveRange(6000, 8200));
    expect(d0, lessThan(d1));
    expect(d1, lessThan(d2));

    final pauses = [for (var i = 0; i < 50; i++) schedule.nextPause().inMilliseconds];
    for (var i = 0; i < pauses.length; i++) {
      expect(pauses[i], inInclusiveRange(4000, 14000));
      if (i > 0) {
        expect((pauses[i] - pauses[i - 1]).abs(), greaterThanOrEqualTo(2400));
      }
    }

    final backoff = schedule.nextBackoff();
    expect(backoff.inMilliseconds, inInclusiveRange(1600, 3800));
  });

  test('PlateAnimationCoordinator enforces turn-taking and start gap', () {
    final coord = PlateAnimationCoordinator(minStartGap: const Duration(milliseconds: 1800));
    final tokens = [Object(), Object(), Object(), Object()];
    for (var i = 0; i < tokens.length; i++) {
      expect(coord.register(tokens[i]), i);
    }

    final t0 = DateTime(2026, 12, 11, 15, 0, 0);
    // First bird starts playing.
    expect(coord.tryAcquire(tokens[0], now: t0), isTrue);
    expect(coord.activeCount, 1);
    // Second bird cannot start while first is playing.
    expect(coord.tryAcquire(tokens[1], now: t0.add(const Duration(seconds: 5))), isFalse);

    // Even right after first releases, minStartGap prevents back-to-back jump.
    coord.release(tokens[0]);
    expect(coord.tryAcquire(tokens[1], now: t0.add(const Duration(milliseconds: 900))), isFalse);
    // Once minStartGap passes, second bird gets a turn.
    expect(coord.tryAcquire(tokens[1], now: t0.add(const Duration(milliseconds: 1900))), isTrue);

    // Unregistering cleans up active lock so another bird isn't starved.
    coord.unregister(tokens[1]);
    expect(coord.activeCount, 0);
    expect(coord.tryAcquire(tokens[2], now: t0.add(const Duration(seconds: 5))), isTrue);
    coord.release(tokens[2]);

    // With 8+ registered birds, up to 2 can overlap if separated by minStartGap.
    final extra = [for (var i = 0; i < 5; i++) Object()];
    for (final e in extra) {
      coord.register(e);
    }
    expect(coord.registeredCount, 8);
    expect(coord.tryAcquire(tokens[0], now: t0.add(const Duration(seconds: 10))), isTrue);
    expect(coord.tryAcquire(tokens[2], now: t0.add(const Duration(seconds: 12))), isTrue);
    expect(coord.activeCount, 2);
    expect(coord.tryAcquire(tokens[3], now: t0.add(const Duration(seconds: 15))), isFalse);
  });

  testWidgets('OrganicAnimatedPlate starts paused on still plate, plays decoded WebP frames, and disposes cleanly',
      (tester) async {
    final realAnim = File('assets/plates/animated/pica-pica.webp');
    expect(realAnim.existsSync(), isTrue);

    final coord = PlateAnimationCoordinator(minStartGap: Duration.zero);
    final schedule = OrganicPauseSchedule(
      pauseMin: const Duration(milliseconds: 500),
      pauseMax: const Duration(milliseconds: 800),
      minDelta: const Duration(milliseconds: 100),
      random: math.Random(1),
    );
    final art = PlateArt(
      heroStatic,
      const PlateCandidate('pica', ready: true, credit: 'test'),
      1.0,
      animatedFile: realAnim,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OrganicAnimatedPlate(
            art: art,
            width: 240,
            schedule: schedule,
            coordinator: coord,
          ),
        ),
      ),
    );

    // Initially resting on still plate while waiting for initial stagger.
    expect(find.byType(Image), findsOneWidget);
    expect(coord.registeredCount, 1);
    expect(coord.activeCount, 0);

    // Advance FakeAsync past max initial delay (1400ms) so _tryStartPlay starts,
    // then allow real dart:ui codec decoding to complete and pump a frame.
    await tester.pump(const Duration(milliseconds: 1500));
    for (var i = 0; i < 30; i++) {
      if (find.byType(Image).evaluate().isEmpty) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }

    expect(find.byType(Image), findsNothing);
    final rawImages = tester.widgetList<RawImage>(find.byType(RawImage)).toList();
    expect(rawImages, hasLength(1));
    expect(rawImages.single.image, isNotNull);
    expect(coord.activeCount, 1);

    // Unmounting mid-playback cancels timers, disposes frames/codec, and releases coordinator.
    await tester.pumpWidget(const SizedBox());
    expect(coord.registeredCount, 0);
    expect(coord.activeCount, 0);
  });

  test('PlateLibrary indexes bundled animated_still WebPs and allows attachment', () {
    final indexed = PlateLibrary.indexBundledStillAssets([
      'assets/plates/animated_still/strix-aluco.webp',
      'assets/plates/animated_still/pica-pica.webp',
      'assets/plates/animated/strix-aluco.webp',
      'assets/plates/bats/bat.png',
    ]);
    expect(indexed, {
      'strix-aluco': 'assets/plates/animated_still/strix-aluco.webp',
      'pica-pica': 'assets/plates/animated_still/pica-pica.webp',
    });
    expect(
      PlateLibrary.shouldAttachBundledAnimated(
        chosenUrl: 'asset:assets/plates/animated_still/strix-aluco.webp',
        slug: 'strix-aluco',
      ),
      isTrue,
    );
  });

  test('PlateAnimationCoordinator.forceAcquire bypasses cooldown and active cap', () {
    final coord = PlateAnimationCoordinator(minStartGap: const Duration(seconds: 30));
    final a = Object();
    final b = Object();
    coord.register(a);
    coord.register(b);
    final t0 = DateTime(2026, 12, 11, 21, 0, 0);
    expect(coord.tryAcquire(a, now: t0), isTrue);
    expect(coord.tryAcquire(b, now: t0.add(const Duration(seconds: 1))), isFalse);

    coord.forceAcquire(b, now: t0.add(const Duration(seconds: 1)));
    expect(coord.activeCount, 2);
  });

  testWidgets('PlateAnimationSync restarts matching OrganicAnimatedPlate immediately', (tester) async {
    final realAnim = File('assets/plates/animated/strix-aluco.webp');
    expect(realAnim.existsSync(), isTrue);

    final coord = PlateAnimationCoordinator(minStartGap: const Duration(seconds: 30));
    final sync = PlateAnimationSync.test();
    final schedule = OrganicPauseSchedule(
      pauseMin: const Duration(seconds: 60),
      pauseMax: const Duration(seconds: 90),
      minDelta: const Duration(seconds: 5),
      random: math.Random(7),
    );
    final art = PlateArt(
      heroStatic,
      const PlateCandidate('strix', ready: true, credit: 'test'),
      0.73,
      animatedFile: realAnim,
      syncSlug: 'strix-aluco',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OrganicAnimatedPlate(
            art: art,
            width: 240,
            schedule: schedule,
            coordinator: coord,
            syncListenable: sync,
          ),
        ),
      ),
    );

    expect(coord.activeCount, 0);
    // Unrelated species does not wake this owl.
    sync.trigger('pica-pica');
    expect(coord.activeCount, 0);

    // Triggering Strix aluco immediately acquires playback and decodes frames.
    sync.trigger('strix-aluco');
    for (var i = 0; i < 30; i++) {
      if (find.byType(Image).evaluate().isEmpty) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(coord.activeCount, 1);
    expect(find.byType(RawImage), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    expect(coord.registeredCount, 0);
  });

  testWidgets('OrganicAnimatedPlate(playImmediately: true) starts without waiting for schedule or gap',
      (tester) async {
    final realAnim = File('assets/plates/animated/strix-aluco.webp');
    expect(realAnim.existsSync(), isTrue);

    final coord = PlateAnimationCoordinator(minStartGap: const Duration(seconds: 30));
    final blocker = Object();
    coord.register(blocker);
    expect(coord.tryAcquire(blocker), isTrue);

    final art = PlateArt(
      heroStatic,
      const PlateCandidate('strix', ready: true, credit: 'test'),
      0.73,
      animatedFile: realAnim,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 240,
            height: 240,
            child: OrganicAnimatedPlate(
              art: art,
              width: 240,
              coordinator: coord,
              playImmediately: true,
            ),
          ),
        ),
      ),
    );

    for (var i = 0; i < 30; i++) {
      if (find.byType(Image).evaluate().isEmpty) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }

    expect(coord.activeCount, 2);
    expect(find.byType(RawImage), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    coord.unregister(blocker);
    expect(coord.registeredCount, 0);
  });

  testWidgets('OrganicAnimatedPlate starts immediately on mouse enter while paused', (tester) async {
    final realAnim = File('assets/plates/animated/pica-pica.webp');
    expect(realAnim.existsSync(), isTrue);

    final coord = PlateAnimationCoordinator(minStartGap: const Duration(seconds: 30));
    final art = PlateArt(
      heroStatic,
      const PlateCandidate('pica', ready: true, credit: 'test'),
      1.0,
      animatedFile: realAnim,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              height: 240,
              child: OrganicAnimatedPlate(
                art: art,
                width: 240,
                coordinator: coord,
              ),
            ),
          ),
        ),
      ),
    );

    expect(coord.activeCount, 0);
    expect(find.byType(Image), findsOneWidget);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.byType(OrganicAnimatedPlate)));
    await tester.pump();

    for (var i = 0; i < 30; i++) {
      if (find.byType(Image).evaluate().isEmpty) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }

    expect(coord.activeCount, 1);
    expect(find.byType(RawImage), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    expect(coord.registeredCount, 0);
  });

  testWidgets('OrganicAnimatedPlate starts immediately on touch pointer down while paused', (tester) async {
    final realAnim = File('assets/plates/animated/pica-pica.webp');
    expect(realAnim.existsSync(), isTrue);

    final coord = PlateAnimationCoordinator(minStartGap: const Duration(seconds: 30));
    final art = PlateArt(
      heroStatic,
      const PlateCandidate('pica', ready: true, credit: 'test'),
      1.0,
      animatedFile: realAnim,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              height: 240,
              child: OrganicAnimatedPlate(
                art: art,
                width: 240,
                coordinator: coord,
              ),
            ),
          ),
        ),
      ),
    );

    expect(coord.activeCount, 0);
    expect(find.byType(Image), findsOneWidget);

    final touch = await tester.startGesture(tester.getCenter(find.byType(OrganicAnimatedPlate)));
    await tester.pump();

    for (var i = 0; i < 30; i++) {
      if (find.byType(Image).evaluate().isEmpty) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }

    expect(coord.activeCount, 1);
    expect(find.byType(RawImage), findsOneWidget);

    await touch.up();
    await tester.pumpWidget(const SizedBox());
    expect(coord.registeredCount, 0);
  });

  testWidgets('OrganicAnimatedPlate playTrigger starts paused at 0 and plays immediately on mount or increment',
      (tester) async {
    final realAnim = File('assets/plates/animated/strix-aluco.webp');
    expect(realAnim.existsSync(), isTrue);

    final coord = PlateAnimationCoordinator(minStartGap: const Duration(seconds: 30));
    final blocker = Object();
    coord.register(blocker);
    expect(coord.tryAcquire(blocker), isTrue);

    final art = PlateArt(
      heroStatic,
      const PlateCandidate('strix', ready: true, credit: 'test'),
      0.73,
      animatedFile: realAnim,
    );

    Widget buildWithTrigger(int trigger) => MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 240,
              height: 240,
              child: OrganicAnimatedPlate(
                art: art,
                width: 240,
                coordinator: coord,
                playTrigger: trigger,
              ),
            ),
          ),
        );

    // Mounted with playTrigger: 0 -> stays paused on still plate.
    await tester.pumpWidget(buildWithTrigger(0));
    expect(find.byType(Image), findsOneWidget);
    expect(coord.activeCount, 1);

    // Incrementing playTrigger 0 -> 1 bypasses coordinator and starts playing immediately.
    await tester.pumpWidget(buildWithTrigger(1));
    for (var i = 0; i < 30; i++) {
      if (find.byType(Image).evaluate().isEmpty) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(coord.activeCount, 2);
    expect(find.byType(Image), findsNothing);
    expect(find.byType(RawImage), findsOneWidget);

    await tester.pumpWidget(const SizedBox());

    // Newly mounted with playTrigger: 1 -> starts playing immediately without waiting for schedule.
    await tester.pumpWidget(buildWithTrigger(1));
    for (var i = 0; i < 30; i++) {
      if (find.byType(Image).evaluate().isEmpty) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(coord.activeCount, 2);
    expect(find.byType(Image), findsNothing);
    expect(find.byType(RawImage), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    coord.unregister(blocker);
    expect(coord.registeredCount, 0);
  });

  testWidgets('CollageView plays bird animation immediately on live entry and detectionTriggers increment',
      (tester) async {
    final owlAnim = File('assets/plates/animated/strix-aluco.webp');
    final magpieAnim = File('assets/plates/animated/pica-pica.webp');
    expect(owlAnim.existsSync(), isTrue);
    expect(magpieAnim.existsSync(), isTrue);

    final birds = [
      CollageBird('Strix aluco', 'Tawny Owl', 10, DateTime(2026, 12, 15, 10, 0)),
      CollageBird('Pica pica', 'Eurasian Magpie', 3, DateTime(2026, 12, 15, 9, 55)),
    ];
    final art = <String, PlateArt?>{
      'Strix aluco': PlateArt(
        heroStatic,
        const PlateCandidate('strix', ready: true, credit: 'test'),
        1.0,
        animatedFile: owlAnim,
      ),
      'Pica pica': PlateArt(
        sideStatic,
        const PlateCandidate('pica', ready: true, credit: 'test'),
        1.0,
        animatedFile: magpieAnim,
      ),
    };

    Widget buildScene({
      Set<String> live = const {},
      Map<String, int> detectionTriggers = const {},
    }) =>
        MaterialApp(
          home: Scaffold(
            body: CollageView(
              birds: birds,
              art: art,
              size: const Size(800, 600),
              sizeBy: 'calls',
              markAt: 'below',
              newest: 'Strix aluco',
              live: live,
              detectionTriggers: detectionTriggers,
              animatedPlates: 'all',
              liveGrace: const Duration(seconds: 5),
              onOpen: (_) {},
            ),
          ),
        );

    Finder plateFor(String path) => find.byWidgetPredicate(
          (w) => w is OrganicAnimatedPlate && w.art.animatedFile?.path == path,
        );

    await tester.pumpWidget(buildScene());
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.descendant(of: plateFor(owlAnim.path), matching: find.byType(Image)), findsOneWidget);
    expect(find.descendant(of: plateFor(magpieAnim.path), matching: find.byType(Image)), findsOneWidget);

    // Local live detection: Strix aluco enters `live` -> animates immediately even with liveGrace.
    await tester.pumpWidget(buildScene(live: {'Strix aluco'}));
    for (var i = 0; i < 30; i++) {
      if (find.descendant(of: plateFor(owlAnim.path), matching: find.byType(Image)).evaluate().isEmpty) {
        break;
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(find.descendant(of: plateFor(owlAnim.path), matching: find.byType(Image)), findsNothing);
    expect(find.descendant(of: plateFor(owlAnim.path), matching: find.byType(RawImage)), findsOneWidget);
    expect(find.descendant(of: plateFor(magpieAnim.path), matching: find.byType(Image)), findsOneWidget);

    // Remote / repeat detection trigger: Pica pica increments -> animates immediately too.
    await tester.pumpWidget(buildScene(live: {'Strix aluco'}, detectionTriggers: {'Pica pica': 1}));
    for (var i = 0; i < 30; i++) {
      if (find.descendant(of: plateFor(magpieAnim.path), matching: find.byType(Image)).evaluate().isEmpty) {
        break;
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(find.descendant(of: plateFor(magpieAnim.path), matching: find.byType(Image)), findsNothing);
    expect(find.descendant(of: plateFor(magpieAnim.path), matching: find.byType(RawImage)), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    expect(PlateAnimationCoordinator.instance.registeredCount, 0);
    expect(PlateAnimationCoordinator.instance.activeCount, 0);
  });
}
