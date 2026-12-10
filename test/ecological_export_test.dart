import 'dart:convert';
import 'dart:typed_data';

import 'package:birdsong_app/native/conservation_status.dart';
import 'package:birdsong_app/store/detection_store.dart';
import 'package:birdsong_app/store/ecological_export.dart';
import 'package:birdsong_app/store/media.dart';
import 'package:flutter_test/flutter_test.dart';

List<String> _splitCsvRow(String line) {
  final out = <String>[];
  final buf = StringBuffer();
  var inQuotes = false;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (ch == '"') {
      if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
        buf.write('"');
        i++;
      } else {
        inQuotes = !inQuotes;
      }
    } else if (ch == ',' && !inQuotes) {
      out.add(buf.toString());
      buf.clear();
    } else {
      buf.write(ch);
    }
  }
  out.add(buf.toString());
  return out;
}

void main() {
  test('Darwin Core CSV uses MachineObservation/HumanObservation and blurs Schedule 1 & bats by default', () {
    final t = DateTime.utc(2026, 12, 7, 7, 15, 0);
    final ses = Session(id: 1, uuid: 'ev-1', start: t, lat: 51.14321, lon: -2.81234);
    final owl = Detection(
      id: 1,
      uuid: 'occ-owl',
      model: 'BirdNET+ v3.0',
      sci: 'Tyto alba',
      common: 'Barn Owl',
      confidence: 0.91,
      at: t,
      reviewStatus: 'correct',
      reviewedBy: 'E.S.',
    );
    final bat = Detection(
      id: 2,
      uuid: 'occ-bat',
      model: 'BattyBirdNET',
      sci: 'Pipistrellus pipistrellus',
      common: 'Common Pipistrelle',
      confidence: 0.88,
      at: t.add(const Duration(minutes: 1)),
    );
    final robin = Detection(
      id: 3,
      uuid: 'occ-robin',
      model: 'Manual',
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      confidence: 1.0,
      at: t.add(const Duration(minutes: 2)),
      source: 'manual',
      evidence: 'seen',
      note: 'On hedge',
    );

    final records = [
      EcologicalRecord.fromLocal(owl, ses),
      EcologicalRecord.fromLocal(bat, ses),
      EcologicalRecord.fromLocal(robin, ses),
    ];

    final blurred2km = exportDarwinCoreCsv(records, privacy: CoordinatePrivacy.publicBlurred2km);
    final lines = blurred2km.trim().split('\n');
    expect(lines.length, 4);
    expect(lines.first, contains('basisOfRecord'));

    final headers = _splitCsvRow(lines.first);
    final statusIdx = headers.indexOf('identificationVerificationStatus');
    expect(statusIdx, greaterThanOrEqualTo(0));
    final owlRow = _splitCsvRow(lines[1]);
    final batRow = _splitCsvRow(lines[2]);

    // Owl (Schedule 1) & bat are blurred to 2000m and do not emit exact 51.14321,-2.81234
    expect(lines[1], contains('MachineObservation'));
    expect(owlRow[statusIdx], 'verified');
    expect(batRow[statusIdx], 'unverified');
    expect(lines[1], contains('E.S.'));
    expect(lines[1], contains(',2000,'));
    expect(lines[1], isNot(contains('51.14321')));
    expect(lines[2], contains(',2000,'));
    expect(lines[2], isNot(contains('51.14321')));

    // Robin (non-sensitive manual sighting) keeps HumanObservation + exact coords (50m)
    expect(lines[3], contains('HumanObservation'));
    expect(lines[3], contains('51.14321,-2.81234,50,'));

    // 10 km blur uses 10000m precision
    final blurred10km = exportDarwinCoreCsv(records, privacy: CoordinatePrivacy.publicBlurred10km);
    expect(blurred10km.trim().split('\n')[1], contains(',10000,'));

    // Confidential LERC toggle preserves full resolution for Schedule 1 & bats
    final full = exportDarwinCoreCsv(records, privacy: CoordinatePrivacy.confidentialFull);
    expect(full.trim().split('\n')[1], contains('51.14321,-2.81234,50,'));
    expect(full.trim().split('\n')[2], contains('51.14321,-2.81234,50,'));
  });

  test('BTO/eBird, iRecord, and GCSE Fieldwork CSV exports format columns cleanly', () {
    final start = DateTime(2026, 12, 7, 8, 0);
    final bto = exportBirdTrackChecklistCsv(
      locationName: 'Ham Wall, Somerset',
      start: start,
      duration: const Duration(minutes: 60),
      distanceKm: 2.4,
      lat: 51.14321,
      lon: -2.81234,
      species: const [
        ChecklistSpecies(sci: 'Apus apus', common: 'Common Swift', count: 4, activeMinutes: 3),
        ChecklistSpecies(sci: 'Tyto alba', common: 'Barn Owl', count: 1, activeMinutes: 1),
      ],
      observer: 'Ed Stone',
    );
    final btoLines = bto.trim().split('\n');
    expect(btoLines.length, 3);
    expect(btoLines[1], contains('"Ham Wall, Somerset"'));
    expect(btoLines[1], contains(',Red list,No,'));
    expect(btoLines[1], contains(',Traveling,'));
    expect(btoLines[1], contains(',2000,')); // Whole checklist blurred when any species is sensitive
    expect(btoLines[1], isNot(contains('51.14321')));
    expect(btoLines[2], contains(',Yes,')); // Schedule 1 = Yes
    expect(btoLines[2], contains(',2000,')); // Blurred

    final irec = exportIRecordCsv([
      EcologicalRecord(
        occurrenceId: 'id-1',
        eventId: 'ev-1',
        at: start,
        sci: 'Erithacus rubecula',
        common: 'European Robin',
        confidence: 0.9,
        model: 'BirdNET+ v3.0',
        reviewStatus: 'correct',
        reviewedBy: 'ES',
        lat: 51.14321,
        lon: -2.81234,
      ),
    ], recorder: 'Ed Stone');
    expect(irec, contains('Taxon,Common name,Date,Time,'));
    expect(irec, contains('Erithacus rubecula,European Robin,2026-12-07,08:00:00,51.14321,-2.81234,50,1,Ed Stone,ES,verified,'));

    final gcse = exportGcseFieldworkCsv(
      dateLabel: 'Mon 7 Dec',
      hourlySpecies: List<int>.generate(24, (h) => h == 7 ? 12 : 0),
      hourlyActiveMinutes: List<int>.generate(24, (h) => h == 7 ? 34 : 0),
      hourlyCalls: List<int>.generate(24, (h) => h == 7 ? 88 : 0),
      weather: const {'temperatureC': 7.5, 'symbol': 'partlycloudy_day'},
    );
    final gcseLines = gcse.trim().split('\n');
    expect(gcseLines.length, 25);
    expect(gcseLines[8], 'Mon 7 Dec,07:00,12,34,88,7.5,partlycloudy_day');
  });

  test('appendGuanoChunk embeds a valid RIFF guan subchunk with GUANO 1.0 payload', () {
    final wav = encodeWav(Float32List(160), 48000);
    final record = EcologicalRecord(
      occurrenceId: 'occ-1',
      eventId: 'ev-1',
      at: DateTime.utc(2026, 12, 7, 21, 30),
      sci: 'Pipistrellus pipistrellus',
      common: 'Common Pipistrelle',
      confidence: 0.923,
      model: 'BattyBirdNET',
      reviewStatus: 'correct',
      reviewedBy: 'ES',
      lat: 51.14321,
      lon: -2.81234,
      modelType: 'bat',
    );
    final tagged = appendGuanoChunk(wav, guanoFieldsFor(record));
    expect(tagged.length, greaterThan(wav.length));
    // Total RIFF size at bytes 4..7 == tagged.length - 8
    final bd = ByteData.sublistView(tagged);
    expect(bd.getUint32(4, Endian.little), tagged.length - 8);
    // 'guan' chunk starts right at wav.length
    expect(String.fromCharCodes(tagged.sublist(wav.length, wav.length + 4)), 'guan');
    final payloadLen = bd.getUint32(wav.length + 4, Endian.little);
    final payloadText = utf8.decode(tagged.sublist(wav.length + 8, wav.length + 8 + payloadLen));
    expect(payloadText, startsWith('GUANO|Version:1.0\n'));
    expect(payloadText, contains('Species Auto ID: Pipistrellus pipistrellus'));
    expect(payloadText, contains('Species Manual ID: Pipistrellus pipistrellus'));
    expect(payloadText, contains('Birdsongs|Verifier: ES'));
    // Blurred position rather than exact 51.14321
    expect(payloadText, isNot(contains('51.14321')));
  });

  test('JSON exports match DwC, BTO/eBird, iRecord, and GCSE schemas and preserve coordinate privacy', () {
    final t = DateTime.utc(2026, 12, 7, 7, 15);
    final ses = Session(id: 1, uuid: 'ev-1', start: t, lat: 51.14321, lon: -2.81234);
    final owl = EcologicalRecord.fromLocal(
      Detection(
        id: 1,
        uuid: 'occ-owl',
        model: 'BirdNET+ v3.0',
        sci: 'Tyto alba',
        common: 'Barn Owl',
        confidence: 0.91,
        at: t,
      ),
      ses,
    );
    final dwc = jsonDecode(exportDarwinCoreJson([owl])) as Map<String, dynamic>;
    expect(dwc['schema'], 'DarwinCore');
    final dwcRec = (dwc['records'] as List).single as Map<String, dynamic>;
    expect(dwcRec['scientificName'], 'Tyto alba');
    expect(dwcRec['coordinateUncertaintyInMeters'], 2000);
    expect(dwcRec['decimalLatitude'], isNot(51.14321));

    final bto = jsonDecode(exportBirdTrackChecklistJson(
      locationName: 'Ham Wall',
      start: t,
      lat: 51.14321,
      lon: -2.81234,
      species: const [
        ChecklistSpecies(sci: 'Tyto alba', common: 'Barn Owl', count: 1, activeMinutes: 1),
      ],
    )) as Map<String, dynamic>;
    expect(bto['schema'], 'BTO/eBird');
    expect(((bto['species'] as List).single as Map)['schedule1'], 'Yes');

    final irec = jsonDecode(exportIRecordJson([owl], recorder: 'Ed')) as Map<String, dynamic>;
    expect(irec['schema'], 'iRecord');
    expect(((irec['records'] as List).single as Map)['Recorder'], 'Ed');

    final gcse = jsonDecode(exportGcseFieldworkJson(
      dateLabel: 'Mon 7 Dec',
      hourlySpecies: List<int>.generate(24, (h) => h == 7 ? 5 : 0),
      hourlyActiveMinutes: List<int>.generate(24, (h) => h == 7 ? 12 : 0),
      hourlyCalls: List<int>.generate(24, (h) => h == 7 ? 20 : 0),
      weather: const {'temperatureC': 6.0, 'symbol': 'cloudy'},
    )) as Map<String, dynamic>;
    expect(gcse['schema'], 'GCSE Hourly');
    final hours = gcse['hours'] as List;
    expect(hours.length, 24);
    expect((hours[7] as Map)['Species richness'], 5);
  });

  test('Astur gentilis resolves to UK Schedule 1 and checklist isBat blurs whole checklist', () {
    expect(isUkSchedule1('Astur gentilis'), isTrue);
    final pos = applyCoordinatePrivacy(
      lat: 51.14321,
      lon: -2.81234,
      sci: 'Astur gentilis',
    );
    expect(pos.uncertaintyM, 2000);
    expect(pos.lat, isNot(51.14321));

    final bto = exportBirdTrackChecklistCsv(
      locationName: 'Somerset Levels',
      start: DateTime(2026, 12, 7, 21, 0),
      lat: 51.14321,
      lon: -2.81234,
      species: const [
        ChecklistSpecies(
          sci: 'Erithacus rubecula',
          common: 'European Robin',
          count: 1,
          activeMinutes: 1,
        ),
        ChecklistSpecies(
          sci: 'Chiroptera sp',
          common: 'Unidentified Bat Call',
          count: 5,
          activeMinutes: 3,
          isBat: true,
        ),
      ],
    );
    final lines = bto.trim().split('\n');
    expect(lines.length, 3);
    expect(lines[1], contains(',2000,'));
    expect(lines[1], isNot(contains('51.14321')));
    expect(lines[2], contains(',2000,'));
    expect(lines[2], isNot(contains('51.14321')));
  });

  test('GCSE hourly exports leave unavailable series blank/omitted rather than emitting 0', () {
    final csv = exportGcseFieldworkCsv(
      dateLabel: 'Mon 7 Dec',
      hourlySpecies: List<int>.generate(24, (h) => h == 7 ? 5 : 0),
      hourlyActiveMinutes: null,
      hourlyCalls: List<int>.generate(24, (h) => h == 7 ? 20 : 0),
    );
    expect(csv.trim().split('\n')[8], 'Mon 7 Dec,07:00,5,,20,,');

    final decoded = jsonDecode(exportGcseFieldworkJson(
      dateLabel: 'Mon 7 Dec',
      hourlySpecies: List<int>.generate(24, (h) => h == 7 ? 5 : 0),
      hourlyActiveMinutes: null,
      hourlyCalls: List<int>.generate(24, (h) => h == 7 ? 20 : 0),
    )) as Map<String, dynamic>;
    final h7 = (decoded['hours'] as List)[7] as Map<String, dynamic>;
    expect(h7['Species richness'], 5);
    expect(h7['Calls'], 20);
    expect(h7.containsKey('Active minutes'), isFalse);
  });

  test('CSV exports neutralise leading spreadsheet formula characters while keeping signed numbers', () {
    final csv = exportDarwinCoreCsv([
      EcologicalRecord(
        occurrenceId: 'id-1',
        eventId: 'ev-1',
        at: DateTime.utc(2026, 12, 7, 9, 0),
        sci: 'Erithacus rubecula',
        common: 'European Robin',
        confidence: 0.9,
        model: 'BirdNET+ v3.0',
        note: '=HYPERLINK("https://evil.example","click")',
        lat: 51.14321,
        lon: -2.81234,
      ),
    ]);
    expect(csv, contains('\'=HYPERLINK'));
    expect(csv, contains(',51.14321,-2.81234,'));
  });

  test('GUANO marks manual sightings, deduplicates GUANO|Version, and rejects header-only WAVs', () {
    final manualFields = guanoFieldsFor(
      EcologicalRecord(
        occurrenceId: 'man-1',
        eventId: 'ev-1',
        at: DateTime.utc(2026, 12, 7, 10, 0),
        sci: 'Erithacus rubecula',
        common: 'European Robin',
        confidence: 1.0,
        model: 'Manual',
        isManual: true,
      ),
    );
    expect(manualFields['Species Manual ID'], 'Erithacus rubecula');
    expect(manualFields.containsKey('Species Auto ID'), isFalse);

    final wav = encodeWav(Float32List(160), 48000);
    final tagged = appendGuanoChunk(wav, {...manualFields, 'GUANO|Version': '1.0'});
    final payloadLen = ByteData.sublistView(tagged).getUint32(wav.length + 4, Endian.little);
    final payloadText = utf8.decode(tagged.sublist(wav.length + 8, wav.length + 8 + payloadLen));
    expect('GUANO|Version:'.allMatches(payloadText).length, 1);

    final stub = Uint8List.fromList([... 'RIFF'.codeUnits, 4, 0, 0, 0, ...'WAVE'.codeUnits]);
    expect(() => appendGuanoChunk(stub, manualFields), throwsFormatException);
  });
}
