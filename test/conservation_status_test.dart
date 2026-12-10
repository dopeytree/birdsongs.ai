import 'package:birdsong_app/native/conservation_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('BoCC5 Red list includes 2021 additions and 2024 seabird addendum', () {
    for (final sci in const [
      'Apus apus', // Swift
      'Delichon urbicum', // House Martin
      'Chloris chloris', // Greenfinch
      'Passer domesticus', // House Sparrow
      'Sturnus vulgaris', // Starling
      'Turdus viscivorus', // Mistle Thrush
      'Numenius arquata', // Curlew
      'Vanellus vanellus', // Lapwing
      'Cuculus canorus', // Cuckoo
      'Larus argentatus', // Herring Gull
      'Larus canus', // Common Gull (2024)
      'Stercorarius skua', // Great Skua (2024)
    ]) {
      expect(boccStatusOf(sci), BoccStatus.red, reason: '$sci should be BoCC5 Red');
    }
  });

  test('BoCC5 Amber list classifies Song Thrush, Wren, Dunnock, Bullfinch, and raptors accurately', () {
    for (final sci in const [
      'Turdus philomelos', // Song Thrush moved Red -> Amber in BoCC5
      'Nannus troglodytes', // Wren
      'Prunella modularis', // Dunnock
      'Pyrrhula pyrrhula', // Bullfinch
      'Strix aluco', // Tawny Owl
      'Falco tinnunculus', // Kestrel
      'Accipiter nisus', // Sparrowhawk
      'Corvus frugilegus', // Rook
      'Columba palumbus', // Woodpigeon
      'Anthus pratensis', // Meadow Pipit
    ]) {
      expect(boccStatusOf(sci), BoccStatus.amber, reason: '$sci should be BoCC5 Amber');
    }
  });

  test('taxonomic synonyms resolve to the same BoCC5 status', () {
    expect(boccStatusOf('Troglodytes troglodytes'), BoccStatus.amber);
    expect(boccStatusOf('Nannus troglodytes'), BoccStatus.amber);
    expect(boccStatusOf('Carduelis chloris'), BoccStatus.red);
    expect(boccStatusOf('Chloris chloris'), BoccStatus.red);
    expect(boccStatusOf('Sylvia communis'), BoccStatus.amber);
    expect(boccStatusOf('Curruca communis'), BoccStatus.amber);
    expect(boccStatusOf('Acanthis cabaret'), BoccStatus.red);
    expect(boccStatusOf('Acanthis flammea'), BoccStatus.red);
  });

  test('UK Schedule 1 and sensitive-species blurring flags match law', () {
    expect(isUkSchedule1('Tyto alba'), isTrue);
    expect(isUkSchedule1('Alcedo atthis'), isTrue);
    expect(isUkSchedule1('Falco peregrinus'), isTrue);
    expect(isUkSchedule1('Lullula arborea'), isTrue);
    expect(isUkSchedule1('Cettia cetti'), isTrue);
    expect(isUkSchedule1('Turdus iliacus'), isTrue);
    expect(isUkSchedule1('Erithacus rubecula'), isFalse);

    expect(isSensitiveLocationSpecies('Tyto alba'), isTrue);
    expect(isSensitiveLocationSpecies('Pipistrellus pipistrellus', common: 'Common Pipistrelle'), isTrue);
    expect(isSensitiveLocationSpecies('Erithacus rubecula', common: 'European Robin'), isFalse);

    final info = conservationStatusOf('Alcedo atthis');
    expect(info, isNotNull);
    expect(info!.bocc, isNull);
    expect(info.schedule1, isTrue);

    expect(boccStatusOf('Lullula arborea'), isNull);
    expect(isUkSchedule1('Lullula arborea'), isTrue);
    expect(boccStatusOf('Ficedula hypoleuca'), BoccStatus.amber);
    expect(boccStatusOf('Charadrius hiaticula'), BoccStatus.red);
    expect(boccStatusOf('Ixobrychus minutus'), BoccStatus.amber);
    expect(isUkSchedule1('Ixobrychus minutus'), isTrue);
  });
}
