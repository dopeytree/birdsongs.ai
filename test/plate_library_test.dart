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
}
