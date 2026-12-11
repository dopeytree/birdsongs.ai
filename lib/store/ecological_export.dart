import 'dart:convert';
import 'dart:typed_data';

import '../native/conservation_status.dart';
import '../native/station_feed.dart';
import '../settings.dart' show Station;
import 'detection_store.dart';

/// Location privacy mode applied to exported coordinates.
enum CoordinatePrivacy {
  publicBlurred2km('2 km blur', 'Blur UK Schedule 1 & bats to 2 km tetrad'),
  publicBlurred10km('10 km blur', 'Blur UK Schedule 1 & bats to 10 km hectad'),
  confidentialFull('Full coordinates', 'Confidential LERC / licensed ecologist export');

  const CoordinatePrivacy(this.label, this.summary);
  final String label;
  final String summary;
}

double _snapGrid(double value, double step) {
  final idx = (value / step).floor();
  return double.parse(((idx + 0.5) * step).toStringAsFixed(5));
}

/// Applies Schedule 1 & bat coordinate blurring unless [privacy] is
/// [CoordinatePrivacy.confidentialFull].
({double? lat, double? lon, int? uncertaintyM, String? withheld}) applyCoordinatePrivacy({
  required double? lat,
  required double? lon,
  required String sci,
  String common = '',
  String? modelType,
  String? classification,
  CoordinatePrivacy privacy = CoordinatePrivacy.publicBlurred2km,
}) {
  if (lat == null || lon == null || !lat.isFinite || !lon.isFinite) {
    return (lat: null, lon: null, uncertaintyM: null, withheld: null);
  }
  final sensitive = isSensitiveLocationSpecies(
    sci,
    common: common,
    modelType: modelType,
    classification: classification,
  );
  if (sensitive && privacy != CoordinatePrivacy.confidentialFull) {
    if (privacy == CoordinatePrivacy.publicBlurred10km) {
      return (
        lat: _snapGrid(lat, 0.1),
        lon: _snapGrid(lon, 0.15),
        uncertaintyM: 10000,
        withheld: 'Coordinates blurred to 10 km for sensitive species (UK Schedule 1 / bat)',
      );
    }
    return (
      lat: _snapGrid(lat, 0.02),
      lon: _snapGrid(lon, 0.03),
      uncertaintyM: 2000,
      withheld: 'Coordinates blurred to 2 km for sensitive species (UK Schedule 1 / bat)',
    );
  }
  return (
    lat: double.parse(lat.toStringAsFixed(5)),
    lon: double.parse(lon.toStringAsFixed(5)),
    uncertaintyM: 50,
    withheld: null,
  );
}

/// Normalised observation record for ecological exports (local or remote station).
class EcologicalRecord {
  const EcologicalRecord({
    required this.occurrenceId,
    required this.eventId,
    required this.at,
    required this.sci,
    required this.common,
    required this.confidence,
    required this.model,
    this.isManual = false,
    this.evidence,
    this.reviewStatus = 'unreviewed',
    this.reviewedBy,
    this.note,
    this.lat,
    this.lon,
    this.samplingProtocol = 'Passive acoustic monitoring',
    this.modelType,
    this.speciesClass,
  });

  final String occurrenceId;
  final String eventId;
  final DateTime at;
  final String sci;
  final String common;
  final double confidence;
  final String model;
  final bool isManual;
  final String? evidence;
  final String reviewStatus;
  final String? reviewedBy;
  final String? note;
  final double? lat;
  final double? lon;
  final String samplingProtocol;
  final String? modelType;
  final String? speciesClass;

  factory EcologicalRecord.fromLocal(Detection d, Session ses) => EcologicalRecord(
        occurrenceId: d.uuid,
        eventId: ses.uuid,
        at: d.at,
        sci: d.sci,
        common: d.common,
        confidence: d.confidence,
        model: d.model,
        isManual: d.source == 'manual',
        evidence: d.evidence,
        reviewStatus: d.reviewStatus,
        reviewedBy: d.reviewedBy,
        note: d.note,
        lat: d.lat ?? ses.lat,
        lon: d.lon ?? ses.lon,
        samplingProtocol: d.source == 'manual'
            ? 'Human field observation'
            : 'Passive acoustic monitoring; handheld mobile device',
      );

  factory EcologicalRecord.fromStationCall(
    StationCall c,
    Station st, {
    (double, double)? place,
  }) =>
      EcologicalRecord(
        occurrenceId: '${st.id}-${c.id}-${c.at.millisecondsSinceEpoch}',
        eventId: '${st.id}-${_ymd(c.at)}',
        at: c.at,
        sci: c.sci,
        common: c.common,
        confidence: c.confidence,
        model: st.isBirdWeather ? 'BirdWeather' : 'BirdNET-Go',
        reviewStatus: switch (c.verified) {
          'correct' => 'correct',
          'false_positive' || 'wrong' => 'wrong',
          _ => 'unreviewed',
        },
        lat: place?.$1,
        lon: place?.$2,
        samplingProtocol: c.modelType == 'bat' || c.speciesClass == 'bat'
            ? 'Passive acoustic monitoring; static ultrasonic station'
            : 'Passive acoustic monitoring; static station',
        modelType: c.modelType,
        speciesClass: c.speciesClass,
      );
}

String _two(int n) => n.toString().padLeft(2, '0');
String _ymd(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';
String _hms(DateTime d) => '${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)}';

String _csvCell(Object? value) {
  if (value == null) return '';
  var s = '$value';
  if (value is String && s.isNotEmpty) {
    final first = s.codeUnitAt(0);
    final isFormulaLead = first == 0x3D /* = */ ||
        first == 0x2B /* + */ ||
        first == 0x40 /* @ */ ||
        first == 0x09 /* \t */ ||
        first == 0x0D /* \r */ ||
        (first == 0x2D /* - */ && num.tryParse(s) == null);
    if (isFormulaLead) {
      s = "'$s";
    }
  }
  if (s.contains(',') || s.contains('"') || s.contains('\n') || s.contains('\r')) {
    return '"${s.replaceAll('"', '""')}"';
  }
  return s;
}

String _csvRow(List<Object?> cells) => cells.map(_csvCell).join(',');

String _mapsToCsv(List<String> columns, List<Map<String, Object?>> rows) {
  final lines = <String>[_csvRow(columns)];
  for (final row in rows) {
    lines.add(_csvRow([for (final col in columns) row[col]]));
  }
  return '${lines.join('\n')}\n';
}

String _prettyJson(Object? data) => '${const JsonEncoder.withIndent('  ').convert(data)}\n';

List<Map<String, Object?>> _stripNulls(List<Map<String, Object?>> rows) => [
      for (final row in rows)
        {
          for (final entry in row.entries)
            if (entry.value != null && entry.value != '') entry.key: entry.value,
        },
    ];

String _dwcVerificationStatus(String reviewStatus) => switch (reviewStatus) {
      'correct' => 'verified',
      'wrong' || 'false_positive' => 'rejected',
      _ => 'unverified',
    };

const List<String> _dwcColumns = [
  'occurrenceID',
  'eventID',
  'basisOfRecord',
  'scientificName',
  'vernacularName',
  'eventDate',
  'decimalLatitude',
  'decimalLongitude',
  'coordinateUncertaintyInMeters',
  'geodeticDatum',
  'identificationVerificationStatus',
  'identifiedBy',
  'identificationRemarks',
  'samplingProtocol',
  'informationWithheld',
  'occurrenceRemarks',
];

List<Map<String, Object?>> _darwinCoreRows(
  List<EcologicalRecord> records, {
  CoordinatePrivacy privacy = CoordinatePrivacy.publicBlurred2km,
  String defaultObserver = '',
}) {
  return [
    for (final r in records)
      () {
        final pos = applyCoordinatePrivacy(
          lat: r.lat,
          lon: r.lon,
          sci: r.sci,
          common: r.common,
          modelType: r.modelType,
          classification: r.speciesClass,
          privacy: privacy,
        );
        final verifier = r.reviewedBy?.trim().isNotEmpty == true
            ? r.reviewedBy!.trim()
            : (r.reviewStatus != 'unreviewed' || r.isManual ? defaultObserver.trim() : '');
        final identifiedBy = verifier.isNotEmpty ? verifier : r.model;
        final idRemarks = r.isManual
            ? 'Manual field sighting${r.evidence != null ? ' (${r.evidence})' : ''}'
            : 'Model: ${r.model}; confidence: ${r.confidence.toStringAsFixed(3)}';
        return <String, Object?>{
          'occurrenceID': r.occurrenceId,
          'eventID': r.eventId,
          'basisOfRecord': r.isManual ? 'HumanObservation' : 'MachineObservation',
          'scientificName': r.sci,
          'vernacularName': r.common,
          'eventDate': r.at.toUtc().toIso8601String(),
          'decimalLatitude': pos.lat,
          'decimalLongitude': pos.lon,
          'coordinateUncertaintyInMeters': pos.uncertaintyM,
          'geodeticDatum': pos.lat != null ? 'WGS84' : null,
          'identificationVerificationStatus': _dwcVerificationStatus(r.reviewStatus),
          'identifiedBy': identifiedBy,
          'identificationRemarks': idRemarks,
          'samplingProtocol': r.samplingProtocol,
          'informationWithheld': pos.withheld,
          'occurrenceRemarks': r.note,
        };
      }(),
  ];
}

/// Darwin Core (DwC) occurrence CSV (`basisOfRecord: MachineObservation` / `HumanObservation`)
/// compatible with NBN Atlas and GBIF.
String exportDarwinCoreCsv(
  List<EcologicalRecord> records, {
  CoordinatePrivacy privacy = CoordinatePrivacy.publicBlurred2km,
  String defaultObserver = '',
}) =>
    _mapsToCsv(_dwcColumns, _darwinCoreRows(records, privacy: privacy, defaultObserver: defaultObserver));

/// Darwin Core (DwC) occurrence JSON matching [exportDarwinCoreCsv].
String exportDarwinCoreJson(
  List<EcologicalRecord> records, {
  CoordinatePrivacy privacy = CoordinatePrivacy.publicBlurred2km,
  String defaultObserver = '',
}) =>
    _prettyJson({
      'schema': 'DarwinCore',
      'privacy': privacy.name,
      'records': _stripNulls(_darwinCoreRows(records, privacy: privacy, defaultObserver: defaultObserver)),
    });

/// Species summary row for BTO BirdTrack / eBird checklist exports.
class ChecklistSpecies {
  const ChecklistSpecies({
    required this.sci,
    required this.common,
    required this.count,
    required this.activeMinutes,
    this.isBat = false,
  });

  final String sci;
  final String common;
  final int count;
  final int activeMinutes;
  final bool isBat;
}

const List<String> _btoColumns = [
  'scientificName',
  'commonName',
  'count',
  'activeMinutes',
  'bocc5Status',
  'schedule1',
  'date',
  'startTime',
  'durationMinutes',
  'distanceKm',
  'protocol',
  'latitude',
  'longitude',
  'coordinateUncertaintyInMeters',
  'locationName',
  'observer',
];

List<Map<String, Object?>> _birdTrackRows({
  required String locationName,
  required DateTime start,
  Duration? duration,
  double? distanceKm,
  double? lat,
  double? lon,
  required List<ChecklistSpecies> species,
  CoordinatePrivacy privacy = CoordinatePrivacy.publicBlurred2km,
  String observer = '',
}) {
  final protocol = distanceKm != null && distanceKm >= 0.05 ? 'Traveling' : 'Stationary';
  final durMin = duration?.inMinutes;
  final distStr = distanceKm?.toStringAsFixed(2);
  // All checklist rows share one survey location, so blur the entire
  // checklist whenever any included species is protected or a bat.
  final hasSensitive = species.any(
    (sp) =>
        sp.isBat ||
        isSensitiveLocationSpecies(
          sp.sci,
          common: sp.common,
        ),
  );
  final pos = applyCoordinatePrivacy(
    lat: lat,
    lon: lon,
    sci: '',
    classification: hasSensitive ? 'bat' : null,
    privacy: privacy,
  );
  return [
    for (final sp in species)
      () {
        final cons = conservationStatusOf(sp.sci);
        return <String, Object?>{
          'scientificName': sp.sci,
          'commonName': sp.common,
          'count': sp.count,
          'activeMinutes': sp.activeMinutes,
          'bocc5Status': cons?.bocc?.shortLabel ?? 'Green',
          'schedule1': cons?.schedule1 == true ? 'Yes' : 'No',
          'date': _ymd(start),
          'startTime': '${_two(start.hour)}:${_two(start.minute)}',
          'durationMinutes': durMin,
          'distanceKm': distStr,
          'protocol': protocol,
          'latitude': pos.lat,
          'longitude': pos.lon,
          'coordinateUncertaintyInMeters': pos.uncertaintyM,
          'locationName': locationName,
          'observer': observer.trim(),
        };
      }(),
  ];
}

/// Effort-normalised intermediate species checklist CSV for BTO BirdTrack / eBird workflows.
String exportBirdTrackChecklistCsv({
  required String locationName,
  required DateTime start,
  Duration? duration,
  double? distanceKm,
  double? lat,
  double? lon,
  required List<ChecklistSpecies> species,
  CoordinatePrivacy privacy = CoordinatePrivacy.publicBlurred2km,
  String observer = '',
}) =>
    _mapsToCsv(
      _btoColumns,
      _birdTrackRows(
        locationName: locationName,
        start: start,
        duration: duration,
        distanceKm: distanceKm,
        lat: lat,
        lon: lon,
        species: species,
        privacy: privacy,
        observer: observer,
      ),
    );

/// Effort-normalised intermediate species checklist JSON matching [exportBirdTrackChecklistCsv].
String exportBirdTrackChecklistJson({
  required String locationName,
  required DateTime start,
  Duration? duration,
  double? distanceKm,
  double? lat,
  double? lon,
  required List<ChecklistSpecies> species,
  CoordinatePrivacy privacy = CoordinatePrivacy.publicBlurred2km,
  String observer = '',
}) =>
    _prettyJson({
      'schema': 'BTO/eBird',
      'privacy': privacy.name,
      'species': _stripNulls(_birdTrackRows(
        locationName: locationName,
        start: start,
        duration: duration,
        distanceKm: distanceKm,
        lat: lat,
        lon: lon,
        species: species,
        privacy: privacy,
        observer: observer,
      )),
    });

const List<String> _irecordColumns = [
  'Taxon',
  'Common name',
  'Date',
  'Time',
  'Latitude',
  'Longitude',
  'Precision (m)',
  'Count',
  'Recorder',
  'Verifier',
  'Verification status',
  'Comment',
];

List<Map<String, Object?>> _irecordRows(
  List<EcologicalRecord> records, {
  CoordinatePrivacy privacy = CoordinatePrivacy.publicBlurred2km,
  String recorder = '',
}) {
  return [
    for (final r in records)
      () {
        final pos = applyCoordinatePrivacy(
          lat: r.lat,
          lon: r.lon,
          sci: r.sci,
          common: r.common,
          modelType: r.modelType,
          classification: r.speciesClass,
          privacy: privacy,
        );
        final recName = recorder.trim().isNotEmpty ? recorder.trim() : r.model;
        final verName = r.reviewedBy?.trim().isNotEmpty == true ? r.reviewedBy!.trim() : '';
        return <String, Object?>{
          'Taxon': r.sci,
          'Common name': r.common,
          'Date': _ymd(r.at),
          'Time': _hms(r.at),
          'Latitude': pos.lat,
          'Longitude': pos.lon,
          'Precision (m)': pos.uncertaintyM,
          'Count': 1,
          'Recorder': recName,
          'Verifier': verName,
          'Verification status': _dwcVerificationStatus(r.reviewStatus),
          'Comment': r.note,
        };
      }(),
  ];
}

/// iRecord / LERC submission CSV with verification status and precision.
String exportIRecordCsv(
  List<EcologicalRecord> records, {
  CoordinatePrivacy privacy = CoordinatePrivacy.publicBlurred2km,
  String recorder = '',
}) =>
    _mapsToCsv(_irecordColumns, _irecordRows(records, privacy: privacy, recorder: recorder));

/// iRecord / LERC submission JSON matching [exportIRecordCsv].
String exportIRecordJson(
  List<EcologicalRecord> records, {
  CoordinatePrivacy privacy = CoordinatePrivacy.publicBlurred2km,
  String recorder = '',
}) =>
    _prettyJson({
      'schema': 'iRecord',
      'privacy': privacy.name,
      'records': _stripNulls(_irecordRows(records, privacy: privacy, recorder: recorder)),
    });

const List<String> _gcseColumns = [
  'Date',
  'Hour',
  'Species richness',
  'Active minutes',
  'Calls',
  'Temperature C',
  'Weather',
];

List<Map<String, Object?>> _gcseRows({
  required String dateLabel,
  List<int>? hourlySpecies,
  List<int>? hourlyActiveMinutes,
  List<int>? hourlyCalls,
  Map<String, dynamic>? weather,
}) {
  final temp = weather?['temperatureC'] as num?;
  final symbol = weather?['symbol'] as String?;
  return [
    for (var h = 0; h < 24; h++)
      <String, Object?>{
        'Date': dateLabel,
        'Hour': '${_two(h)}:00',
        'Species richness': hourlySpecies != null && h < hourlySpecies.length ? hourlySpecies[h] : null,
        'Active minutes':
            hourlyActiveMinutes != null && h < hourlyActiveMinutes.length ? hourlyActiveMinutes[h] : null,
        'Calls': hourlyCalls != null && h < hourlyCalls.length ? hourlyCalls[h] : null,
        'Temperature C': temp,
        'Weather': symbol,
      },
  ];
}

/// GCSE Natural History / Geography hourly fieldwork CSV (`00:00`..`23:00`).
String exportGcseFieldworkCsv({
  required String dateLabel,
  List<int>? hourlySpecies,
  List<int>? hourlyActiveMinutes,
  List<int>? hourlyCalls,
  Map<String, dynamic>? weather,
}) =>
    _mapsToCsv(
      _gcseColumns,
      _gcseRows(
        dateLabel: dateLabel,
        hourlySpecies: hourlySpecies,
        hourlyActiveMinutes: hourlyActiveMinutes,
        hourlyCalls: hourlyCalls,
        weather: weather,
      ),
    );

/// GCSE Natural History / Geography hourly fieldwork JSON (`00:00`..`23:00`).
String exportGcseFieldworkJson({
  required String dateLabel,
  List<int>? hourlySpecies,
  List<int>? hourlyActiveMinutes,
  List<int>? hourlyCalls,
  Map<String, dynamic>? weather,
}) =>
    _prettyJson({
      'schema': 'GCSE Hourly',
      'date': dateLabel,
      'hours': _stripNulls(_gcseRows(
        dateLabel: dateLabel,
        hourlySpecies: hourlySpecies,
        hourlyActiveMinutes: hourlyActiveMinutes,
        hourlyCalls: hourlyCalls,
        weather: weather,
      )),
    });

/// Builds standard GUANO metadata key/value pairs for an [EcologicalRecord].
Map<String, String> guanoFieldsFor(
  EcologicalRecord r, {
  CoordinatePrivacy privacy = CoordinatePrivacy.publicBlurred2km,
}) {
  final pos = applyCoordinatePrivacy(
    lat: r.lat,
    lon: r.lon,
    sci: r.sci,
    common: r.common,
    modelType: r.modelType,
    classification: r.speciesClass,
    privacy: privacy,
  );
  return {
    'Timestamp': r.at.toUtc().toIso8601String(),
    if (r.isManual)
      'Species Manual ID': r.sci
    else ...{
      'Species Auto ID': r.sci,
      if (r.reviewStatus == 'correct') 'Species Manual ID': r.sci,
    },
    if (pos.lat != null && pos.lon != null) 'Loc Position': '${pos.lat} ${pos.lon}',
    if (r.note != null && r.note!.trim().isNotEmpty) 'Note': r.note!.trim(),
    'Birdsongs|Model': r.model,
    'Birdsongs|Confidence': r.confidence.toStringAsFixed(3),
    if (r.reviewedBy != null && r.reviewedBy!.trim().isNotEmpty) 'Birdsongs|Verifier': r.reviewedBy!.trim(),
  };
}

/// Appends a standard RIFF `'guan'` GUANO metadata chunk onto valid WAV bytes.
///
/// Throws [FormatException] if [wavBytes] is not a valid RIFF WAVE file.
Uint8List appendGuanoChunk(Uint8List wavBytes, Map<String, String> fields) {
  if (wavBytes.length < 12) {
    throw const FormatException('Not a valid RIFF WAVE buffer.');
  }
  final riff = String.fromCharCodes(wavBytes.sublist(0, 4));
  final wave = String.fromCharCodes(wavBytes.sublist(8, 12));
  if (riff != 'RIFF' || wave != 'WAVE') {
    throw const FormatException('Not a valid RIFF WAVE buffer.');
  }

  final srcBd = ByteData.sublistView(wavBytes);
  var offset = 12;
  var hasFmt = false;
  var hasData = false;
  while (offset + 8 <= wavBytes.length) {
    final chunkId = String.fromCharCodes(wavBytes.sublist(offset, offset + 4));
    final chunkSize = srcBd.getUint32(offset + 4, Endian.little);
    final next = offset + 8 + chunkSize + (chunkSize.isOdd ? 1 : 0);
    if (next > wavBytes.length) {
      throw const FormatException('Truncated RIFF WAVE chunk.');
    }
    if (chunkId == 'fmt ' && chunkSize >= 16) hasFmt = true;
    if (chunkId == 'data') hasData = true;
    offset = next;
  }
  if (!hasFmt || !hasData) {
    throw const FormatException('RIFF WAVE buffer is missing required fmt/data chunks.');
  }

  final keys = fields.keys.toList()..sort();
  final buf = StringBuffer('GUANO|Version:1.0\n');
  for (final k in keys) {
    if (k == 'GUANO|Version') continue;
    final v = fields[k]?.replaceAll('\r', ' ').replaceAll('\n', ' ').trim() ?? '';
    if (v.isEmpty) continue;
    buf.writeln('$k: $v');
  }
  final payload = Uint8List.fromList(utf8.encode(buf.toString()));
  final pad = payload.length.isOdd ? 1 : 0;
  final out = Uint8List(wavBytes.length + 8 + payload.length + pad);
  out.setRange(0, wavBytes.length, wavBytes);

  final chunkStart = wavBytes.length;
  out[chunkStart] = 0x67; // g
  out[chunkStart + 1] = 0x75; // u
  out[chunkStart + 2] = 0x61; // a
  out[chunkStart + 3] = 0x6E; // n

  final bd = ByteData.sublistView(out);
  bd.setUint32(chunkStart + 4, payload.length, Endian.little);
  out.setRange(chunkStart + 8, chunkStart + 8 + payload.length, payload);
  if (pad == 1) out[chunkStart + 8 + payload.length] = 0;

  // Update RIFF chunk size (total file length - 8 bytes).
  bd.setUint32(4, out.length - 8, Endian.little);
  return out;
}
