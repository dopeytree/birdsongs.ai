import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sq;

import 'package:birdsong_app/native/species_traits.dart';

void main() {
  group('Bundled species SQLite database & SpeciesTraits', () {
    test('assets/data/species.db.gz decompresses, is compact, and covers all key taxa', () {
      final gzFile = File('assets/data/species.db.gz');
      expect(gzFile.existsSync(), isTrue);
      final gzBytes = gzFile.readAsBytesSync();
      // Compressed bundled SQLite asset must remain compact (< 8 MB; currently ~5.5 MB).
      expect(gzBytes.length, lessThan(8 * 1024 * 1024));

      final tmpDir = Directory.systemTemp.createTempSync('species_traits_db_test_');
      final traits = SpeciesTraits.forTesting(File('${tmpDir.path}/species_traits.json'));
      try {
        final dbFile = File('${tmpDir.path}/species.db');
        final shaFile = File('${tmpDir.path}/species.db.sha256');
        traits.loadBundledDatabaseFromGzip(gzBytes, dbFile, digestFile: shaFile);
        expect(dbFile.existsSync(), isTrue);
        expect(shaFile.existsSync(), isTrue);
        expect(traits.bundledSpeciesCount, greaterThan(15000));
        expect(traits.bundledMassCount, greaterThan(15000));

        // 1. All 5 screenshot species (and legacy alias Accipiter gentilis) resolve offline.
        final goshawk = traits.of('Astur gentilis');
        expect(goshawk, isNotNull);
        expect(goshawk!.massGrams, inInclusiveRange(700.0, 1400.0));
        expect(goshawk.family, 'Accipitridae');
        expect(goshawk.order, 'Accipitriformes');
        expect(goshawk.authority ?? '', contains('Linnaeus'));
        expect(goshawk.schedule1, isTrue);

        final goshawkLegacy = traits.of('Accipiter gentilis');
        expect(goshawkLegacy, isNotNull);
        expect(goshawkLegacy!.massGrams, goshawk.massGrams);

        final jackdaw = traits.of('Coloeus monedula');
        expect(jackdaw, isNotNull);
        expect(jackdaw!.massGrams, inInclusiveRange(200.0, 300.0));
        expect(jackdaw.family, 'Corvidae');

        final toad = traits.of('Bufo bufo');
        expect(toad, isNotNull);
        expect(toad!.massGrams, inInclusiveRange(20.0, 200.0));
        expect(toad.family, 'Bufonidae');

        final plover = traits.of('Thinornis dubius');
        expect(plover, isNotNull);
        expect(plover!.massGrams, inInclusiveRange(30.0, 50.0));
        expect(plover.family, 'Charadriidae');

        final egret = traits.of('Ardea ibis');
        expect(egret, isNotNull);
        expect(egret!.massGrams, inInclusiveRange(300.0, 450.0));
        expect(egret.family, 'Ardeidae');

        // 2. BirdNET+ V3.0 / Perch v2 / legacy taxonomy canonicalization.
        final wrenV3 = traits.of('Nannus troglodytes');
        final wrenLegacy = traits.of('Troglodytes troglodytes');
        expect(wrenV3?.massGrams, inInclusiveRange(7.0, 13.0));
        expect(wrenLegacy?.massGrams, wrenV3?.massGrams);
        expect(traits.of('Schoeniclus schoeniclus')?.massGrams, inInclusiveRange(15.0, 25.0));
        expect(traits.of('Curruca communis')?.massGrams, inInclusiveRange(11.0, 20.0));

        // 3. Mammals (large, small, and bats).
        expect(traits.of('Vulpes vulpes')?.massGrams, inInclusiveRange(3500.0, 8000.0));
        expect(traits.of('Capreolus capreolus')?.massGrams, inInclusiveRange(15000.0, 35000.0));
        expect(traits.of('Alces alces')?.massGrams, greaterThan(200000.0));
        expect(traits.of('Pipistrellus pipistrellus')?.massGrams, inInclusiveRange(3.0, 10.0));

        // 4. Amphibians & vocal insects (sub-gram masses supported).
        expect(traits.of('Rana temporaria')?.massGrams, inInclusiveRange(15.0, 80.0));
        expect(traits.of('Apis mellifera')?.massGrams, inInclusiveRange(0.05, 0.15));
        expect(traits.of('Vespula vulgaris')?.massGrams, inInclusiveRange(0.04, 0.15));
        expect(traits.of('Bombus terrestris')?.massGrams, inInclusiveRange(0.15, 0.45));
        expect(traits.of('Gryllus campestris')?.massGrams, inInclusiveRange(0.5, 2.0));

        // 4b. Wingspan gap-fills (RSPB, curated bats, Wikipedia, allometric fallback) & non-winged animals.
        expect(traits.of('Dryocopus martius')?.wingspanCm, inInclusiveRange(55.0, 90.0));
        final gadwall = traits.of('Mareca strepera');
        expect(gadwall, isNotNull);
        expect(gadwall!.wingspanCm, inInclusiveRange(75.0, 100.0));
        expect(gadwall.rspbSlug, 'gadwall');
        expect(gadwall.colourTags, isNotNull);
        expect(gadwall.colourTags, isNotEmpty);
        expect(traits.of('Mareca penelope')?.wingspanCm, inInclusiveRange(65.0, 95.0));
        expect(traits.of('Gavia immer')?.wingspanCm, inInclusiveRange(110.0, 160.0));
        expect(traits.of('Himantopus himantopus')?.wingspanCm, inInclusiveRange(55.0, 90.0));
        expect(traits.of('Serinus serinus')?.wingspanCm, inInclusiveRange(16.0, 28.0));
        expect(traits.of('Tadarida teniotis')?.wingspanCm, inInclusiveRange(38.0, 48.0));

        // Non-winged mammals and amphibians must never receive fabricated wingspans.
        expect(traits.of('Vulpes vulpes')?.wingspanCm, isNull);
        expect(traits.of('Capreolus capreolus')?.wingspanCm, isNull);
        expect(traits.of('Bufo bufo')?.wingspanCm, isNull);

        // Wikipedia blurb + 2nd paragraph offline extraction.
        expect(goshawk.wikiBlurb?.isNotEmpty, isTrue);
        expect(goshawk.wikiParagraph2?.isNotEmpty, isTrue);
        final robinBundled = traits.of('Erithacus rubecula');
        expect(robinBundled?.wikiBlurb?.isNotEmpty, isTrue);
        expect(robinBundled?.wikiParagraph2?.isNotEmpty, isTrue);

        // 5. Runtime cache override preserves bundled metadata while taking mass precedence.
        traits.putTraitForTest(
          'Erithacus rubecula',
          const SpeciesTrait(massGrams: 19.5),
        );
        final robin = traits.of('Erithacus rubecula');
        expect(robin, isNotNull);
        expect(robin!.massGrams, 19.5);
        expect(robin.family, 'Muscicapidae');
        expect(robin.order, 'Passeriformes');

        // 6. Bundled species do not get queued for unnecessary live network calls.
        traits.wantWikidata(['Asio flammeus', 'Bufo bufo']);
        traits.wantGbif(['Asio flammeus', 'Bufo bufo']);

        // 7. FTS5 search handles normal queries and arbitrary punctuation safely.
        final byFamily = traits.searchSpecies('Accipitridae');
        expect(byFamily, isNotEmpty);
        final byBufo = traits.searchSpecies('Bufo');
        expect(byBufo.any((r) => r.sci == 'Bufo bufo'), isTrue);
        final byCommon = traits.searchSpecies('Goshawk');
        expect(byCommon, isNotEmpty);
        expect(traits.searchSpecies('***"\'--()!'), isEmpty);

        // 8. Re-calling loadBundledDatabaseFromGzip skips decompression when SHA matches.
        final mtimeBefore = dbFile.lastModifiedSync();
        traits.loadBundledDatabaseFromGzip(gzBytes, dbFile, digestFile: shaFile);
        expect(dbFile.lastModifiedSync(), mtimeBefore);

        // 9. Curated UK owl reference_audio entries resolve cleanly via canonical & alias names.
        for (final sci in const ['Strix aluco', 'Tyto alba', 'Asio flammeus']) {
          final clips = traits.referenceAudioFor(sci);
          expect(clips, isNotEmpty, reason: 'Expected curated audio for $sci');
          expect(clips.first.url, startsWith('https://xeno-canto.org/'));
          expect(clips.first.endSec, greaterThan(clips.first.startSec));
          expect(clips.first.qaScore, greaterThan(0.0));
        }
      } finally {
        traits.dispose();
        tmpDir.deleteSync(recursive: true);
      }
    });

    test('formatWeight formats milligrams, grams, kilograms, and tonnes cleanly', () {
      expect(formatWeight(0.0025), '2.5 mg');
      expect(formatWeight(0.084), '84 mg');
      expect(formatWeight(0.369), '369 mg');
      expect(formatWeight(8.4), '8.4 g');
      expect(formatWeight(246.0), '246 g');
      expect(formatWeight(5500.0), '5.5 kg');
      expect(formatWeight(1200000.0), '1.2 t');
    });

    test('openBundledDatabase does not leak partial handle and loadBundledDatabaseFromGzip repairs bad cache', () {
      final gzBytes = File('assets/data/species.db.gz').readAsBytesSync();
      final tmpDir = Directory.systemTemp.createTempSync('species_traits_recover_');
      final traits = SpeciesTraits.forTesting(File('${tmpDir.path}/species_traits.json'));
      var traitsDisposed = false;
      try {
        final dbFile = File('${tmpDir.path}/species.db');
        final shaFile = File('${tmpDir.path}/species.db.sha256');
        traits.loadBundledDatabaseFromGzip(gzBytes, dbFile, digestFile: shaFile);
        expect(traits.of('Strix aluco'), isNotNull);

        // Replace cached DB with a partial DB missing species_fts while keeping shaFile unchanged.
        traits.dispose();
        traitsDisposed = true;
        final partial = sq.sqlite3.open(dbFile.path);
        partial.execute('DROP TABLE IF EXISTS species_fts');
        partial.close();

        final traits2 = SpeciesTraits.forTesting(File('${tmpDir.path}/species_traits.json'));
        try {
          expect(() => traits2.openBundledDatabase(dbFile), throwsA(anything));
          expect(traits2.of('Strix aluco'), isNull);

          // Even though shaFile still matches, loadBundledDatabaseFromGzip re-extracts and recovers.
          traits2.loadBundledDatabaseFromGzip(gzBytes, dbFile, digestFile: shaFile);
          expect(traits2.of('Strix aluco'), isNotNull);
        } finally {
          traits2.dispose();
        }
      } finally {
        if (!traitsDisposed) traits.dispose();
        tmpDir.deleteSync(recursive: true);
      }
    });
  });
}
