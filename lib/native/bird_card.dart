import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/release_flags.dart';
import '../engine/geo_advisor.dart';
import '../main.dart' show caps, ink, madder, paper, paperDeep, rule, sepia, serif;
import '../store/codex_curation.dart';
import '../store/detection_store.dart';
import '../ui/paper_surface.dart' show PaperSurface, hapticTap;
import 'bird_records.dart' show RangeSeason;
import 'bird_tags.dart';
import 'collage_view.dart' show PlateImage, calls;
import 'index_view.dart' show thousands;
import 'plate_library.dart';
import 'range_map_preview.dart';
import 'reference_audio.dart';
import 'species_traits.dart';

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
        if (first != null) ('First heard', whenHeard(first!)),
        if (last != null) ('Last heard', whenHeard(last!)),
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
            key: '${d.id}',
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
    this.onSelectTag,
    this.onOpenNearby,
    this.onOpenFullMap,
    this.stationPlace,
    this.stationName,
    this.onDeleteDetection,
    this.onIgnoreSpecies,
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
  final ValueChanged<BirdTag>? onSelectTag;
  final VoidCallback? onOpenNearby;
  final ValueChanged<RangeSeason>? onOpenFullMap;
  final (double, double)? stationPlace;
  final String? stationName;
  final Future<void> Function(Detection d)? onDeleteDetection;
  final VoidCallback? onIgnoreSpecies;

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
  late final Future<({List<int> hours, String label})?> _hours = widget.source.hours();
  late final Future<List<({DateTime day, int count})>?> _trend = widget.source.trend();
  late final Future<List<CardRecording>> _recs = widget.source.recordings();
  Future<List<ReferenceClip>>? _refClips;
  StreamSubscription<Duration>? _at;
  double? _stopAt;
  String? _choosing;
  bool _rejecting = false;

  // One player for the card; the id of the recording playing, if any.
  final AudioPlayer _player = AudioPlayer();
  StreamSubscription<void>? _done;
  String? _playing;
  final Set<String> _deletedKeys = {};

  @override
  void initState() {
    super.initState();
    widget.traits?.wantAll([widget.source.sci]);
    widget.geo?.ensureMonthly(
      stationPlace: widget.stationPlace,
      stationName: widget.stationName,
    );
    _reloadRefClips();
    // Play alongside a session that is recording and whatever music is on,
    // as the recorder does (engine/listen_engine.dart).
    _player
        .setAudioContext(AudioContext(
          iOS: AudioContextIOS(category: AVAudioSessionCategory.playAndRecord, options: const {
            AVAudioSessionOptions.mixWithOthers,
            AVAudioSessionOptions.defaultToSpeaker,
            AVAudioSessionOptions.allowBluetoothA2DP,
          }),
          android: AudioContextAndroid(audioFocus: AndroidAudioFocus.none),
        ))
        .catchError((Object _) {});
    _done = _player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _playing = null);
    });
    // a station's call within a longer recording stops at its end
    _at = _player.onPositionChanged.listen((p) {
      final end = _stopAt;
      if (end != null && p.inMilliseconds / 1000 >= end) {
        _player.stop();
        if (mounted) setState(() => _playing = null);
      }
    });
  }

  @override
  void dispose() {
    _done?.cancel();
    _at?.cancel();
    _player.dispose();
    super.dispose();
  }

  Future<void> _play(CardRecording r) async {
    final was = _playing;
    await _player.stop();
    if (!mounted) return;
    setState(() => _playing = null);
    if (was == r.key) return; // that was Stop
    final clip = r.clip;
    _stopAt = clip?.$2;
    try {
      final f = r.file, u = r.url;
      if (f != null) {
        await _player.play(DeviceFileSource(f.path));
      } else if (u != null) {
        await _player.play(UrlSource(u),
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
  }

  Future<void> _playRef(ReferenceClip clip) async {
    final key = 'ref:${clip.url}';
    final was = _playing;
    await _player.stop();
    if (!mounted) return;
    setState(() => _playing = null);
    if (was == key) return;
    _stopAt = null;
    try {
      final cached = await widget.referenceAudio?.cachedFileFor(clip);
      if (!mounted) return;
      if (cached != null) {
        await _player.play(DeviceFileSource(cached.path));
      } else {
        await _player.play(UrlSource(clip.url));
      }
      if (mounted) setState(() => _playing = key);
    } catch (_) {}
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
            child: const Text('Cancel', style: TextStyle(fontFamily: serif, color: sepia)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Ignore', style: TextStyle(fontFamily: serif, color: madder)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    onIgnore();
    Navigator.of(context).pop();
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
        final cand = PlateCandidate(pref, ready: false, credit: 'Curated custom illustration.');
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
            narrow ? 20 : 28.8,
            narrow ? topPad + 44 : 28.8,
            narrow ? 20 : 28.8,
            narrow ? bottomPad + 24 : 28.8,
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
                : Column(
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
                              ],
                            ),
                          ),
                          const SizedBox(width: 32),
                          Expanded(
                            flex: 100,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _nameAndBlurb(text, padRightForClose: true),
                                _detailsAndCharts(text),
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
        Positioned(
          top: narrow ? topPad : 8,
          right: narrow ? 6 : 8,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.onIgnoreSpecies != null)
                IconButton(
                  tooltip: 'Ignore ${widget.source.common}',
                  icon: const Icon(Symbols.block),
                  iconSize: 19,
                  color: sepia,
                  onPressed: () => unawaited(_confirmIgnoreSpecies()),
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
    if (narrow) {
      return Dialog.fullscreen(
        backgroundColor: paper,
        child: inner,
      );
    }
    return Dialog(
      backgroundColor: paper.withValues(alpha: 0.97),
      surfaceTintColor: Colors.transparent,
      elevation: 10,
      shadowColor: const Color(0x382A241C),
      insetPadding: EdgeInsets.symmetric(horizontal: screen.width * .03, vertical: screen.height * .04),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: rule.withValues(alpha: 0.7)),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: math.min(960, screen.width * .94), maxHeight: screen.height * .92),
        child: inner,
      ),
    );
  }

  void _openFullImage(PlateArt art) {
    final screen = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final topPad = pad.top > 24 ? math.max(16.0, pad.top - 16.0) : math.max(8.0, pad.top);
    showDialog<void>(
      context: context,
      useSafeArea: false,
      barrierColor: const Color(0x8C2A241C),
      builder: (c) => Dialog.fullscreen(
        backgroundColor: paper,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => Navigator.of(c).pop(),
                child: InteractiveViewer(
                  minScale: 1,
                  maxScale: 4,
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(20, topPad + 44, 20, math.max(24.0, pad.bottom + 12)),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(maxHeight: screen.height * 0.72),
                            child: PlateImage(
                              art: art,
                              width: math.min(screen.width - 40, screen.height * 0.72),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            widget.source.common,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontFamily: serif, fontSize: 20, height: 1.2, color: ink),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.source.sci,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 15, color: sepia),
                          ),
                        ],
                      ),
                    ),
                  ),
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
            style: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: text.fontSize! * .85, color: sepia),
          )
        else
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () => _openFullImage(art),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: screen.height * (narrow ? .42 : .52)),
                child: PlateImage(art: art, width: math.min(500, screen.width * .9)),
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
            _small('Reference calls', text),
            const DecoratedBox(decoration: BoxDecoration(border: Border(top: BorderSide(color: rule)))),
            for (final clip in clips)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 5),
                decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: rule))),
                child: Row(
                  children: [
                    SizedBox(
                      width: size * 2.6,
                      child: _Link(
                        _playing == 'ref:${clip.url}' ? 'Stop' : 'Play',
                        onTap: () => _playRef(clip),
                        size: size,
                        color: madder,
                      ),
                    ),
                    SizedBox(width: size * .6),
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
                              style: TextStyle(fontSize: size * .84, fontStyle: FontStyle.italic, color: sepia),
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
                        icon: const Icon(Symbols.open_in_new, color: sepia),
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
                        icon: const Icon(Symbols.thumb_down, color: sepia),
                        onPressed: () {
                          hapticTap();
                          if (_playing == 'ref:${clip.url}') _player.stop();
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
    final creditText = art.credit.replaceFirst(RegExp(r'^After\s+'), '');
    final style = TextStyle(fontFamily: serif, fontSize: 11.5, height: 1.35, color: sepia.withValues(alpha: 0.85));
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Container(
        padding: const EdgeInsets.only(top: 8),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: rule))),
        child: Text.rich(
          TextSpan(text: creditText, children: [
            if (art.from.page != null) ...[
              const TextSpan(text: ' '),
              WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: _Link('Source', onTap: () => _open(art.from.page!), size: 11.5, italic: false),
              ),
            ],
          ]),
          style: style,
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
            child: const Text('Cancel', style: TextStyle(fontFamily: serif, color: sepia)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete', style: TextStyle(fontFamily: serif, color: madder)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (_playing == r.key) {
      await _player.stop();
      if (!mounted) return;
      setState(() => _playing = null);
    }
    await onDelete(det);
    if (!mounted) return;
    final remaining = visibleRecs.where((x) => x.key != r.key).toList();
    setState(() => _deletedKeys.add(r.key));
    if (remaining.isEmpty) {
      unawaited(Navigator.of(context).maybePop());
    }
  }

  /// The latest recordings and spectrogram.
  Widget _recordingsSection(TextStyle text) => FutureBuilder<List<CardRecording>>(
        future: _recs,
        builder: (context, snap) {
          final allRecs = snap.data ?? const <CardRecording>[];
          final recs = [for (final r in allRecs) if (!_deletedKeys.contains(r.key)) r];
          if (recs.isEmpty) return const SizedBox();
          final newest = recs.first;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 19.2),
              _small('Latest recordings', text),
              if (newest.spectrogramFile != null || newest.spectrogramUrl != null)
                _Spectrogram(file: newest.spectrogramFile, url: newest.spectrogramUrl),
              const DecoratedBox(decoration: BoxDecoration(border: Border(top: BorderSide(color: rule)))),
              for (final r in recs) _recording(r, text, recs),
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
    final hasNote = d.note != null && d.note!.trim().isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 4.8),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: rule))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              if (d.playable) ...[
                SizedBox(
                  width: size * 2.6,
                  child: Semantics(
                    label: '${_playing == d.key ? 'Stop' : 'Play'} the recording from ${dayLabel(d.at)} at ${_two(d.at.hour)}:${_two(d.at.minute)}',
                    excludeSemantics: true,
                    child: _Link(_playing == d.key ? 'Stop' : 'Play', onTap: () => _play(d), size: size, color: madder),
                  ),
                ),
                SizedBox(width: size * .8),
              ],
              Text('${dayLabel(d.at)}, ${_two(d.at.hour)}:${_two(d.at.minute)}', style: TextStyle(fontSize: size)),
              SizedBox(width: size * .8),
              if (d.source == 'manual')
                Text(
                  _evidenceLabel(d.evidence),
                  style: TextStyle(fontSize: size, fontStyle: FontStyle.italic, color: sepia),
                )
              else
                Text(inHundred(d.confidence), style: TextStyle(fontSize: size)),
              if (d.weather != null)
                Expanded(
                  child: Text(d.weather!,
                      textAlign: TextAlign.right,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: size, fontStyle: FontStyle.italic, color: sepia)),
                )
              else if (canDelete)
                const Spacer(),
              if (canDelete) ...[
                SizedBox(width: size * .5),
                Tooltip(
                  message: 'Delete detection',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => unawaited(_deleteRecording(d, visibleRecs)),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(Symbols.delete, size: 16, color: madder.withValues(alpha: 0.78)),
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
                style: TextStyle(fontSize: size * .9, fontStyle: FontStyle.italic, color: sepia),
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
      );
      final entry = cur?.of(f.sci);
      final tagIds = {
        for (final t in baseTags)
          if (!(entry?.removedTags.contains(t.id) ?? false)) t.id,
        ...?entry?.addedTags,
      };
      final tags = [for (final t in allBirdTags) if (tagIds.contains(t.id)) t];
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
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(tag.icon, size: 14, color: tag.id == 'likely' ? madder : ink),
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
                Flexible(
                  child: Text(displayCommon, style: TextStyle(fontSize: size * 2 * 16 / 18, height: 1.1)),
                ),
                if (kDevTools && overallVerdict == CurationVerdict.correct) ...[
                  const SizedBox(width: 8),
                  const Tooltip(
                    message: 'Curated & verified',
                    child: Icon(Symbols.verified, fill: 1.0, size: 19, color: madder),
                  ),
                ] else if (kDevTools && overallVerdict == CurationVerdict.wrong) ...[
                  const SizedBox(width: 8),
                  const Tooltip(
                    message: 'Flagged for data review',
                    child: Icon(Symbols.flag, fill: 1.0, size: 18, color: madder),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(height: size * .15),
          Text(f.sci, style: TextStyle(fontStyle: FontStyle.italic, color: sepia, fontSize: size * 1.15 * 16 / 18)),
          tagRow(),
          SizedBox(height: size * .6),
          if (entry?.blurbOverride != null && entry!.blurbOverride!.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: size),
              child: Text(entry.blurbOverride!, style: const TextStyle(height: 1.4)),
            )
          else
            FutureBuilder<({String text, String url})?>(
              future: _blurb,
              builder: (context, snap) {
                final b = snap.data;
                if (b == null || b.text.isEmpty) return const SizedBox();
                return Padding(
                  padding: EdgeInsets.only(bottom: size),
                  child: Text.rich(
                    TextSpan(text: b.text, children: [
                      if (b.url.isNotEmpty) ...[
                        const TextSpan(text: ' '),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.baseline,
                          baseline: TextBaseline.alphabetic,
                          child: _Link('Wikipedia', onTap: () => _open(b.url), size: size * .85, underline: false),
                        ),
                      ],
                    ]),
                    style: const TextStyle(height: 1.4),
                  ),
                );
              },
            ),
          if (entry?.notes != null && entry!.notes!.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: size * 0.8),
              child: Text(
                'Note: ${entry.notes!}',
                style: TextStyle(fontSize: size * 0.9, fontStyle: FontStyle.italic, color: sepia, height: 1.35),
              ),
            ),
        ],
      );
    }

    return listenables.isNotEmpty
        ? ListenableBuilder(listenable: Listenable.merge(listenables), builder: (_, __) => content())
        : content();
  }

  /// Particulars, seasonal likelihood, the two bar charts, and other plates.
  Widget _detailsAndCharts(TextStyle text) {
    final f = widget.source, size = text.fontSize!;
    final traits = widget.traits;
    final geo = widget.geo;
    Widget buildParticulars(List<(String, String)> extra, List<int>? hoursList) {
      final t = traits?.of(f.sci);
      final cur = widget.curation?.of(f.sci);
      final meanHour = hoursList == null ? null : circularMeanHour(hoursList);
      final todayScore = geo?.likelihoodToday(f.sci);
      final existingKeys = {for (final r in [...f.rows, ...extra]) r.$1.toLowerCase()};
      final family = cur?.familyOverride ?? t?.family;
      final region = cur?.regionOverride ?? t?.region;
      final wingspan = cur?.wingspanCmOverride ?? t?.wingspanCm;
      final mass = cur?.massGramsOverride ?? t?.massGrams;
      final bioRows = <(String, String)>[
        if (todayScore != null)
          (
            geo?.locationLabel != null ? 'Today (${geo!.locationLabel})' : 'Likely today',
            GeoAdvisor.formatLikelihood(todayScore),
          ),
        if (meanHour != null) ('Most active', formatActiveHour(meanHour)),
        if (family != null && !existingKeys.contains('family')) ('Family', family),
        if (region != null) ('Native range', region),
        if (wingspan != null) ('Wingspan', formatWingspan(wingspan)),
        if (mass != null) ('Weight', formatWeight(mass)),
      ];
      return _particulars([...f.rows, ...extra, ...bioRows], text);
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
                      geo.locationLabel != null
                          ? 'Likelihood through the year (${geo.locationLabel})'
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
                          style: TextStyle(fontSize: size * .85, fontStyle: FontStyle.italic, color: sepia),
                        ),
                      ),
                      if (!geo.downloading) ...[
                        const SizedBox(width: 8),
                        _Link('Download', onTap: () => geo.installModel(), size: size * .85, color: madder),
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
        if (kShowGbifBirdData)
          RangeMapPreview(
            sci: f.sci,
            common: widget.curation?.commonName(f.sci, f.common) ?? f.common,
            userLocation: geo?.location,
            onOpenNearby: widget.onOpenNearby == null
                ? null
                : () {
                    Navigator.of(context).pop();
                    widget.onOpenNearby!();
                  },
            onOpenFullMap: widget.onOpenFullMap == null
                ? null
                : (season) {
                    Navigator.of(context).pop();
                    widget.onOpenFullMap!(season);
                  },
          ),
        const SizedBox(height: 14),
        _alternatives(text),
      ],
    );
  }

  /// The page's dl: name in italic sepia, value beside it; the count large
  /// and in madder; ruled above and below.
  Widget _particulars(List<(String, String)> rows, TextStyle text) {
    final size = text.fontSize!;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 9.6),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: rule), bottom: BorderSide(color: rule)),
      ),
      child: Table(
        columnWidths: const {0: IntrinsicColumnWidth(), 1: FlexColumnWidth()},
        defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          for (var i = 0; i < rows.length; i++)
            TableRow(children: [
              Padding(
                padding: EdgeInsets.only(right: 19.2, bottom: i == rows.length - 1 ? 0 : 2.4),
                child: Text(rows[i].$1, style: const TextStyle(fontStyle: FontStyle.italic, color: sepia)),
              ),
              Text(rows[i].$2,
                  style: i == 0 ? TextStyle(color: madder, fontSize: size * 1.3 * 16 / 18, height: 1.2) : null),
            ]),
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
              _small('Other plates of this species', text),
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

  Widget _small(String s, TextStyle text) => Padding(
        padding: const EdgeInsets.only(bottom: 6.4),
        child: Text(s,
            style: TextStyle(fontSize: text.fontSize! * .92, color: sepia, fontStyle: FontStyle.italic)),
      );
}

/// An underlined word that does something: Close, Play, View the source.
class _Link extends StatelessWidget {
  const _Link(this.text,
      {required this.onTap, required this.size, this.color = sepia, this.italic = true, this.underline = true});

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

/// The newest recording's spectrogram: a band 5.5rem tall, ruled in sepia,
/// greyed and warmed (the page's grayscale(1) sepia(.7) contrast(1.15)).
class _Spectrogram extends StatelessWidget {
  const _Spectrogram({this.file, this.url});

  final File? file;
  final String? url;

  // grayscale, then sepia at .7, then contrast 1.15, as one matrix
  static List<double> _mul(List<double> a, List<double> b) => [
        for (var r = 0; r < 4; r++)
          for (var c = 0; c < 5; c++)
            a[r * 5] * b[c] +
                a[r * 5 + 1] * b[5 + c] +
                a[r * 5 + 2] * b[10 + c] +
                a[r * 5 + 3] * b[15 + c] +
                (c == 4 ? a[r * 5 + 4] : 0),
      ];

  static final ColorFilter _filter = _makeFilter(invert: false);
  static final ColorFilter _remoteFilter = _makeFilter(invert: true);

  static ColorFilter _makeFilter({required bool invert}) {
    const grey = <double>[
      .2126, .7152, .0722, 0, 0, //
      .2126, .7152, .0722, 0, 0,
      .2126, .7152, .0722, 0, 0,
      0, 0, 0, 1, 0,
    ];
    const inv = <double>[
      -1, 0, 0, 0, 255, //
      0, -1, 0, 0, 255,
      0, 0, -1, 0, 255,
      0, 0, 0, 1, 0,
    ];
    const s = .7;
    final sepiaM = <double>[
      .393 + .607 * (1 - s), .769 - .769 * (1 - s), .189 - .189 * (1 - s), 0, 0, //
      .349 - .349 * (1 - s), .686 + .314 * (1 - s), .168 - .168 * (1 - s), 0, 0,
      .272 - .272 * (1 - s), .534 - .534 * (1 - s), .131 + .869 * (1 - s), 0, 0,
      0, 0, 0, 1, 0,
    ];
    const k = 1.15, o = (1 - 1.15) / 2 * 255;
    const contrast = <double>[
      k, 0, 0, 0, o, //
      0, k, 0, 0, o,
      0, 0, k, 0, o,
      0, 0, 0, 1, 0,
    ];
    final base = invert ? _mul(inv, grey) : grey;
    return ColorFilter.matrix(_mul(contrast, _mul(sepiaM, base)));
  }

  @override
  Widget build(BuildContext context) => Container(
        height: 88,
        margin: const EdgeInsets.only(bottom: 4.8),
        decoration: BoxDecoration(border: Border.all(color: sepia)),
        child: ColorFiltered(
          // Remote station spectrograms (BirdNET-Go / BirdWeather) come on a
          // dark background; invert them so they render as dark ink on paper.
          colorFilter: file != null ? _filter : _remoteFilter,
          child: file != null
              ? Image.file(file!, fit: BoxFit.fill, width: double.infinity, errorBuilder: (_, __, ___) => const SizedBox())
              : Image.network(url!, fit: BoxFit.fill, width: double.infinity, errorBuilder: (_, __, ___) => const SizedBox()),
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
            for (final l in labels) Text(l, style: TextStyle(fontSize: size * .8, color: sepia)),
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
                        style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 13, color: sepia),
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
                      style: TextStyle(fontFamily: caps, fontSize: 11, letterSpacing: 0.5, color: sepia),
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
          Text(label, style: const TextStyle(fontFamily: caps, fontSize: 10.5, letterSpacing: 0.5, color: sepia)),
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
                  color: sepia.withValues(alpha: 0.7),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
