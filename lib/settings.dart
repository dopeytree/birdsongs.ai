import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'engine/labels.dart' show isAnimalLabel, taxonClassOf;
import 'native/station_filter.dart' show StationFilterConfig, StationWeightingMode;

enum AppMode { station, listen }

/// Everything the user can change, saved as JSON beside the app's data.
class Settings extends ChangeNotifier {
  Settings._(this._file);

  final File _file;

  /// False until the welcome screens have been finished or skipped.
  bool onboarded = false;

  AppMode mode = AppMode.listen;

  /// Remote stations the user has saved; [stationId] is the one in use.
  List<Station> stations = [];
  String? stationId;

  /// Whether each station's past days are filled in on this device (by
  /// its id): a phone asks first; elsewhere they are, unless switched off.
  Map<String, bool> stationKeepPast = {};

  /// Deleted remote station ids -> epoch ms when deleted, so removed stations
  /// never resurrect across devices synced via iCloud Drive.
  Map<String, int> deletedStations = {};

  /// Whether this device fills in [st]'s past days: as answered, else yes
  /// on a computer and not yet on a phone; null on a phone not yet asked.
  bool? keepPastOf(Station st) =>
      stationKeepPast[st.id] ?? (Platform.isIOS || Platform.isAndroid ? null : true);

  /// The station a remote plate shows: the chosen one, else the first.
  Station? get station {
    for (final x in stations) {
      if (x.id == stationId) return x;
    }
    return stations.isEmpty ? null : stations.first;
  }

  /// The station in use, as the rest of the app asks for it.
  String get birdnetUrl => station?.birdnetUrl ?? '';
  String get birdweatherStation => station?.birdweather ?? '';

  /// The plate's station button: from Listen here, the station last shown;
  /// on a station, the next saved one, round again.
  void nextStation() => update((x) {
        if (x.stations.isEmpty) return;
        if (x.mode == AppMode.listen) {
          x.mode = AppMode.station;
          x.stationId = x.station!.id;
          x.plateMode = defaultPlateMode;
          return;
        }
        final i = x.stations.indexWhere((st) => st.id == x.station?.id);
        x.stationId = x.stations[(i + 1) % x.stations.length].id;
      });

  /// Where the station button goes next, for its tooltip.
  String get nextStationName {
    if (stations.isEmpty) return 'Add a station';
    if (mode == AppMode.listen) return station!.name;
    final i = stations.indexWhere((st) => st.id == station?.id);
    return stations[(i + 1) % stations.length].name;
  }

  /// Saves a new station, or [replace]s one, and switches to it.
  void putStation(Station st, {String? replace}) => update((x) {
        if (replace != null && replace != st.id) {
          x.deletedStations[replace] = DateTime.now().millisecondsSinceEpoch;
          x.stationKeepPast.remove(replace);
        }
        x.deletedStations.remove(st.id);
        final i = x.stations.indexWhere((o) => o.id == (replace ?? st.id));
        if (i >= 0) {
          x.stations[i] = st;
        } else {
          x.stations.add(st);
        }
        x.stationId = st.id;
        x.mode = AppMode.station;
        x.plateMode = defaultPlateMode;
        x.nativeSizeBy = 'calls';
      });

  /// Forgets a station; a plate that was showing it moves to the next one,
  /// or to Listen here when none is left.
  void removeStation(String id) => update((x) {
        final i = x.stations.indexWhere((o) => o.id == id);
        if (i < 0) return;
        final wasShown = x.station?.id == id;
        x.stations.removeAt(i);
        x.deletedStations[id] = DateTime.now().millisecondsSinceEpoch;
        x.stationKeepPast.remove(id);
        if (!wasShown) return;
        if (x.stations.isEmpty) {
          x.stationId = null;
          x.mode = AppMode.listen;
          x.plateMode = defaultPlateMode;
          x.nativeSizeBy = 'time';
        } else {
          x.stationId = x.stations[i.clamp(0, x.stations.length - 1)].id;
        }
      });

  /// Listen here: minimum score for a detection.
  double threshold = 0.65;

  /// Listen here: seconds between analyses.
  double hopSeconds = 1.0;

  /// Listen here: which microphone hears the birds. 'phone' (the phone's
  /// own: full range, and music keeps playing in high quality on Bluetooth
  /// headphones) or 'headset' (headphones' or a headset's: Bluetooth sends
  /// it at call quality, which loses the higher songs and turns music to
  /// call quality too). Other apps' audio keeps playing either way.
  String micSource = 'phone';

  /// Listen here: saved clip audio format — 'aac' (AAC 128 kbps .m4a, default)
  /// or 'wav' (uncompressed PCM .wav).
  String clipFormat = 'aac';

  /// Optional LAN / Unraid Codex server URL (e.g. `http://192.168.1.50:8090`).
  /// When set, the app checks this server first for cached plates & thumbnails
  /// and can bidirectionally sync curation verdicts with its Review UI.
  String codexServerUrl = '';

  /// Optional recorder / verifier name or initials for review trails and exports.
  String verifierName = '';

  /// Sync sessions, recordings, plate choices, preferences and logs via iCloud
  /// Drive on Apple devices (enabled by default on iOS and macOS).
  bool icloudSync = Platform.isIOS || Platform.isMacOS;

  /// Timestamp (epoch ms) of the latest portable preference edit, used when
  /// merging settings across devices via iCloud Drive.
  int syncUpdatedAt = 0;

  /// True while [mergeFromSyncJson] is notifying listeners so [ICloudSync]
  /// does not trigger a redundant upload loop.
  bool applyingRemoteSync = false;

  /// Listen here: the same species from the same model within this many
  /// seconds counts as the same call.
  double repeatSeconds = 10.0;

  /// Non-animal sound classes (Music, Siren, Engine, etc.) are permanently
  /// filtered out everywhere in the app.
  bool get animalsOnly => true;

  /// Post a local notification when a brand-new lifetime species is detected.
  bool notifyNewSpecies = true;

  /// Test mode: post a local notification for every detected species, not just
  /// brand-new lifetime species.
  bool notifyAllSpecies = false;

  /// Default species / sound names ignored from detections and the plate.
  static const defaultIgnoredSpecies = <String>[
    'Human',
    'Humans',
    'Dog',
    'Domestic Cat',
    'Engine',
    'Domestic sounds',
    'Home sounds',
    'Harbor Seal',
  ];

  /// Species or sound names to ignore (case-insensitive whole-word match
  /// against common or scientific name). Editable in Settings > Listening.
  List<String> ignoredSpecies = List<String>.of(defaultIgnoredSpecies);

  /// Optional taxonomic class filters (BirdNET Live style).
  bool ignoreMammals = false;
  bool ignoreAmphibians = false;
  bool ignoreInsects = false;

  String? _ignoredKey;
  List<RegExp> _ignoredRes = const [];

  /// Whether a species or sound label should be hidden — either because it is
  /// a non-animal sound class (when [sci] is provided), excluded by taxonomic
  /// class toggles, or matches [ignoredSpecies].
  bool isIgnoredSpecies(String common, [String sci = '']) {
    final trimmedSci = sci.trim();
    if (trimmedSci.isNotEmpty && !isAnimalLabel(trimmedSci, common.trim())) {
      return true;
    }
    if (ignoreMammals || ignoreAmphibians || ignoreInsects) {
      final cls = taxonClassOf(trimmedSci, common);
      if (ignoreMammals && cls == 'mammalia') return true;
      if (ignoreAmphibians && cls == 'amphibia') return true;
      if (ignoreInsects && cls == 'insecta') return true;
    }
    if (ignoredSpecies.isEmpty) return false;
    final key = ignoredSpecies.join('\u0000');
    if (key != _ignoredKey) {
      _ignoredKey = key;
      _ignoredRes = [
        for (final raw in ignoredSpecies)
          if (raw.trim().isNotEmpty)
            RegExp(r'\b' + RegExp.escape(raw.trim()) + r'\b', caseSensitive: false),
      ];
    }
    for (final re in _ignoredRes) {
      if (re.hasMatch(common) || (sci.isNotEmpty && re.hasMatch(sci))) return true;
    }
    return false;
  }

  bool useGeomodel = false;
  double? latitude;
  double? longitude;
  double geoThreshold = 0.03;

  /// Run models on Apple's Core ML (Neural Engine or GPU) instead of the CPU.
  bool useCoreMl = false;

  /// Note the weather when a session starts (MET Norway, rough position).
  bool recordWeather = true;

  /// What the plate shows: its place, 1 to 7, in [plateModes], lettered a to
  /// g in the order the view button steps through them. Saved by the mode's [PlateMode.key], so a new order of
  /// the modes keeps the one chosen.
  int plateMode = defaultPlateMode;

  /// Models that listen. Each window goes through every one of them.
  Set<String> activeModels = {'bnl-v3-10k'};

  /// Which model's detections the plate draws, or 'all'.
  String plateModel = 'bnl-v3-10k';

  /// When installed models were last checked for a newer build, epoch ms.
  /// 0 until the first check succeeds.
  int modelCheckAt = 0;

  /// A manifest path to the epoch ms until which its notice stays hidden.
  Map<String, int> modelSnoozed = {};

  /// Manifest paths the user does not want offered again.
  Set<String> modelSkipped = {};

  /// Whether the user skipped the one-time prompt to download Laura's offline voice.
  bool voiceOfferSkipped = false;

  /// A newer build taken in place of a catalogue model, keyed by spec id.
  /// The fields are written by ModelUpdates.accept.
  Map<String, Map<String, dynamic>> modelOverrides = {};

  /// Sort order saved for "No pecking order":
  /// defaults to 'family' (Species), ascending, labels off.
  String equalSort = 'family';

  /// Sort direction for [equalSort]: true = ascending, false = descending.
  bool equalSortAsc = true;

  /// Name-ticket labels toggle saved specifically for "No pecking order"
  /// (per-view filter state so cycling views never bleeds labels onto Home).
  bool equalLabels = false;

  /// The Flutter plate's heading: the title line ("Birdsong #3/12") and the
  /// lines under it (when, where, the weather), as the web plate's Title
  /// and Date switches.
  bool nativeShowTitle = true;
  bool nativeShowDate = true;

  /// What runs along the bottom of the plate between the buttons (Listen here):
  /// 'scope_unfiltered' (HD live sonograph, default), 'scribble' (sepia pencil
  /// line), 'wave' (lighter black waveform for slower devices), or 'off'.
  String songScribbleMode = 'scope_unfiltered';

  bool get songScribble => songScribbleMode != 'off';

  /// The Flutter plate's collage: 'calls' (noisiest species), 'time'
  /// (recent ramblings) or 'equal' (no pecking order).
  String nativeSizeBy = 'calls';

  /// The Flutter plate: what is done to a plate still on its paper:
  /// 'cutout' (lifted off the page, as the web plate does), 'tint' or
  /// 'plain' (PlateStyle in lib/native/plate_library.dart).
  String nativePlateStyle = 'cutout';

  /// The Flutter plate: whether bundled animated plates are used:
  /// 'all' (on for all available species, default),
  /// 'center' (only the largest centred bird on the collage animates),
  /// or 'off' (always show normal still plates).
  String nativeAnimatedPlates = 'all';

  /// The Flutter plate: how the creature heard last is marked: 'centre' (a
  /// dot over it), 'below' (a dot under it, the app's choice for the web
  /// plate in Listen here), 'fade' (the rest faded) or 'none'.
  String nativeMarkAt = 'below';

  /// The Flutter plate: the collage takes what the heading and index leave
  /// of the screen, as the web plate's "Fit everything on one screen".
  bool nativeFit = true;

  /// The Flutter plate: power-law exponent controlling how much larger the
  /// centre/most-heard bird is relative to surrounding birds
  /// (`0.0` = even size, `0.30` = gentle default, `0.45` = classic, `0.60` = bold).
  double nativeCollageScale = 0.30;

  /// The Flutter plate: the index folded away under its heading (the web
  /// plate keeps this as birdplate.bsIndexFolded).
  bool nativeIndexFolded = true;

  /// The Flutter plate: offer plates of skulls, wings and eggs among a
  /// bird's other plates (never chosen first), as the web plate's option.
  bool nativeParts = false;

  /// The Flutter plate: draw and list only the [nativeLimit] most heard
  /// species; 0 for all (the web plate's Limit species).
  int nativeLimit = 0;

  /// The Flutter plate: the heading's "22 species from 90 calls" line. Off
  /// unless chosen; the index's heading carries the number of species.
  bool nativeTotals = false;

  /// The Flutter plate: the whole heading (title, number, date, place,
  /// weather) in small capitals, as Index of Species is set (the default),
  /// or in the page's serif and italic.
  bool nativeTitleCaps = true;

  /// The Flutter plate: the lines under the title (session number, date,
  /// place, weather) in the title's ink (the default) or in sepia.
  bool nativeHeadingInk = true;

  /// The Flutter plate: show a bird's info ticket on mouse hover (off by
  /// default so clicking opens the bird card, as on touch devices).
  bool nativeHoverInfo = false;

  /// The Flutter plate: show name tickets on all birds in the collage (off by
  /// default; toggled from the Filters bar or Display settings).
  bool nativeAllNameTickets = false;

  /// Full-screen Replay sonograph: cap to at most 2 highest-scoring recordings
  /// per species (applies to both local sessions and remote stations).
  bool sonographLimitPerSpecies = true;

  /// Show the latest detected species along the bottom of the screen (both
  /// local and remote).
  bool nativeShowLatestDetection = true;

  /// Render the bottom latest-detection readout inside a paper ticket box.
  bool nativeBottomTicket = true;

  /// Move the source pill vertically under the Menu button and swap the
  /// lifetime heart counter to the left of the Menu button.
  bool verticalSourcePill = true;

  /// Index of Species count/marker display style (`10` = number only default).
  int indexCountMarker = 10;

  /// Automatically open Field Note Summary whenever a walk, best walk, or
  /// calendar date/session is opened.
  bool autoShowSummary = true;

  /// Which detections feed the large Latest Heard bird at the top of Menu:
  /// `'blend'` (local & remote), `'local'`, or `'remote'`.
  String menuLatestBirdSource = 'blend';

  /// Skip saving audio clips when human voice is detected (BirdNET-Go style
  /// audio privacy; bird detections still remain in logs).
  bool humanVoicePrivacy = true;

  /// User's starred/favourite species scientific names.
  Set<String> starredSpecies = {};

  bool isStarred(String sci) => starredSpecies.contains(sci);

  void toggleStarred(String sci) => update((x) {
        final next = Set<String>.of(x.starredSpecies);
        if (!next.add(sci)) next.remove(sci);
        x.starredSpecies = next;
      });

  /// Listen here: show the walk on a map in place of the collage.
  bool showMap = false;

  /// The map's crosses: 'first' (where each species was first heard) or
  /// 'all' (every call).
  String mapBirds = 'first';

  /// The map's extras: listed buildings, scheduled monuments, protected
  /// nature sites and Wikipedia places along the walk. Off by default, as
  /// they send the walk's area to Historic England, Natural England and
  /// Wikipedia.
  bool mapExtras = false;

  /// Whether "Passed on the way" says what each place is (its kind, or its
  /// Wikipedia description) after its name. The name alone is shorter; the
  /// map's label still says it.
  bool mapPassedAbout = true;

  /// Whether the map shows its timing readout (debug builds only).
  bool mapDebugReadout = false;

  /// The map's layers (its layers button): what each kind of extra shows,
  /// and so what is looked up. Heritage: Historic England. Nature sites:
  /// Natural England, NatureScot, Natural Resources Wales. Wikipedia places.
  /// Reserves and Hides & viewpoints: from OpenStreetMap, in the map tiles.
  bool mapShowHeritage = true;
  bool mapShowNature = true;

  /// Ancient woods (Natural England) a shade deeper than other woods.
  bool mapShowAncient = true;
  bool mapShowWiki = true;
  bool mapShowReserves = true;
  bool mapShowHides = true;

  /// The bird whose records (GBIF) are shown on the map, by scientific
  /// name; '' for none.
  String mapRecordsSci = '';

  /// Wildlife pictures on the map: a deer in a wood, a whale at sea, for
  /// decoration (from the map's own tiles; nothing looked up).
  bool mapWildlife = true;

  /// Map button appearance: 'ink' (all-black icons with hover-only background,
  /// default), 'paper' (round warm paper background with madder icons), or
  /// 'madder' (solid madder).
  String mapButtonStyle = 'ink';

  static Future<Settings> load(Directory dir) async {
    final s = Settings._(File('${dir.path}/settings.json'));
    try {
      if (await s._file.exists()) {
        s._fromJson(jsonDecode(await s._file.readAsString()) as Map<String, dynamic>);
      }
    } catch (e) {
      debugPrint('settings: could not read, using defaults ($e)');
    }
    return s;
  }

  void _fromJson(Map<String, dynamic> j) {
    onboarded = (j['onboarded'] as bool?) ?? onboarded;
    mode = j['mode'] == 'station' ? AppMode.station : AppMode.listen;
    final list = j['stations'];
    if (list is List) {
      stations = list.whereType<Map<String, dynamic>>().map(Station.fromJson).toList();
      stationId = j['station'] as String?;
    } else {
      // Settings from before saved stations: one BirdNET-Go address and/or
      // one BirdWeather number, the number winning when both were set.
      final url = ((j['birdnetUrl'] as String?) ?? '').trim();
      final bw = ((j['birdweatherStation'] as String?) ?? '').trim();
      if (url.isNotEmpty) stations.add(Station(id: 'birdnet', name: 'BirdNET-Go', birdnetUrl: url));
      if (bw.isNotEmpty) stations.add(Station(id: 'birdweather', name: 'BirdWeather $bw', birdweather: bw));
      stationId = stations.isEmpty ? null : stations.last.id;
    }
    final keep = j['stationKeepPast'];
    if (keep is Map) {
      stationKeepPast = {
        for (final e in keep.entries)
          if (e.value is bool) '${e.key}': e.value as bool
      };
    }
    final delSt = j['deletedStations'];
    if (delSt is Map) {
      deletedStations = {
        for (final e in delSt.entries)
          if (e.value is num && (e.value as num).isFinite) '${e.key}': (e.value as num).toInt()
      };
    }
    threshold = (j['threshold'] as num?)?.toDouble() ?? threshold;
    hopSeconds = (j['hopSeconds'] as num?)?.toDouble() ?? hopSeconds;
    micSource = j['micSource'] == 'headset' ? 'headset' : 'phone';
    clipFormat = j['clipFormat'] == 'wav' ? 'wav' : 'aac';
    codexServerUrl = ((j['codexServerUrl'] as String?) ?? codexServerUrl).trim();
    verifierName = ((j['verifierName'] as String?) ?? verifierName).trim();
    icloudSync = (j['icloudSync'] as bool?) ?? icloudSync;
    final syncedAt = j['syncUpdatedAt'];
    if (syncedAt is num && syncedAt.isFinite) syncUpdatedAt = math.max(0, syncedAt.toInt());
    repeatSeconds = (j['repeatSeconds'] as num?)?.toDouble() ?? repeatSeconds;
    notifyNewSpecies = (j['notifyNewSpecies'] as bool?) ?? notifyNewSpecies;
    notifyAllSpecies = (j['notifyAllSpecies'] as bool?) ?? notifyAllSpecies;
    final ignored = j['ignoredSpecies'];
    if (ignored is List) {
      ignoredSpecies = [
        for (final x in ignored.whereType<String>())
          if (x.trim().isNotEmpty) x.trim(),
      ];
    }
    ignoreMammals = (j['ignoreMammals'] as bool?) ?? ignoreMammals;
    ignoreAmphibians = (j['ignoreAmphibians'] as bool?) ?? ignoreAmphibians;
    ignoreInsects = (j['ignoreInsects'] as bool?) ?? ignoreInsects;
    useGeomodel = (j['useGeomodel'] as bool?) ?? useGeomodel;
    latitude = (j['latitude'] as num?)?.toDouble();
    longitude = (j['longitude'] as num?)?.toDouble();
    geoThreshold = (j['geoThreshold'] as num?)?.toDouble() ?? geoThreshold;
    useCoreMl = (j['useCoreMl'] as bool?) ?? useCoreMl;
    recordWeather = (j['recordWeather'] as bool?) ?? recordWeather;
    // plateView, by key; or legacy plateMode numbers from the old 7-view list.
    const firstOrder = ['calls', 'time', 'equal', 'noindex', 'index', 'latest', 'top'];
    final oldN = (j['plateMode'] as num?)?.toInt();
    var key = j['plateView'] as String? ??
        (oldN != null && oldN >= 1 && oldN <= firstOrder.length ? firstOrder[oldN - 1] : null);
    if (key == 'latest' || key == 'top') key = 'spotlight';
    final at = plateModes.indexWhere((m) => m.key == key);
    if (at >= 0) plateMode = at + 1;
    final active = j['activeModels'];
    if (active is List) activeModels = active.whereType<String>().toSet();
    plateModel = (j['plateModel'] as String?) ?? plateModel;
    // A bad value is skipped, never thrown: a throw here would drop every
    // field after this one.
    final checked = j['modelCheckAt'];
    if (checked is num && checked.isFinite) modelCheckAt = math.max(0, checked.toInt());
    final snoozed = j['modelSnoozed'];
    if (snoozed is Map) {
      final next = <String, int>{};
      for (final e in snoozed.entries) {
        if (e.value is! num || !(e.value as num).isFinite) continue;
        next['${e.key}'] = (e.value as num).toInt();
      }
      modelSnoozed = next;
    }
    final skipped = j['modelSkipped'];
    if (skipped is List) modelSkipped = skipped.whereType<String>().toSet();
    voiceOfferSkipped = (j['voiceOfferSkipped'] as bool?) ?? voiceOfferSkipped;
    final overrides = j['modelOverrides'];
    if (overrides is Map) {
      final next = <String, Map<String, dynamic>>{};
      for (final e in overrides.entries) {
        if (e.value is! Map) continue;
        final inner = <String, dynamic>{};
        for (final f in (e.value as Map).entries) {
          if (f.key is! String) continue;
          inner[f.key as String] = f.value;
        }
        next['${e.key}'] = inner;
      }
      modelOverrides = next;
    }
    var rawSort = j['equalSort'] as String?;
    if (rawSort == 'size') rawSort = 'weight';
    if (rawSort == 'sci') rawSort = 'family';
    if (const [
      'calls',
      'visits',
      'recent',
      'active',
      'name',
      'family',
      'rare',
      'weight',
      'wingspan',
      'region',
      'colour',
      'artist',
      'likely',
    ].contains(rawSort)) {
      equalSort = rawSort!;
    }
    equalSortAsc = (j['equalSortAsc'] as bool?) ?? equalSortAsc;
    equalLabels = (j['equalLabels'] as bool?) ?? equalLabels;
    nativeShowTitle = (j['nativeShowTitle'] as bool?) ?? nativeShowTitle;
    nativeShowDate = (j['nativeShowDate'] as bool?) ?? nativeShowDate;
    final sonoMode = j['sonographMode'] ?? j['soundScopeMode'];
    if (const ['scope_unfiltered', 'scribble', 'wave', 'off'].contains(sonoMode)) {
      songScribbleMode = sonoMode as String;
    } else if (sonoMode == 'scope' || sonoMode == 'scope_sharp') {
      songScribbleMode = 'scope_unfiltered';
    } else if (j['songScribbleMode'] == 'off' || j['songScribble'] == false) {
      songScribbleMode = 'off';
    }
    nativePlateStyle = const ['cutout', 'tint', 'plain'].contains(j['nativePlateStyle'])
        ? j['nativePlateStyle'] as String
        : nativePlateStyle;
    nativeAnimatedPlates = const ['all', 'center', 'off'].contains(j['nativeAnimatedPlates'])
        ? j['nativeAnimatedPlates'] as String
        : nativeAnimatedPlates;
    nativeMarkAt = const ['centre', 'below', 'fade', 'none'].contains(j['nativeMarkAt'])
        ? j['nativeMarkAt'] as String
        : nativeMarkAt;
    nativeFit = (j['nativeFit'] as bool?) ?? nativeFit;
    if (j['nativeCollageScale'] is num) {
      nativeCollageScale = (j['nativeCollageScale'] as num).toDouble().clamp(0.0, 0.60);
    }
    nativeIndexFolded = (j['nativeIndexFolded'] as bool?) ?? nativeIndexFolded;
    nativeParts = (j['nativeParts'] as bool?) ?? nativeParts;
    nativeLimit = math.max(0, (j['nativeLimit'] as num?)?.toInt() ?? nativeLimit);
    nativeTotals = (j['nativeTotals'] as bool?) ?? nativeTotals;
    nativeTitleCaps = (j['nativeTitleCaps'] as bool?) ?? nativeTitleCaps;
    nativeHeadingInk = (j['nativeHeadingInk'] as bool?) ?? nativeHeadingInk;
    nativeHoverInfo = (j['nativeHoverInfo'] as bool?) ?? nativeHoverInfo;
    nativeAllNameTickets = (j['nativeAllNameTickets'] as bool?) ?? nativeAllNameTickets;
    sonographLimitPerSpecies = (j['sonographLimitPerSpecies'] as bool?) ?? sonographLimitPerSpecies;
    nativeShowLatestDetection = (j['nativeShowLatestDetection'] as bool?) ?? nativeShowLatestDetection;
    nativeBottomTicket = (j['nativeBottomTicket'] as bool?) ?? nativeBottomTicket;
    verticalSourcePill = (j['verticalSourcePill'] as bool?) ?? verticalSourcePill;
    indexCountMarker = ((j['indexCountMarker'] as num?)?.toInt() ?? indexCountMarker).clamp(0, 10);
    autoShowSummary = (j['autoShowSummary'] as bool?) ?? autoShowSummary;
    if (const ['blend', 'local', 'remote'].contains(j['menuLatestBirdSource'])) {
      menuLatestBirdSource = j['menuLatestBirdSource'] as String;
    }
    humanVoicePrivacy = (j['humanVoicePrivacy'] as bool?) ?? humanVoicePrivacy;
    final rawStarred = j['starredSpecies'];
    if (rawStarred is List) {
      starredSpecies = {
        for (final x in rawStarred.whereType<String>())
          if (x.trim().isNotEmpty) x.trim(),
      };
    }
    nativeSizeBy = const ['calls', 'time', 'equal'].contains(j['nativeSizeBy'])
        ? j['nativeSizeBy'] as String
        : nativeSizeBy;
    showMap = (j['showMap'] as bool?) ?? showMap;
    mapBirds = j['mapBirds'] == 'all' ? 'all' : 'first';
    mapExtras = (j['mapExtras'] as bool?) ?? mapExtras;
    mapPassedAbout = (j['mapPassedAbout'] as bool?) ?? mapPassedAbout;
    mapDebugReadout = (j['mapDebugReadout'] as bool?) ?? mapDebugReadout;
    mapShowHeritage = (j['mapShowHeritage'] as bool?) ?? mapShowHeritage;
    mapShowNature = (j['mapShowNature'] as bool?) ?? mapShowNature;
    mapShowAncient = (j['mapShowAncient'] as bool?) ?? mapShowAncient;
    mapShowWiki = (j['mapShowWiki'] as bool?) ?? mapShowWiki;
    mapShowReserves = (j['mapShowReserves'] as bool?) ?? mapShowReserves;
    mapShowHides = (j['mapShowHides'] as bool?) ?? mapShowHides;
    mapRecordsSci = (j['mapRecordsSci'] as String?) ?? mapRecordsSci;
    mapWildlife = (j['mapWildlife'] as bool?) ?? mapWildlife;
    mapButtonStyle = const ['paper', 'ink', 'madder'].contains(j['mapButtonStyle'])
        ? j['mapButtonStyle'] as String
        : mapButtonStyle;
    // Settings saved before defaults v2 still carry the first test build's
    // defaults (3 s, 50 %); move those, and only those, to the new ones.
    final ver = (j['defaults'] as num?)?.toInt() ?? 1;
    if (ver < 2) {
      if (hopSeconds == 3.0) hopSeconds = 1.0;
      if (threshold == 0.5) threshold = 0.65;
    }
    if (ver < 3 && !ignoredSpecies.any((x) => x.toLowerCase() == 'domestic cat')) {
      ignoredSpecies = [...ignoredSpecies, 'Domestic Cat'];
    }
  }

  /// The listening settings saved with each session, so its results can be
  /// read later knowing how they were made.
  Map<String, dynamic> get listeningSnapshot => {
        'confidenceThreshold': threshold,
        'hopSeconds': hopSeconds,
        'repeatSeconds': repeatSeconds,
        'animalsOnly': animalsOnly,
        'notifyNewSpecies': notifyNewSpecies,
        'ignoredSpecies': List<String>.of(ignoredSpecies),
        'ignoreMammals': ignoreMammals,
        'ignoreAmphibians': ignoreAmphibians,
        'ignoreInsects': ignoreInsects,
        'microphone': micSource,
        'locationFilter': useGeomodel,
        if (useGeomodel) 'locationFilterThreshold': geoThreshold,
        'coreMl': useCoreMl,
        'plateModel': plateModel,
      };

  Map<String, dynamic> toJson() => {
        'defaults': 3,
        'onboarded': onboarded,
        'mode': mode.name,
        'stations': [for (final st in stations) st.toJson()],
        'station': stationId,
        if (stationKeepPast.isNotEmpty) 'stationKeepPast': stationKeepPast,
        if (deletedStations.isNotEmpty) 'deletedStations': deletedStations,
        // the station in use, as builds before saved stations read it
        'birdnetUrl': birdnetUrl,
        'birdweatherStation': birdweatherStation,
        'threshold': threshold,
        'hopSeconds': hopSeconds,
        'micSource': micSource,
        'clipFormat': clipFormat,
        'codexServerUrl': codexServerUrl,
        if (verifierName.isNotEmpty) 'verifierName': verifierName,
        'icloudSync': icloudSync,
        'syncUpdatedAt': syncUpdatedAt,
        'repeatSeconds': repeatSeconds,
        'animalsOnly': animalsOnly,
        'notifyNewSpecies': notifyNewSpecies,
        'notifyAllSpecies': notifyAllSpecies,
        'ignoredSpecies': List<String>.of(ignoredSpecies),
        'ignoreMammals': ignoreMammals,
        'ignoreAmphibians': ignoreAmphibians,
        'ignoreInsects': ignoreInsects,
        'useGeomodel': useGeomodel,
        'latitude': latitude,
        'longitude': longitude,
        'geoThreshold': geoThreshold,
        'useCoreMl': useCoreMl,
        'recordWeather': recordWeather,
        'plateView': plateModes[(plateMode - 1).clamp(0, plateModes.length - 1)].key,
        'activeModels': activeModels.toList(),
        'plateModel': plateModel,
        'modelCheckAt': modelCheckAt,
        'modelSnoozed': modelSnoozed,
        'modelSkipped': modelSkipped.toList(),
        'voiceOfferSkipped': voiceOfferSkipped,
        'modelOverrides': modelOverrides,
        'equalSort': equalSort,
        'equalSortAsc': equalSortAsc,
        'equalLabels': equalLabels,
        'nativeShowTitle': nativeShowTitle,
        'nativeShowDate': nativeShowDate,
        'songScribble': songScribble,
        'sonographMode': songScribbleMode,
        'nativeSizeBy': nativeSizeBy,
        'nativePlateStyle': nativePlateStyle,
        'nativeAnimatedPlates': nativeAnimatedPlates,
        'nativeMarkAt': nativeMarkAt,
        'nativeFit': nativeFit,
        'nativeCollageScale': nativeCollageScale,
        'nativeIndexFolded': nativeIndexFolded,
        'nativeParts': nativeParts,
        'nativeLimit': nativeLimit,
        'nativeTotals': nativeTotals,
        'nativeTitleCaps': nativeTitleCaps,
        'nativeHeadingInk': nativeHeadingInk,
        'nativeHoverInfo': nativeHoverInfo,
        'nativeAllNameTickets': nativeAllNameTickets,
        'sonographLimitPerSpecies': sonographLimitPerSpecies,
        'nativeShowLatestDetection': nativeShowLatestDetection,
        'nativeBottomTicket': nativeBottomTicket,
        'verticalSourcePill': verticalSourcePill,
        'indexCountMarker': indexCountMarker,
        'autoShowSummary': autoShowSummary,
        'menuLatestBirdSource': menuLatestBirdSource,
        'humanVoicePrivacy': humanVoicePrivacy,
        'starredSpecies': starredSpecies.toList()..sort(),
        'showMap': showMap,
        'mapBirds': mapBirds,
        'mapExtras': mapExtras,
        'mapPassedAbout': mapPassedAbout,
        'mapDebugReadout': mapDebugReadout,
        'mapShowHeritage': mapShowHeritage,
        'mapShowNature': mapShowNature,
        'mapShowAncient': mapShowAncient,
        'mapShowWiki': mapShowWiki,
        'mapShowReserves': mapShowReserves,
        'mapShowHides': mapShowHides,
        'mapRecordsSci': mapRecordsSci,
        'mapWildlife': mapWildlife,
        'mapButtonStyle': mapButtonStyle,
      };

  /// Portable user preferences synced across devices via iCloud Drive
  /// (excludes device-specific hardware/transient state such as Core ML,
  /// microphone source, local GPS, installed models, or active view).
  Map<String, dynamic> toSyncJson() => {
        'updatedAt': syncUpdatedAt,
        'stations': [for (final st in stations) st.toJson()],
        if (stationKeepPast.isNotEmpty) 'stationKeepPast': stationKeepPast,
        if (deletedStations.isNotEmpty) 'deletedStations': deletedStations,
        'threshold': threshold,
        'hopSeconds': hopSeconds,
        'clipFormat': clipFormat,
        'codexServerUrl': codexServerUrl,
        'verifierName': verifierName,
        'repeatSeconds': repeatSeconds,
        'animalsOnly': animalsOnly,
        'notifyNewSpecies': notifyNewSpecies,
        'ignoredSpecies': List<String>.of(ignoredSpecies),
        'ignoreMammals': ignoreMammals,
        'ignoreAmphibians': ignoreAmphibians,
        'ignoreInsects': ignoreInsects,
        'recordWeather': recordWeather,
        'equalSort': equalSort,
        'equalSortAsc': equalSortAsc,
        'equalLabels': equalLabels,
        'nativeShowTitle': nativeShowTitle,
        'nativeShowDate': nativeShowDate,
        'sonographMode': songScribbleMode,
        'nativePlateStyle': nativePlateStyle,
        'nativeAnimatedPlates': nativeAnimatedPlates,
        'nativeMarkAt': nativeMarkAt,
        'nativeFit': nativeFit,
        'nativeCollageScale': nativeCollageScale,
        'nativeParts': nativeParts,
        'nativeLimit': nativeLimit,
        'nativeTotals': nativeTotals,
        'nativeTitleCaps': nativeTitleCaps,
        'nativeHeadingInk': nativeHeadingInk,
        'nativeHoverInfo': nativeHoverInfo,
        'nativeAllNameTickets': nativeAllNameTickets,
        'sonographLimitPerSpecies': sonographLimitPerSpecies,
        'nativeShowLatestDetection': nativeShowLatestDetection,
        'nativeBottomTicket': nativeBottomTicket,
        'verticalSourcePill': verticalSourcePill,
        'indexCountMarker': indexCountMarker,
        'autoShowSummary': autoShowSummary,
        'menuLatestBirdSource': menuLatestBirdSource,
        'humanVoicePrivacy': humanVoicePrivacy,
        'starredSpecies': starredSpecies.toList()..sort(),
        'mapBirds': mapBirds,
        'mapExtras': mapExtras,
        'mapPassedAbout': mapPassedAbout,
        'mapShowHeritage': mapShowHeritage,
        'mapShowNature': mapShowNature,
        'mapShowAncient': mapShowAncient,
        'mapShowWiki': mapShowWiki,
        'mapShowReserves': mapShowReserves,
        'mapShowHides': mapShowHides,
        'mapWildlife': mapWildlife,
        'mapButtonStyle': mapButtonStyle,
      };

  /// Merges portable preferences synced from iCloud Drive. Stations are unioned
  /// by id so adding one on iPhone never erases one added on Mac; scalar
  /// preferences update whenever [remote] carries a newer `updatedAt`.
  /// Returns true when local settings changed.
  bool mergeFromSyncJson(Map<String, dynamic> remote) {
    final before = jsonEncode(toSyncJson());
    final remoteUpdated = (remote['updatedAt'] as num?)?.toInt() ?? 0;
    final newer = remoteUpdated > syncUpdatedAt;

    final rDeletedStations = remote['deletedStations'];
    if (rDeletedStations is Map) {
      for (final e in rDeletedStations.entries) {
        if (e.value is! num || !(e.value as num).isFinite) continue;
        final ts = (e.value as num).toInt();
        final prev = deletedStations['${e.key}'];
        if (prev == null || ts > prev) {
          deletedStations['${e.key}'] = ts;
        }
      }
    }

    final byId = <String, Station>{
      for (final st in stations)
        if (!deletedStations.containsKey(st.id)) st.id: st,
    };
    final rStations = remote['stations'];
    if (rStations is List) {
      for (final raw in rStations.whereType<Map>()) {
        final st = Station.fromJson(Map<String, dynamic>.from(raw));
        if (deletedStations.containsKey(st.id)) continue;
        if (!byId.containsKey(st.id) || newer) {
          byId[st.id] = st;
        }
      }
    }
    stations = byId.values.toList();
    for (final delId in deletedStations.keys) {
      stationKeepPast.remove(delId);
    }
    if (stationId != null && deletedStations.containsKey(stationId)) {
      stationId = stations.isEmpty ? null : stations.first.id;
      if (stations.isEmpty && mode == AppMode.station) {
        mode = AppMode.listen;
      }
    }

    final keep = remote['stationKeepPast'];
    if (keep is Map) {
      for (final e in keep.entries) {
        if (e.value is bool && (!stationKeepPast.containsKey('${e.key}') || newer)) {
          stationKeepPast['${e.key}'] = e.value as bool;
        }
      }
    }

    if (newer) {
      syncUpdatedAt = remoteUpdated;
      threshold = (remote['threshold'] as num?)?.toDouble() ?? threshold;
      hopSeconds = (remote['hopSeconds'] as num?)?.toDouble() ?? hopSeconds;
      if (remote['clipFormat'] == 'wav' || remote['clipFormat'] == 'aac') {
        clipFormat = remote['clipFormat'] as String;
      }
      if (remote['codexServerUrl'] is String) {
        codexServerUrl = (remote['codexServerUrl'] as String).trim();
      }
      if (remote['verifierName'] is String) {
        verifierName = (remote['verifierName'] as String).trim();
      }
      repeatSeconds = (remote['repeatSeconds'] as num?)?.toDouble() ?? repeatSeconds;
      notifyNewSpecies = (remote['notifyNewSpecies'] as bool?) ?? notifyNewSpecies;
      final ignored = remote['ignoredSpecies'];
      if (ignored is List) {
        ignoredSpecies = [
          for (final x in ignored.whereType<String>())
            if (x.trim().isNotEmpty) x.trim(),
        ];
      }
      ignoreMammals = (remote['ignoreMammals'] as bool?) ?? ignoreMammals;
      ignoreAmphibians = (remote['ignoreAmphibians'] as bool?) ?? ignoreAmphibians;
      ignoreInsects = (remote['ignoreInsects'] as bool?) ?? ignoreInsects;
      recordWeather = (remote['recordWeather'] as bool?) ?? recordWeather;
      final rawSort = remote['equalSort'] as String?;
      if (const [
        'calls',
        'visits',
        'recent',
        'active',
        'name',
        'family',
        'rare',
        'weight',
        'wingspan',
        'region',
        'colour',
        'artist',
        'likely',
      ].contains(rawSort)) {
        equalSort = rawSort!;
      }
      equalSortAsc = (remote['equalSortAsc'] as bool?) ?? equalSortAsc;
      equalLabels = (remote['equalLabels'] as bool?) ?? equalLabels;
      nativeShowTitle = (remote['nativeShowTitle'] as bool?) ?? nativeShowTitle;
      nativeShowDate = (remote['nativeShowDate'] as bool?) ?? nativeShowDate;
      final sono = remote['sonographMode'] ?? remote['soundScopeMode'];
      if (const ['scope_unfiltered', 'scribble', 'wave', 'off'].contains(sono)) {
        songScribbleMode = sono as String;
      } else if (sono == 'scope' || sono == 'scope_sharp') {
        songScribbleMode = 'scope_unfiltered';
      } else if (remote['songScribbleMode'] == 'off') {
        songScribbleMode = 'off';
      }
      if (const ['cutout', 'tint', 'plain'].contains(remote['nativePlateStyle'])) {
        nativePlateStyle = remote['nativePlateStyle'] as String;
      }
      if (const ['all', 'center', 'off'].contains(remote['nativeAnimatedPlates'])) {
        nativeAnimatedPlates = remote['nativeAnimatedPlates'] as String;
      }
      if (const ['centre', 'below', 'fade', 'none'].contains(remote['nativeMarkAt'])) {
        nativeMarkAt = remote['nativeMarkAt'] as String;
      }
      nativeFit = (remote['nativeFit'] as bool?) ?? nativeFit;
      if (remote['nativeCollageScale'] is num) {
        nativeCollageScale = (remote['nativeCollageScale'] as num).toDouble().clamp(0.0, 0.60);
      }
      nativeParts = (remote['nativeParts'] as bool?) ?? nativeParts;
      nativeLimit = math.max(0, (remote['nativeLimit'] as num?)?.toInt() ?? nativeLimit);
      nativeTotals = (remote['nativeTotals'] as bool?) ?? nativeTotals;
      nativeTitleCaps = (remote['nativeTitleCaps'] as bool?) ?? nativeTitleCaps;
      nativeHeadingInk = (remote['nativeHeadingInk'] as bool?) ?? nativeHeadingInk;
      nativeHoverInfo = (remote['nativeHoverInfo'] as bool?) ?? nativeHoverInfo;
      nativeAllNameTickets = (remote['nativeAllNameTickets'] as bool?) ?? nativeAllNameTickets;
      sonographLimitPerSpecies =
          (remote['sonographLimitPerSpecies'] as bool?) ?? sonographLimitPerSpecies;
      nativeShowLatestDetection = (remote['nativeShowLatestDetection'] as bool?) ?? nativeShowLatestDetection;
      nativeBottomTicket = (remote['nativeBottomTicket'] as bool?) ?? nativeBottomTicket;
      verticalSourcePill = (remote['verticalSourcePill'] as bool?) ?? verticalSourcePill;
      if (remote['indexCountMarker'] is num) {
        indexCountMarker = (remote['indexCountMarker'] as num).toInt().clamp(0, 10);
      }
      autoShowSummary = (remote['autoShowSummary'] as bool?) ?? autoShowSummary;
      if (const ['blend', 'local', 'remote'].contains(remote['menuLatestBirdSource'])) {
        menuLatestBirdSource = remote['menuLatestBirdSource'] as String;
      }
      humanVoicePrivacy = (remote['humanVoicePrivacy'] as bool?) ?? humanVoicePrivacy;
      final rawStarred = remote['starredSpecies'];
      if (rawStarred is List) {
        starredSpecies = {
          for (final x in rawStarred.whereType<String>())
            if (x.trim().isNotEmpty) x.trim(),
        };
      }
      if (remote['mapBirds'] == 'all' || remote['mapBirds'] == 'first') {
        mapBirds = remote['mapBirds'] as String;
      }
      mapExtras = (remote['mapExtras'] as bool?) ?? mapExtras;
      mapPassedAbout = (remote['mapPassedAbout'] as bool?) ?? mapPassedAbout;
      mapShowHeritage = (remote['mapShowHeritage'] as bool?) ?? mapShowHeritage;
      mapShowNature = (remote['mapShowNature'] as bool?) ?? mapShowNature;
      mapShowAncient = (remote['mapShowAncient'] as bool?) ?? mapShowAncient;
      mapShowWiki = (remote['mapShowWiki'] as bool?) ?? mapShowWiki;
      mapShowReserves = (remote['mapShowReserves'] as bool?) ?? mapShowReserves;
      mapShowHides = (remote['mapShowHides'] as bool?) ?? mapShowHides;
      mapWildlife = (remote['mapWildlife'] as bool?) ?? mapWildlife;
      if (const ['paper', 'ink', 'madder'].contains(remote['mapButtonStyle'])) {
        mapButtonStyle = remote['mapButtonStyle'] as String;
      }
    }

    final after = jsonEncode(toSyncJson());
    if (before == after) return false;
    applyingRemoteSync = true;
    try {
      notifyListeners();
    } finally {
      applyingRemoteSync = false;
    }
    _writeDisk();
    return true;
  }

  void _writeDisk() {
    final json = const JsonEncoder.withIndent('  ').convert(toJson());
    _saving = _saving.then((_) => _file.writeAsString(json)).then((_) {}, onError: (Object e) {
      debugPrint('settings: could not save ($e)');
    });
  }

  void update(void Function(Settings s) change) {
    final beforeSync = jsonEncode(toSyncJson());
    change(this);
    final afterSync = jsonEncode(toSyncJson());
    if (beforeSync != afterSync) {
      syncUpdatedAt = DateTime.now().millisecondsSinceEpoch;
    }
    notifyListeners();
    // one save after another, so a quick run of changes lands in order
    _writeDisk();
  }

  Future<void> _saving = Future.value();

  /// Done when every change so far is on disk.
  Future<void> get saved => _saving;

  /// BirdNET-Go address without a trailing slash, with http:// if missing.
  String get birdnetBase {
    var u = birdnetUrl.trim();
    if (u.isEmpty) return '';
    if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'http://$u';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  /// Self-hosted Codex server address without a trailing slash, with http:// if missing.
  String get codexServerBase {
    var u = codexServerUrl.trim();
    if (u.isEmpty) return '';
    if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'http://$u';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  String get stationDigits => birdweatherStation.replaceAll(RegExp(r'\D'), '');
}

/// The plate's modes, lettered a to c ([plateLetter]) in the order the view
/// button steps through them (with the walk map inserted after a in Listen here).
class PlateMode {
  const PlateMode(this.key, this.name, {this.sizeBy});

  /// Saved in settings.json as plateView; never changes.
  final String key;

  final String name;

  /// Collage sizing mode ('calls', 'time', 'equal'), or null for spotlight.
  final String? sizeBy;
}

const plateModes = <PlateMode>[
  PlateMode('time', 'Recent ramblings', sizeBy: 'time'),                           // a (default): Most recent -> Map
  PlateMode('spotlight', 'Latest & most heard'),                                   // b: Combined Latest + Most heard (after Map)
  PlateMode('equal', 'Finds', sizeBy: 'equal'),                                      // c: Equal size -> back to Most recent
];

/// The view the app opens on until another is chosen: recent ramblings.
final defaultPlateMode = plateModes.indexWhere((m) => m.key == 'time') + 1;

/// Mode [n] (1 to 7) as its letter, a to g: how the modes are named in the code and tests.
String plateLetter(int n) => String.fromCharCode(0x60 + n);

/// A remote station: a BirdNET-Go address, or a public BirdWeather station.
class Station {
  Station({
    required this.id,
    required this.name,
    this.birdnetUrl = '',
    this.birdweather = '',
    this.dedupSources = true,
    int dedupWindowSeconds = 12,
    String weightingMode = 'activeMinutes',
    int manualBatCap = 50,
  })  : dedupWindowSeconds = dedupWindowSeconds.clamp(3, 60),
        weightingMode = StationWeightingMode.fromKey(weightingMode).key,
        manualBatCap = manualBatCap.clamp(1, 10000);

  /// Reads what someone typed or pasted: a BirdWeather station number (with
  /// or without a leading #) or page (app.birdweather.com/stations/1234),
  /// else a BirdNET-Go address.
  factory Station.fromInput(
    String name,
    String input, {
    String? id,
    bool dedupSources = true,
    int dedupWindowSeconds = 12,
    String weightingMode = 'activeMinutes',
    int manualBatCap = 50,
  }) {
    final t = input.trim();
    final bw = RegExp(r'birdweather\.com/stations/#?(\d+)').firstMatch(t)?.group(1) ??
        RegExp(r'^#?\s*(\d+)$').firstMatch(t)?.group(1);
    final kind = bw != null ? 'BirdWeather $bw' : 'BirdNET-Go';
    return Station(
      id: id ?? 's${DateTime.now().microsecondsSinceEpoch}-${_made++}',
      name: name.trim().isNotEmpty ? name.trim() : kind,
      birdnetUrl: bw == null ? t : '',
      birdweather: bw ?? '',
      dedupSources: dedupSources,
      dedupWindowSeconds: dedupWindowSeconds,
      weightingMode: weightingMode,
      manualBatCap: manualBatCap,
    );
  }

  static int _made = 0;

  factory Station.fromJson(Map<String, dynamic> j) => Station(
        id: (j['id'] as String?) ?? 's${j.hashCode}',
        name: (j['name'] as String?) ?? 'Station',
        birdnetUrl: (j['birdnetUrl'] as String?) ?? '',
        birdweather: (j['birdweather'] as String?) ?? '',
        dedupSources: (j['dedupSources'] as bool?) ?? true,
        dedupWindowSeconds: ((j['dedupWindowSeconds'] as num?)?.toInt() ?? 12).clamp(3, 60),
        weightingMode: StationWeightingMode.fromKey(j['weightingMode'] as String?).key,
        manualBatCap: ((j['manualBatCap'] as num?)?.toInt() ?? 50).clamp(1, 10000),
      );

  final String id;
  final String name;
  final String birdnetUrl;
  final String birdweather;
  final bool dedupSources;
  final int dedupWindowSeconds;
  final String weightingMode;
  final int manualBatCap;

  StationFilterConfig get filterConfig => StationFilterConfig(
        dedupSources: dedupSources,
        dedupWindowSeconds: dedupWindowSeconds,
        weightingMode: StationWeightingMode.fromKey(weightingMode),
        manualBatCap: manualBatCap,
      );

  String get filterSignature => filterConfig.signature;

  Station copyWith({
    String? id,
    String? name,
    String? birdnetUrl,
    String? birdweather,
    bool? dedupSources,
    int? dedupWindowSeconds,
    String? weightingMode,
    int? manualBatCap,
  }) =>
      Station(
        id: id ?? this.id,
        name: name ?? this.name,
        birdnetUrl: birdnetUrl ?? this.birdnetUrl,
        birdweather: birdweather ?? this.birdweather,
        dedupSources: dedupSources ?? this.dedupSources,
        dedupWindowSeconds: dedupWindowSeconds ?? this.dedupWindowSeconds,
        weightingMode: weightingMode ?? this.weightingMode,
        manualBatCap: manualBatCap ?? this.manualBatCap,
      );

  bool get isBirdWeather => birdweather.replaceAll(RegExp(r'\D'), '').isNotEmpty;

  /// What sort of station, for a subtitle: "BirdNET-Go" or "BirdWeather 1234".
  String get kind => isBirdWeather ? 'BirdWeather ${birdweather.replaceAll(RegExp(r'\D'), '')}' : 'BirdNET-Go';

  /// What it was set up from, as the user would type it again.
  String get input => isBirdWeather ? birdweather : birdnetUrl;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (birdnetUrl.isNotEmpty) 'birdnetUrl': birdnetUrl,
        if (birdweather.isNotEmpty) 'birdweather': birdweather,
        if (!dedupSources) 'dedupSources': false,
        if (dedupWindowSeconds != 12) 'dedupWindowSeconds': dedupWindowSeconds,
        if (weightingMode != 'activeMinutes') 'weightingMode': weightingMode,
        if (manualBatCap != 50) 'manualBatCap': manualBatCap,
      };
}
