import 'dart:io';

import 'package:birdsong_app/engine/geo_advisor.dart';
import 'package:birdsong_app/engine/model_catalog.dart';
import 'package:birdsong_app/engine/model_manager.dart';
import 'package:birdsong_app/native/codex_catalog.dart';
import 'package:birdsong_app/native/plate_library.dart';
import 'package:birdsong_app/native/species_sort.dart';
import 'package:birdsong_app/store/detection_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('CodexCatalog merges installed labels, filters non-animals, and overlays heard counts', () async {
    final tmp = await Directory.systemTemp.createTemp('birdsongs_codex_test_');
    addTearDown(() => tmp.delete(recursive: true));

    final modelsDir = await Directory('${tmp.path}/models').create(recursive: true);
    final models = ModelManager(modelsDir);
    await models.fileFor(sharedNames).writeAsString([
      'sci_name;com_name;class',
      'Erithacus rubecula;European Robin;Aves',
      'Tyto alba;Barn Owl;Aves',
      'Engine;Engine;Human/Noise',
      'Corvus corax;Common Raven;Aves',
    ].join('\n'));

    final store = await DetectionStore.open(tmp);
    final ses = await store.startSession(at: DateTime(2026, 11, 25, 7, 30));
    await store.add(
      model: 'bnl-v3-10k',
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      confidence: 0.91,
      at: DateTime(2026, 11, 25, 7, 35),
    );
    await store.endSession(ses, at: DateTime(2026, 11, 25, 7, 45));
    await store.flush();

    final list = await CodexCatalog.load(
      models: models,
      store: store,
      allowDownloadLabels: false,
    );
    expect(list.length, 3);
    expect(list.map((s) => s.sci), isNot(contains('Engine')));
    final robin = list.firstWhere((s) => s.sci == 'Erithacus rubecula');
    expect(robin.heard, isTrue);
    expect(robin.heardCount, 1);
    final owl = list.firstWhere((s) => s.sci == 'Tyto alba');
    expect(owl.heard, isFalse);

    store.dispose();
  });

  test('GeoAdvisor likelihood tiers format cleanly', () {
    expect(GeoAdvisor.likelihoodLabel(0.52), 'Very likely');
    expect(GeoAdvisor.likelihoodLabel(0.18), 'Likely');
    expect(GeoAdvisor.likelihoodLabel(0.05), 'Uncommon');
    expect(GeoAdvisor.likelihoodLabel(0.01), 'Rare here today');
    expect(GeoAdvisor.formatLikelihood(0.48), 'Very likely (48%)');
    expect(GeoAdvisor.formatLikelihood(0.002), 'Rare here today (<1%)');
  });

  test('formatCompactCount formats small and large species counts cleanly', () {
    expect(formatCompactCount(20), '20');
    expect(formatCompactCount(200), '200');
    expect(formatCompactCount(999), '999');
    expect(formatCompactCount(1000), '1k');
    expect(formatCompactCount(1240), '1.2k');
    expect(formatCompactCount(10048), '10k');
    expect(formatCompactCount(20100), '20k');
  });

  test('PlateLibrary.resolveCutoutSlug bridges BirdNET+ V3.0 taxonomy renames to Fugleramme slugs', () {
    const slugs = {
      'erithacus-rubecula',
      'emberiza-schoeniclus',
      'troglodytes-troglodytes',
      'setophaga-petechia',
      'icterus-bullockii',
      'acanthis-cabaret',
      'sylvia-communis',
    };
    expect(PlateLibrary.resolveCutoutSlug('Erithacus rubecula', slugs, const {}), 'erithacus-rubecula');
    expect(PlateLibrary.resolveCutoutSlug('Schoeniclus schoeniclus', slugs, const {}), 'emberiza-schoeniclus');
    expect(PlateLibrary.resolveCutoutSlug('Nannus troglodytes', slugs, const {}), 'troglodytes-troglodytes');
    expect(PlateLibrary.resolveCutoutSlug('Setophaga aestiva', slugs, const {}), 'setophaga-petechia');
    expect(PlateLibrary.resolveCutoutSlug('Icterus bullockiorum', slugs, const {}), 'icterus-bullockii');
    expect(PlateLibrary.resolveCutoutSlug('Acanthis flammea', slugs, const {}), 'acanthis-cabaret');
    expect(PlateLibrary.resolveCutoutSlug('Curruca communis', slugs, const {}), 'sylvia-communis');
    expect(PlateLibrary.resolveCutoutSlug('Unknown species', slugs, const {}), isNull);
  });
}
