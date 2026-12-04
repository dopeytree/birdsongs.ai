import 'package:birdsong_app/native/collage_view.dart';
import 'package:birdsong_app/native/native_plate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('collageShowingKey stays identical with empty filters and ignores species count', () {
    final base = '12|cutout|';
    final k1 = collageShowingKey(base, sizeBy: 'time');
    final k2 = collageShowingKey(base, sizeBy: 'time', searchQuery: '   ', tagIds: const []);
    expect(k1, base);
    expect(k2, k1);

    final eq1 = collageShowingKey(base, sizeBy: 'equal');
    final eq2 = collageShowingKey(base, sizeBy: 'equal', searchQuery: ' ', tagIds: const ['  ']);
    expect(eq1, '$base|equal');
    expect(eq2, eq1);

    // Changes on session/style, view mode, search query, or tag selection.
    expect(collageShowingKey('13|cutout|', sizeBy: 'time'), isNot(k1));
    expect(collageShowingKey(base, sizeBy: 'calls', searchQuery: 'robin'), isNot(k1));
    expect(collageShowingKey(base, sizeBy: 'time', tagIds: const ['thrushes']), isNot(k1));
    expect(
      collageShowingKey(base, sizeBy: 'time', tagIds: const ['owls', 'raptors']),
      collageShowingKey(base, sizeBy: 'time', tagIds: const ['raptors', 'owls']),
    );
  });

  testWidgets('adding a newly detected species preserves existing CollageView and bird state', (tester) async {
    final bird1 = CollageBird('Erithacus rubecula', 'European Robin', 1, DateTime(2026, 12, 3, 9, 0));
    final bird2 = CollageBird('Turdus merula', 'Common Blackbird', 1, DateTime(2026, 12, 3, 9, 1));
    const baseShowing = '1|cutout|';

    Widget buildHost(List<CollageBird> birds) {
      final showing = collageShowingKey(baseShowing, sizeBy: 'time');
      return MaterialApp(
        home: Scaffold(
          body: ZoomableCollage(
            key: ValueKey('$showing|time'),
            size: const Size(500, 360),
            allPlatforms: true,
            onHold: (_) {},
            child: CollageView(
              birds: birds,
              art: {for (final b in birds) b.sci: null},
              size: const Size(500, 360),
              sizeBy: 'time',
              markAt: 'below',
              newest: birds.last.sci,
              live: {birds.last.sci},
              onOpen: (_) {},
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildHost([bird1]));
    await tester.pump(const Duration(seconds: 1));

    final initialCollageState = tester.state(find.byType(CollageView));
    final initialRobinState = tester.state(
      find
          .descendant(
            of: find.byKey(const ValueKey('Erithacus rubecula')),
            matching: find.byWidgetPredicate((w) => w is StatefulWidget),
          )
          .first,
    );
    final initialRobinFade = tester.widget<FadeTransition>(
      find
          .descendant(
            of: find.byKey(const ValueKey('Erithacus rubecula')),
            matching: find.byType(FadeTransition),
          )
          .first,
    );
    expect(initialRobinFade.opacity.value, closeTo(1.0, 0.01));

    // A second species arrives during live recording: CollageView and _Bird
    // states are preserved and the existing bird does not reset to opacity 0.
    await tester.pumpWidget(buildHost([bird1, bird2]));
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.state(find.byType(CollageView)), same(initialCollageState));
    expect(
      tester.state(
        find
            .descendant(
              of: find.byKey(const ValueKey('Erithacus rubecula')),
              matching: find.byWidgetPredicate((w) => w is StatefulWidget),
            )
            .first,
      ),
      same(initialRobinState),
    );
    final robinFadeAfter = tester.widget<FadeTransition>(
      find
          .descendant(
            of: find.byKey(const ValueKey('Erithacus rubecula')),
            matching: find.byType(FadeTransition),
          )
          .first,
    );
    expect(robinFadeAfter.opacity.value, closeTo(1.0, 0.01));
    expect(find.byKey(const ValueKey('Turdus merula')), findsOneWidget);
  });

  testWidgets('liveGrace throttles rapid detection reshuffles to at most once every 5s', (tester) async {
    final bird1 = CollageBird('Erithacus rubecula', 'European Robin', 1, DateTime(2026, 12, 3, 9, 0));
    final bird2 = CollageBird('Turdus merula', 'Common Blackbird', 1, DateTime(2026, 12, 3, 9, 1));
    final bird3 = CollageBird('Parus major', 'Great Tit', 1, DateTime(2026, 12, 3, 9, 2));

    Widget buildHost(List<CollageBird> birds) => MaterialApp(
          home: Scaffold(
            body: CollageView(
              birds: birds,
              art: {for (final b in birds) b.sci: null},
              size: const Size(500, 360),
              sizeBy: 'time',
              markAt: 'below',
              newest: birds.last.sci,
              live: {birds.last.sci},
              liveGrace: const Duration(seconds: 5),
              onOpen: (_) {},
            ),
          ),
        );

    await tester.pumpWidget(buildHost([bird1]));
    await tester.pump(const Duration(seconds: 1));

    // First new arrival commits immediately and starts the 5 s grace window.
    await tester.pumpWidget(buildHost([bird1, bird2]));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('Turdus merula')), findsOneWidget);

    // Another arrival 1 s later is held back until the 5 s grace window elapses.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(buildHost([bird1, bird2, bird3]));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const ValueKey('Parus major')), findsNothing);

    // After the remaining grace period completes, the third bird glides in.
    await tester.pump(const Duration(seconds: 3));
    expect(find.byKey(const ValueKey('Parus major')), findsOneWidget);
    // Drain the follow-up grace timer before test teardown.
    await tester.pump(const Duration(seconds: 6));
  });
}
