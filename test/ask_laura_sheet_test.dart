import 'dart:io';
import 'dart:typed_data';

import 'package:birdsong_app/engine/bird_guide.dart';
import 'package:birdsong_app/engine/bird_speech.dart';
import 'package:birdsong_app/engine/geo_advisor.dart';
import 'package:birdsong_app/engine/model_manager.dart';
import 'package:birdsong_app/native/species_traits.dart';
import 'package:birdsong_app/settings.dart';
import 'package:birdsong_app/store/detection_store.dart';
import 'package:birdsong_app/ui/ask_laura_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';

class _FakeSpeechDriver implements SpeechDriver {
  final List<String> spokenTexts = [];
  int stopCalls = 0;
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
  Future<void> stop() async {
    stopCalls += 1;
  }

  @override
  Future<void> dispose() async {}

  @override
  void setOnSpeakDone(SpeakDoneCallback? handler) => onDone = handler;
}

class _FakeGuide extends BirdGuide {
  _FakeGuide({required super.store, required super.geo});

  final List<String> asked = [];
  final List<GuideTurn> _localHistory = [];

  @override
  Future<GuideAnswer> ask(String rawQuestion) async {
    asked.add(rawQuestion);
    late GuideAnswer ans;
    if (rawQuestion.toLowerCase() == 'tony owl') {
      ans = const GuideAnswer(
        text: 'Tawny owls haunt mature woodland after dusk, calling with a ringing hoo-oo.',
        spokenText: 'Tawny owls haunt mature woodland after dusk, calling with a ringing hoo-oo.',
        species: (sci: 'Strix aluco', common: 'Tawny Owl'),
        sources: ['Species DB', 'Your walks'],
        correctedFrom: 'tony owl',
      );
    } else if (rawQuestion.toLowerCase() == 'blargle owl') {
      ans = const GuideAnswer(
        text: "I heard 'blargle owl' and wasn't sure which bird you meant. Did you mean Tawny Owl or Barn Owl?",
        spokenText: "I heard 'blargle owl' and wasn't sure which bird you meant. Did you mean Tawny Owl or Barn Owl?",
        suggestions: [
          (sci: 'Strix aluco', common: 'Tawny Owl'),
          (sci: 'Tyto alba', common: 'Barn Owl'),
        ],
      );
    } else {
      ans = const GuideAnswer(
        text: 'Tawny owls haunt mature woodland after dusk, calling with a ringing hoo-oo.',
        spokenText: 'Tawny owls haunt mature woodland after dusk, calling with a ringing hoo-oo.',
        species: (sci: 'Strix aluco', common: 'Tawny Owl'),
        sources: ['Species DB', 'Your walks'],
      );
    }
    _localHistory.add(GuideTurn(role: 'user', text: rawQuestion));
    _localHistory.add(GuideTurn(
      role: 'assistant',
      text: ans.text,
      species: ans.species,
      sources: ans.sources,
      correctedFrom: ans.correctedFrom,
      suggestions: ans.suggestions,
    ));
    return ans;
  }

  @override
  List<GuideTurn> get history => List.unmodifiable(_localHistory);
}

void main() {
  late Directory root;
  late Directory modelsDir;
  late Settings settings;
  late ModelManager models;
  late DetectionStore store;
  late GeoAdvisor geo;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ask_laura_widget_');
    modelsDir = Directory('${root.path}/models');
    final bundleDir = Directory('${modelsDir.path}/${BirdSpeech.bundleDirName}');
    Directory('${bundleDir.path}/voices').createSync(recursive: true);
    File('${bundleDir.path}/bundle.json').writeAsStringSync('{}');
    File('${bundleDir.path}/tokenizer.json').writeAsStringSync('{}');
    File('${bundleDir.path}/voices/Laura.safetensors').writeAsBytesSync([1, 2, 3, 4]);
    settings = await Settings.load(root);
    models = ModelManager(modelsDir);
    store = await DetectionStore.open(root);
    geo = GeoAdvisor(settings, models, store);
  });

  tearDown(() async {
    geo.dispose();
    await store.flush();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  testWidgets('AskLauraSheet submits starter prompt, shows reply & sources, and speaks reply',
      (tester) async {
    final driver = _FakeSpeechDriver();
    final speech = BirdSpeech(
      modelsDir,
      driver: driver,
      loadAsset: (_) async => ByteData.sublistView(Uint8List.fromList([1, 2, 3, 4])),
    );
    await speech.checkSupported();
    final guide = _FakeGuide(store: store, geo: geo);

    String? openedSci;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AskLauraSheet.parts(
            speech: speech,
            store: store,
            geo: geo,
            traits: SpeciesTraits.forTesting(File('${root.path}/traits.json')),
            guideOverride: guide,
            canGenerateReplyOverride: () async => true,
            startListeningOverride: () async => true,
            stopListeningOverride: () async {},
            onOpenSpecies: (sci, common) => openedSci = sci,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Ask Laura'), findsOneWidget);
    expect(find.text('On-device field guide · Apple Intelligence'), findsOneWidget);
    expect(find.text('Tell me about Tawny Owls'), findsOneWidget);

    await tester.tap(find.text('Tell me about Tawny Owls'));
    await tester.pumpAndSettle();

    expect(guide.asked, ['Tell me about Tawny Owls']);
    expect(
      find.text('Tawny owls haunt mature woodland after dusk, calling with a ringing hoo-oo.'),
      findsOneWidget,
    );
    expect(find.text('Species DB · Your walks'), findsOneWidget);
    expect(driver.spokenTexts, isNotEmpty);

    await tester.tap(find.text('Tawny Owl'));
    expect(openedSci, 'Strix aluco');
  });

  testWidgets('AskLauraSheet blocks voice mic while BirdWatch is recording', (tester) async {
    final driver = _FakeSpeechDriver();
    final speech = BirdSpeech(modelsDir, driver: driver);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AskLauraSheet.parts(
            speech: speech,
            store: store,
            geo: geo,
            isListeningBlocked: () => true,
            canGenerateReplyOverride: () async => false,
            startListeningOverride: () async => true,
            stopListeningOverride: () async {},
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byIcon(Symbols.mic));
    await tester.pump();

    expect(
      find.text('Stop bird listening to use the mic, or type your question.'),
      findsOneWidget,
    );
  });

  testWidgets('AskLauraSheet displays heard-correction caption and clickable suggestion chips',
      (tester) async {
    final driver = _FakeSpeechDriver();
    final speech = BirdSpeech(modelsDir, driver: driver);
    final guide = _FakeGuide(store: store, geo: geo);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AskLauraSheet.parts(
            speech: speech,
            store: store,
            geo: geo,
            guideOverride: guide,
            canGenerateReplyOverride: () async => false,
            startListeningOverride: () async => true,
            stopListeningOverride: () async {},
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.enterText(find.byType(TextField), 'tony owl');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();

    expect(find.text('Heard “tony owl” · showing Tawny Owl'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'blargle owl');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();

    expect(find.text('Barn Owl'), findsOneWidget);
    await tester.tap(find.text('Barn Owl'));
    await tester.pumpAndSettle();

    expect(guide.asked, ['tony owl', 'blargle owl', 'Tell me about Barn Owl']);
  });
}
