import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show Float32List, compute;
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:plate_share/plate_share.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/release_flags.dart';
import '../engine/bird_speech.dart';
import '../engine/geo_advisor.dart';
import '../main.dart' show caps, ink, madder, paper, paperDeep, rule, sepia, serif;
import '../store/codex_curation.dart';
import '../store/detection_store.dart';
import '../store/media.dart' show spectrogramBmp;
import '../ui/paper_surface.dart' show PaperSurface, hapticTap;
import 'bird_records.dart' show RangeSeason;
import 'bird_tags.dart';
import 'bundled_slot1_audio.dart';
import 'collage_view.dart' show PlateAnimationSync, PlateImage, calls;
import 'conservation_status.dart';
import 'index_view.dart' show thousands;
import 'plate_library.dart';
import 'range_map_preview.dart';
import 'reference_audio.dart';
import 'sonograph_grid.dart';
import 'species_traits.dart';
import 'station_filter.dart';

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December'
];
String _two(int n) => n.toString().padLeft(2, '0');
String _ymd(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';
bool _sameDay(DateTime a, DateTime b) => _ymd(a) == _ymd(b);

/// The page's when(): "today at 07:42", or "20 November 2026, 07:42".
String whenHeard(DateTime t, {DateTime? now}) {
  final time = '${_two(t.hour)}:${_two(t.minute)}';
  if (_sameDay(t, now ?? DateTime.now())) return 'today at $time';
  return '${t.day} ${_months[t.month - 1]} ${t.year}, $time';
}

/// The page's dayLabel: "20 Nov".
String dayLabel(DateTime t) => '${t.day} ${_months[t.month - 1].substring(0, 3)}';

/// The page's pct: a confidence as "87 in 100".
String inHundred(double c) {
  if (!c.isFinite) return '—';
  return '${(c * (c <= 1 ? 100 : 1)).clamp(0, 100).round()} in 100';
}

/// What the card says about one species, worked out from the detections.
class BirdFacts {
  BirdFacts._(this.sci, this.common, this.heard, this.latest, this.daysKnown);

  /// [heard]: this species' detections on the plate (the session's), any
  /// order; [ever]: every detection of it on this device, for how long it
  /// has been known here.
  factory BirdFacts.of(String sci, String common, List<Detection> heard, List<Detection> ever,
      {DateTime? now}) {
    final mine = [for (final d in heard) if (d.sci == sci) d]..sort((a, b) => b.at.compareTo(a.at));
    DateTime? first;
    for (final d in ever) {
      if (d.sci == sci && (first == null || d.at.isBefore(first))) first = d.at;
    }
    final days = first == null ? 0 : (now ?? DateTime.now()).difference(first).inDays;
    return BirdFacts._(sci, common, mine, mine.take(4).toList(), days);
  }

  BirdFacts withoutDeleted(Set<String> deletedUuids) {
    if (deletedUuids.isEmpty) return this;
    final kept = [for (final d in heard) if (!deletedUuids.contains(d.uuid)) d];
    return BirdFacts._(sci, common, kept, kept.take(4).toList(), daysKnown);
  }

  final String sci;
  final String common;

  /// Newest first.
  final List<Detection> heard;

  /// The latest four, for the recordings.
  final List<Detection> latest;
  final int daysKnown;

  int get count => heard.length;
  DateTime? get first => heard.isEmpty ? null : heard.last.at;
  DateTime? get last => heard.isEmpty ? null : heard.first.at;
  double get maxConfidence =>
      heard.fold(0.0, (m, d) => d.confidence.isFinite ? math.max(m, d.confidence) : m);
  double get avgConfidence {
    var sum = 0.0;
    var n = 0;
    for (final d in heard) {
      if (d.confidence.isFinite) {
        sum += d.confidence;
        n++;
      }
    }
    return n == 0 ? 0.0 : sum / n;
  }

  /// Calls in each hour of the day.
  List<int> get hours {
    final h = List<int>.filled(24, 0);
    for (final d in heard) {
      h[d.at.hour]++;
    }
    return h;
  }

  int get activeMinutes => activeMinutesForDetections(heard);
  int get hoursHeard => distinctClockHoursOf(hours);
  int get visits => countBouts(heard.map((d) => d.at));

  /// Calls each day for the thirty days to [today], oldest first.
  List<({DateTime day, int count})> trend({DateTime? today}) {
    final end = today ?? DateTime.now();
    final by = <String, int>{};
    for (final d in heard) {
      by[_ymd(d.at)] = (by[_ymd(d.at)] ?? 0) + 1;
    }
    return [
      for (var i = 29; i >= 0; i--)
        (day: DateTime(end.year, end.month, end.day - i), count: by[_ymd(DateTime(end.year, end.month, end.day - i))] ?? 0)
    ];
  }

  /// The card's particulars, in the page's order and words.
  List<(String, String)> get rows => [
        ('Heard', calls(count)),
        if (activeMinutes > 0) ('Active minutes', activeMinutes == 1 ? '1 min' : '$activeMinutes min'),
        if (hoursHeard > 1) ('Hours heard', '$hoursHeard of 24 h'),
        if (visits > 1 && visits < count) ('Visits', '$visits'),
        if (first != null) ('First heard', whenHeard(first!)),
        if (maxConfidence > 0) ('Surest identification', inHundred(maxConfidence)),
        if (avgConfidence > 0) ('Usual confidence', inHundred(avgConfidence)),
        if (daysKnown > 0)
          ('Known at this station', daysKnown == 1 ? 'since yesterday' : 'for ${thousands(daysKnown)} days'),
      ];
}

/// One recording on a card: on this device ([file]) or at a station
/// ([url], [clip] the call within a longer recording).
class CardRecording {
  const CardRecording({
    required this.key,
    required this.at,
    required this.confidence,
    this.weather,
    this.file,
    this.url,
    this.clip,
    this.spectrogramFile,
    this.spectrogramUrl,
    this.detection,
    this.source = 'auto',
    this.evidence,
    this.note,
  });

  final String key;
  final DateTime at;
  final double confidence;
  final String? weather;
  final File? file;
  final String? url;
  final (double, double)? clip;
  final File? spectrogramFile;
  final String? spectrogramUrl;
  final Detection? detection;
  final String source;
  final String? evidence;
  final String? note;

  bool get playable => file != null || url != null;
}

/// Where a card's particulars come from: this device's sessions
/// ([LocalCard]) or a remote station (native_plate.dart's station card).
abstract class CardSource {
  String get sci;
  String get common;

  /// The particulars known at once, the count first.
  List<(String, String)> get rows;

  /// More particulars that take asking for (a station's family, its first
  /// and last call...), added under the first.
  Future<List<(String, String)>> moreRows();

  Future<({List<int> hours, String label})?> hours();
  Future<List<({DateTime day, int count})>?> trend();
  Future<List<CardRecording>> recordings();
}

/// A card from the detections on this device.
class LocalCard implements CardSource {
  LocalCard(this.facts, {required this.clipOf, required this.spectrogramOf});

  final BirdFacts facts;
  final File? Function(Detection) clipOf;
  final File? Function(Detection) spectrogramOf;

  @override
  String get sci => facts.sci;
  @override
  String get common => facts.common;
  @override
  List<(String, String)> get rows => facts.rows;
  @override
  Future<List<(String, String)>> moreRows() async => const [];
  @override
  Future<({List<int> hours, String label})?> hours() async =>
      (hours: facts.hours, label: 'Calls by hour of the day, over this period');
  @override
  Future<List<({DateTime day, int count})>?> trend() async => facts.trend();
  @override
  Future<List<CardRecording>> recordings() async => [
        for (final d in facts.latest)
          CardRecording(
            key: d.uuid,
            at: d.at,
            confidence: d.confidence,
            file: d.hasClip ? clipOf(d) : null,
            spectrogramFile: d.hasClip ? spectrogramOf(d) : null,
            detection: d,
            source: d.source,
            evidence: d.evidence,
            note: d.note,
          )
      ];
}

/// The web plate's detail card (#detail), in Flutter: the plate with its
/// credit, the latest recordings with the spectrogram of the newest and a
/// Play for each, the names, a few lines from Wikipedia, the particulars,
/// calls by hour and by day, and the other plates of the species (tap one
/// to make it this bird's plate).
///
/// Two columns, or one on a screen of 720 or less, in the page's ruled
/// dialog.
class BirdCard extends StatefulWidget {
  const BirdCard({
    super.key,
    required this.lib,
    required this.style,
    required this.source,
    required this.art,
    required this.onChosen,
    this.traits,
    this.geo,
    this.curation,
    this.referenceAudio,
    this.heardByMe = false,
    this.isStarred = false,
    this.onToggleStar,
    this.onSelectTag,
    this.onOpenNearby,
    this.onOpenFullMap,
    this.stationPlace,
    this.stationName,
    this.onDeleteDetection,
    this.onDeleteSpeciesFromSession,
    this.onReviewDetection,
    this.onIgnoreSpecies,
    this.isRecording,
    this.onOpenDetectionSonograph,
    this.animatePlate = false,
    this.speech,
    this.onAskLaura,
  });

  final PlateLibrary lib;
  final PlateStyle style;
  final CardSource source;
  final PlateArt? art;
  final ValueChanged<PlateArt?> onChosen;
  final SpeciesTraits? traits;
  final GeoAdvisor? geo;
  final CodexCurationStore? curation;
  final ReferenceAudio? referenceAudio;
  final bool heardByMe;
  final bool isStarred;
  final VoidCallback? onToggleStar;
  final ValueChanged<BirdTag>? onSelectTag;
  final VoidCallback? onOpenNearby;
  final ValueChanged<RangeSeason>? onOpenFullMap;
  final (double, double)? stationPlace;
  final String? stationName;
  final Future<void> Function(Detection d)? onDeleteDetection;
  final Future<bool> Function()? onDeleteSpeciesFromSession;
  final Future<void> Function(Detection d, String status)? onReviewDetection;
  final VoidCallback? onIgnoreSpecies;
  final bool Function()? isRecording;
  final void Function(CardRecording rec, SonographPalette palette)? onOpenDetectionSonograph;
  final bool animatePlate;
  final BirdSpeech? speech;
  final VoidCallback? onAskLaura;

  /// Open the card over [context]. `useSafeArea: false` ensures mobile
  /// [Dialog.fullscreen] runs truly edge-to-edge on iPhone without dark bars.
  static Future<void> show(BuildContext context, BirdCard card) => showDialog<void>(
        context: context,
        useSafeArea: false,
        barrierColor: const Color(0x8C2A241C), // rgba(42,36,28,.55)
        builder: (_) => card,
      );

  @override
  State<BirdCard> createState() => _BirdCardState();
}

class _BirdCardState extends State<BirdCard> {
  late PlateArt? _art = widget.art;
  late Future<List<PlateCandidate>> _others =
      widget.lib.candidates(widget.source.sci, widget.source.common);
  late final Future<({String text, String url})?> _blurb = widget.lib.blurb(widget.source.sci);
  late final Future<List<(String, String)>> _more = widget.source.moreRows();
  late Future<({List<int> hours, String label})?> _hours = widget.source.hours();
  late Future<List<({DateTime day, int count})>?> _trend = widget.source.trend();
  late Future<List<CardRecording>> _recs = widget.source.recordings();
  Future<List<ReferenceClip>>? _refClips;
  Future<File?>? _refSonogram;
  StreamSubscription<Duration>? _at;
  double? _stopAt;
  late bool _starred = widget.isStarred;
  bool _showLatest = true;
  bool _showRefCalls = false;
  bool _showFacts = true;
  bool _showOtherPlates = false;
  SonographPalette _sonographPalette = SonographPalette.dark;
  CardRecording? _previewDetection;
  final Map<String, File> _generatedDetSonograms = {};
  final Set<String> _generatingDetSonograms = {};
  String? _choosing;
  bool _rejecting = false;
  bool _ownsSpeech = false;

  // One player for the card, created lazily when playing a recording.
  AudioPlayer? _player;
  StreamSubscription<void>? _done;
  String? _playing;
  final Set<String> _deletedKeys = {};

  @override
  void didUpdateWidget(covariant BirdCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isStarred != widget.isStarred) {
      _starred = widget.isStarred;
    }
  }

  @override
  void initState() {
    super.initState();
    widget.traits?.wantAll([widget.source.sci]);
    widget.geo?.ensureMonthly(
      stationPlace: widget.stationPlace,
      stationName: widget.stationName,
    );
    _reloadRefClips();
  }

  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;
    final player = AudioPlayer();
    // Play alongside a session that is recording and whatever music is on,
    // as the recorder does (engine/listen_engine.dart).
    player
        .setAudioContext(AudioContext(
          iOS: AudioContextIOS(category: AVAudioSessionCategory.playAndRecord, options: const {
            AVAudioSessionOptions.mixWithOthers,
            AVAudioSessionOptions.defaultToSpeaker,
            AVAudioSessionOptions.allowBluetoothA2DP,
          }),
          android: AudioContextAndroid(audioFocus: AndroidAudioFocus.none),
        ))
        .catchError((Object _) {});
    _done = player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _playing = null);
    });
    // a station's call within a longer recording stops at its end
    _at = player.onPositionChanged.listen((p) {
      final end = _stopAt;
      if (end != null && p.inMilliseconds / 1000 >= end) {
        player.stop();
        if (mounted) setState(() => _playing = null);
      }
    });
    _player = player;
    return player;
  }

  void _deleteTempFile(File? f) {
    if (f == null) return;
    unawaited(f.delete().then((_) {}, onError: (_) {}));
  }

  bool _canPlayAudio() {
    if (widget.isRecording?.call() == true) {
      _notifyPlaybackBlocked();
      return false;
    }
    return true;
  }

  CardSource get _activeSource {
    final s = widget.source;
    if (s is LocalCard && _deletedKeys.isNotEmpty) {
      return LocalCard(
        s.facts.withoutDeleted(_deletedKeys),
        clipOf: s.clipOf,
        spectrogramOf: s.spectrogramOf,
      );
    }
    return s;
  }

  @override
  void dispose() {
    if (_ownsSpeech) unawaited(widget.speech?.stop());
    _done?.cancel();
    _at?.cancel();
    _player?.dispose();
    for (final f in _generatedDetSonograms.values) {
      _deleteTempFile(f);
    }
    _generatedDetSonograms.clear();
    super.dispose();
  }

  void _notifyPlaybackBlocked() {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      const SnackBar(
        content: Text('Bird call playback is blocked until recording ends.'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _play(CardRecording r) async {
    unawaited(widget.speech?.stop());
    final was = _playing;
    await _player?.stop();
    if (!mounted) return;
    setState(() => _playing = null);
    if (was == r.key) return; // that was Stop
    if (widget.isRecording?.call() == true) {
      _notifyPlaybackBlocked();
      return;
    }
    unawaited(_showPreviewDetection(r));
    final clip = r.clip;
    _stopAt = clip?.$2;
    try {
      final player = _ensurePlayer();
      final f = r.file, u = r.url;
      if (f != null) {
        await player.play(DeviceFileSource(f.path));
      } else if (u != null) {
        await player.play(UrlSource(u),
            position: (clip == null || !clip.$1.isFinite)
                ? null
                : Duration(milliseconds: math.max(0, (clip.$1 * 1000).round())));
      } else {
        return;
      }
      if (mounted) setState(() => _playing = r.key);
    } catch (_) {}
  }

  void _reloadRefClips() {
    final svc = widget.referenceAudio;
    if (svc == null) return;
    _refClips = svc.clipsFor(widget.source.sci, limit: 2, curation: widget.curation);
    _refSonogram = svc.primarySonogramFor(widget.source.sci, curation: widget.curation);
  }

  Future<void> _playRef(ReferenceClip clip) async {
    unawaited(widget.speech?.stop());
    final key = 'ref:${clip.url}';
    final was = _playing;
    await _player?.stop();
    if (!mounted) return;
    setState(() => _playing = null);
    if (was == key) return;
    if (widget.isRecording?.call() == true) {
      _notifyPlaybackBlocked();
      return;
    }
    _stopAt = null;
    try {
      final cached = await widget.referenceAudio?.cachedFileFor(clip);
      if (!mounted || !_canPlayAudio()) return;
      final syncSlug = BundledSlot1Audio.slugFromUrl(clip.url);
      if (syncSlug != null) {
        PlateAnimationSync.instance.trigger(syncSlug);
      }
      final player = _ensurePlayer();
      if (cached != null) {
        await player.play(DeviceFileSource(cached.path));
      } else {
        await player.play(UrlSource(clip.url));
      }
      if (mounted) setState(() => _playing = key);
    } catch (_) {}
  }

  Future<void> _speakSection(String key, String text) async {
    final speech = widget.speech;
    if (speech == null) return;
    if (!_canPlayAudio()) return;
    if (_playing != null) {
      try {
        await _player?.stop();
      } catch (_) {}
      if (mounted) setState(() => _playing = null);
    }
    hapticTap();
    _ownsSpeech = true;
    await speech.toggleSpeak(key: key, text: text);
  }

  Widget _speakable({
    required String key,
    required String text,
    required Widget child,
    bool expand = false,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
  }) {
    final speech = widget.speech;
    if (speech == null || formatTextForSpeech(text).isEmpty) return child;
    return ListenableBuilder(
      listenable: speech,
      builder: (context, _) {
        final active = speech.activeKey == key;
        return Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          child: InkWell(
            borderRadius: BorderRadius.circular(4),
            hoverColor: ink.withValues(alpha: 0.06),
            highlightColor: ink.withValues(alpha: 0.10),
            onTap: () => unawaited(_speakSection(key, text)),
            child: Padding(
              padding: padding,
              child: Row(
                mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
                crossAxisAlignment: expand ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                children: [
                  if (expand) Expanded(child: child) else Flexible(child: child),
                  if (active) ...[
                    const SizedBox(width: 6),
                    const Icon(Symbols.volume_up, size: 15, color: ink),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _speechStatusStrip(double size) {
    final speech = widget.speech;
    if (speech == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: speech,
      builder: (context, _) {
        final String? msg = switch (speech.phase) {
          SpeechPhase.downloading =>
            'Downloading Laura voice model… ${(speech.downloadProgress * 100).round()}%',
          SpeechPhase.compiling => 'Preparing Neural Engine voice (first run)…',
          SpeechPhase.error => speech.error ?? 'On-device speech unavailable.',
          _ => null,
        };
        if (msg == null) return const SizedBox.shrink();
        return Padding(
          padding: EdgeInsets.only(top: size * 0.45),
          child: Text(
            msg,
            style: TextStyle(fontSize: size * 0.85, fontStyle: FontStyle.italic, color: ink),
          ),
        );
      },
    );
  }

  Future<void> _confirmIgnoreSpecies() async {
    final onIgnore = widget.onIgnoreSpecies;
    if (onIgnore == null) return;
    hapticTap();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: paper,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: rule),
          borderRadius: BorderRadius.circular(6),
        ),
        title: Text('Ignore ${widget.source.common}?', style: const TextStyle(fontFamily: serif, color: ink)),
        content: Text(
          'Hides this species from plates, index, and future detections. You can undo this in Settings → Listening.',
          style: TextStyle(fontFamily: serif, color: ink.withValues(alpha: 0.85)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel', style: TextStyle(fontFamily: serif, color: ink)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Ignore', style: TextStyle(fontFamily: serif, color: ink)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    onIgnore();
    Navigator.of(context).pop();
  }

  Future<void> _confirmDeleteSpeciesFromSession() async {
    final onDelete = widget.onDeleteSpeciesFromSession;
    if (onDelete == null) return;
    hapticTap();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: paper,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: rule),
          borderRadius: BorderRadius.circular(6),
        ),
        title: Text(
          'Remove ${widget.source.common} from this session?',
          style: const TextStyle(fontFamily: serif, color: ink),
        ),
        content: Text(
          'Permanently deletes all detections of this species from this session only.',
          style: TextStyle(fontFamily: serif, color: ink.withValues(alpha: 0.85)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel', style: TextStyle(fontFamily: serif, color: ink)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete', style: TextStyle(fontFamily: serif, color: ink)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final removed = await onDelete();
    if (mounted && removed) Navigator.of(context).pop();
  }

  Future<void> _verifyCurrentImage() async {
    final art = _art;
    final cur = widget.curation;
    if (art == null || cur == null) return;
    hapticTap();
    final already = cur.isImageVerified(widget.source.sci, art.from.url);
    cur.setImageVerdict(widget.source.sci, art.from.url, already ? null : CurationVerdict.correct);
    if (!already) {
      final chosen = await widget.lib.choose(widget.source.sci, art.from, widget.style);
      if (mounted && chosen != null) widget.onChosen(chosen);
    }
    if (mounted) setState(() {});
  }

  Future<void> _rejectCurrentImage() async {
    final art = _art;
    if (art == null || _rejecting) return;
    hapticTap();
    setState(() => _rejecting = true);
    final next = await widget.lib.rejectImage(
      widget.source.sci,
      art.from.url,
      widget.source.common,
      widget.style,
    );
    if (!mounted) return;
    setState(() {
      _rejecting = false;
      _art = next;
      _others = widget.lib.candidates(widget.source.sci, widget.source.common);
    });
    widget.onChosen(next);
  }

  Future<void> _openEditor() async {
    final cur = widget.curation;
    if (cur == null) return;
    hapticTap();
    final saved = await showDialog<bool>(
      context: context,
      barrierColor: const Color(0x8C2A241C),
      builder: (_) => _CurationEditorDialog(
        sci: widget.source.sci,
        defaultCommon: widget.source.common,
        trait: widget.traits?.of(widget.source.sci),
        curation: cur,
      ),
    );
    if (saved == true && mounted) {
      // If user added a custom image URL, load and select it immediately.
      final entry = cur.of(widget.source.sci);
      final pref = entry?.preferredImageUrl;
      if (pref != null && pref.isNotEmpty && _art?.from.url != pref) {
        final cand = PlateCandidate(pref, ready: false, credit: 'Curated Custom Illustration');
        final next = await widget.lib.choose(widget.source.sci, cand, widget.style);
        if (mounted && next != null) {
          setState(() {
            _art = next;
            _others = widget.lib.candidates(widget.source.sci, widget.source.common);
          });
          widget.onChosen(next);
          return;
        }
      }
      setState(() {
        _others = widget.lib.candidates(widget.source.sci, widget.source.common);
      });
    }
  }

  Future<void> _choose(PlateCandidate c) async {
    setState(() => _choosing = c.url);
    final art = await widget.lib.choose(widget.source.sci, c, widget.style);
    if (!mounted) return;
    setState(() {
      _choosing = null;
      if (art != null) _art = art;
    });
    if (art != null) widget.onChosen(art);
  }

  void _open(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

  Future<void> _openInAppBrowser(Uri uri) async {
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
      if (ok) return;
    } catch (_) {}
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final narrow = screen.width <= 720;
    final topPad = narrow ? (pad.top > 24 ? math.max(16.0, pad.top - 16.0) : math.max(8.0, pad.top)) : 0.0;
    final bottomPad = narrow ? math.max(16.0, pad.bottom) : 0.0;
    final body = narrow ? 16.0 : 18.0;
    final text = TextStyle(fontFamily: serif, fontSize: body, height: 1.5, color: ink);
    final inner = Stack(
      children: [
        SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            narrow ? 20 : 48.0,
            narrow ? topPad + 44 : 56.0,
            narrow ? 20 : 48.0,
            narrow ? bottomPad + 24 : 40.0,
          ),
          child: DefaultTextStyle(
            style: text,
            child: narrow
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _artSection(text, screen, true),
                      const SizedBox(height: 12),
                      _nameAndBlurb(text, padRightForClose: false),
                      _recordingsSection(text),
                      _referenceAudioSection(text),
                      _detailsAndCharts(text),
                      _creditFooter(),
                    ],
                  )
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1080),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 105,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    _artSection(text, screen, false),
                                    _recordingsSection(text),
                                    _referenceAudioSection(text),
                                    const SizedBox(height: 14),
                                    _rangeMapSection(),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 36),
                              Expanded(
                                flex: 100,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    _nameAndBlurb(text, padRightForClose: false),
                                    _detailsAndCharts(text, includeMap: false),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          _creditFooter(),
                        ],
                      ),
                    ),
                  ),
          ),
        ),
        if (widget.onIgnoreSpecies != null || widget.onDeleteSpeciesFromSession != null)
          Positioned(
            top: narrow ? topPad : 14,
            left: narrow ? 6 : 16,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.onDeleteSpeciesFromSession != null)
                  IconButton(
                    tooltip: 'Remove ${widget.source.common} from this session',
                    icon: const Icon(Symbols.delete, weight: 400),
                    iconSize: 19,
                    color: ink,
                    onPressed: () => unawaited(_confirmDeleteSpeciesFromSession()),
                  ),
                if (widget.onIgnoreSpecies != null)
                  IconButton(
                    tooltip: 'Ignore ${widget.source.common}',
                    icon: const Icon(Symbols.block, weight: 400),
                    iconSize: 19,
                    color: ink,
                    onPressed: () => unawaited(_confirmIgnoreSpecies()),
                  ),
              ],
            ),
          ),
        Positioned(
          top: narrow ? topPad : 14,
          right: narrow ? 6 : 16,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (kEnableAskLaura && widget.onAskLaura != null)
                IconButton(
                  tooltip: 'Ask Laura about ${widget.source.common}',
                  icon: const Icon(Symbols.record_voice_over, weight: 400),
                  iconSize: 20,
                  color: ink,
                  onPressed: () {
                    hapticTap();
                    widget.onAskLaura!();
                  },
                ),
              IconButton(
                tooltip: 'Close',
                icon: const Icon(Symbols.close),
                color: ink,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ),
      ],
    );
    return Dialog.fullscreen(
      backgroundColor: paper,
      child: inner,
    );
  }

  Future<Size?> _readImageSize(File file) async {
    ui.ImmutableBuffer? buf;
    ui.ImageDescriptor? desc;
    try {
      buf = await ui.ImmutableBuffer.fromFilePath(file.path);
      desc = await ui.ImageDescriptor.encoded(buf);
      return Size(desc.width.toDouble(), desc.height.toDouble());
    } catch (_) {
      return null;
    } finally {
      desc?.dispose();
      buf?.dispose();
    }
  }

  Widget _buildFullImageSonograph(String common, PlateArt art) {
    Widget bandFor(
      File? file,
      String? url, {
      File? audioFile,
      String? audioUrl,
      (double, double)? audioClip,
      Future<({File? file, String? url})?> Function()? loadAudio,
    }) {
      if (file == null && (url == null || url.isEmpty)) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 14),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: SpectrogramBand(
            file: file,
            url: url,
            audioFile: audioFile,
            audioUrl: audioUrl,
            audioClip: audioClip,
            loadAudio: loadAudio,
            speciesName: common,
            sciName: widget.source.sci,
            art: art,
            height: 84,
            padding: EdgeInsets.zero,
            darkBackground: _sonographPalette.isDark,
            palette: _sonographPalette,
            showPlayButton: true,
            canPlay: _canPlayAudio,
          ),
        ),
      );
    }

    Widget latestRecFallback() => FutureBuilder<List<CardRecording>>(
          future: _recs,
          builder: (_, recSnap) {
            final recs = [
              for (final r in recSnap.data ?? const <CardRecording>[])
                if (!_deletedKeys.contains(r.key)) r,
            ];
            if (recs.isEmpty) return const SizedBox.shrink();
            final newest = recs.first;
            return bandFor(
              newest.spectrogramFile,
              newest.spectrogramUrl,
              audioFile: newest.file,
              audioUrl: newest.url,
              audioClip: newest.clip,
            );
          },
        );

    if (_refSonogram != null) {
      return FutureBuilder<File?>(
        future: _refSonogram,
        builder: (_, sonoSnap) {
          final refFile = sonoSnap.data;
          if (refFile != null) {
            return bandFor(
              refFile,
              null,
              loadAudio: widget.referenceAudio == null
                  ? null
                  : () => widget.referenceAudio!.primaryAudioFor(widget.source.sci, curation: widget.curation),
            );
          }
          return latestRecFallback();
        },
      );
    }
    return latestRecFallback();
  }

  void _openFullImage(PlateArt art) {
    final pad = MediaQuery.paddingOf(context);
    final topPad = pad.top > 24 ? math.max(16.0, pad.top - 16.0) : math.max(8.0, pad.top);
    final common = widget.curation?.commonName(widget.source.sci, widget.source.common) ?? widget.source.common;
    final sizeFuture = _readImageSize(art.file);
    showDialog<void>(
      context: context,
      useSafeArea: false,
      barrierColor: const Color(0x8C2A241C),
      builder: (c) => Dialog.fullscreen(
        backgroundColor: paper,
        child: Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  math.max(16.0, pad.left + 16.0),
                  topPad + 44,
                  math.max(16.0, pad.right + 16.0),
                  math.max(20.0, pad.bottom + 14.0),
                ),
                child: Column(
                  children: [
                    Expanded(
                      child: LayoutBuilder(
                        builder: (_, box) => FutureBuilder<Size?>(
                          future: sizeFuture,
                          builder: (_, sizeSnap) {
                            final nat = sizeSnap.data;
                            final maxW = nat != null && nat.width > 0
                                ? math.min(box.maxWidth, nat.width * 1.3)
                                : box.maxWidth;
                            final maxH = nat != null && nat.height > 0
                                ? math.min(box.maxHeight, nat.height * 1.3)
                                : box.maxHeight;
                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => Navigator.of(c).pop(),
                              child: InteractiveViewer(
                                minScale: 1,
                                maxScale: 4,
                                child: Center(
                                  child: SizedBox(
                                    width: maxW,
                                    height: maxH,
                                    child: PlateImage(
                                      art: art,
                                      width: 0,
                                      animate: widget.animatePlate,
                                      playImmediately: true,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      common,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontFamily: serif, fontSize: 22, height: 1.2, color: ink),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      widget.source.sci,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: serif,
                        fontStyle: FontStyle.italic,
                        fontSize: 15.5,
                        color: ink,
                      ),
                    ),
                    _buildFullImageSonograph(common, art),
                  ],
                ),
              ),
            ),
            Positioned(
              top: topPad,
              right: 8,
              child: IconButton(
                tooltip: 'Close',
                icon: const Icon(Symbols.close),
                color: ink,
                onPressed: () => Navigator.of(c).pop(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The plate artwork (tap to view full screen) + subtle curation bar to
  /// mark images Correct / Wrong or edit species data.
  Widget _artSection(TextStyle text, Size screen, bool narrow) {
    final art = _art;
    final cur = widget.curation;
    final verified = art != null && (cur?.isImageVerified(widget.source.sci, art.from.url) ?? false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (art == null)
          Text(
            'No plate has been found for this species.',
            style: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: text.fontSize! * .85, color: ink),
          )
        else
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () => _openFullImage(art),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: screen.height * (narrow ? .42 : .52)),
                child: PlateImage(
                  art: art,
                  width: math.min(500, screen.width * .9),
                  animate: widget.animatePlate,
                  playImmediately: true,
                ),
              ),
            ),
          ),
        if (kDevTools && cur != null) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            alignment: WrapAlignment.center,
            children: [
              if (art != null) ...[
                _curatePill(
                  icon: Symbols.thumb_up,
                  label: verified ? 'Image verified' : 'Correct image',
                  active: verified,
                  onTap: _verifyCurrentImage,
                ),
                _curatePill(
                  icon: Symbols.thumb_down,
                  label: _rejecting ? 'Replacing…' : 'Wrong image',
                  danger: true,
                  onTap: _rejecting ? null : _rejectCurrentImage,
                ),
              ],
              _curatePill(
                icon: Symbols.edit,
                label: 'Edit data',
                onTap: _openEditor,
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _curatePill({
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    bool active = false,
    bool danger = false,
  }) {
    final bg = active ? ink : paperDeep.withValues(alpha: 0.52);
    final fg = active ? paper : (danger ? madder : ink);
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(11),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        hoverColor: active ? null : ink.withValues(alpha: 0.08),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, fill: active ? 1.0 : 0.0, size: 14, color: fg),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(fontFamily: caps, fontSize: 11, letterSpacing: 0.35, color: fg),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Up to 2 public reference recordings (Song & Call from Xeno-canto / iNaturalist),
  /// with optional Correct / Wrong curation flags.
  Widget _referenceAudioSection(TextStyle text) {
    final fut = _refClips;
    if (fut == null) return const SizedBox.shrink();
    final cur = widget.curation;
    final size = text.fontSize! * .92;
    return FutureBuilder<List<ReferenceClip>>(
      future: fut,
      builder: (context, snap) {
        final clips = snap.data ?? const <ReferenceClip>[];
        if (clips.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 14),
            _collapsibleHeader(
              'Reference calls',
              text,
              open: _showRefCalls,
              badge: '${clips.length}',
              onToggle: () => setState(() => _showRefCalls = !_showRefCalls),
            ),
            if (_showRefCalls) ...[
              if (_refSonogram != null)
                FutureBuilder<List<CardRecording>>(
                  future: _recs,
                  builder: (context, recSnap) {
                    final hasVisibleRecs = (recSnap.data ?? const <CardRecording>[])
                        .any((r) => !_deletedKeys.contains(r.key));
                    if (hasVisibleRecs) return const SizedBox.shrink();
                    return FutureBuilder<File?>(
                      future: _refSonogram,
                      builder: (context, sonoSnap) {
                        final refFile = sonoSnap.data;
                        if (refFile == null) return const SizedBox.shrink();
                        return SpectrogramBand(
                          file: refFile,
                          loadAudio: widget.referenceAudio == null
                              ? null
                              : () => widget.referenceAudio!
                                  .primaryAudioFor(widget.source.sci, curation: widget.curation),
                          speciesName:
                              widget.curation?.commonName(widget.source.sci, widget.source.common) ?? widget.source.common,
                          sciName: widget.source.sci,
                          art: _art,
                          height: 112,
                          darkBackground: _sonographPalette.isDark,
                          palette: _sonographPalette,
                          showPlayButton: true,
                          canPlay: _canPlayAudio,
                          onToggleInvert: () => setState(() => _sonographPalette = _sonographPalette.next),
                        );
                      },
                    );
                  },
                ),
              const DecoratedBox(decoration: BoxDecoration(border: Border(top: BorderSide(color: rule)))),
              for (final clip in clips)
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: rule))),
                  child: Row(
                    children: [
                      Semantics(
                        label: '${_playing == 'ref:${clip.url}' ? 'Stop' : 'Play'} reference call ${clip.label}',
                        button: true,
                        excludeSemantics: true,
                        onTap: () => _playRef(clip),
                        child: Tooltip(
                          message: _playing == 'ref:${clip.url}' ? 'Stop' : 'Play',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: () => _playRef(clip),
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Icon(
                                _playing == 'ref:${clip.url}' ? Symbols.stop : Symbols.play_arrow,
                                fill: 1.0,
                                size: 20,
                                color: ink,
                              ),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: size * .5),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${clip.label} · ${clip.source}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: size, color: ink),
                            ),
                            if (clip.recordist.isNotEmpty || clip.location.isNotEmpty)
                              Text(
                                [if (clip.recordist.isNotEmpty) clip.recordist, if (clip.location.isNotEmpty) clip.location]
                                    .join(' — '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: size * .84, fontStyle: FontStyle.italic, color: ink),
                              ),
                          ],
                        ),
                      ),
                      if (clip.pageUrl != null)
                        IconButton(
                          constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                          padding: EdgeInsets.zero,
                          iconSize: 15,
                          tooltip: 'Open on ${clip.source}',
                          icon: const Icon(Symbols.open_in_new, color: ink),
                          onPressed: () => _open(clip.pageUrl!),
                        ),
                      if (kDevTools && cur != null) ...[
                        IconButton(
                          constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                          padding: EdgeInsets.zero,
                          iconSize: 15,
                          tooltip: 'Mark recording correct',
                          icon: Icon(
                            Symbols.thumb_up,
                            fill: cur.audioVerdict(widget.source.sci, clip.url) == CurationVerdict.correct ? 1.0 : 0.0,
                            color: cur.audioVerdict(widget.source.sci, clip.url) == CurationVerdict.correct ? madder : ink,
                          ),
                          onPressed: () {
                            hapticTap();
                            final isOn = cur.audioVerdict(widget.source.sci, clip.url) == CurationVerdict.correct;
                            cur.setAudioVerdict(widget.source.sci, clip.url, isOn ? null : CurationVerdict.correct);
                            setState(() {});
                          },
                        ),
                        IconButton(
                          constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                          padding: EdgeInsets.zero,
                          iconSize: 15,
                          tooltip: 'Wrong recording (hide & replace)',
                          icon: const Icon(Symbols.thumb_down, color: ink),
                          onPressed: () {
                            hapticTap();
                            if (_playing == 'ref:${clip.url}') _player?.stop();
                            cur.setAudioVerdict(widget.source.sci, clip.url, CurationVerdict.wrong);
                            setState(() {
                              if (_playing == 'ref:${clip.url}') _playing = null;
                              _reloadRefClips();
                            });
                          },
                        ),
                      ],
                    ],
                  ),
                ),
            ],
            const SizedBox(height: 12),
          ],
        );
      },
    );
  }

  /// Subtle legal attribution at the bottom of the pop-up.
  Widget _creditFooter() {
    final art = _art;
    if (art == null) return const SizedBox.shrink();
    final rawText = art.credit.replaceFirst(RegExp(r'^After\s+', caseSensitive: false), '').trim();
    final creditText = PlateLibrary.titleCaseCredit(rawText);
    if (creditText.isEmpty) return const SizedBox.shrink();
    final style = TextStyle(fontFamily: serif, fontSize: 11.5, height: 1.35, color: ink.withValues(alpha: 0.85));
    final pageUrl = art.from.page;

    final List<InlineSpan> spans;
    if (creditText.contains('→') && pageUrl != null && pageUrl.isNotEmpty) {
      final parts = creditText.split('→').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      if (parts.length >= 2) {
        final leading = '${parts.sublist(0, parts.length - 1).join(' → ')} → ';
        final lastCrumb = parts.last;
        spans = [
          TextSpan(text: leading),
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: _Link(lastCrumb, onTap: () => _open(pageUrl), size: 11.5, italic: false),
          ),
        ];
      } else {
        spans = [
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: _Link(creditText, onTap: () => _open(pageUrl), size: 11.5, italic: false),
          ),
        ];
      }
    } else if (pageUrl != null && pageUrl.isNotEmpty) {
      if (creditText.length <= 48 && !creditText.contains('Cut-Out From The Fugleramme')) {
        spans = [
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: _Link(creditText, onTap: () => _open(pageUrl), size: 11.5, italic: false),
          ),
        ];
      } else {
        spans = [
          TextSpan(text: '$creditText '),
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: _Link('Source', onTap: () => _open(pageUrl), size: 11.5, italic: false),
          ),
        ];
      }
    } else {
      spans = [TextSpan(text: creditText)];
    }

    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Container(
        padding: const EdgeInsets.only(top: 8),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: rule))),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1.5),
              child: Icon(Icons.palette_outlined, size: 14.5, color: ink.withValues(alpha: 0.85)),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text.rich(TextSpan(children: spans), style: style),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteRecording(CardRecording r, List<CardRecording> visibleRecs) async {
    final det = r.detection;
    final onDelete = widget.onDeleteDetection;
    if (det == null || onDelete == null) return;
    hapticTap();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: paper,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: rule),
          borderRadius: BorderRadius.circular(6),
        ),
        title: const Text('Delete detection?', style: TextStyle(fontFamily: serif, color: ink)),
        content: Text(
          'Remove this ${r.source == 'manual' ? 'sighting' : 'detection'} from ${dayLabel(r.at)} at ${_two(r.at.hour)}:${_two(r.at.minute)}?',
          style: TextStyle(fontFamily: serif, color: ink.withValues(alpha: 0.85)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel', style: TextStyle(fontFamily: serif, color: ink)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete', style: TextStyle(fontFamily: serif, color: ink)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (_playing == r.key) {
      await _player?.stop();
      if (!mounted) return;
      setState(() => _playing = null);
    }
    try {
      await onDelete(det);
    } catch (e) {
      debugPrint('delete detection: $e');
      if (mounted) {
        final messenger = ScaffoldMessenger.maybeOf(context);
        messenger?.hideCurrentSnackBar();
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Could not delete recording.'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    final generated = _generatedDetSonograms.remove(r.key);
    _deleteTempFile(generated);
    setState(() {
      _deletedKeys.add(r.key);
      if (_previewDetection?.key == r.key) {
        _previewDetection = null;
      }
      final src = _activeSource;
      _recs = src.recordings();
      _hours = src.hours();
      _trend = src.trend();
    });
    final src = _activeSource;
    final isEmptyNow = src is LocalCard
        ? src.facts.heard.isEmpty
        : visibleRecs.every((x) => _deletedKeys.contains(x.key));
    if (isEmptyNow) {
      unawaited(Navigator.of(context).maybePop());
    }
  }

  Future<void> _toggleReview(Detection det, String targetStatus) async {
    final onReview = widget.onReviewDetection;
    if (onReview == null) return;
    hapticTap();
    final next = det.reviewStatus == targetStatus ? 'unreviewed' : targetStatus;
    await onReview(det, next);
    if (mounted) setState(() {});
  }

  static List<int> _renderDetBmp(Float32List samples) => spectrogramBmp(samples, 48000);

  Future<void> _showPreviewDetection(CardRecording d) async {
    if (!mounted) return;
    if (_previewDetection?.key != d.key) {
      setState(() => _previewDetection = d);
    }
    final specExists = d.spectrogramFile != null && d.spectrogramFile!.existsSync();
    final hasFileOrUrl = specExists || (d.spectrogramUrl != null && d.spectrogramUrl!.isNotEmpty);
    if (hasFileOrUrl || _generatedDetSonograms.containsKey(d.key) || _generatingDetSonograms.contains(d.key)) {
      return;
    }
    final audioFile = d.file;
    if (audioFile == null || !audioFile.existsSync() || !PlateShare.supported) return;
    setState(() => _generatingDetSonograms.add(d.key));
    try {
      final pcm = await PlateShare.decodePcm(audioFile.path, sampleRate: 48000);
      if (!mounted || pcm == null || pcm.lengthInBytes < 4096) return;
      final samples = ReferenceAudio.extractPeakWindowFromPcm16(pcm);
      if (samples.isEmpty) return;
      final bmp = await compute(_renderDetBmp, samples);
      if (!mounted || bmp.isEmpty) return;
      final name = d.key.hashCode.toUnsigned(32).toRadixString(16);
      final out = File('${Directory.systemTemp.path}/birdcard_det_$name.bmp');
      await out.writeAsBytes(bmp, flush: true);
      if (mounted && !_deletedKeys.contains(d.key)) {
        setState(() => _generatedDetSonograms[d.key] = out);
      } else {
        _deleteTempFile(out);
      }
    } catch (_) {} finally {
      _generatingDetSonograms.remove(d.key);
      if (mounted) setState(() {});
    }
  }

  Future<void> _togglePreviewDetection(CardRecording d) async {
    hapticTap();
    if (_previewDetection?.key == d.key) {
      setState(() => _previewDetection = null);
      return;
    }
    await _showPreviewDetection(d);
  }

  void _openRealDetectionSonograph(CardRecording d, String commonName) {
    hapticTap();
    final specFile = (d.spectrogramFile != null && d.spectrogramFile!.existsSync())
        ? d.spectrogramFile
        : _generatedDetSonograms[d.key];
    if (widget.onOpenDetectionSonograph != null) {
      final resolved = specFile != null && specFile != d.spectrogramFile
          ? CardRecording(
              key: d.key,
              at: d.at,
              confidence: d.confidence,
              weather: d.weather,
              file: d.file,
              url: d.url,
              clip: d.clip,
              spectrogramFile: specFile,
              spectrogramUrl: d.spectrogramUrl,
              detection: d.detection,
              source: d.source,
              evidence: d.evidence,
              note: d.note,
            )
          : d;
      widget.onOpenDetectionSonograph!(resolved, _sonographPalette);
      return;
    }
    unawaited(showFullScreenSpectrogram(
      context,
      file: specFile,
      url: d.spectrogramUrl,
      audioFile: d.file,
      audioUrl: d.url,
      audioClip: d.clip,
      speciesName: commonName,
      sciName: widget.source.sci,
      art: _art,
      darkBackground: _sonographPalette.isDark,
      palette: _sonographPalette,
      canPlay: _canPlayAudio,
    ));
  }

  /// The latest recordings and spectrogram.
  Widget _recordingsSection(TextStyle text) => FutureBuilder<List<CardRecording>>(
        future: _recs,
        builder: (context, snap) {
          final allRecs = snap.data ?? const <CardRecording>[];
          final recs = [for (final r in allRecs) if (!_deletedKeys.contains(r.key)) r];
          if (recs.isEmpty) return const SizedBox();
          final newest = recs.first;
          final commonName =
              widget.curation?.commonName(widget.source.sci, widget.source.common) ?? widget.source.common;
          final preview = _previewDetection;
          final previewFile = preview == null
              ? null
              : ((preview.spectrogramFile != null && preview.spectrogramFile!.existsSync())
                  ? preview.spectrogramFile
                  : _generatedDetSonograms[preview.key]);
          final previewGenerating = preview != null &&
              previewFile == null &&
              (preview.spectrogramUrl == null || preview.spectrogramUrl!.isEmpty) &&
              _generatingDetSonograms.contains(preview.key);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 19.2),
              _collapsibleHeader(
                'Latest',
                text,
                open: _showLatest,
                badge: '${recs.length}',
                onToggle: () => setState(() => _showLatest = !_showLatest),
              ),
              if (_showLatest) ...[
                if (preview != null)
                  if (previewGenerating)
                    Container(
                      height: 112,
                      margin: const EdgeInsets.only(bottom: 4.8),
                      decoration: BoxDecoration(
                        color: _sonographPalette.background,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      alignment: Alignment.center,
                      child: SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 1.8, color: _sonographPalette.accentColor),
                      ),
                    )
                  else
                    SpectrogramBand(
                      file: previewFile,
                      url: preview.spectrogramUrl,
                      audioFile: preview.file,
                      audioUrl: preview.url,
                      audioClip: preview.clip,
                      speciesName: commonName,
                      sciName: widget.source.sci,
                      art: _art,
                      height: 112,
                      darkBackground: _sonographPalette.isDark,
                      palette: _sonographPalette,
                      showPlayButton: true,
                      onToggleInvert: () => setState(() => _sonographPalette = _sonographPalette.next),
                      onTap: () => _openRealDetectionSonograph(preview, commonName),
                    )
                else if (_refSonogram != null)
                  FutureBuilder<File?>(
                    future: _refSonogram,
                    builder: (context, sonoSnap) {
                      final refFile = sonoSnap.data;
                      if (refFile != null) {
                        return SpectrogramBand(
                          file: refFile,
                          loadAudio: widget.referenceAudio == null
                              ? null
                              : () => widget.referenceAudio!
                                  .primaryAudioFor(widget.source.sci, curation: widget.curation),
                          speciesName: commonName,
                          sciName: widget.source.sci,
                          art: _art,
                          height: 112,
                          darkBackground: _sonographPalette.isDark,
                          palette: _sonographPalette,
                          showPlayButton: true,
                          canPlay: _canPlayAudio,
                          onToggleInvert: () => setState(() => _sonographPalette = _sonographPalette.next),
                        );
                      }
                      if (newest.spectrogramFile != null || newest.spectrogramUrl != null) {
                        return SpectrogramBand(
                          file: newest.spectrogramFile,
                          url: newest.spectrogramUrl,
                          audioFile: newest.file,
                          audioUrl: newest.url,
                          audioClip: newest.clip,
                          speciesName: commonName,
                          sciName: widget.source.sci,
                          art: _art,
                          height: 112,
                          darkBackground: _sonographPalette.isDark,
                          palette: _sonographPalette,
                          showPlayButton: true,
                          canPlay: _canPlayAudio,
                          onToggleInvert: () => setState(() => _sonographPalette = _sonographPalette.next),
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  )
                else if (newest.spectrogramFile != null || newest.spectrogramUrl != null)
                  SpectrogramBand(
                    file: newest.spectrogramFile,
                    url: newest.spectrogramUrl,
                    audioFile: newest.file,
                    audioUrl: newest.url,
                    audioClip: newest.clip,
                    speciesName: commonName,
                    sciName: widget.source.sci,
                    art: _art,
                    height: 112,
                    darkBackground: _sonographPalette.isDark,
                    palette: _sonographPalette,
                    showPlayButton: true,
                    onToggleInvert: () => setState(() => _sonographPalette = _sonographPalette.next),
                  ),
                const DecoratedBox(decoration: BoxDecoration(border: Border(top: BorderSide(color: rule)))),
                for (final r in recs) _recording(r, text, recs),
              ],
              const SizedBox(height: 17.6),
            ],
          );
        },
      );

  static String _evidenceLabel(String? evidence) => switch (evidence) {
        'heard' => 'Heard',
        'seen' => 'Seen',
        'heard_and_seen' => 'Heard & seen',
        _ => 'Manual',
      };

  Widget _recording(CardRecording d, TextStyle text, List<CardRecording> visibleRecs) {
    final size = text.fontSize! * .95;
    final canDelete = widget.onDeleteDetection != null && d.detection != null;
    final canReview = widget.onReviewDetection != null && d.detection != null;
    final hasSonograph =
        d.spectrogramFile != null || (d.spectrogramUrl != null && d.spectrogramUrl!.isNotEmpty);
    final canInspectSonograph = hasSonograph || d.playable;
    final isPreviewing = _previewDetection?.key == d.key;
    final det = d.detection;
    final commonName = widget.curation?.commonName(widget.source.sci, widget.source.common) ?? widget.source.common;
    final hasNote = d.note != null && d.note!.trim().isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 4.8),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: rule))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (d.playable) ...[
                Semantics(
                  label: '${_playing == d.key ? 'Stop' : 'Play'} the recording from ${dayLabel(d.at)} at ${_two(d.at.hour)}:${_two(d.at.minute)}',
                  button: true,
                  excludeSemantics: true,
                  onTap: () {
                    hapticTap();
                    _play(d);
                  },
                  child: Tooltip(
                    message: _playing == d.key ? 'Stop' : 'Play',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        hapticTap();
                        _play(d);
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          _playing == d.key ? Symbols.stop : Symbols.play_arrow,
                          fill: 1.0,
                          size: 20,
                          color: ink,
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: size * .5),
              ],
              Text('${dayLabel(d.at)}, ${_two(d.at.hour)}:${_two(d.at.minute)}', style: TextStyle(fontSize: size)),
              SizedBox(width: size * .8),
              if (d.source == 'manual')
                Text(
                  _evidenceLabel(d.evidence),
                  style: TextStyle(fontSize: size, fontStyle: FontStyle.italic, color: ink),
                )
              else
                Text(inHundred(d.confidence), style: TextStyle(fontSize: size)),
              if (d.weather != null)
                Expanded(
                  child: Text(d.weather!,
                      textAlign: TextAlign.right,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: size, fontStyle: FontStyle.italic, color: ink)),
                )
              else if (canInspectSonograph || canDelete || canReview)
                const Spacer(),
              if (canInspectSonograph) ...[
                SizedBox(width: size * .4),
                Tooltip(
                  message: isPreviewing ? 'Return to default call sonograph' : 'Preview detection sonograph',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => unawaited(_togglePreviewDetection(d)),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Symbols.visibility,
                        fill: isPreviewing ? 1.0 : 0.0,
                        size: 16,
                        color: isPreviewing ? ink : sepia.withValues(alpha: 0.72),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: size * .35),
                Tooltip(
                  message: 'Open detection in full-screen sonograph',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => _openRealDetectionSonograph(d, commonName),
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(Symbols.graphic_eq, size: 16, color: ink),
                    ),
                  ),
                ),
              ],
              if (canReview && det != null) ...[
                SizedBox(width: size * .4),
                Tooltip(
                  message: det.reviewStatus == 'correct' ? 'Verified (tap to clear)' : 'Verify ID',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => unawaited(_toggleReview(det, 'correct')),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Symbols.check_circle,
                        fill: det.reviewStatus == 'correct' ? 1.0 : 0.0,
                        size: 16,
                        color: det.reviewStatus == 'correct' ? ink : sepia.withValues(alpha: 0.65),
                      ),
                    ),
                  ),
                ),
                Tooltip(
                  message: det.reviewStatus == 'wrong' ? 'Flagged wrong (tap to clear)' : 'Mark wrong ID',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => unawaited(_toggleReview(det, 'wrong')),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Symbols.cancel,
                        fill: det.reviewStatus == 'wrong' ? 1.0 : 0.0,
                        size: 16,
                        color: det.reviewStatus == 'wrong' ? madder : sepia.withValues(alpha: 0.65),
                      ),
                    ),
                  ),
                ),
              ],
              if (canDelete) ...[
                SizedBox(width: size * .5),
                Tooltip(
                  message: 'Delete detection',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => unawaited(_deleteRecording(d, visibleRecs)),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(Symbols.delete, weight: 400, size: 16, color: madder.withValues(alpha: 0.78)),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (hasNote)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                d.note!.trim(),
                style: TextStyle(fontSize: size * .9, fontStyle: FontStyle.italic, color: ink),
              ),
            ),
        ],
      ),
    );
  }

  /// Names, clickable bird tags, and Wikipedia/curated blurb.
  Widget _nameAndBlurb(TextStyle text, {required bool padRightForClose}) {
    final f = widget.source, size = text.fontSize!;
    final cur = widget.curation;
    final listenables = <Listenable>[
      if (widget.traits != null) widget.traits!,
      if (widget.geo != null) widget.geo!,
      if (cur != null) cur,
    ];
    Widget tagRow() {
      final baseTags = tagsForSpecies(
        sci: f.sci,
        common: cur?.commonName(f.sci, f.common) ?? f.common,
        trait: widget.traits?.of(f.sci),
        likelihoodToday: widget.geo?.likelihoodToday(f.sci),
        heardByMe: widget.heardByMe,
        starred: _starred,
      );
      final entry = cur?.of(f.sci);
      final tagIds = {
        for (final t in baseTags)
          if (!(entry?.removedTags.contains(t.id) ?? false)) t.id,
        ...?entry?.addedTags,
      };
      const contextOrder = ['nocturnal', 'likely', 'heard', 'bocc_red', 'bocc_amber', 'starred'];
      final tags = <BirdTag>[
        for (final t in allBirdTags)
          if (!t.isContext && tagIds.contains(t.id)) t,
        for (final id in contextOrder)
          if (tagIds.contains(id) && birdTagById(id) != null) birdTagById(id)!,
      ];
      if (tags.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.only(top: size * .45),
        child: Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final tag in tags)
              Material(
                color: paperDeep.withValues(alpha: 0.52),
                borderRadius: BorderRadius.circular(12),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  hoverColor: ink.withValues(alpha: 0.08),
                  highlightColor: ink.withValues(alpha: 0.12),
                  onTap: widget.onSelectTag == null
                      ? null
                      : () {
                          hapticTap();
                          Navigator.of(context).pop();
                          widget.onSelectTag!(tag);
                        },
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: tag.id == 'starred' ? 8 : 9, vertical: 4),
                    child: tag.id == 'starred'
                        ? BirdTagIcon(
                            tag: tag,
                            size: 14,
                            color: ink,
                            fill: 1.0,
                          )
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              BirdTagIcon(
                                tag: tag,
                                size: tag.isContext ? 14 : 16,
                                color: ink,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                tag.label,
                                style: const TextStyle(
                                  fontFamily: caps,
                                  fontSize: 11.5,
                                  letterSpacing: 0.4,
                                  color: ink,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    Widget content() {
      final entry = cur?.of(f.sci);
      final displayCommon = cur?.commonName(f.sci, f.common) ?? f.common;
      final overallVerdict = cur?.fieldVerdict(f.sci, 'overall');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: size * .4),
          Padding(
            padding: EdgeInsets.only(
              right: padRightForClose ? (widget.onIgnoreSpecies != null ? 88 : 44) : 0,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Flexible(
                        child: _speakable(
                          key: 'name',
                          text: displayCommon,
                          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                          child: Text(displayCommon, style: TextStyle(fontSize: size * 2 * 16 / 18, height: 1.1)),
                        ),
                      ),
                      if (kDevTools && overallVerdict == CurationVerdict.correct) ...[
                        const SizedBox(width: 8),
                        const Tooltip(
                          message: 'Curated & verified',
                          child: Icon(Symbols.verified, fill: 1.0, size: 19, color: ink),
                        ),
                      ] else if (kDevTools && overallVerdict == CurationVerdict.wrong) ...[
                        const SizedBox(width: 8),
                        const Tooltip(
                          message: 'Flagged for data review',
                          child: Icon(Symbols.flag, fill: 1.0, size: 18, color: ink),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: size * .15),
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Flexible(
                child: _speakable(
                  key: 'sci',
                  text: f.sci,
                  padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                  child: Text(
                    f.sci,
                    style: TextStyle(fontStyle: FontStyle.italic, color: ink, fontSize: size * 1.15 * 16 / 18),
                  ),
                ),
              ),
              if (widget.onToggleStar != null) ...[
                const SizedBox(width: 4),
                Tooltip(
                  message: _starred ? 'Remove from favourites' : 'Add to favourites',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () {
                      hapticTap();
                      setState(() => _starred = !_starred);
                      widget.onToggleStar!();
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: Icon(
                        Symbols.star,
                        fill: _starred ? 1.0 : 0.0,
                        size: 16,
                        color: ink,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          tagRow(),
          _speechStatusStrip(size),
          SizedBox(height: size * .6),
          if (entry?.blurbOverride != null && entry!.blurbOverride!.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: size),
              child: _speakable(
                key: 'blurb',
                text: entry.blurbOverride!,
                expand: true,
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                child: Text(entry.blurbOverride!, style: const TextStyle(height: 1.4)),
              ),
            )
          else
            FutureBuilder<({String text, String url})?>(
              future: _blurb,
              builder: (context, snap) {
                final b = snap.data;
                if (b == null || b.text.isEmpty) return const SizedBox();
                return Padding(
                  padding: EdgeInsets.only(bottom: size),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _speakable(
                        key: 'blurb',
                        text: b.text,
                        expand: true,
                        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                        child: Text(b.text, style: const TextStyle(height: 1.4)),
                      ),
                      if (b.url.isNotEmpty)
                        Align(
                          alignment: Alignment.centerRight,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: _Link('~ Wikipedia', onTap: () => _open(b.url), size: size * .85, underline: false),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          if (entry?.notes != null && entry!.notes!.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: size * 0.8),
              child: _speakable(
                key: 'notes',
                text: 'Note: ${entry.notes!}',
                expand: true,
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                child: Text(
                  'Note: ${entry.notes!}',
                  style: TextStyle(fontSize: size * 0.9, fontStyle: FontStyle.italic, color: ink, height: 1.35),
                ),
              ),
            ),
        ],
      );
    }

    return listenables.isNotEmpty
        ? ListenableBuilder(listenable: Listenable.merge(listenables), builder: (_, __) => content())
        : content();
  }

  static IconData? _factIcon(String label) => switch (label.toLowerCase()) {
        'heard' || 'calls logged' => Symbols.graphic_eq,
        'raw hits' => Symbols.radar,
        'active minutes' => Symbols.timer,
        'hours heard' => Symbols.schedule,
        'visits' => Symbols.repeat,
        'first heard' => Symbols.history,
        'surest identification' => Symbols.verified,
        'usual confidence' => Symbols.analytics,
        'known at this station' => Symbols.calendar_month,
        'place' => Symbols.location_on,
        'status' => Symbols.info,
        _ => null,
      };

  static String _displayLocationLabel(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty ||
        trimmed.toLowerCase() == 'saved location' ||
        trimmed.toLowerCase() == 'gps') {
      return 'GPS';
    }
    return trimmed;
  }

  Widget _rangeMapSection() => RangeMapPreview(
        sci: widget.source.sci,
        common: widget.curation?.commonName(widget.source.sci, widget.source.common) ?? widget.source.common,
        userLocation: widget.geo?.location,
        onOpenNearby: kShowGbifBirdData ? widget.onOpenNearby : null,
        onOpenFullMap: kShowGbifBirdData ? widget.onOpenFullMap : null,
      );

  /// Particulars, seasonal likelihood, the two bar charts, and other plates.
  Widget _detailsAndCharts(TextStyle text, {bool includeMap = true}) {
    final f = _activeSource, size = text.fontSize!;
    final traits = widget.traits;
    final geo = widget.geo;
    Widget buildParticulars(List<(String, String)> extra, List<int>? hoursList) {
      final t = traits?.of(f.sci);
      final cur = widget.curation?.of(f.sci);
      final meanHour = hoursList == null ? null : circularMeanHour(hoursList);
      final todayScore = geo?.likelihoodToday(f.sci);
      final combinedSource = [...f.rows, ...extra];
      String? sourceFamily;
      String? sourceOrder;
      final sessionFacts = <_FactItem>[];
      for (final r in combinedSource) {
        final key = r.$1.toLowerCase();
        if (key == 'last heard') continue;
        if (key == 'family') {
          sourceFamily ??= r.$2;
          continue;
        }
        if (key == 'order') {
          sourceOrder ??= r.$2;
          continue;
        }
        sessionFacts.add((
          label: r.$1,
          value: r.$2,
          icon: _factIcon(r.$1),
          onTap: null,
        ));
      }
      final family = cur?.familyOverride ?? t?.family ?? sourceFamily;
      final order = t?.order ?? sourceOrder;
      final region = cur?.regionOverride ?? t?.region;
      final wingspan = cur?.wingspanCmOverride ?? t?.wingspanCm;
      final mass = cur?.massGramsOverride ?? t?.massGrams;
      final cons = conservationStatusOf(f.sci);
      final commonName = widget.curation?.commonName(f.sci, f.common) ?? f.common;
      void openConservationSearch() => unawaited(_openInAppBrowser(
            Uri.https('www.google.com', '/search', {
              'q': '$commonName (${f.sci}) conservation status',
            }),
          ));
      final rows = <_FactItem>[
        if (family != null && family.isNotEmpty)
          (label: 'Family', value: family, icon: Symbols.category, onTap: null),
        if (order != null && order.isNotEmpty)
          (label: 'Order', value: order, icon: Symbols.account_tree, onTap: null),
        if (region != null && region.isNotEmpty)
          (label: 'Native range', value: region, icon: Symbols.public, onTap: null),
        if (wingspan != null)
          (label: 'Wingspan', value: formatWingspan(wingspan), icon: Symbols.arrow_range, onTap: null),
        if (mass != null)
          (label: 'Weight', value: formatWeight(mass), icon: Symbols.scale, onTap: null),
        if (cons?.bocc != null)
          (
            label: 'Conservation status',
            value: '${cons!.bocc!.label}${cons.schedule1 ? ' · Schedule 1' : ''}',
            icon: Symbols.pulse_alert,
            onTap: openConservationSearch,
          )
        else if (cons?.schedule1 == true)
          (
            label: 'Conservation status',
            value: 'UK Schedule 1',
            icon: Symbols.pulse_alert,
            onTap: openConservationSearch,
          ),
        ...sessionFacts,
        if (meanHour != null)
          (label: 'Most active', value: formatActiveHour(meanHour), icon: Symbols.wb_twilight, onTap: null),
        if (todayScore != null)
          (
            label: 'Today',
            value: GeoAdvisor.formatLikelihood(todayScore),
            icon: Symbols.visibility,
            onTap: null,
          ),
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _collapsibleHeader(
            'Details',
            text,
            open: _showFacts,
            onToggle: () => setState(() => _showFacts = !_showFacts),
          ),
          if (_showFacts) _particulars(rows, text),
        ],
      );
    }

    final listenables = <Listenable>[
      if (traits != null) traits,
      if (geo != null) geo,
      if (widget.curation != null) widget.curation!,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FutureBuilder<List<(String, String)>>(
          future: _more,
          builder: (context, moreSnap) => FutureBuilder<({List<int> hours, String label})?>(
            future: _hours,
            builder: (context, hourSnap) {
              final extra = moreSnap.data ?? const <(String, String)>[];
              final hrs = hourSnap.data?.hours;
              if (listenables.isEmpty) return buildParticulars(extra, hrs);
              return ListenableBuilder(
                listenable: Listenable.merge(listenables),
                builder: (context, _) => buildParticulars(extra, hrs),
              );
            },
          ),
        ),
        SizedBox(height: size * 1.2),
        if (geo != null)
          ListenableBuilder(
            listenable: geo,
            builder: (context, _) {
              final monthly = geo.monthlyLikelihood(f.sci);
              if (monthly != null && monthly.any((v) => v > 0.005)) {
                final scaled = [for (final v in monthly) (v * 1000).round()];
                final nowMonth = DateTime.now().month - 1;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _small(
                      geo.locationLabel != null && _displayLocationLabel(geo.locationLabel) != 'GPS'
                          ? 'Likelihood through the year (${_displayLocationLabel(geo.locationLabel)})'
                          : 'Likelihood through the year',
                      text,
                    ),
                    _Bars(
                      values: scaled,
                      highlightIndex: nowMonth,
                      label: (i, _) {
                        final pct = (monthly[i] * 100).round();
                        return '${_months[i]}: ${GeoAdvisor.likelihoodLabel(monthly[i])} ($pct%)';
                      },
                    ),
                    _BarLabels(const ['Jan', 'Apr', 'Jul', 'Oct', 'Dec'], size),
                  ],
                );
              }
              if (!geo.installed) {
                return Padding(
                  padding: EdgeInsets.only(bottom: size * 0.9),
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          geo.downloading
                              ? 'Downloading location model… ${((geo.downloadProgress ?? 0) * 100).round()}%'
                              : 'Download the 7 MB location model for local likelihood & seasonal charts.',
                          style: TextStyle(fontSize: size * .85, fontStyle: FontStyle.italic, color: ink),
                        ),
                      ),
                      if (!geo.downloading) ...[
                        const SizedBox(width: 8),
                        _Link('Download', onTap: () => geo.installModel(), size: size * .85, color: ink),
                      ],
                    ],
                  ),
                );
              }
              return const SizedBox.shrink();
            },
          ),
        FutureBuilder<({List<int> hours, String label})?>(
          future: _hours,
          builder: (context, snap) {
            final h = snap.data;
            if (h == null) return const SizedBox();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _small(h.label, text),
                _Bars(values: h.hours, label: (i, n) => '$i:00, ${calls(n)}'),
                _BarLabels(const ['midnight', '6', 'noon', '18', '24'], size),
              ],
            );
          },
        ),
        FutureBuilder<List<({DateTime day, int count})>?>(
          future: _trend,
          builder: (context, snap) {
            final days = snap.data;
            if (days == null || days.isEmpty) return const SizedBox();
            final last = days.last.day, now = DateTime.now();
            final isToday = last.year == now.year && last.month == now.month && last.day == now.day;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _small('Calls each day, the last thirty days', text),
                _Bars(values: [for (final d in days) d.count], label: (i, n) => '${dayLabel(days[i].day)}, ${calls(n)}'),
                _BarLabels([dayLabel(days.first.day), isToday ? 'today' : dayLabel(last)], size),
              ],
            );
          },
        ),
        if (includeMap) _rangeMapSection(),
        const SizedBox(height: 14),
        _alternatives(text),
      ],
    );
  }

  /// Two-column ruled particulars grid, with optional icons on each label
  /// and `madder` emphasis on the primary count.
  Widget _particulars(List<_FactItem> rows, TextStyle text) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final size = text.fontSize!;
    Widget cell(_FactItem item) {
      final speech = widget.speech;
      final detailKey = 'detail:${item.label}';
      final spoken = formatDetailForSpeech(item.label, item.value);

      Widget buildContent({required bool active}) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (item.icon != null) ...[
                    Icon(item.icon, size: 14, color: ink),
                    const SizedBox(width: 5),
                  ],
                  Flexible(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontStyle: FontStyle.italic, color: ink, fontSize: size * .86),
                    ),
                  ),
                  if (active) ...[
                    const SizedBox(width: 5),
                    const Icon(Symbols.volume_up, size: 13, color: ink),
                  ],
                ],
              ),
              const SizedBox(height: 1.5),
              if (item.onTap != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: speech != null
                          ? Text(
                              item.value,
                              style: TextStyle(color: ink, fontSize: size * .96, height: 1.25),
                            )
                          : MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  hapticTap();
                                  item.onTap!();
                                },
                                child: Text(
                                  item.value,
                                  style: TextStyle(color: ink, fontSize: size * .96, height: 1.25),
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(width: 4),
                    Tooltip(
                      message: 'Search conservation status',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: () {
                          hapticTap();
                          item.onTap!();
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(Symbols.open_in_new, size: 12, color: ink.withValues(alpha: 0.7)),
                        ),
                      ),
                    ),
                  ],
                )
              else
                Text(
                  item.value,
                  style: TextStyle(color: ink, fontSize: size * .96, height: 1.25),
                ),
            ],
          );

      if (speech == null) return buildContent(active: false);

      return ListenableBuilder(
        listenable: speech,
        builder: (context, _) {
          final active = speech.activeKey == detailKey;
          return Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(4),
            child: InkWell(
              borderRadius: BorderRadius.circular(4),
              hoverColor: ink.withValues(alpha: 0.06),
              highlightColor: ink.withValues(alpha: 0.10),
              onTap: () => unawaited(_speakSection(detailKey, spoken)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                child: buildContent(active: active),
              ),
            ),
          );
        },
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: rule), bottom: BorderSide(color: rule)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < rows.length; i += 2) ...[
            if (i > 0) const SizedBox(height: 9),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: cell(rows[i])),
                const SizedBox(width: 16),
                Expanded(
                  child: i + 1 < rows.length ? cell(rows[i + 1]) : const SizedBox.shrink(),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _alternatives(TextStyle text) => FutureBuilder<List<PlateCandidate>>(
        future: _others,
        builder: (context, snap) {
          final all = snap.data ?? const <PlateCandidate>[];
          final art = _art;
          // as the page: shown when there is a choice to make
          if (all.length < 2 && !(all.length == 1 && (art == null || art.from.url != all.first.url))) {
            return const SizedBox();
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _collapsibleHeader(
                'Other plates',
                text,
                open: _showOtherPlates,
                badge: '${all.length}',
                onToggle: () => setState(() => _showOtherPlates = !_showOtherPlates),
              ),
              if (_showOtherPlates)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in all)
                      _Alt(
                        lib: widget.lib,
                        style: widget.style,
                        candidate: c,
                        on: art?.from.url == c.url,
                        busy: _choosing == c.url,
                        onTap: _choosing == null && art?.from.url != c.url ? () => _choose(c) : null,
                      ),
                  ],
                ),
            ],
          );
        },
      );

  Widget _collapsibleHeader(
    String title,
    TextStyle text, {
    required bool open,
    required VoidCallback onToggle,
    String? badge,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 4.8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () {
            hapticTap();
            onToggle();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: text.fontSize! * .92,
                      color: ink,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),
                if (badge != null) ...[
                  Text(
                    '($badge)',
                    style: TextStyle(
                      fontSize: text.fontSize! * .92,
                      color: ink,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Icon(
                  open ? Symbols.expand_less : Symbols.expand_more,
                  size: 18,
                  color: ink,
                ),
              ],
            ),
          ),
        ),
      );

  Widget _small(String s, TextStyle text) => Padding(
        padding: const EdgeInsets.only(bottom: 6.4),
        child: Text(s,
            style: TextStyle(fontSize: text.fontSize! * .92, color: ink, fontStyle: FontStyle.italic)),
      );
}

typedef _FactItem = ({String label, String value, IconData? icon, VoidCallback? onTap});

/// An underlined word that does something: Close, Play, View the source.
class _Link extends StatelessWidget {
  const _Link(this.text,
      {required this.onTap, required this.size, this.color = ink, this.italic = true, this.underline = true});

  final String text;
  final VoidCallback onTap;
  final double size;
  final Color color;
  final bool italic;
  final bool underline;

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Semantics(
          button: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Text(text,
                style: TextStyle(
                  fontFamily: serif,
                  fontSize: size,
                  fontStyle: italic ? FontStyle.italic : FontStyle.normal,
                  color: color,
                  decoration: underline ? TextDecoration.underline : null,
                  decorationColor: color,
                )),
          ),
        ),
      );
}

/// The page's .bars: hatched columns with a rule on top, on a sepia base.
class _Bars extends StatelessWidget {
  const _Bars({required this.values, required this.label, this.highlightIndex});

  final List<int> values;
  final String Function(int i, int n) label;
  final int? highlightIndex;

  @override
  Widget build(BuildContext context) {
    final top = math.max(1, values.fold<int>(0, (a, b) => a > b ? a : b));
    return Container(
      height: 67.2,
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: sepia))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < values.length; i++) ...[
            if (i > 0) const SizedBox(width: 2),
            Expanded(
              child: Tooltip(
                message: label(i, values[i]),
                child: FractionallySizedBox(
                  heightFactor: values[i] / top,
                  alignment: Alignment.bottomCenter,
                  child: values[i] == 0
                      ? const SizedBox(width: double.infinity)
                      : CustomPaint(painter: _Hatch(color: i == highlightIndex ? madder : sepia)),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// repeating-linear-gradient(135deg, sepia 0 1px, transparent 1px 3px),
/// with a border on top.
class _Hatch extends CustomPainter {
  const _Hatch({this.color = sepia});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    // lines of slope +1 every 3px across, as 135deg stripes run
    for (var x = -size.height; x < size.width; x += 3 * math.sqrt2) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), p);
    }
    canvas.restore();
    canvas.drawLine(Offset.zero, Offset(size.width, 0), p);
  }

  @override
  bool shouldRepaint(_Hatch old) => old.color != color;
}

class _BarLabels extends StatelessWidget {
  const _BarLabels(this.labels, this.size);

  final List<String> labels;
  final double size;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(top: 2, bottom: size * 1.1),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final l in labels) Text(l, style: TextStyle(fontSize: size * .8, color: ink)),
          ],
        ),
      );
}

/// One of the other plates: 4.4 by 5.6rem on the deeper paper, ringed in
/// madder when it is the one in use.
class _Alt extends StatefulWidget {
  const _Alt({
    required this.lib,
    required this.style,
    required this.candidate,
    required this.on,
    required this.busy,
    required this.onTap,
  });

  final PlateLibrary lib;
  final PlateStyle style;
  final PlateCandidate candidate;
  final bool on;
  final bool busy;
  final VoidCallback? onTap;

  @override
  State<_Alt> createState() => _AltState();
}

class _AltState extends State<_Alt> {
  late final Future<PlateArt?> _art =
      widget.lib.load(widget.candidate, widget.style).then<PlateArt?>((a) => a).catchError((Object _) => null);

  @override
  Widget build(BuildContext context) => Tooltip(
        message: widget.candidate.credit,
        child: Semantics(
          button: true,
          selected: widget.on,
          label: 'Another plate',
          child: GestureDetector(
            onTap: widget.onTap,
            child: Container(
              width: 70.4,
              height: 89.6,
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: paperDeep,
                border: Border.all(color: widget.on ? madder : rule, width: widget.on ? 2 : 1),
              ),
              child: widget.busy
                  ? const Center(
                      child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: madder)))
                  : FutureBuilder<PlateArt?>(
                      future: _art,
                      builder: (context, snap) =>
                          snap.data == null ? const SizedBox() : PlateImage(art: snap.data!, width: 66),
                    ),
            ),
          ),
        ),
      );
}

/// Modal editor for human curation of a species entry in the Codex / BirdCard.
/// Saves overrides & verifications straight to [CodexCurationStore] (local + iCloud)
/// so they apply immediately and feed future offline DB / embeddings builds.
class _CurationEditorDialog extends StatefulWidget {
  const _CurationEditorDialog({
    required this.sci,
    required this.defaultCommon,
    required this.trait,
    required this.curation,
  });

  final String sci;
  final String defaultCommon;
  final SpeciesTrait? trait;
  final CodexCurationStore curation;

  @override
  State<_CurationEditorDialog> createState() => _CurationEditorDialogState();
}

class _CurationEditorDialogState extends State<_CurationEditorDialog> {
  late final TextEditingController _common;
  late final TextEditingController _family;
  late final TextEditingController _region;
  late final TextEditingController _wingspan;
  late final TextEditingController _mass;
  late final TextEditingController _blurb;
  late final TextEditingController _notes;
  late final TextEditingController _customImage;
  late final Set<String> _addedTags;
  late final Set<String> _removedTags;
  CurationVerdict? _overallVerdict;

  @override
  void initState() {
    super.initState();
    final e = widget.curation.of(widget.sci);
    final t = widget.trait;
    _common = TextEditingController(text: e?.commonOverride ?? '');
    _family = TextEditingController(text: e?.familyOverride ?? '');
    _region = TextEditingController(text: e?.regionOverride ?? '');
    _wingspan = TextEditingController(
      text: e?.wingspanCmOverride != null ? e!.wingspanCmOverride!.toStringAsFixed(0) : '',
    );
    _mass = TextEditingController(
      text: e?.massGramsOverride != null ? e!.massGramsOverride!.toStringAsFixed(0) : '',
    );
    _blurb = TextEditingController(text: e?.blurbOverride ?? '');
    _notes = TextEditingController(text: e?.notes ?? '');
    _customImage = TextEditingController();
    _addedTags = Set<String>.from(e?.addedTags ?? const {});
    _removedTags = Set<String>.from(e?.removedTags ?? const {});
    _overallVerdict = widget.curation.fieldVerdict(widget.sci, 'overall');
    // Touch trait fields so analyzer keeps `t` used cleanly for hint text below.
    assert(t == null || t.family == null || t.family!.isNotEmpty || true);
  }

  @override
  void dispose() {
    _common.dispose();
    _family.dispose();
    _region.dispose();
    _wingspan.dispose();
    _mass.dispose();
    _blurb.dispose();
    _notes.dispose();
    _customImage.dispose();
    super.dispose();
  }

  void _save() {
    hapticTap();
    widget.curation.updateMetadata(
      widget.sci,
      commonOverride: _common.text,
      familyOverride: _family.text,
      regionOverride: _region.text,
      wingspanCmOverride: double.tryParse(_wingspan.text.trim()),
      massGramsOverride: double.tryParse(_mass.text.trim()),
      blurbOverride: _blurb.text,
      notes: _notes.text,
      addedTags: _addedTags,
      removedTags: _removedTags,
    );
    widget.curation.setFieldVerdict(widget.sci, 'overall', _overallVerdict);
    if (_customImage.text.trim().isNotEmpty) {
      widget.curation.addCustomImageUrl(widget.sci, _customImage.text.trim());
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.trait;
    final baseTagIds = {
      for (final tag in tagsForSpecies(sci: widget.sci, common: widget.defaultCommon, trait: t))
        if (!tag.isContext) tag.id,
    };
    final groupTags = [for (final tag in allBirdTags) if (!tag.isContext) tag];

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: PaperSurface(
        borderRadius: 18,
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 680),
        padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Curate species data',
                        style: TextStyle(fontFamily: caps, fontSize: 15, letterSpacing: 0.8, color: ink),
                      ),
                      Text(
                        widget.sci,
                        style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 13, color: ink),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  constraints: const BoxConstraints.tightFor(width: 34, height: 34),
                  padding: EdgeInsets.zero,
                  icon: const Icon(Symbols.close, size: 20, color: ink),
                  onPressed: () => Navigator.of(context).pop(false),
                ),
              ],
            ),
            const SizedBox(height: 8),
            // Overall data status: Verified Correct / Flagged Incorrect
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _verdictPill(
                  icon: Symbols.verified,
                  label: 'Data correct',
                  selected: _overallVerdict == CurationVerdict.correct,
                  onTap: () => setState(() {
                    _overallVerdict = _overallVerdict == CurationVerdict.correct ? null : CurationVerdict.correct;
                  }),
                ),
                _verdictPill(
                  icon: Symbols.flag,
                  label: 'Needs correction',
                  selected: _overallVerdict == CurationVerdict.wrong,
                  danger: true,
                  onTap: () => setState(() {
                    _overallVerdict = _overallVerdict == CurationVerdict.wrong ? null : CurationVerdict.wrong;
                  }),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(right: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _field('Common name', _common, hint: widget.defaultCommon),
                    _field('Family', _family, hint: t?.family ?? 'e.g. Turdidae'),
                    _field('Native range', _region, hint: t?.region ?? 'e.g. Europe & Western Asia'),
                    Row(
                      children: [
                        Expanded(
                          child: _field(
                            'Wingspan (cm)',
                            _wingspan,
                            hint: t?.wingspanCm != null ? '${t!.wingspanCm!.round()}' : 'e.g. 24',
                            number: true,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _field(
                            'Weight (g)',
                            _mass,
                            hint: t?.massGrams != null ? '${t!.massGrams!.round()}' : 'e.g. 18',
                            number: true,
                          ),
                        ),
                      ],
                    ),
                    _field('Description override', _blurb, hint: 'Leave empty to keep Wikipedia summary', maxLines: 3),
                    _field('Curator notes', _notes, hint: 'e.g. Good plate, needs spring song clip', maxLines: 2),
                    _field('Add custom plate image URL', _customImage, hint: 'https://… (sets as preferred plate)'),
                    const SizedBox(height: 6),
                    const Text(
                      'Group tags',
                      style: TextStyle(fontFamily: caps, fontSize: 11, letterSpacing: 0.5, color: ink),
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: [
                        for (final tag in groupTags)
                          () {
                            final active = (baseTagIds.contains(tag.id) && !_removedTags.contains(tag.id)) ||
                                _addedTags.contains(tag.id);
                            return Material(
                              color: active ? ink : paperDeep.withValues(alpha: 0.50),
                              borderRadius: BorderRadius.circular(10),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                onTap: () {
                                  hapticTap();
                                  setState(() {
                                    if (active) {
                                      _addedTags.remove(tag.id);
                                      if (baseTagIds.contains(tag.id)) _removedTags.add(tag.id);
                                    } else {
                                      _removedTags.remove(tag.id);
                                      if (!baseTagIds.contains(tag.id)) _addedTags.add(tag.id);
                                    }
                                  });
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  child: Text(
                                    tag.label,
                                    style: TextStyle(
                                      fontFamily: caps,
                                      fontSize: 10.5,
                                      letterSpacing: 0.35,
                                      color: active ? paper : ink,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }(),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _save,
                  child: const Text('Save curation'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _verdictPill({
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    bool danger = false,
  }) {
    final bg = selected ? (danger ? madder : ink) : paperDeep.withValues(alpha: 0.50);
    final fg = selected ? paper : (danger ? madder : ink);
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(11),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, fill: selected ? 1.0 : 0.0, size: 14.5, color: fg),
              const SizedBox(width: 5),
              Text(label, style: TextStyle(fontFamily: caps, fontSize: 11, letterSpacing: 0.35, color: fg)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _field(
    String label,
    TextEditingController ctrl, {
    required String hint,
    int maxLines = 1,
    bool number = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontFamily: caps, fontSize: 10.5, letterSpacing: 0.5, color: ink)),
          const SizedBox(height: 3),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: paperDeep.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(10),
            ),
            child: TextField(
              controller: ctrl,
              maxLines: maxLines,
              keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
              style: const TextStyle(fontFamily: serif, fontSize: 14, color: ink),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: hint,
                hintStyle: TextStyle(
                  fontFamily: serif,
                  fontStyle: FontStyle.italic,
                  fontSize: 13.5,
                  color: ink.withValues(alpha: 0.55),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
