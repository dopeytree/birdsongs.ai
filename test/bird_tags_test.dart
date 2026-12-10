import 'package:birdsong_app/native/bird_tags.dart';
import 'package:birdsong_app/native/species_traits.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('tagsForSpecies classifies taxonomic groups offline and via GBIF traits', () {
    final owlTags = tagsForSpecies(sci: 'Tyto alba', common: 'Barn Owl');
    expect(owlTags.map((t) => t.id), containsAll(['owls', 'nocturnal']));

    final raptorTags = tagsForSpecies(sci: 'Falco peregrinus', common: 'Peregrine Falcon');
    expect(raptorTags.map((t) => t.id), contains('raptors'));

    final titTags = tagsForSpecies(sci: 'Cyanistes caeruleus', common: 'Eurasian Blue Tit');
    expect(titTags.map((t) => t.id), contains('tits'));

    final finchTags = tagsForSpecies(sci: 'Carduelis carduelis', common: 'European Goldfinch');
    expect(finchTags.map((t) => t.id), contains('finches'));

    final corvidTags = tagsForSpecies(sci: 'Corvus corax', common: 'Common Raven');
    expect(corvidTags.map((t) => t.id), contains('corvids'));

    // GBIF family takes precedence when present even for unfamiliar names
    final traitTags = tagsForSpecies(
      sci: 'Unknownus birdus',
      common: 'Mystery Bird',
      trait: const SpeciesTrait(order: 'Anseriformes', family: 'Anatidae'),
    );
    expect(traitTags.map((t) => t.id), contains('waterfowl'));
  });

  test('tagsForSpecies attaches contextual likely, heard, and nocturnal tags', () {
    final tags = tagsForSpecies(
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      likelihoodToday: 0.42,
      heardByMe: true,
      meanActiveHour: 23.0,
    );
    expect(tags.map((t) => t.id), containsAll(['thrushes', 'likely', 'heard', 'nocturnal']));
    expect(
      speciesMatchesTag(
        tagId: 'likely',
        sci: 'Erithacus rubecula',
        common: 'European Robin',
        likelihoodToday: 0.01,
      ),
      isFalse,
    );
  });

  test('speciesMatchesTags combines groups with OR and context tags with AND', () {
    // Raptors OR Owls matches both Peregrine Falcon and Barn Owl, but not Robin.
    expect(
      speciesMatchesTags(tagIds: const {'raptors', 'owls'}, sci: 'Falco peregrinus', common: 'Peregrine Falcon'),
      isTrue,
    );
    expect(
      speciesMatchesTags(tagIds: const {'raptors', 'owls'}, sci: 'Tyto alba', common: 'Barn Owl'),
      isTrue,
    );
    expect(
      speciesMatchesTags(tagIds: const {'raptors', 'owls'}, sci: 'Erithacus rubecula', common: 'European Robin'),
      isFalse,
    );

    // Adding a context tag (likely + heard) narrows via AND.
    expect(
      speciesMatchesTags(
        tagIds: const {'raptors', 'owls', 'likely', 'heard'},
        sci: 'Tyto alba',
        common: 'Barn Owl',
        likelihoodToday: 0.25,
        heardByMe: true,
      ),
      isTrue,
    );
    expect(
      speciesMatchesTags(
        tagIds: const {'raptors', 'owls', 'likely', 'heard'},
        sci: 'Tyto alba',
        common: 'Barn Owl',
        likelihoodToday: 0.25,
        heardByMe: false,
      ),
      isFalse,
    );
  });
}
