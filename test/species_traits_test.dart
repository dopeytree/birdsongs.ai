import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:birdsong_app/native/species_traits.dart';

void main() {
  group('Bundled species weights dataset & SpeciesTraits fallback', () {
    test('assets/data/species_weights.json parses and includes Short-eared Owl', () {
      final file = File('assets/data/species_weights.json');
      expect(file.existsSync(), isTrue);

      final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      expect(decoded.length, greaterThan(5000));

      final owlMass = (decoded['Asio flammeus'] as num?)?.toDouble();
      expect(owlMass, isNotNull);
      expect(owlMass!, inInclusiveRange(200.0, 500.0));

      expect((decoded['Erithacus rubecula'] as num?)?.toDouble(), inInclusiveRange(10.0, 30.0));
      expect((decoded['Cyanocitta cristata'] as num?)?.toDouble(), inInclusiveRange(60.0, 120.0));
      expect((decoded['Pipistrellus pipistrellus'] as num?)?.toDouble(), inInclusiveRange(3.0, 10.0));
    });

    test('SpeciesTraits.of merges bundled mass for uncached and partially cached species', () {
      final tmpDir = Directory.systemTemp.createTempSync('species_traits_test_');
      try {
        final traits = SpeciesTraits.forTesting(File('${tmpDir.path}/species_traits.json'));
        traits.loadBundledMassFromJson(File('assets/data/species_weights.json').readAsStringSync());
        expect(traits.bundledMassCount, greaterThan(5000));

        // 1. Completely uncached species receives bundled mass immediately.
        final owl = traits.of('Asio flammeus');
        expect(owl, isNotNull);
        expect(owl!.massGrams, inInclusiveRange(200.0, 500.0));

        // 2. Cached species with null massGrams receives bundled mass while preserving fields.
        traits.putTraitForTest(
          'Erithacus rubecula',
          const SpeciesTrait(
            wingspanCm: 21.0,
            iucnRank: 1,
            order: 'Passeriformes',
            family: 'Muscicapidae',
            region: 'Europe',
          ),
        );
        final robin = traits.of('Erithacus rubecula');
        expect(robin, isNotNull);
        expect(robin!.massGrams, inInclusiveRange(10.0, 30.0));
        expect(robin.wingspanCm, 21.0);
        expect(robin.family, 'Muscicapidae');
        expect(robin.region, 'Europe');

        // 3. Cached massGrams takes precedence over bundled fallback.
        traits.putTraitForTest(
          'Cyanocitta cristata',
          const SpeciesTrait(massGrams: 92.5, family: 'Corvidae'),
        );
        final jay = traits.of('Cyanocitta cristata');
        expect(jay!.massGrams, 92.5);
        expect(jay.family, 'Corvidae');
      } finally {
        tmpDir.deleteSync(recursive: true);
      }
    });
  });
}
