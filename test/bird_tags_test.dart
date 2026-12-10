import 'dart:io';

import 'package:birdsong_app/engine/labels.dart';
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

  test('BoCC5 conservation tags classify Red and Amber species and union with OR', () {
    final swiftTags = tagsForSpecies(sci: 'Apus apus', common: 'Common Swift');
    expect(swiftTags.map((t) => t.id), contains('bocc_red'));
    expect(swiftTags.firstWhere((t) => t.id == 'bocc_red').label, 'Endangered');

    final thrushTags = tagsForSpecies(sci: 'Turdus philomelos', common: 'Song Thrush');
    expect(thrushTags.map((t) => t.id), contains('bocc_amber'));
    expect(thrushTags.firstWhere((t) => t.id == 'bocc_amber').label, 'At risk');

    expect(
      speciesMatchesTags(tagIds: const {'bocc_red', 'bocc_amber'}, sci: 'Apus apus', common: 'Common Swift'),
      isTrue,
    );
    expect(
      speciesMatchesTags(tagIds: const {'bocc_red', 'bocc_amber'}, sci: 'Turdus philomelos', common: 'Song Thrush'),
      isTrue,
    );
    expect(
      speciesMatchesTags(tagIds: const {'bocc_red', 'bocc_amber'}, sci: 'Erithacus rubecula', common: 'European Robin'),
      isFalse,
    );
  });

  test('bats receive bats and nocturnal tags and do not match bird groups', () {
    final pipTags = tagsForSpecies(sci: 'Pipistrellus pipistrellus', common: 'Common Pipistrelle');
    expect(pipTags.map((t) => t.id), containsAll(['bats', 'nocturnal']));
    expect(
      tagsForSpecies(sci: 'Erithacus rubecula', common: 'European Robin', starred: true).map((t) => t.id),
      contains('starred'),
    );
    expect(
      speciesMatchesTags(tagIds: const {'starred'}, sci: 'Erithacus rubecula', common: 'European Robin', starred: true),
      isTrue,
    );
    expect(
      speciesMatchesTags(tagIds: const {'starred'}, sci: 'Erithacus rubecula', common: 'European Robin', starred: false),
      isFalse,
    );
    expect(
      speciesMatchesTags(tagIds: const {'bats'}, sci: 'Pipistrellus pipistrellus', common: 'Common Pipistrelle'),
      isTrue,
    );
    expect(
      speciesMatchesTags(tagIds: const {'songbirds', 'owls'}, sci: 'Pipistrellus pipistrellus', common: 'Common Pipistrelle'),
      isFalse,
    );

    final longEaredOwl = tagsForSpecies(
      sci: 'Asio otus',
      common: 'Long-eared Owl',
      trait: const SpeciesTrait(order: 'Strigiformes', family: 'Strigidae'),
    );
    expect(longEaredOwl.map((t) => t.id), containsAll(['owls', 'nocturnal']));
    expect(longEaredOwl.map((t) => t.id), isNot(contains('bats')));
  });

  test('every non-context species group has a bundled PNG asset icon', () {
    for (final t in allBirdTags) {
      if (t.isContext) {
        expect(t.assetPath, isNull);
      } else {
        expect(t.assetPath, 'assets/icons/species/${t.id}.png');
        expect(File(t.assetPath!).existsSync(), isTrue, reason: 'Missing ${t.assetPath}');
      }
    }
  });

  test('taxonClassOf recognises supported bat genera and avoids false matches on bird common names', () {
    for (final sci in const [
      'Barbastella barbastellus',
      'Vespertilio murinus',
      'Tadarida teniotis',
      'Miniopterus schreibersii',
      'Hypsugo savii',
    ]) {
      expect(taxonClassOf(sci, ''), 'mammalia', reason: sci);
    }

    for (final pair in const [
      ('Merops apiaster', 'European Bee-eater'),
      ('Passerella iliaca', 'Fox Sparrow'),
      ('Locustella naevia', 'Grasshopper Warbler'),
      ('Macheiramphus alcinus', 'Bat Hawk'),
      ('Piaya cayana', 'Squirrel Cuckoo'),
    ]) {
      expect(taxonClassOf(pair.$1, pair.$2), '', reason: '${pair.$1} (${pair.$2})');
    }

    expect(taxonClassOf('Vulpes vulpes', 'Red Fox'), 'mammalia');
    expect(taxonClassOf('Unknownus sp', 'Common Frog'), 'amphibia');
    expect(taxonClassOf('Unknownus sp', 'Field Cricket'), 'insecta');
  });
}
