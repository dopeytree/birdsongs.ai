import 'dart:io';

import 'package:birdsong_app/engine/bird_guide.dart';
import 'package:birdsong_app/engine/geo_advisor.dart';
import 'package:birdsong_app/engine/model_manager.dart';
import 'package:birdsong_app/native/nearby_birds.dart';
import 'package:birdsong_app/native/species_traits.dart';
import 'package:birdsong_app/settings.dart';
import 'package:birdsong_app/store/detection_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:sqlite3/sqlite3.dart' as sq;

Future<({Directory root, SpeciesTraits traits, DetectionStore store, GeoAdvisor geo})>
    _createFixture() async {
  final root = await Directory.systemTemp.createTemp('bird_guide_test_');
  final dbFile = File('${root.path}/species.db');
  final db = sq.sqlite3.open(dbFile.path);
  db.execute('''
    CREATE TABLE species (
      sci TEXT PRIMARY KEY,
      common TEXT,
      taxon_class TEXT,
      order_name TEXT,
      family TEXT,
      authority TEXT,
      gbif_key INTEGER,
      wikidata_id TEXT,
      mass_g REAL,
      mass_est INTEGER,
      wingspan_cm REAL,
      span_est INTEGER,
      length_cm REAL,
      wing_mm REAL,
      beak_mm REAL,
      tail_mm REAL,
      tarsus_mm REAL,
      hwi REAL,
      mass_source TEXT,
      span_source TEXT,
      len_source TEXT,
      habitat TEXT,
      habitat_density INTEGER,
      lifestyle TEXT,
      diet TEXT,
      strata TEXT,
      activity TEXT,
      migration TEXT,
      region TEXT,
      nest_type TEXT,
      clutch_min REAL,
      clutch_max REAL,
      incubation_d REAL,
      fledging_d REAL,
      broods REAL,
      lifespan_y REAL,
      breeding_months TEXT,
      colour_tags TEXT,
      colour_sort_key REAL,
      beak_colour TEXT,
      leg_colour TEXT,
      iucn TEXT,
      iucn_rank INTEGER,
      gbif_count INTEGER,
      bocc5 TEXT,
      schedule1 INTEGER,
      guilds TEXT,
      uk_breeding TEXT,
      uk_wintering TEXT,
      uk_months TEXT,
      fugleramme_slug TEXT,
      bat_plate INTEGER,
      rspb_slug TEXT,
      wiki_title TEXT,
      wiki_url TEXT,
      wiki_blurb TEXT,
      wiki_p2 TEXT
    );
    CREATE TABLE aliases (
      alias TEXT PRIMARY KEY,
      canonical TEXT NOT NULL
    );
    CREATE VIRTUAL TABLE species_fts USING fts5(
      sci,
      common,
      order_name,
      family,
      authority,
      habitat,
      diet,
      region,
      colour_tags,
      content='species',
      content_rowid='rowid'
    );
  ''');

  void insertSpecies({
    required String sci,
    required String common,
    required String orderName,
    required String family,
    double? massG,
    double? wingspanCm,
    double? lengthCm,
    String? habitat,
    String? lifestyle,
    String? diet,
    String? activity,
    String? region,
    double? clutchMin,
    double? clutchMax,
    double? lifespanY,
    String? bocc5,
    String? ukBreeding,
    String? ukMonths,
    String? wikiBlurb,
  }) {
    db.execute(
      '''
      INSERT INTO species (
        sci, common, order_name, family, mass_g, wingspan_cm, length_cm,
        habitat, lifestyle, diet, activity, region, clutch_min, clutch_max,
        lifespan_y, bocc5, uk_breeding, uk_months, wiki_blurb
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        sci,
        common,
        orderName,
        family,
        massG,
        wingspanCm,
        lengthCm,
        habitat,
        lifestyle,
        diet,
        activity,
        region,
        clutchMin,
        clutchMax,
        lifespanY,
        bocc5,
        ukBreeding,
        ukMonths,
        wikiBlurb,
      ],
    );
  }

  insertSpecies(
    sci: 'Strix aluco',
    common: 'Tawny Owl',
    orderName: 'Strigiformes',
    family: 'Strigidae',
    massG: 475,
    wingspanCm: 94,
    lengthCm: 38,
    habitat: 'Forest',
    lifestyle: 'Woodland',
    diet: 'Carnivore (small rodents and birds)',
    activity: 'Nocturnal',
    region: 'Europe & Asia',
    clutchMin: 2,
    clutchMax: 5,
    lifespanY: 18,
    bocc5: 'Amber',
    ukBreeding: '50,000 pairs',
    ukMonths: '1,2,3,4,5,6,7,8,9,10,11,12',
    wikiBlurb:
        'The tawny owl or brown owl is a stocky, medium-sized owl commonly found in woodlands across much of Eurasia.',
  );
  insertSpecies(
    sci: 'Tyto alba',
    common: 'Barn Owl',
    orderName: 'Strigiformes',
    family: 'Tytonidae',
    massG: 340,
    wingspanCm: 85,
    habitat: 'Grassland',
    diet: 'Carnivore (voles and mice)',
    activity: 'Nocturnal',
    region: 'Cosmopolitan',
    bocc5: 'Green',
    ukBreeding: '12,000 pairs',
    wikiBlurb: 'The barn owl is a pale nocturnal hunter of open grassland and farmland edges.',
  );
  insertSpecies(
    sci: 'Erithacus rubecula',
    common: 'European Robin',
    orderName: 'Passeriformes',
    family: 'Muscicapidae',
    massG: 18,
    wingspanCm: 21,
    habitat: 'Forest',
    diet: 'Invertivore',
    activity: 'Diurnal',
    region: 'Europe',
    bocc5: 'Green',
    ukBreeding: '7,300,000 territories',
    wikiBlurb: 'The European robin is a small insectivorous passerine famous for its orange breast.',
  );
  insertSpecies(
    sci: 'Aegolius funereus',
    common: 'Boreal Owl',
    orderName: 'Strigiformes',
    family: 'Strigidae',
    massG: 140,
    wingspanCm: 56,
    lengthCm: 23,
    habitat: 'Forest',
    diet: 'Vertivore',
    activity: 'Nocturnal',
    region: 'Boreal forests',
    wikiBlurb: "The boreal owl, sometimes called Tengmalm's owl, inhabits northern taiga forests.",
  );
  insertSpecies(
    sci: 'Phylloscopus collybita',
    common: 'Common Chiffchaff',
    orderName: 'Passeriformes',
    family: 'Phylloscopidae',
    massG: 8,
    wingspanCm: 18,
    habitat: 'Forest',
    diet: 'Invertivore',
    activity: 'Diurnal',
    region: 'Europe',
    bocc5: 'Green',
    ukBreeding: '1,700,000 territories',
    wikiBlurb: 'The common chiffchaff is a widespread leaf-warbler known for its rhythmic song.',
  );
  insertSpecies(
    sci: 'Sitta europaea',
    common: 'Eurasian Nuthatch',
    orderName: 'Passeriformes',
    family: 'Sittidae',
    massG: 23,
    wingspanCm: 23,
    habitat: 'Forest',
    diet: 'Omnivore',
    activity: 'Diurnal',
    region: 'Eurasia',
    bocc5: 'Green',
    ukBreeding: '260,000 territories',
    wikiBlurb: 'The Eurasian nuthatch climbs headfirst down tree trunks.',
  );
  db.execute("INSERT INTO species_fts(species_fts) VALUES('rebuild')");
  db.close();

  final traits = SpeciesTraits.forTesting(File('${root.path}/species_traits.json'));
  traits.openBundledDatabase(dbFile);

  final settings = await Settings.load(root);
  final models = ModelManager(Directory('${root.path}/models'));
  final store = await DetectionStore.open(root);
  final ses = await store.startSession(at: DateTime(2026, 12, 15, 21, 0));
  ses.placeName = 'Leigh Woods';
  ses.lat = 51.46;
  ses.lon = -2.64;
  await store.saveSession(ses);
  await store.add(
    model: 'bnl-v3-10k',
    sci: 'Erithacus rubecula',
    common: 'European Robin',
    confidence: 0.91,
    at: DateTime(2026, 12, 15, 8, 10),
    session: ses,
  );
  await store.add(
    model: 'bnl-v3-10k',
    sci: 'Erithacus rubecula',
    common: 'European Robin',
    confidence: 0.87,
    at: DateTime(2026, 12, 15, 8, 14),
    session: ses,
  );
  await store.add(
    model: 'bnl-v3-10k',
    sci: 'Strix aluco',
    common: 'Tawny Owl',
    confidence: 0.94,
    at: DateTime(2026, 12, 15, 21, 15),
    session: ses,
  );
  final geo = GeoAdvisor(settings, models, store);

  return (root: root, traits: traits, store: store, geo: geo);
}

void main() {
  test('BirdGuide resolves plural common name and grounds reply on traits, walks, and woodland advice',
      () async {
    final fx = await _createFixture();
    addTearDown(() async {
      fx.traits.dispose();
      fx.geo.dispose();
      await fx.store.flush();
      await fx.root.delete(recursive: true);
    });

    final guide = BirdGuide(
      store: fx.store,
      geo: fx.geo,
      getTraits: () => fx.traits,
      canUseLocalLlm: () async => false,
      fetchNearbySightings: ({required sci, required common, required center}) async => [
        NearbySighting(
          sci: sci,
          common: common,
          at: LatLng(51.47, -2.65),
          distanceKm: 1.4,
          source: 'iNaturalist',
          placeName: 'Ashton Court',
          observedOn: DateTime.now().subtract(const Duration(days: 2)),
        ),
      ],
      fetchNearbyHabitats: (center, {required woodland}) async => [
        if (woodland) (name: 'Leigh Woods', kind: 'Ancient woodland', distanceKm: 0.9),
      ],
    );

    final overview = await guide.ask('Tell me about tawny owls');
    expect(overview.species?.sci, 'Strix aluco');
    expect(overview.species?.common, 'Tawny Owl');
    expect(overview.text, contains('commonly found in woodlands'));
    expect(overview.text, contains('50,000 pairs'));
    expect(overview.text, contains('at dusk and through the night'));
    expect(overview.text, contains('Leigh Woods'));
    expect(overview.sources, containsAll(['Species DB', 'Your walks', 'Nearby sightings', 'Nearby woods & reserves']));

    final whereFollowUp = await guide.ask('Where can I hear one?');
    expect(whereFollowUp.species?.sci, 'Strix aluco');
    expect(whereFollowUp.text, contains('Leigh Woods'));
    expect(whereFollowUp.text, contains('Ashton Court'));

    final dietFollowUp = await guide.ask('What does it eat?');
    expect(dietFollowUp.species?.sci, 'Strix aluco');
    expect(dietFollowUp.text.toLowerCase(), contains('small rodents'));

    final sizeFollowUp = await guide.ask('How big are they?');
    expect(sizeFollowUp.species?.sci, 'Strix aluco');
    expect(sizeFollowUp.text, contains('94 cm'));
    expect(sizeFollowUp.spokenText, contains('94 centimetres'));
  });

  test('BirdGuide answers personal walk frequency questions from DetectionStore', () async {
    final fx = await _createFixture();
    addTearDown(() async {
      fx.traits.dispose();
      fx.geo.dispose();
      await fx.store.flush();
      await fx.root.delete(recursive: true);
    });

    final guide = BirdGuide(
      store: fx.store,
      geo: fx.geo,
      getTraits: () => fx.traits,
      canUseLocalLlm: () async => false,
    );

    final walks = await guide.ask('What have I heard most?');
    expect(walks.sources, contains('Your walks'));
    expect(walks.text, contains('European Robin'));
    expect(walks.text, contains('2 detections'));
    expect(walks.species?.sci, 'Erithacus rubecula');
  });

  test('BirdGuide delegates to Apple Foundation Models when available and falls back on error',
      () async {
    final fx = await _createFixture();
    addTearDown(() async {
      fx.traits.dispose();
      fx.geo.dispose();
      await fx.store.flush();
      await fx.root.delete(recursive: true);
    });

    String? receivedPrompt;
    final guide = BirdGuide(
      store: fx.store,
      geo: fx.geo,
      getTraits: () => fx.traits,
      canUseLocalLlm: () async => true,
      generateLocalLlm: ({required systemPrompt, required prompt}) async {
        receivedPrompt = prompt;
        return '**Tawny Owls** love mature woods after dusk with a 94 cm wingspan.';
      },
      fetchNearbySightings: ({required sci, required common, required center}) async => const [],
      fetchNearbyHabitats: (center, {required woodland}) async => const [],
    );

    final ans = await guide.ask('Tell me about Strix aluco');
    expect(ans.usedLocalModel, isTrue);
    expect(receivedPrompt, contains('Strix aluco'));
    expect(ans.spokenText, 'Tawny Owls love mature woods after dusk with a 94 centimetres wingspan.');

    final throwingGuide = BirdGuide(
      store: fx.store,
      geo: fx.geo,
      getTraits: () => fx.traits,
      canUseLocalLlm: () async => true,
      generateLocalLlm: ({required systemPrompt, required prompt}) async {
        throw StateError('model busy');
      },
      fetchNearbySightings: ({required sci, required common, required center}) async => const [],
      fetchNearbyHabitats: (center, {required woodland}) async => const [],
    );
    final fallback = await throwingGuide.ask('Tell me about Barn Owl');
    expect(fallback.usedLocalModel, isFalse);
    expect(fallback.species?.sci, 'Tyto alba');
    expect(fallback.text, contains('open grassland'));
  });

  test('BirdGuide resolves STT sound-alikes like Tony owl, chef chaff, and nut hatch accurately',
      () async {
    final fx = await _createFixture();
    addTearDown(() async {
      fx.traits.dispose();
      fx.geo.dispose();
      await fx.store.flush();
      await fx.root.delete(recursive: true);
    });

    final guide = BirdGuide(
      store: fx.store,
      geo: fx.geo,
      getTraits: () => fx.traits,
      canUseLocalLlm: () async => false,
      fetchNearbySightings: ({required sci, required common, required center}) async => const [],
      fetchNearbyHabitats: (center, {required woodland}) async => const [],
    );

    final tonyOwl = await guide.ask('Tony owl');
    expect(tonyOwl.species?.sci, 'Strix aluco');
    expect(tonyOwl.species?.common, 'Tawny Owl');
    expect(tonyOwl.correctedFrom, 'tony owl');

    final chefChaff = await guide.ask('Tell me about chef chaff');
    expect(chefChaff.species?.sci, 'Phylloscopus collybita');
    expect(chefChaff.species?.common, 'Common Chiffchaff');
    expect(chefChaff.correctedFrom, 'chef chaff');

    final nutHatch = await guide.ask('Where can I hear a nut hatch?');
    expect(nutHatch.species?.sci, 'Sitta europaea');
    expect(nutHatch.species?.common, 'Eurasian Nuthatch');

    final garbled = await guide.ask('blargle owl');
    expect(garbled.species, isNull);
    expect(garbled.suggestions, isNotEmpty);
    expect(garbled.text, contains('Did you mean'));

    final borealDiet = await guide.ask('What does Boreal Owl eat?');
    expect(borealDiet.species?.sci, 'Aegolius funereus');
    expect(borealDiet.text, contains('small mammals, birds, and other vertebrates'));
    expect(borealDiet.text.toLowerCase(), isNot(contains('vertivore')));

    final vocab = guide.speechVocabularyHints(limit: 20);
    expect(vocab, containsAll(['Tawny Owl', 'European Robin', 'Common Chiffchaff']));
    expect(vocab.length, vocab.toSet().length);
  });

  test('BirdGuide excludes wrong identifications and keeps active bird for "Have I heard one?"',
      () async {
    final fx = await _createFixture();
    addTearDown(() async {
      fx.traits.dispose();
      fx.geo.dispose();
      await fx.store.flush();
      await fx.root.delete(recursive: true);
    });

    // Reject the only Tawny Owl detection.
    final tawnyDet = fx.store.all.firstWhere((d) => d.sci == 'Strix aluco');
    await fx.store.setReview(tawnyDet, 'wrong');

    final guide = BirdGuide(
      store: fx.store,
      geo: fx.geo,
      getTraits: () => fx.traits,
      canUseLocalLlm: () async => false,
      fetchNearbySightings: ({required sci, required common, required center}) async => const [],
      fetchNearbyHabitats: (center, {required woodland}) async => const [],
    );

    final tawnyOverview = await guide.ask('Tell me about Tawny Owl');
    expect(tawnyOverview.species?.sci, 'Strix aluco');
    expect(tawnyOverview.sources, isNot(contains('Your walks')));

    final heardOne = await guide.ask('Have I heard one?');
    expect(heardOne.species?.sci, 'Strix aluco');
    expect(heardOne.sources, isNot(contains('Your walks')));

    final walks = await guide.ask('What have I heard most?');
    expect(walks.species?.sci, 'Erithacus rubecula');
    expect(walks.text, isNot(contains('Tawny Owl')));
  });
}
