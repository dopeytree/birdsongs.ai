import 'dart:io';
import 'dart:typed_data';

import 'package:birdsong_app/main.dart' show ink, paper;
import 'package:birdsong_app/native/sonograph_grid.dart';
import 'package:birdsong_app/store/media.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';

void main() {
  testWidgets('SpectrogramBand opens full-screen viewer with common and Latin name and closes on X', (tester) async {
    final tmpDir = Directory.systemTemp.createTempSync('sono_band_test');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final bmpFile = File('${tmpDir.path}/robin.bmp')
      ..writeAsBytesSync(spectrogramBmp(Float32List(4800), 48000));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpectrogramBand(
            file: bmpFile,
            speciesName: 'European Robin',
            sciName: 'Erithacus rubecula',
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('European Robin'), findsNothing);
    await tester.tap(find.byType(SpectrogramBand));
    await tester.pumpAndSettle();

    expect(find.text('European Robin'), findsOneWidget);
    expect(find.text('Erithacus rubecula'), findsOneWidget);
    expect(find.byIcon(Symbols.close), findsOneWidget);

    await tester.tap(find.byIcon(Symbols.close));
    await tester.pumpAndSettle();

    expect(find.text('European Robin'), findsNothing);
    expect(find.text('Erithacus rubecula'), findsNothing);
  });

  testWidgets('SpectrogramBand inline invert button invokes callback', (tester) async {
    final tmpDir = Directory.systemTemp.createTempSync('sono_inv_test');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final bmpFile = File('${tmpDir.path}/robin.bmp')
      ..writeAsBytesSync(spectrogramBmp(Float32List(4800), 48000));
    var flips = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpectrogramBand(
            file: bmpFile,
            darkBackground: true,
            onToggleInvert: () => flips++,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byIcon(Symbols.contrast));
    expect(flips, 1);
  });

  test('SonographPalette provides 6 alpha-preserving styles and cycles through all', () {
    expect(SonographPalette.values.length, 6);
    expect(SonographPalette.dark.next, SonographPalette.warmDark);
    expect(SonographPalette.warmDark.next, SonographPalette.light);
    expect(SonographPalette.light.next, SonographPalette.magma);
    expect(SonographPalette.magma.next, SonographPalette.viridis);
    expect(SonographPalette.viridis.next, SonographPalette.ocean);
    expect(SonographPalette.ocean.next, SonographPalette.dark);

    expect(SonographPalette.dark.background, const Color(0xFF000000));
    expect(SonographPalette.dark.accentColor, const Color(0xFFFFFFFF));
    expect(SonographPalette.dark.rgbAt(0), (0, 0, 0));
    expect(SonographPalette.dark.rgbAt(255), (255, 255, 255));

    expect(SonographPalette.warmDark.background, ink);
    expect(SonographPalette.warmDark.accentColor, paper);
    expect(SonographPalette.warmDark.rgbAt(0), (42, 36, 28));
    expect(SonographPalette.warmDark.rgbAt(255), (239, 233, 216));

    final isLittle = Endian.host == Endian.little;
    for (final p in SonographPalette.values) {
      for (final isFile in [true, false]) {
        final m = p.colorMatrix(isFile: isFile);
        if (m != null) {
          expect(m.length, 20);
          // Alpha row must preserve alpha (0, 0, 0, 1, 0) for macOS Impeller safety.
          expect(m.sublist(15), [0.0, 0.0, 0.0, 1.0, 0.0]);
        }
      }
      final lut = p.rgbaLut(transparentZero: true);
      expect(lut.length, 256);
      // Silent pixel must be 100% transparent (0, 0, 0, 0) so premultiplied alpha never washes the ground.
      expect(lut[0], 0);
      for (var v = 0; v < 256; v++) {
        final w = lut[v];
        final r = isLittle ? (w & 0xFF) : ((w >> 24) & 0xFF);
        final g = isLittle ? ((w >> 8) & 0xFF) : ((w >> 16) & 0xFF);
        final b = isLittle ? ((w >> 16) & 0xFF) : ((w >> 8) & 0xFF);
        final a = isLittle ? ((w >> 24) & 0xFF) : (w & 0xFF);
        expect(r, lessThanOrEqualTo(a));
        expect(g, lessThanOrEqualTo(a));
        expect(b, lessThanOrEqualTo(a));
      }
    }
    final darkLut = SonographPalette.dark.rgbaLut(transparentZero: true);
    final darkPeak = darkLut[255];
    final darkR = isLittle ? (darkPeak & 0xFF) : ((darkPeak >> 24) & 0xFF);
    final darkG = isLittle ? ((darkPeak >> 8) & 0xFF) : ((darkPeak >> 16) & 0xFF);
    final darkB = isLittle ? ((darkPeak >> 16) & 0xFF) : ((darkPeak >> 8) & 0xFF);
    final darkA = isLittle ? ((darkPeak >> 24) & 0xFF) : (darkPeak & 0xFF);
    expect((darkR, darkG, darkB, darkA), (255, 255, 255, 255));

    final warmDarkLut = SonographPalette.warmDark.rgbaLut(transparentZero: true);
    final warmDarkPeak = warmDarkLut[255];
    final peakR = isLittle ? (warmDarkPeak & 0xFF) : ((warmDarkPeak >> 24) & 0xFF);
    final peakA = isLittle ? ((warmDarkPeak >> 24) & 0xFF) : (warmDarkPeak & 0xFF);
    expect(peakR, greaterThan(200));
    expect(peakA, greaterThan(200));

    // Multi-stop palettes must NOT be collinear (midpoint hue diverges from endpoints).
    for (final p in const [SonographPalette.magma, SonographPalette.viridis, SonographPalette.ocean]) {
      final c0 = p.rgbAt(0);
      final cMid = p.rgbAt(128);
      final cEnd = p.rgbAt(255);
      final linR = (c0.$1 + cEnd.$1) / 2.0;
      final linG = (c0.$2 + cEnd.$2) / 2.0;
      final linB = (c0.$3 + cEnd.$3) / 2.0;
      final dist = (cMid.$1 - linR).abs() + (cMid.$2 - linG).abs() + (cMid.$3 - linB).abs();
      expect(dist, greaterThan(40.0), reason: '${p.name} midpoint must diverge from linear tint');
    }
  });

  test('remapSpectrogramBmp produces valid 24-bit multi-hue BMP', () {
    final samples = Float32List(48000);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = (i % 24 == 0) ? 0.6 : 0.02;
    }
    final src = spectrogramBmp(samples, 48000);
    final magma = remapSpectrogramBmp(src, SonographPalette.magma);
    expect(magma, isNotNull);
    expect(magma!.length, src.length);
    expect(magma[0], 0x42);
    expect(magma[1], 0x4D);
    expect(magma, isNot(equals(src)));
  });

  testWidgets('SpectrogramBand uses bottom-aligned fitWidth rather than squashing with BoxFit.fill', (tester) async {
    final tmpDir = Directory.systemTemp.createTempSync('sono_align_test');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final bmpFile = File('${tmpDir.path}/robin.bmp')
      ..writeAsBytesSync(spectrogramBmp(Float32List(4800), 48000));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpectrogramBand(
            file: bmpFile,
            palette: SonographPalette.magma,
            height: 120,
          ),
        ),
      ),
    );
    await tester.pump();
    final img = tester.widget<Image>(find.byType(Image));
    expect(img.fit, BoxFit.fitWidth);
    expect(img.alignment, Alignment.bottomCenter);
  });

  testWidgets('Full-screen spectrogram viewer cycles and selects across all 6 styles, dark bg, and play icon',
      (tester) async {
    final tmpDir = Directory.systemTemp.createTempSync('sono_styles_test');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final bmpFile = File('${tmpDir.path}/owl.bmp')
      ..writeAsBytesSync(spectrogramBmp(Float32List(4800), 48000));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpectrogramBand(
            file: bmpFile,
            audioUrl: 'https://example.org/owl.mp3',
            speciesName: 'Short-eared Owl',
            sciName: 'Asio flammeus',
            palette: SonographPalette.dark,
            showPlayButton: true,
          ),
        ),
      ),
    );
    await tester.pump();
    // Inline bottom-left Play button is shown directly on SpectrogramBand.
    expect(find.byIcon(Symbols.play_arrow), findsOneWidget);
    await tester.tap(find.byType(SpectrogramBand));
    await tester.pumpAndSettle();

    // Pure black background for default Dark palette, white text, and borderless play button.
    final darkScaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
    expect(darkScaffold.backgroundColor, const Color(0xFF000000));
    expect(tester.widget<Text>(find.text('Short-eared Owl')).style?.color, paper);
    expect(find.byIcon(Symbols.play_arrow), findsOneWidget);

    await tester.tap(find.byIcon(Symbols.contrast));
    await tester.pump();
    expect(find.text('Sonograph: Warm Dark'), findsOneWidget);
    final warmDarkScaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
    expect(warmDarkScaffold.backgroundColor, ink);
    expect(tester.widget<Text>(find.text('Short-eared Owl')).style?.color, paper);

    await tester.tap(find.byIcon(Symbols.contrast));
    await tester.pump();
    expect(find.text('Sonograph: Light'), findsOneWidget);
    final lightScaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
    expect(lightScaffold.backgroundColor, paper);
    expect(tester.widget<Text>(find.text('Short-eared Owl')).style?.color, ink);

    await tester.tap(find.byIcon(Symbols.contrast));
    await tester.pump();
    expect(find.text('Sonograph: Magma'), findsOneWidget);
    await tester.tap(find.byIcon(Symbols.contrast));
    await tester.pump();
    expect(find.text('Sonograph: Viridis'), findsOneWidget);
    await tester.tap(find.byIcon(Symbols.contrast));
    await tester.pump();
    expect(find.text('Sonograph: Ocean'), findsOneWidget);
    await tester.tap(find.byIcon(Symbols.contrast));
    await tester.pump();
    expect(find.text('Sonograph: Dark'), findsOneWidget);
  });

  test('computeSonographGridLayout centres small counts and scrolls large lists', () {
    final four = computeSonographGridLayout(count: 4, maxWidth: 1000, maxHeight: 600);
    expect(four.fitsOnScreen, isTrue);
    expect(four.columns, 2);
    expect(four.rows, 2);

    final two = computeSonographGridLayout(count: 2, maxWidth: 1000, maxHeight: 600);
    expect(two.fitsOnScreen, isTrue);
    expect(two.columns, 2);
    expect(two.rows, 1);

    final one = computeSonographGridLayout(count: 1, maxWidth: 1000, maxHeight: 600);
    expect(one.fitsOnScreen, isTrue);
    expect(one.columns, 1);
    expect(one.rows, 1);

    final many = computeSonographGridLayout(count: 60, maxWidth: 1000, maxHeight: 600);
    expect(many.fitsOnScreen, isFalse);
  });

  testWidgets('SonographSpeciesGrid renders contrasting text for black and white modes and opens full-screen viewer',
      (tester) async {
    final tmpDir = Directory.systemTemp.createTempSync('sono_grid_test');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final bmpFile = File('${tmpDir.path}/wren.bmp')
      ..writeAsBytesSync(spectrogramBmp(Float32List(4800), 48000));

    // Mode 1: black box -> white (paper) text.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SonographSpeciesGrid(
            items: [
              SonographGridItem(
                sci: 'Troglodytes troglodytes',
                common: 'Eurasian Wren',
                fallbackFile: bmpFile,
                fallbackAudioUrl: 'https://example.org/wren.mp3',
              ),
            ],
            darkBackground: true,
            loadSonogram: (_) async => bmpFile,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final darkLabel = tester.widget<Text>(find.text('Eurasian Wren'));
    expect(darkLabel.style?.color, paper);
    expect(find.byIcon(Symbols.play_arrow), findsOneWidget);

    // Mode 2: white/paper box -> dark (ink) text.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SonographSpeciesGrid(
            items: [
              SonographGridItem(
                sci: 'Troglodytes troglodytes',
                common: 'Eurasian Wren',
                fallbackFile: bmpFile,
                fallbackAudioUrl: 'https://example.org/wren.mp3',
              ),
            ],
            darkBackground: false,
            loadSonogram: (_) async => bmpFile,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final lightLabel = tester.widget<Text>(find.text('Eurasian Wren'));
    expect(lightLabel.style?.color, ink);

    await tester.tap(find.text('Eurasian Wren'));
    await tester.pumpAndSettle();

    expect(find.text('Troglodytes troglodytes'), findsOneWidget);
    expect(find.byIcon(Symbols.close), findsOneWidget);
  });

  test('SonographGridMode.next cycles all 7 styles and off with matching notifications', () {
    expect(SonographGridMode.off.next, SonographGridMode.dark);
    expect(SonographGridMode.dark.next, SonographGridMode.warmDark);
    expect(SonographGridMode.warmDark.next, SonographGridMode.light);
    expect(SonographGridMode.light.next, SonographGridMode.magma);
    expect(SonographGridMode.magma.next, SonographGridMode.viridis);
    expect(SonographGridMode.viridis.next, SonographGridMode.ocean);
    expect(SonographGridMode.ocean.next, SonographGridMode.off);

    expect(SonographGridMode.dark.notificationLabel, 'Sonograph: Dark');
    expect(SonographGridMode.warmDark.notificationLabel, 'Sonograph: Warm Dark');
    expect(SonographGridMode.light.notificationLabel, 'Sonograph: Light');
    expect(SonographGridMode.magma.notificationLabel, 'Sonograph: Magma');
    expect(SonographGridMode.viridis.notificationLabel, 'Sonograph: Viridis');
    expect(SonographGridMode.ocean.notificationLabel, 'Sonograph: Ocean');
    expect(SonographGridMode.off.notificationLabel, 'Sonograph: Off');
  });

  testWidgets('SpectrogramBand handles white-on-black WebP polarity cleanly in Dark, Warm Dark, and Light modes',
      (tester) async {
    final tmpDir = Directory.systemTemp.createTempSync('sono_webp_test');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    // Minimal 1x1 lossless WebP payload (enough to test widget tree & ColorFilter wiring).
    final webpFile = File('${tmpDir.path}/strix-aluco.webp')
      ..writeAsBytesSync(const <int>[
        0x52, 0x49, 0x46, 0x46, 0x1a, 0x00, 0x00, 0x00,
        0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x4c,
        0x0d, 0x00, 0x00, 0x00, 0x2f, 0x00, 0x00, 0x00,
        0x10, 0x07, 0x10, 0x11, 0x11, 0x88, 0x88, 0xfe,
        0x07, 0x00,
      ]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpectrogramBand(
            file: webpFile,
            palette: SonographPalette.dark,
            height: 120,
          ),
        ),
      ),
    );
    await tester.pump();
    // Dark mode renders pure white-on-black WebP natively without ColorFiltered.
    expect(find.byType(ColorFiltered), findsNothing);
    expect(
      tester.widget<ColoredBox>(find.descendant(of: find.byType(ClipRRect), matching: find.byType(ColoredBox))).color,
      const Color(0xFF000000),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpectrogramBand(
            file: webpFile,
            palette: SonographPalette.warmDark,
            height: 120,
          ),
        ),
      ),
    );
    await tester.pump();
    // Warm Dark mode maps pure white-on-black WebP to #EFE9D8 on #2A241C.
    expect(tester.widget<ColorFiltered>(find.byType(ColorFiltered)).colorFilter, SpectrogramBand.pureToInkFilter);
    expect(
      tester.widget<ColoredBox>(find.descendant(of: find.byType(ClipRRect), matching: find.byType(ColoredBox))).color,
      ink,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpectrogramBand(
            file: webpFile,
            palette: SonographPalette.light,
            height: 120,
          ),
        ),
      ),
    );
    await tester.pump();
    // Light mode applies pureToPaperFilter to invert #000000 -> #EFE9D8 and #FFFFFF -> #2A241C.
    final filtered = tester.widget<ColorFiltered>(find.byType(ColorFiltered));
    expect(filtered.colorFilter, SpectrogramBand.pureToPaperFilter);

    // Existing .bmp files map warm paper to pure black/white in Dark mode, use warmInvertFilter in Warm Dark, and none in Light mode.
    final bmpFile = File('${tmpDir.path}/robin.bmp')
      ..writeAsBytesSync(spectrogramBmp(Float32List(4800), 48000));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpectrogramBand(
            file: bmpFile,
            palette: SonographPalette.dark,
            height: 120,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.widget<ColorFiltered>(find.byType(ColorFiltered)).colorFilter, SpectrogramBand.paperToPureFilter);
    expect(
      tester.widget<ColoredBox>(find.descendant(of: find.byType(ClipRRect), matching: find.byType(ColoredBox))).color,
      const Color(0xFF000000),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpectrogramBand(
            file: bmpFile,
            palette: SonographPalette.warmDark,
            height: 120,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.widget<ColorFiltered>(find.byType(ColorFiltered)).colorFilter, SpectrogramBand.warmInvertFilter);
    expect(
      tester.widget<ColoredBox>(find.descendant(of: find.byType(ClipRRect), matching: find.byType(ColoredBox))).color,
      ink,
    );
  });
}
