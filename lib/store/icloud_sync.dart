import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;

import 'package:flutter/foundation.dart';
import 'package:plate_share/plate_share.dart';

import '../native/plate_library.dart';
import '../settings.dart';
import 'codex_curation.dart';
import 'detection_store.dart';
import 'journal_store.dart';
import 'map_pins.dart';

/// The Apple iCloud ubiquity container shared across iPhone, iPad and Mac.
const icloudContainerId = 'iCloud.uk.co.edstone.birdsongApp';

/// Full bidirectional iCloud Drive sync across Apple devices:
///
/// - `sessions/`: finished listening walks (`session.json`, `detections.jsonl`,
///   `track.jsonl`, audio clips `.m4a`/`.wav`, spectrograms `.bmp`) + deletion
///   tombstones (`deleted.json`) so deleting a walk stays deleted everywhere
/// - `preferences/plate_choices.json`: user-chosen bird illustrations merged
///   per-species by `chosenAt` timestamp
/// - `preferences/settings.json`: portable settings & unioned remote stations
/// - `stations/`: remote station history (`station.json`, `days.json`,
///   `fill-log.txt`, and archived day folders)
/// - `logs/icloud-sync.log`: timestamped sync history log mirrored to iCloud
class ICloudSync extends ChangeNotifier {
  ICloudSync(
    this.dataDir,
    this.settings,
    this.store, {
    this.pins,
    this.curation,
    this.journal,
    Future<String?> Function()? cloudPathProvider,
    bool? supportedOverride,
    Future<bool> Function(String path)? onStartDownload,
    Future<int> Function()? onRefreshContainer,
  })  : _cloudPathProvider = cloudPathProvider,
        _supportedOverride = supportedOverride,
        _startDownloadOverride = onStartDownload,
        _refreshContainerOverride = onRefreshContainer {
    store.addListener(_scheduleSync);
    settings.addListener(_onSettingsChanged);
    pins?.addListener(_onPinsChanged);
    curation?.addListener(_onCurationChanged);
    journal?.addListener(_onJournalChanged);
    PlateLibrary.choicesChanged.addListener(_scheduleSync);
  }

  final Directory dataDir;
  final Settings settings;
  final DetectionStore store;
  final MapPinStore? pins;
  final CodexCurationStore? curation;
  final JournalStore? journal;
  final Future<String?> Function()? _cloudPathProvider;
  final bool? _supportedOverride;
  final Future<bool> Function(String path)? _startDownloadOverride;
  final Future<int> Function()? _refreshContainerOverride;

  bool syncing = false;
  double? progress;
  String? status;
  String? error;
  DateTime? lastSynced;

  /// Incremented whenever iCloud sync merges newer plate choices from another
  /// device so an open [NativePlate] can refresh those illustrations live.
  int plateChoicesRevision = 0;

  Timer? _debounce;
  Timer? _retryTimer;
  bool _syncPending = false;
  bool _reloadAfterLive = false;
  int _retryAttempt = 0;
  int _tmpSeq = 0;
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);

  static final _conflictName = RegExp(r' \d+(?:\.[^./\\]+)?$');
  static const _immutableMediaExts = {'.m4a', '.wav', '.bmp', '.png', '.jpg', '.jpeg'};
  static const _metaFileNames = {'session.json', 'detections.jsonl', 'track.jsonl', 'station.json', 'days.json'};

  static const _retryDelays = [
    Duration(seconds: 3),
    Duration(seconds: 6),
    Duration(seconds: 12),
    Duration(seconds: 20),
    Duration(seconds: 30),
  ];

  bool _isConflictDuplicate(String name) => _conflictName.hasMatch(name);

  File _uniqueTempFile(File target) => File(
        '${target.parent.path}/.${_baseName(target.path)}.$pid.${DateTime.now().microsecondsSinceEpoch}.${_tmpSeq++}.tmp',
      );

  bool get supported => _supportedOverride ?? PlateShare.supported;

  void _setProgress(String message, {double? fraction, bool force = false}) {
    status = message;
    progress = fraction?.clamp(0.0, 1.0);
    final now = DateTime.now();
    if (force || now.difference(_lastProgressNotify).inMilliseconds >= 120) {
      _lastProgressNotify = now;
      notifyListeners();
    }
  }

  File get logFile => File('${dataDir.path}/logs/icloud-sync.log');
  File get localPlateChoicesFile => File('${dataDir.path}/plate_choices.json');
  Directory get localStationsDir => Directory('${dataDir.path}/stations');

  void _onSettingsChanged() {
    if (settings.applyingRemoteSync) return;
    _scheduleSync();
  }

  void _onPinsChanged() {
    if (pins?.applyingRemoteSync ?? false) return;
    _scheduleSync();
  }

  void _onCurationChanged() {
    if (curation?.applyingRemoteSync ?? false) return;
    _scheduleSync();
  }

  void _onJournalChanged() {
    if (journal?.applyingRemoteSync ?? false) return;
    _scheduleSync();
  }

  void _scheduleSync() {
    if (!supported || !settings.icloudSync) return;
    // Never push half-finished walks while recording live; remember to sync once stopped.
    if (store.liveSession != null) {
      _syncPending = true;
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 6), () => unawaited(syncNow(manual: false)));
  }

  /// Reads the newest sync log lines (newest first) for Settings > Data.
  Future<List<String>> readLogLines({int limit = 80}) async {
    try {
      if (!await logFile.exists()) return const [];
      final lines = (await logFile.readAsString()).trim().split('\n').where((l) => l.isNotEmpty).toList();
      return lines.reversed.take(limit).toList();
    } catch (e) {
      debugPrint('iCloud log read: $e');
      return const [];
    }
  }

  Future<String?> _resolveCloudPath() async {
    if (_cloudPathProvider != null) return _cloudPathProvider();
    return await PlateShare.icloudContainerPath(containerId: icloudContainerId) ??
        await PlateShare.icloudContainerPath();
  }

  Future<bool> _requestDownload(String stubPath) async {
    if (_startDownloadOverride != null) return _startDownloadOverride(stubPath);
    if (_cloudPathProvider == null) return PlateShare.icloudStartDownload(stubPath);
    return false;
  }

  Future<void> syncNow({bool manual = true}) async {
    if (!supported || !settings.icloudSync) return;
    if (syncing) {
      _syncPending = true;
      return;
    }
    if (!manual && store.liveSession != null) {
      _syncPending = true;
      return;
    }
    if (manual) _retryAttempt = 0;
    _retryTimer?.cancel();
    _retryTimer = null;
    syncing = true;
    progress = null;
    error = null;
    status = 'Syncing with iCloud…';
    notifyListeners();
    try {
      final path = await _resolveCloudPath();
      if (path == null || path.isEmpty) {
        if (manual) {
          error = 'iCloud Drive is not available for this build. Sign in to iCloud in System Settings, '
              'enable iCloud Drive, and ensure the iCloud (CloudDocuments) capability is enabled in '
              'Xcode under a paid Apple Developer account.';
          status = null;
        } else {
          status = 'iCloud Drive unavailable on this device';
        }
        await _appendLog('iCloud container unavailable');
        return;
      }

      await store.flush();
      await settings.saved;

      var pushed = 0;
      var pulled = 0;
      var sessionsPulled = 0;
      var totalPending = 0;
      var choicesChanged = false;
      var settingsPulled = false;

      final refreshPending = _refreshContainerOverride != null
          ? await _refreshContainerOverride()
          : (_cloudPathProvider == null
              ? await PlateShare.icloudRefreshContainer(containerId: icloudContainerId)
              : 0);
      totalPending += refreshPending;

      // 1. Sessions, recordings & deletion tombstones
      final sessionRes = await _syncSessions(Directory('$path/sessions'));
      pushed += sessionRes.pushed;
      pulled += sessionRes.pulled;
      sessionsPulled = sessionRes.pulled;
      totalPending += sessionRes.pending;

      _setProgress('Syncing preferences & stations…', fraction: 0.90, force: true);

      // 2. Plate image preferences (per-species merge by chosenAt)
      final plateRes = await _syncPlateChoices(File('$path/preferences/plate_choices.json'));
      pushed += plateRes.pushed;
      pulled += plateRes.pulled;
      totalPending += plateRes.pending;
      choicesChanged = plateRes.pulled > 0;

      // 3. Portable settings & remote stations
      final settingsRes = await _syncSettings(File('$path/preferences/settings.json'));
      pushed += settingsRes.pushed;
      pulled += settingsRes.pulled;
      totalPending += settingsRes.pending;
      settingsPulled = settingsRes.pulled > 0;

      // 4. Remote station archives & fill-logs
      final stationRes = await _syncStations(Directory('$path/stations'));
      pushed += stationRes.pushed;
      pulled += stationRes.pulled;
      totalPending += stationRes.pending;

      // 5. User-dropped map pins
      if (pins != null) {
        final pinsRes = await _syncPins(File('$path/preferences/map_pins.json'));
        pushed += pinsRes.pushed;
        pulled += pinsRes.pulled;
        totalPending += pinsRes.pending;
      }

      // 6. Codex human curation ledger (image verdicts, audio flags, metadata edits)
      if (curation != null) {
        final curRes = await _syncCuration(File('$path/preferences/codex_curation.json'));
        pushed += curRes.pushed;
        pulled += curRes.pulled;
        totalPending += curRes.pending;
      }

      // 7. Lifetime Species Journal
      if (journal != null) {
        final jRes = await _syncJournal(File('$path/preferences/journal.json'));
        pushed += jRes.pushed;
        pulled += jRes.pulled;
        totalPending += jRes.pending;
      }

      if (sessionsPulled > 0 || _reloadAfterLive) {
        if (store.liveSession == null) {
          _setProgress('Loading synced sessions…', fraction: 0.96, force: true);
          await store.reload();
          journal?.syncFromDetections(store, settings);
          _reloadAfterLive = false;
        } else {
          _reloadAfterLive = true;
          _syncPending = true;
        }
      }
      if (choicesChanged) {
        plateChoicesRevision++;
      }

      if (totalPending > 0) {
        if (_retryAttempt < _retryDelays.length) {
          final wait = _retryDelays[_retryAttempt++];
          _retryTimer = Timer(wait, () => unawaited(syncNow(manual: false)));
        }
      } else {
        _retryAttempt = 0;
      }

      lastSynced = DateTime.now();
      final parts = <String>[
        if (pushed > 0) '$pushed uploaded',
        if (pulled > 0) '$pulled downloaded',
        if (choicesChanged) 'plates updated',
        if (settingsPulled) 'preferences updated',
        if (totalPending > 0)
          'waiting for $totalPending iCloud file${totalPending == 1 ? '' : 's'}',
      ];
      status = parts.isEmpty ? 'Up to date' : 'Synced (${parts.join(', ')})';
      await _appendLog(status!, cloudLogFile: File('$path/logs/icloud-sync.log'));
    } catch (e) {
      debugPrint('iCloud sync: $e');
      error = 'iCloud sync failed: $e';
      status = null;
      await _appendLog('Sync failed: $e');
    } finally {
      syncing = false;
      progress = null;
      notifyListeners();
      if (_syncPending && supported && settings.icloudSync && store.liveSession == null) {
        _syncPending = false;
        _debounce?.cancel();
        _debounce = Timer(const Duration(seconds: 1), () => unawaited(syncNow(manual: false)));
      }
    }
  }

  Future<({int pushed, int pulled, int pending})> _syncSessions(Directory cloudSessions) async {
    await cloudSessions.create(recursive: true);
    var pushed = 0;
    var pulled = 0;
    var pending = 0;

    // 1a. Merge deletion tombstones first so deleted sessions never resurrect.
    final cloudTombstonesFile = File('${cloudSessions.path}/deleted.json');
    final tombRes = await _readCloudMap(cloudTombstonesFile);
    if (tombRes.pending) pending++;
    final cloudTombstones = <String, String>{
      for (final e in tombRes.data.entries)
        if (e.value is String) e.key: e.value as String,
    };
    final merged = <String, String>{...store.deletedFolders};
    var cloudNeedsTombstones = false;
    var localNeedsTombstones = false;

    for (final e in cloudTombstones.entries) {
      final prev = merged[e.key];
      if (prev == null || e.value.compareTo(prev) > 0) {
        merged[e.key] = e.value;
        localNeedsTombstones = true;
      }
    }
    if (!tombRes.pending) {
      for (final e in merged.entries) {
        final prev = cloudTombstones[e.key];
        if (prev == null || e.value.compareTo(prev) > 0) {
          cloudNeedsTombstones = true;
        }
      }
    }

    if (localNeedsTombstones) {
      await store.applyRemoteTombstones(merged);
    }
    if (cloudNeedsTombstones) {
      await _writeJsonAtomic(cloudTombstonesFile, merged);
      pushed++;
    }
    // Remove tombstoned session folders from iCloud too.
    for (final folder in merged.keys) {
      final cloudDir = Directory('${cloudSessions.path}/$folder');
      if (await cloudDir.exists()) {
        try {
          await cloudDir.delete(recursive: true);
        } catch (e) {
          debugPrint('iCloud delete tombstoned $folder: $e');
        }
      }
    }

    final liveFolders = {
      for (final s in store.sessions)
        if (s.live && s.folder != null) s.folder!,
    };

    // 1b. Push finished local session folders (incl. recordings & spectrograms) to iCloud.
    if (await store.sessionsDir.exists()) {
      final localDirs = <Directory>[];
      await for (final entry in store.sessionsDir.list()) {
        if (entry is! Directory) continue;
        final name = _baseName(entry.path);
        if (name.isEmpty ||
            name.startsWith('.') ||
            _isConflictDuplicate(name) ||
            liveFolders.contains(name) ||
            merged.containsKey(name)) {
          continue;
        }
        localDirs.add(entry);
      }
      localDirs.sort((a, b) => _baseName(b.path).compareTo(_baseName(a.path)));
      for (var i = 0; i < localDirs.length; i++) {
        final dir = localDirs[i];
        _setProgress(
          'Uploading sessions (${i + 1}/${localDirs.length} · $pushed files)…',
          fraction: 0.05 + 0.40 * (i / localDirs.length),
          force: true,
        );
        final dst = Directory('${cloudSessions.path}/${_baseName(dir.path)}');
        try {
          await _mirrorFiles(
            dir,
            dst,
            triggerDownload: false,
            onFileCopied: () {
              pushed++;
              _setProgress(
                'Uploading sessions (${i + 1}/${localDirs.length} · $pushed files)…',
                fraction: 0.05 + 0.40 * ((i + 0.5) / localDirs.length),
              );
            },
          );
        } catch (e) {
          debugPrint('iCloud push session ${_baseName(dir.path)}: $e');
        }
      }
    }

    // 1c. Pull remote iCloud session folders to local storage.
    if (await cloudSessions.exists()) {
      final cloudDirs = <Directory>[];
      await for (final entry in cloudSessions.list()) {
        final name = _baseName(entry.path);
        if (entry is File && name.startsWith('.') && name.endsWith('.icloud') && name.length > 8) {
          final folderName = name.substring(1, name.length - 7);
          if (!_isConflictDuplicate(folderName) &&
              !liveFolders.contains(folderName) &&
              !merged.containsKey(folderName)) {
            pending++;
            unawaited(_requestDownload(entry.path));
          }
          continue;
        }
        if (entry is! Directory) continue;
        if (name.isEmpty ||
            name.startsWith('.') ||
            _isConflictDuplicate(name) ||
            liveFolders.contains(name) ||
            merged.containsKey(name)) {
          continue;
        }
        cloudDirs.add(entry);
      }
      cloudDirs.sort((a, b) => _baseName(b.path).compareTo(_baseName(a.path)));
      for (var i = 0; i < cloudDirs.length; i++) {
        final dir = cloudDirs[i];
        _setProgress(
          'Downloading sessions (${i + 1}/${cloudDirs.length} · $pulled files)…',
          fraction: 0.45 + 0.40 * (i / cloudDirs.length),
          force: true,
        );
        final dst = Directory('${store.sessionsDir.path}/${_baseName(dir.path)}');
        try {
          final res = await _mirrorFiles(
            dir,
            dst,
            triggerDownload: true,
            onFileCopied: () {
              pulled++;
              _setProgress(
                'Downloading sessions (${i + 1}/${cloudDirs.length} · $pulled files)…',
                fraction: 0.45 + 0.40 * ((i + 0.5) / cloudDirs.length),
              );
            },
          );
          pending += res.pending;
        } catch (e) {
          debugPrint('iCloud pull session ${_baseName(dir.path)}: $e');
          pending++;
        }
      }
    }
    return (pushed: pushed, pulled: pulled, pending: pending);
  }

  /// Bidirectionally merges per-species plate illustration preferences using
  /// each entry's `chosenAt` timestamp.
  Future<({int pushed, int pulled, int pending})> _syncPlateChoices(File cloudFile) async {
    await cloudFile.parent.create(recursive: true);
    final local = await _readDynamicMap(localPlateChoicesFile);
    final remoteRes = await _readCloudMap(cloudFile);
    if (remoteRes.pending) return (pushed: 0, pulled: 0, pending: 1);
    final remote = remoteRes.data;
    if (local.isEmpty && remote.isEmpty) return (pushed: 0, pulled: 0, pending: 0);

    final merged = <String, dynamic>{};
    final keys = <String>{...local.keys, ...remote.keys};
    var localDirty = false;
    var remoteDirty = false;

    for (final sci in keys) {
      final l = local[sci];
      final r = remote[sci];
      if (l is Map && r is Map) {
        final lt = (l['chosenAt'] as num?)?.toInt() ?? 0;
        final rt = (r['chosenAt'] as num?)?.toInt() ?? 0;
        if (rt > lt) {
          merged[sci] = r;
          if (jsonEncode(l) != jsonEncode(r)) localDirty = true;
        } else {
          merged[sci] = l;
          if (jsonEncode(l) != jsonEncode(r)) remoteDirty = true;
        }
      } else if (l is Map) {
        merged[sci] = l;
        remoteDirty = true;
      } else if (r is Map) {
        merged[sci] = r;
        localDirty = true;
      }
    }

    var pushed = 0;
    var pulled = 0;
    if (localDirty) {
      await _writeJsonAtomic(localPlateChoicesFile, merged);
      pulled = 1;
    }
    if (remoteDirty) {
      await _writeJsonAtomic(cloudFile, merged);
      pushed = 1;
    }
    return (pushed: pushed, pulled: pulled, pending: 0);
  }

  /// Bidirectionally merges portable settings and remote stations.
  Future<({int pushed, int pulled, int pending})> _syncSettings(File cloudFile) async {
    await cloudFile.parent.create(recursive: true);
    final remoteRes = await _readCloudMap(cloudFile);
    if (remoteRes.pending) return (pushed: 0, pulled: 0, pending: 1);
    final remote = remoteRes.data;
    var pushed = 0;
    var pulled = 0;

    if (remote.isNotEmpty) {
      if (settings.mergeFromSyncJson(remote)) {
        await settings.saved;
        pulled = 1;
      }
    }
    final localSync = settings.toSyncJson();
    final hasLocalEdits = settings.syncUpdatedAt > 0 ||
        settings.stations.isNotEmpty ||
        settings.deletedStations.isNotEmpty;
    if ((remote.isEmpty && hasLocalEdits) ||
        (remote.isNotEmpty && jsonEncode(remote) != jsonEncode(localSync))) {
      await _writeJsonAtomic(cloudFile, localSync);
      pushed = 1;
    }
    return (pushed: pushed, pulled: pulled, pending: 0);
  }

  /// Bidirectionally mirrors remote station archives and `fill-log.txt` logs.
  Future<({int pushed, int pulled, int pending})> _syncStations(Directory cloudStations) async {
    var pushed = 0;
    var pulled = 0;
    var pending = 0;
    final hasLocal = await localStationsDir.exists();
    final hasCloud = await cloudStations.exists();
    if (!hasLocal && !hasCloud) return (pushed: 0, pulled: 0, pending: 0);

    // Purge station folders deleted via removeStation/replace on any device.
    for (final id in settings.deletedStations.keys) {
      for (final root in [localStationsDir, cloudStations]) {
        final dir = Directory('${root.path}/$id');
        if (await dir.exists()) {
          try {
            await dir.delete(recursive: true);
          } catch (e) {
            debugPrint('iCloud delete station $id: $e');
          }
        }
      }
    }

    await cloudStations.create(recursive: true);
    await localStationsDir.create(recursive: true);

    await for (final entry in localStationsDir.list()) {
      if (entry is! Directory) continue;
      final name = _baseName(entry.path);
      if (name.isEmpty ||
          name.startsWith('.') ||
          _isConflictDuplicate(name) ||
          settings.deletedStations.containsKey(name)) {
        continue;
      }
      try {
        final res = await _mirrorFiles(entry, Directory('${cloudStations.path}/$name'), triggerDownload: false);
        pushed += res.copied;
      } catch (e) {
        debugPrint('iCloud push station $name: $e');
      }
    }
    await for (final entry in cloudStations.list()) {
      if (entry is! Directory) continue;
      final name = _baseName(entry.path);
      if (name.isEmpty ||
          name.startsWith('.') ||
          _isConflictDuplicate(name) ||
          settings.deletedStations.containsKey(name)) {
        continue;
      }
      try {
        final res = await _mirrorFiles(entry, Directory('${localStationsDir.path}/$name'), triggerDownload: true);
        pulled += res.copied;
        pending += res.pending;
      } catch (e) {
        debugPrint('iCloud pull station $name: $e');
        pending++;
      }
    }
    return (pushed: pushed, pulled: pulled, pending: pending);
  }

  /// Bidirectionally merges dropped map pins & tombstones.
  Future<({int pushed, int pulled, int pending})> _syncPins(File cloudFile) async {
    final p = pins;
    if (p == null) return (pushed: 0, pulled: 0, pending: 0);
    await cloudFile.parent.create(recursive: true);
    await p.saved;
    final remoteRes = await _readCloudMap(cloudFile);
    if (remoteRes.pending) return (pushed: 0, pulled: 0, pending: 1);
    final remote = remoteRes.data;
    var pushed = 0;
    var pulled = 0;
    if (remote.isNotEmpty) {
      if (p.mergeFromSyncJson(remote)) {
        await p.saved;
        pulled = 1;
      }
    }
    final localSync = p.toSyncJson();
    if ((p.pins.isNotEmpty || p.deletedIds.isNotEmpty) &&
        (remote.isEmpty || jsonEncode(remote) != jsonEncode(localSync))) {
      await _writeJsonAtomic(cloudFile, localSync);
      pushed = 1;
    }
    return (pushed: pushed, pulled: pulled, pending: 0);
  }

  /// Bidirectionally merges Codex curation edits, image/audio verdicts & audit events.
  Future<({int pushed, int pulled, int pending})> _syncCuration(File cloudFile) async {
    final c = curation;
    if (c == null) return (pushed: 0, pulled: 0, pending: 0);
    await cloudFile.parent.create(recursive: true);
    await c.saved;
    final remoteRes = await _readCloudMap(cloudFile);
    if (remoteRes.pending) return (pushed: 0, pulled: 0, pending: 1);
    final remote = remoteRes.data;
    var pushed = 0;
    var pulled = 0;
    if (remote.isNotEmpty) {
      if (c.mergeFromSyncJson(remote)) {
        await c.saved;
        pulled = 1;
      }
    }
    final localSync = c.toSyncJson();
    if ((c.curatedCount > 0 || c.deletedCount > 0 || c.events.isNotEmpty) &&
        (remote.isEmpty || jsonEncode(remote) != jsonEncode(localSync))) {
      await _writeJsonAtomic(cloudFile, localSync);
      pushed = 1;
    }
    return (pushed: pushed, pulled: pulled, pending: 0);
  }

  /// Bidirectionally merges the lifetime Species Journal.
  Future<({int pushed, int pulled, int pending})> _syncJournal(File cloudFile) async {
    final j = journal;
    if (j == null) return (pushed: 0, pulled: 0, pending: 0);
    await cloudFile.parent.create(recursive: true);
    await j.saved;
    final remoteRes = await _readCloudMap(cloudFile);
    if (remoteRes.pending) return (pushed: 0, pulled: 0, pending: 1);
    final remote = remoteRes.data;
    var pushed = 0;
    var pulled = 0;
    if (remote.isNotEmpty) {
      if (j.mergeFromSyncJson(remote)) {
        await j.saved;
        pulled = 1;
      }
    }
    final localSync = j.toSyncJson();
    if (j.entries.isNotEmpty &&
        (remote.isEmpty || jsonEncode(remote) != jsonEncode(localSync))) {
      await _writeJsonAtomic(cloudFile, localSync);
      pushed = 1;
    }
    return (pushed: pushed, pulled: pulled, pending: 0);
  }

  Future<void> _appendLog(String message, {File? cloudLogFile}) async {
    try {
      await logFile.parent.create(recursive: true);
      final now = DateTime.now();
      String two(int n) => n.toString().padLeft(2, '0');
      final stamp = '${now.year}-${two(now.month)}-${two(now.day)} ${two(now.hour)}:${two(now.minute)}:${two(now.second)}';
      final line = '$stamp · $message';
      final lines = <String>[];
      if (await logFile.exists()) {
        lines.addAll((await logFile.readAsString()).split('\n').where((l) => l.isNotEmpty));
      }
      lines.add(line);
      final trimmed = lines.length > 200 ? lines.sublist(lines.length - 200) : lines;
      final body = '${trimmed.join('\n')}\n';
      await logFile.writeAsString(body, flush: true);
      if (cloudLogFile != null) {
        await cloudLogFile.parent.create(recursive: true);
        await cloudLogFile.writeAsString(body, flush: true);
      }
    } catch (e) {
      debugPrint('iCloud log: $e');
    }
  }

  File _placeholderOf(File f) => File('${f.parent.path}/.${_baseName(f.path)}.icloud');

  /// Reads a JSON map from iCloud Drive without clobbering unmaterialized
  /// `.icloud` placeholder files.
  Future<({Map<String, dynamic> data, bool pending})> _readCloudMap(File f) async {
    if (await f.exists()) {
      return (data: await _readDynamicMap(f), pending: false);
    }
    final stub = _placeholderOf(f);
    if (await stub.exists()) {
      await _requestDownload(stub.path);
      if (_cloudPathProvider == null) {
        for (var i = 0; i < 4; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          if (await f.exists()) {
            return (data: await _readDynamicMap(f), pending: false);
          }
        }
      }
      return (data: const <String, dynamic>{}, pending: true);
    }
    return (data: const <String, dynamic>{}, pending: false);
  }

  Future<Map<String, dynamic>> _readDynamicMap(File f) async {
    try {
      if (await f.exists()) {
        final decoded = jsonDecode(await f.readAsString());
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
    } catch (e) {
      debugPrint('iCloud read ${f.path}: $e');
    }
    return {};
  }

  Future<void> _writeJsonAtomic(File file, Object data) async {
    await file.parent.create(recursive: true);
    final tmp = _uniqueTempFile(file);
    try {
      await tmp.writeAsString(const JsonEncoder.withIndent('  ').convert(data), flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<({int copied, int pending})> _mirrorFiles(
    Directory srcRoot,
    Directory dstRoot, {
    required bool triggerDownload,
    void Function()? onFileCopied,
  }) async {
    var copied = 0;
    var pending = 0;
    final files = <File>[];

    Future<void> collect(Directory dir) async {
      try {
        await for (final entity in dir.list()) {
          final base = _baseName(entity.path);
          if (entity is Directory) {
            if (base.isEmpty || base.startsWith('.') || _isConflictDuplicate(base)) continue;
            await collect(entity);
            continue;
          }
          if (entity is! File) continue;
          if (base.endsWith('.pending') ||
              base.endsWith('.tmp') ||
              base == '.DS_Store' ||
              _isConflictDuplicate(base)) {
            continue;
          }
          if (base.startsWith('.') && base.endsWith('.icloud')) {
            if (triggerDownload) {
              pending++;
              unawaited(_requestDownload(entity.path));
            }
            continue;
          }
          if (base.startsWith('.')) continue;
          files.add(entity);
        }
      } catch (e) {
        debugPrint('iCloud list ${dir.path}: $e');
        if (triggerDownload) {
          pending++;
          unawaited(_requestDownload(dir.path));
        }
      }
    }

    await collect(srcRoot);
    files.sort((a, b) {
      final aMeta = _metaFileNames.contains(_baseName(a.path));
      final bMeta = _metaFileNames.contains(_baseName(b.path));
      if (aMeta != bMeta) return aMeta ? -1 : 1;
      return a.path.compareTo(b.path);
    });

    const concurrency = 4;
    var nextIndex = 0;
    Future<void> worker() async {
      while (nextIndex < files.length) {
        final entity = files[nextIndex++];
        final rel = entity.path.substring(srcRoot.path.length + 1);
        final dstFile = File('${dstRoot.path}/$rel');
        try {
          final srcStat = await entity.stat();
          if (await dstFile.exists()) {
            final dstStat = await dstFile.stat();
            if (dstStat.size == srcStat.size) {
              final lower = rel.toLowerCase();
              if (_immutableMediaExts.any(lower.endsWith)) continue;
              if (!srcStat.modified.isAfter(dstStat.modified.add(const Duration(seconds: 2)))) {
                continue;
              }
              if (srcStat.size <= 262144 &&
                  listEquals(await entity.readAsBytes(), await dstFile.readAsBytes())) {
                continue;
              }
            }
          }
          await dstFile.parent.create(recursive: true);
          final tmp = _uniqueTempFile(dstFile);
          try {
            await entity.copy(tmp.path);
            await tmp.rename(dstFile.path);
          } catch (_) {
            try {
              if (await tmp.exists()) await tmp.delete();
            } catch (_) {}
            rethrow;
          }
          copied++;
          onFileCopied?.call();
        } catch (e) {
          debugPrint('iCloud copy $rel: $e');
          if (triggerDownload) {
            pending++;
            unawaited(_requestDownload(entity.path));
          }
        }
      }
    }

    if (files.isNotEmpty) {
      final workers = min(concurrency, files.length);
      await Future.wait(List.generate(workers, (_) => worker()));
    }
    return (copied: copied, pending: pending);
  }

  String _baseName(String path) {
    final parts = path.split(Platform.pathSeparator).where((p) => p.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _retryTimer?.cancel();
    store.removeListener(_scheduleSync);
    settings.removeListener(_onSettingsChanged);
    pins?.removeListener(_onPinsChanged);
    curation?.removeListener(_onCurationChanged);
    journal?.removeListener(_onJournalChanged);
    PlateLibrary.choicesChanged.removeListener(_scheduleSync);
    super.dispose();
  }
}
