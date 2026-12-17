import 'dart:convert';
import 'dart:io';

import 'package:birdsong_app/native/plate_library.dart';
import 'package:birdsong_app/native/species_sort.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a plate of the right bird on plain paper beats a famous hand on another', () {
    const sci = 'Erithacus rubecula', common = 'European Robin';
    final right = PlateLibrary.scorePlate('Erithacus rubecula Naumann.jpg', sci, common);
    final other = PlateLibrary.scorePlate('Gould Birds of Europe plate 12.jpg', sci, common);
    expect(right, greaterThan(other));
  });

  test('maps, stamps, eggs and sound files are passed over', () {
    for (final t in [
      'Erithacus rubecula distribution map.png',
      'Robin stamp 1966.jpg',
      'Erithacus rubecula egg.jpg',
      'Erithacus rubecula song.ogg',
    ]) {
      expect(PlateLibrary.scorePlate(t, 'Erithacus rubecula', 'European Robin'), -1, reason: t);
    }
  });

  test('two creatures to a page score lower than one', () {
    const sci = 'Turdus merula', common = 'Common Blackbird';
    expect(PlateLibrary.scorePlate('Turdus merula Keulemans.jpg', sci, common),
        greaterThan(PlateLibrary.scorePlate('Turdus merula and Turdus pilaris Keulemans.jpg', sci, common)));
  });

  test('skulls, wings and eggs: passed over, or offered but never first', () {
    const sci = 'Erithacus rubecula', common = 'European Robin';
    expect(PlateLibrary.plateKind('Erithacus rubecula eggs Naumann.jpg'), 'egg');
    expect(PlateLibrary.plateKind('Skull of a robin.jpg'), 'skull');
    expect(PlateLibrary.plateKind('Erithacus rubecula Naumann.jpg'), '');
    expect(PlateLibrary.scorePlate('Erithacus rubecula eggs Naumann.jpg', sci, common), -1);
    final egg = PlateLibrary.scorePlate('Erithacus rubecula eggs Naumann.jpg', sci, common, parts: true);
    final bird = PlateLibrary.scorePlate('Erithacus rubecula Naumann.jpg', sci, common, parts: true);
    expect(egg, greaterThan(0));
    expect(egg, lessThan(bird));
  });

  test("the page's artists and dated files are scored as the page scores them", () {
    const sci = 'Turdus merula', common = 'Common Blackbird';
    expect(PlateLibrary.scorePlate('Turdus merula 1880.jpg', sci, common), 70 + 50);
    expect(PlateLibrary.scorePlate('Keulemans Onze Vogels Merel.jpg', sci, common), 90);
  });

  test('bundled bat assets index primary plates first and skip non-bat paths', () {
    final indexed = PlateLibrary.indexBundledBatAssets([
      'assets/app/cardinal.png',
      'assets/plates/bats/leislers_bat_(nyctalus_leisleri)-2.png',
      'assets/plates/bats/leislers_bat_(nyctalus_leisleri).png',
      'assets/plates/bats/savis_pipistrelle_(hypsugo_savii)-3.png',
      'assets/plates/bats/savis_pipistrelle_(hypsugo_savii).png',
      'assets/plates/bats/noctule_(nyctalus_noctula).png',
    ]);
    expect(indexed.keys, unorderedEquals(['nyctalus-leisleri', 'hypsugo-savii', 'nyctalus-noctula']));
    expect(indexed['nyctalus-leisleri'], [
      'assets/plates/bats/leislers_bat_(nyctalus_leisleri).png',
      'assets/plates/bats/leislers_bat_(nyctalus_leisleri)-2.png',
    ]);
    expect(indexed['hypsugo-savii']?.first, 'assets/plates/bats/savis_pipistrelle_(hypsugo_savii).png');
  });

  test('Dr. Rose Pipistrelle artworks score strictly higher than other bat illustrators', () {
    const sci = 'Pipistrellus pipistrellus', common = 'Common Pipistrelle';
    final plain = PlateLibrary.scorePlate('Pipistrellus pipistrellus plate.png', sci, common);
    final rose = PlateLibrary.scorePlate('Pipistrellus pipistrellus Dr. Rose Pipistrelle.png', sci, common);
    final thorburn = PlateLibrary.scorePlate('Pipistrellus pipistrellus Thorburn.jpg', sci, common);
    final macgillivray = PlateLibrary.scorePlate('Pipistrellus pipistrellus Macgillivray.jpg', sci, common);
    final brehm = PlateLibrary.scorePlate('Pipistrellus pipistrellus Brehm.jpg', sci, common);
    final dobson = PlateLibrary.scorePlate('Pipistrellus pipistrellus Dobson.jpg', sci, common);
    final iconographia =
        PlateLibrary.scorePlate('Pipistrellus pipistrellus Iconographia Zoologica.tif', sci, common);
    expect(rose - plain, 200);
    expect(rose, greaterThan(thorburn));
    expect(rose, greaterThan(macgillivray));
    expect(rose, greaterThan(brehm));
    expect(rose, greaterThan(dobson));
    expect(rose, greaterThan(iconographia));
  });

  test('artistOfPlate preserves full Dr. Rose Pipistrelle name despite period in Dr.', () {
    final art = PlateArt(
      File('dummy.png'),
      const PlateCandidate('asset:assets/plates/bats/noctule_(nyctalus_noctula).png',
          ready: true, credit: PlateLibrary.bundledBatCredit),
      1.0,
    );
    expect(artistOfPlate(art), PlateLibrary.bundledBatAuthor);
  });

  test('titleCaseCredit capitalises every word and artistOfPlate parses breadcrumb credits', () {
    expect(PlateLibrary.titleCaseCredit('the von wright brothers'), 'The Von Wright Brothers');
    expect(
      PlateLibrary.titleCaseCredit('dr. rose pipistrelle → fugleramme → the von wright brothers'),
      'Dr. Rose Pipistrelle → Fugleramme → The Von Wright Brothers',
    );
    final processedOwl = PlateArt(
      File('dummy.webp'),
      const PlateCandidate(
        'asset:assets/plates/animated_still/strix-aluco.webp',
        ready: true,
        credit: 'Dr. Rose Pipistrelle → Fugleramme → The Von Wright Brothers',
        page: 'https://commons.wikimedia.org/wiki/File:Example.jpg',
      ),
      1.0,
    );
    expect(artistOfPlate(processedOwl), 'Von Wright Brothers');

    final fugGould = PlateArt(
      File('dummy.webp'),
      const PlateCandidate(
        'https://example.com/pica-pica.webp',
        ready: true,
        credit: 'Fugleramme → John Gould',
      ),
      1.0,
    );
    expect(artistOfPlate(fugGould), 'John Gould');
  });

  test('bundled animated assets index all manifest birds + 21 bats and matching stills/audio exist', () {
    const batSlugs = [
      'barbastella-barbastellus',
      'eptesicus-nilssonii',
      'eptesicus-serotinus',
      'hypsugo-savii',
      'miniopterus-schreibersii',
      'myotis-alcathoe',
      'myotis-crypticus',
      'myotis-daubentonii',
      'nyctalus-leisleri',
      'nyctalus-noctula',
      'pipistrellus-kuhlii',
      'pipistrellus-nathusii',
      'pipistrellus-pipistrellus',
      'pipistrellus-pygmaeus',
      'plecotus-auritus',
      'plecotus-austriacus',
      'rhinolophus-euryale',
      'rhinolophus-ferrumequinum',
      'rhinolophus-hipposideros',
      'tadarida-teniotis',
      'vespertilio-murinus',
    ];
    final stillManifest = jsonDecode(
      File('assets/plates/animated_still/manifest.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final birdMap = (stillManifest['species'] as Map<String, dynamic>);
    final birdSlugs = birdMap.keys.toList()..sort();
    expect(birdSlugs, containsAll(['pica-pica', 'athene-noctua', 'strix-aluco', 'bubo-bubo']));

    final slugs = [...birdSlugs, ...batSlugs];
    final paths = [for (final s in slugs) 'assets/plates/animated/$s.webp'];
    final indexed = PlateLibrary.indexBundledAnimatedAssets([
      'assets/app/cardinal.png',
      'assets/plates/bats/noctule_(nyctalus_noctula).png',
      ...paths,
      'assets/plates/animated/ignored.png',
    ]);
    expect(indexed, {for (final s in slugs) s: 'assets/plates/animated/$s.webp'});
    for (final path in indexed.values) {
      expect(File(path).existsSync(), isTrue, reason: path);
    }
    for (final s in birdSlugs) {
      expect(File('assets/plates/animated_still/$s.webp').existsSync(), isTrue, reason: 'still $s');
      expect(File('assets/audio/slot1/$s.m4a').existsSync(), isTrue, reason: 'slot1 $s');
    }
  });

  test('shouldAttachBundledAnimated permits primary plates and rejects alternates', () {
    expect(
      PlateLibrary.shouldAttachBundledAnimated(chosenUrl: null, slug: 'nyctalus-noctula'),
      isTrue,
    );
    expect(
      PlateLibrary.shouldAttachBundledAnimated(
        chosenUrl: 'asset:assets/plates/bats/noctule_(nyctalus_noctula).png',
        slug: 'nyctalus-noctula',
        primaryBundledBatAsset: 'assets/plates/bats/noctule_(nyctalus_noctula).png',
      ),
      isTrue,
    );
    expect(
      PlateLibrary.shouldAttachBundledAnimated(
        chosenUrl: 'asset:assets/plates/bats/leislers_bat_(nyctalus_leisleri)-2.png',
        slug: 'nyctalus-leisleri',
        primaryBundledBatAsset: 'assets/plates/bats/leislers_bat_(nyctalus_leisleri).png',
      ),
      isFalse,
    );
    expect(
      PlateLibrary.shouldAttachBundledAnimated(
        chosenUrl: 'https://upload.wikimedia.org/example/custom_plate.jpg',
        slug: 'nyctalus-noctula',
      ),
      isFalse,
    );
    expect(
      PlateLibrary.shouldAttachBundledAnimated(
        chosenUrl: 'https://raw.githubusercontent.com/arnegiacomo/fugleramme/main/assets/artwork/classic/birds/pica-pica.webp',
        slug: 'pica-pica',
      ),
      isTrue,
    );
    expect(
      PlateLibrary.shouldAttachBundledAnimated(
        chosenUrl: 'https://example.com/custom/pica-pica.webp',
        slug: 'pica-pica',
      ),
      isFalse,
    );
    expect(
      PlateLibrary.shouldAttachBundledAnimated(
        chosenUrl: 'asset:assets/plates/animated/strix-aluco.webp',
        slug: 'pica-pica',
      ),
      isFalse,
    );
    expect(
      PlateLibrary.shouldAttachBundledAnimated(
        chosenUrl: 'asset:assets/plates/animated_still/strix-aluco.webp',
        slug: 'pica-pica',
      ),
      isFalse,
    );
  });

  group('same-genus Fugleramme fallback', () {
    test('resolveGenusCutoutSlugs resolves Horornis vulcanius to horornis-diphone', () {
      final slugs = ['cettia-cetti', 'horornis-diphone', 'sylvia-communis'];
      expect(
        PlateLibrary.resolveGenusCutoutSlugs('Horornis vulcanius', slugs, const {}),
        ['horornis-diphone'],
      );
    });

    test('resolveGenusCutoutSlugs excludes exact species and sorts deterministically with cap', () {
      final slugs = [
        'horornis-fortipes',
        'horornis-diphone',
        'horornis-canturians',
        'horornis-annae',
        'horornis-acanthizoides',
        'horornis-seebohmi',
        'horornis-ruficapilla',
        'horornis-brunnescens',
      ];
      expect(
        PlateLibrary.resolveGenusCutoutSlugs('Horornis diphone', slugs, const {}),
        [
          'horornis-acanthizoides',
          'horornis-annae',
          'horornis-brunnescens',
          'horornis-canturians',
          'horornis-fortipes',
          'horornis-ruficapilla',
        ],
      );
      expect(
        PlateLibrary.resolveGenusCutoutSlugs('Horornis diphone', slugs, const {}, maxResults: 2),
        ['horornis-acanthizoides', 'horornis-annae'],
      );
    });

    test('resolveGenusCutoutSlugs bridges renamed V3.0 genera and aliases', () {
      final slugs = ['sylvia-communis', 'sylvia-curruca', 'emberiza-citrinella'];
      expect(
        PlateLibrary.resolveGenusCutoutSlugs('Curruca boehmi', slugs, const {}),
        ['sylvia-communis', 'sylvia-curruca'],
      );
      expect(
        PlateLibrary.resolveGenusCutoutSlugs(
          'Schoeniclus pallasi',
          slugs,
          const {'Schoeniclus pallasi': 'Emberiza pallasi'},
        ),
        ['emberiza-citrinella'],
      );
    });

    test('resolveGenusCutoutSlugs returns empty for empty or short genus inputs', () {
      expect(PlateLibrary.resolveGenusCutoutSlugs('', ['horornis-diphone'], const {}), isEmpty);
      expect(PlateLibrary.resolveGenusCutoutSlugs('ab cd', ['ab-ef'], const {}), isEmpty);
    });

    test('artistOfPlate parses Fugleramme (Same Genus) breadcrumb credit', () {
      final art = PlateArt(
        File('dummy.webp'),
        const PlateCandidate(
          'https://raw.githubusercontent.com/arnegiacomo/fugleramme/main/assets/artwork/classic/birds/horornis-diphone.webp',
          ready: true,
          credit: 'Fugleramme (Same Genus) → Philipp Franz Von Siebold',
        ),
        1.0,
      );
      expect(artistOfPlate(art), 'Philipp Franz Von Siebold');
    });
  });

  group('bird family Commons fallback and found.json cache migration', () {
    test('resolveFamilyNames combines _family, traitsFamily, and family synonyms without duplicates', () {
      expect(
        PlateLibrary.resolveFamilyNames('Horornis vulcanius', traitsFamily: 'Scotocercidae'),
        ['Scotocercidae', 'Cettiidae'],
      );
      expect(
        PlateLibrary.resolveFamilyNames('Pipistrellus pipistrellus'),
        ['Vespertilionidae'],
      );
      expect(
        PlateLibrary.resolveFamilyNames('Pipistrellus pipistrellus', traitsFamily: 'Vespertilionidae'),
        ['Vespertilionidae'],
      );
      expect(
        PlateLibrary.resolveFamilyNames('Passerella iliaca', traitsFamily: 'Passerellidae'),
        ['Passerellidae', 'Emberizidae'],
      );
    });

    test('parseFreshFoundEntry invalidates legacy v1 empty entries and preserves non-empty scopes', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      expect(
        PlateLibrary.parseFreshFoundEntry({'t': now, 'v': []}, now),
        isNull,
      );
      expect(
        PlateLibrary.parseFreshFoundEntry({
          't': now,
          'v': [
            {
              'url': 'https://example.org/species.jpg',
              'ready': false,
              'credit': 'Wikimedia Commons → Horornis Diphone',
            }
          ],
        }, now)?.scope,
        'species',
      );
      expect(
        PlateLibrary.parseFreshFoundEntry({
          't': now,
          'v': [
            {
              'url': 'https://example.org/genus.jpg',
              'ready': false,
              'credit': 'Wikimedia Commons → Plate A Plate Of The Same Genus.',
            }
          ],
        }, now)?.scope,
        'genus',
      );
      expect(
        PlateLibrary.parseFreshFoundEntry({
          't': now,
          'v': [
            {
              'url': 'https://example.org/family.jpg',
              'ready': false,
              'credit': 'Wikimedia Commons → Plate A Plate Of The Same Family.',
            }
          ],
        }, now)?.scope,
        'family',
      );
      final v2None = PlateLibrary.parseFreshFoundEntry(
        {'t': now, 'ver': 2, 'scope': 'none', 'v': []},
        now,
      );
      expect(v2None, isNotNull);
      expect(v2None!.scope, 'none');
      expect(v2None.candidates, isEmpty);
    });
  });
}
