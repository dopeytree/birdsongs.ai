import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, HardwareKeyboard, LogicalKeyboardKey;
import 'package:material_symbols_icons/symbols.dart';
import 'package:plate_share/plate_share.dart';

import '../app_state.dart';
import '../engine/geo_advisor.dart';
import '../main.dart' show caps, ink, madder, paper, paperDeep, rule, sepia, serif;
import '../ui/paper_surface.dart';
import 'bird_card.dart';
import 'bird_records.dart' show RangeSeason;
import 'bird_tags.dart';
import 'codex_catalog.dart';
import 'collage_view.dart' show PaperBackground, PlateImage;
import 'plate_library.dart';
import 'reference_audio.dart';
import 'species_sort.dart';
import 'species_traits.dart';

enum _CodexScope {
  all('all', 'All', Symbols.menu_book),
  likely('likely', 'Likely today', Symbols.my_location),
  heard('heard', 'Heard', Symbols.favorite),
  plates('plates', 'Vintage plates', Symbols.auto_awesome),
  curated('curated', 'Curated', Symbols.verified);

  const _CodexScope(this.id, this.label, this.icon);
  final String id;
  final String label;
  final IconData icon;

  static _CodexScope byId(String id) =>
      _CodexScope.values.firstWhere((s) => s.id == id, orElse: () => _CodexScope.all);
}

final _codexScopeOptions = <FilterScopeOption>[
  for (final s in _CodexScope.values)
    FilterScopeOption(s.id, s.label, s.icon, isDefault: s == _CodexScope.all),
];

/// Full species database museum gallery ("Codex"), opened from the Menu.
///
/// Renders 10,000+ species at 60 fps on a true virtualized 2D zoom-and-pan
/// museum canvas matching *No pecking order* (pinch/trackpad zoom, 2D drag &
/// kinetic scroll, deep zoom-out to 12–24 columns, full-res zoom into a single
/// bird), with one unified per-view Filters bar (Search + Scope + multi-select
/// Bird Tags + Labels + Sort) and a live species count badge beside the filter.
class CodexScreen extends StatefulWidget {
  const CodexScreen({
    super.key,
    required this.app,
    required this.lib,
    required this.traits,
    this.initialTagId,
    this.initialTagIds = const {},
    this.extraSpecies = const [],
    this.stationPlace,
    this.stationName,
    this.onOpenSpeciesMap,
  });

  final AppState app;
  final PlateLibrary lib;
  final SpeciesTraits traits;
  final String? initialTagId;
  final Set<String> initialTagIds;
  final List<({String sci, String common, int count, DateTime? last})> extraSpecies;
  final (double, double)? stationPlace;
  final String? stationName;
  final void Function(
    String sci,
    String common, {
    required bool nearby,
    required RangeSeason season,
    required List<({String sci, String common})> catalog,
  })? onOpenSpeciesMap;

  static Future<void> open(
    BuildContext context, {
    required AppState app,
    required PlateLibrary lib,
    required SpeciesTraits traits,
    String? initialTagId,
    Set<String> initialTagIds = const {},
    List<({String sci, String common, int count, DateTime? last})> extraSpecies = const [],
    (double, double)? stationPlace,
    String? stationName,
    void Function(
      String sci,
      String common, {
      required bool nearby,
      required RangeSeason season,
      required List<({String sci, String common})> catalog,
    })? onOpenSpeciesMap,
  }) {
    return Navigator.of(context).push(PageRouteBuilder<void>(
      fullscreenDialog: true,
      transitionDuration: const Duration(milliseconds: 200),
      reverseTransitionDuration: const Duration(milliseconds: 160),
      transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
      pageBuilder: (_, __, ___) => CodexScreen(
        app: app,
        lib: lib,
        traits: traits,
        initialTagId: initialTagId,
        initialTagIds: initialTagIds,
        extraSpecies: extraSpecies,
        stationPlace: stationPlace,
        stationName: stationName,
        onOpenSpeciesMap: onOpenSpeciesMap,
      ),
    ));
  }

  @override
  State<CodexScreen> createState() => _CodexScreenState();
}

class _CodexScreenState extends State<CodexScreen> {
  List<CodexSpecies> _all = const [];
  bool _loading = true;
  late _CodexScope _scope;

  // Per-view Codex filter state (completely independent from Home & No pecking order).
  bool _filterOpen = false;
  String _search = '';
  final Set<String> _tagIds = {};
  bool _showLabels = false;
  late String _sortKey;
  late bool _sortAsc;

  /// True = Zoom mode by default (matching No pecking order: scroll wheel &
  /// touch rail zoom deeply around the focal point, drag pans in 2D).
  /// False = Scroll mode (scroll wheel glides vertically through thousands of birds).
  bool _zoomMode = true;

  final _canvasKey = GlobalKey<_ZoomableCodexCanvasState>();

  // Dual-lane, viewport-prioritized plate streamer with 60 ms coalesced repaints:
  // - Fast lane (disk-cached + Fugleramme CDN cut-outs): up to 14 concurrent
  // - Commons lane (Wikimedia API lookups): up to 4 concurrent so we never hit 429s
  final Map<String, PlateArt?> _art = {};
  final Map<String, PlateArt?> _pendingArt = {};
  final Set<String> _inFlightSci = {};
  List<CodexSpecies> _fastQueue = [];
  List<CodexSpecies> _commonsQueue = [];
  int _fastInFlight = 0;
  int _commonsInFlight = 0;
  Timer? _flushTimer;
  String _lastViewportKey = '';
  static const _maxFastConcurrent = 14;
  static const _maxCommonsConcurrent = 4;

  @override
  void dispose() {
    _flushTimer?.cancel();
    super.dispose();
  }

  AppState get app => widget.app;
  PlateStyle get _style => PlateStyle.named(app.settings.nativePlateStyle);

  @override
  void initState() {
    super.initState();
    if (widget.initialTagId != null) _tagIds.add(widget.initialTagId!);
    _tagIds.addAll(widget.initialTagIds);

    // Default to All species unless opened directly via the Likely or Heard tag.
    if (_tagIds.length == 1 && _tagIds.contains('likely')) {
      _scope = _CodexScope.likely;
      _tagIds.remove('likely');
      _sortKey = 'likely';
      _sortAsc = false;
    } else if (_tagIds.length == 1 && _tagIds.contains('heard')) {
      _scope = _CodexScope.heard;
      _tagIds.remove('heard');
      _sortKey = 'calls';
      _sortAsc = false;
    } else {
      _scope = _CodexScope.all;
      _sortKey = 'name';
      _sortAsc = true;
    }
    _initData();
  }

  Future<void> _initData() async {
    await Future.wait([
      widget.lib.ensureManifest(),
      app.geo.ensureToday(stationPlace: widget.stationPlace, stationName: widget.stationName),
    ]);
    final loaded = await CodexCatalog.load(
      models: app.models,
      store: app.store,
      extra: widget.extraSpecies,
    );
    if (!mounted) return;
    setState(() {
      _all = loaded;
      _loading = false;
    });
  }

  /// Replaces pending queues whenever the viewport moves so visible birds
  /// always stream first (with a 2-row lookahead buffer) and off-screen birds
  /// never clog the network queue.
  void _syncViewport(String key, List<CodexSpecies> visible, List<CodexSpecies> prefetch) {
    if (key == _lastViewportKey) return;
    _lastViewportKey = key;
    final nextFast = <CodexSpecies>[];
    final nextCommons = <CodexSpecies>[];
    final seen = <String>{};

    void enqueue(CodexSpecies sp) {
      if (!seen.add(sp.sci)) return;
      if (_art.containsKey(sp.sci) || _pendingArt.containsKey(sp.sci) || _inFlightSci.contains(sp.sci)) return;
      if (widget.lib.isFastLane(sp.sci)) {
        nextFast.add(sp);
      } else {
        nextCommons.add(sp);
      }
    }

    for (final sp in visible) {
      enqueue(sp);
    }
    for (final sp in prefetch) {
      enqueue(sp);
    }
    _fastQueue = nextFast;
    _commonsQueue = nextCommons;
    _drainPlates();
  }

  void _drainPlates() {
    while (_fastInFlight < _maxFastConcurrent && _fastQueue.isNotEmpty) {
      final sp = _fastQueue.removeAt(0);
      if (_art.containsKey(sp.sci) || !_inFlightSci.add(sp.sci)) continue;
      _fastInFlight++;
      widget.lib.plateFor(sp.sci, sp.common, _style).then((art) {
        _fastInFlight--;
        _inFlightSci.remove(sp.sci);
        _queueArtPaint(sp.sci, art);
        _drainPlates();
      });
    }
    while (_commonsInFlight < _maxCommonsConcurrent && _commonsQueue.isNotEmpty) {
      final sp = _commonsQueue.removeAt(0);
      if (_art.containsKey(sp.sci) || !_inFlightSci.add(sp.sci)) continue;
      _commonsInFlight++;
      widget.lib.plateFor(sp.sci, sp.common, _style).then((art) {
        _commonsInFlight--;
        _inFlightSci.remove(sp.sci);
        _queueArtPaint(sp.sci, art);
        _drainPlates();
      });
    }
  }

  void _queueArtPaint(String sci, PlateArt? art) {
    if (!mounted) return;
    _pendingArt[sci] = art;
    _flushTimer ??= Timer(const Duration(milliseconds: 60), () {
      _flushTimer = null;
      if (!mounted || _pendingArt.isEmpty) return;
      setState(() {
        _art.addAll(_pendingArt);
        _pendingArt.clear();
      });
    });
  }

  void _resetFilters() {
    setState(() {
      _scope = _CodexScope.all;
      _search = '';
      _tagIds.clear();
      _showLabels = false;
      _sortKey = 'name';
      _sortAsc = true;
    });
  }

  void _setScopeById(String id) {
    final next = _CodexScope.byId(id);
    setState(() {
      _scope = next;
      if (next == _CodexScope.likely && app.geo.ready) {
        _sortKey = 'likely';
        _sortAsc = false;
      } else if (next == _CodexScope.heard) {
        _sortKey = 'calls';
        _sortAsc = false;
      } else if (_sortKey == 'likely' && !app.geo.ready) {
        _sortKey = 'name';
        _sortAsc = true;
      }
    });
    if (next == _CodexScope.likely) {
      unawaited(app.geo.ensureToday(stationPlace: widget.stationPlace, stationName: widget.stationName));
    }
  }

  void _toggleTag(String id) {
    setState(() {
      if (!_tagIds.remove(id)) _tagIds.add(id);
    });
  }

  List<CodexSpecies> _visibleSpecies() {
    final geo = app.geo;
    // 1. Scope filter
    Iterable<CodexSpecies> list = switch (_scope) {
      _CodexScope.likely => geo.ready
          ? _all.where((s) => (geo.likelihoodToday(s.sci) ?? 0) >= 0.03)
          : const <CodexSpecies>[],
      _CodexScope.heard => _all.where((s) => s.heard),
      _CodexScope.plates => _all.where((s) => widget.lib.hasCutout(s.sci)),
      _CodexScope.curated => _all.where((s) => app.curation.of(s.sci) != null),
      _CodexScope.all => _all,
    };

    // 2. Multi-select Bird Tag filter
    if (_tagIds.isNotEmpty) {
      list = list.where((s) => speciesMatchesTags(
            tagIds: _tagIds,
            sci: s.sci,
            common: s.common,
            trait: widget.traits.of(s.sci),
            likelihoodToday: geo.likelihoodToday(s.sci),
            heardByMe: s.heard,
          ));
    }

    // 3. Per-view search query
    final q = _search.trim().toLowerCase();
    if (q.isNotEmpty) {
      final terms = q.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
      if (terms.isNotEmpty) {
        list = list.where((s) {
          final t = widget.traits.of(s.sci);
          final hay = [
            s.common,
            s.sci,
            t?.family ?? '',
            t?.order ?? '',
            t?.region ?? '',
            artistOfPlate(_art[s.sci]),
          ].join(' ').toLowerCase();
          return terms.every(hay.contains);
        });
      }
    }

    final out = list.toList();
    final dir = _sortAsc ? 1 : -1;

    int cmpOptNum(double? a, double? b, String fa, String fb) {
      if (a == null && b == null) return fa.toLowerCase().compareTo(fb.toLowerCase());
      if (a == null) return 1;
      if (b == null) return -1;
      final c = a.compareTo(b);
      return c != 0 ? c * dir : fa.toLowerCase().compareTo(fb.toLowerCase());
    }

    int cmpOptStr(String? a, String? b, String fa, String fb) {
      final aa = (a ?? '').trim().toLowerCase();
      final bb = (b ?? '').trim().toLowerCase();
      if (aa.isEmpty && bb.isEmpty) return fa.toLowerCase().compareTo(fb.toLowerCase());
      if (aa.isEmpty) return 1;
      if (bb.isEmpty) return -1;
      final c = aa.compareTo(bb);
      return c != 0 ? c * dir : fa.toLowerCase().compareTo(fb.toLowerCase());
    }

    // Lazily warm trait data for only the top visible slice when trait sorting is picked.
    if (const {'family', 'rare', 'weight', 'wingspan', 'region'}.contains(_sortKey) && out.isNotEmpty) {
      final slice = out.take(120).map((s) => s.sci);
      if (_sortKey == 'family') {
        widget.traits.wantGbif(slice);
      } else if (_sortKey == 'rare') {
        widget.traits.wantRarity(slice);
      } else {
        widget.traits.wantWikidata(slice);
      }
    }

    switch (_sortKey) {
      case 'likely':
        out.sort((a, b) => cmpOptNum(
            geo.likelihoodToday(a.sci), geo.likelihoodToday(b.sci), a.common, b.common));
      case 'calls':
        out.sort((a, b) {
          final c = a.heardCount.compareTo(b.heardCount);
          return c != 0 ? c * dir : a.common.toLowerCase().compareTo(b.common.toLowerCase());
        });
      case 'recent':
        out.sort((a, b) {
          final c = (a.lastHeard ?? DateTime(0)).compareTo(b.lastHeard ?? DateTime(0));
          return c != 0 ? c * dir : a.common.toLowerCase().compareTo(b.common.toLowerCase());
        });
      case 'family':
        out.sort((a, b) {
          final ka = widget.traits.of(a.sci)?.taxonomicKey(a.sci) ?? 'zzz|zzz|${a.sci.toLowerCase()}';
          final kb = widget.traits.of(b.sci)?.taxonomicKey(b.sci) ?? 'zzz|zzz|${b.sci.toLowerCase()}';
          return ka.compareTo(kb) * dir;
        });
      case 'rare':
        out.sort((a, b) => cmpOptNum(
            widget.traits.of(a.sci)?.rarityScore, widget.traits.of(b.sci)?.rarityScore, a.common, b.common));
      case 'weight':
        out.sort((a, b) => cmpOptNum(
            widget.traits.of(a.sci)?.massGrams, widget.traits.of(b.sci)?.massGrams, a.common, b.common));
      case 'wingspan':
        out.sort((a, b) => cmpOptNum(
            widget.traits.of(a.sci)?.wingspanCm, widget.traits.of(b.sci)?.wingspanCm, a.common, b.common));
      case 'region':
        out.sort((a, b) => cmpOptStr(
            widget.traits.of(a.sci)?.region, widget.traits.of(b.sci)?.region, a.common, b.common));
      case 'artist':
        out.sort((a, b) => cmpOptStr(
            artistOfPlate(_art[a.sci]), artistOfPlate(_art[b.sci]), a.common, b.common));
      default: // 'name'
        out.sort((a, b) => a.common.toLowerCase().compareTo(b.common.toLowerCase()) * dir);
    }
    return out;
  }

  void _openCard(CodexSpecies sp) {
    hapticTap();
    final store = app.store;
    final model = app.settings.plateModel;
    final allModel = [
      for (final d in store.forPlate(model))
        if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d
    ];
    final mine = [for (final d in allModel) if (d.sci == sp.sci) d];
    final CardSource source = mine.isNotEmpty
        ? LocalCard(
            BirdFacts.of(sp.sci, sp.common, mine, allModel),
            clipOf: (d) => d.hasClip ? store.clipFile(d.id) : null,
            spectrogramOf: (d) => d.hasClip ? store.spectrogramFile(d.id) : null,
          )
        : _CodexCard(sp);

    final catalogList = [for (final s in _all) (sci: s.sci, common: app.curation.commonName(s.sci, s.common))];
    BirdCard.show(
      context,
      BirdCard(
        lib: widget.lib,
        style: _style,
        source: source,
        art: _art[sp.sci],
        traits: widget.traits,
        geo: app.geo,
        curation: app.curation,
        referenceAudio: ReferenceAudio.forDir(app.dataDir),
        heardByMe: sp.heard,
        stationPlace: widget.stationPlace,
        stationName: widget.stationName,
        onOpenNearby: widget.onOpenSpeciesMap == null
            ? null
            : () {
                Navigator.of(context).pop();
                widget.onOpenSpeciesMap!(
                  sp.sci,
                  app.curation.commonName(sp.sci, sp.common),
                  nearby: true,
                  season: RangeSeason.seasonal,
                  catalog: catalogList,
                );
              },
        onOpenFullMap: widget.onOpenSpeciesMap == null
            ? null
            : (season) {
                Navigator.of(context).pop();
                widget.onOpenSpeciesMap!(
                  sp.sci,
                  app.curation.commonName(sp.sci, sp.common),
                  nearby: false,
                  season: season,
                  catalog: catalogList,
                );
              },
        onSelectTag: (tag) {
          if (!mounted) return;
          setState(() {
            if (tag.id == 'likely') {
              _scope = _CodexScope.likely;
            } else if (tag.id == 'heard') {
              _scope = _CodexScope.heard;
            } else {
              _tagIds.add(tag.id);
            }
          });
        },
        onChosen: (art) {
          if (mounted) setState(() => _art[sp.sci] = art);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.paddingOf(context);
    final cornerTop = pad.top > 24 ? 18.0 : 10.0;
    final cornerLeft = pad.left > 16 ? math.max(14.0, pad.left - 10.0) : 12.0;
    final cornerRight = pad.right > 16 ? math.max(14.0, pad.right - 10.0) : 12.0;

    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).maybePop()},
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: paper,
          body: PaperBackground(
            child: ListenableBuilder(
              listenable: Listenable.merge([app.geo, app.models, widget.traits, app.curation]),
              builder: (context, _) {
                final items = _visibleSpecies();
                final filterSig = '${_scope.id}|${_tagIds.toList()..sort()}|$_search|$_sortKey|$_sortAsc';
                return Stack(
                  children: [
                    // Main virtualized 2D zoomable & scrollable museum canvas
                    Positioned.fill(
                      child: _loading
                          ? const Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox.square(
                                      dimension: 22, child: CircularProgressIndicator(strokeWidth: 2, color: ink)),
                                  SizedBox(height: 12),
                                  Text(
                                    'Opening the Codex…',
                                    style: TextStyle(
                                        fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 16, color: sepia),
                                  ),
                                ],
                              ),
                            )
                          : (_scope == _CodexScope.likely && !app.geo.ready)
                              ? _geoPrompt()
                              : items.isEmpty
                                  ? _emptyState()
                                  : _ZoomableCodexCanvas(
                                      key: _canvasKey,
                                      items: items,
                                      filterSignature: filterSig,
                                      art: _art,
                                      zoomMode: _zoomMode,
                                      showLabels: _showLabels,
                                      showLikelihood: _scope == _CodexScope.likely,
                                      likelihoodOf: app.geo.likelihoodToday,
                                      onViewportChanged: _syncViewport,
                                      onOpenCard: _openCard,
                                    ),
                    ),
                    // Top-right quick zoom + close controls (auto-inverting over art)
                    Positioned(
                      top: cornerTop,
                      right: cornerRight,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (app.curation.curatedCount > 0)
                            Builder(
                              builder: (bc) => IconButton(
                                constraints: const BoxConstraints.tightFor(width: 34, height: 36),
                                padding: EdgeInsets.zero,
                                iconSize: 19,
                                tooltip: 'Export curation ledger (${app.curation.curatedCount} curated)',
                                icon: const AdaptiveContrast(
                                  child: Icon(Symbols.ios_share, color: adaptiveInkSource),
                                ),
                                onPressed: () async {
                                  hapticTap();
                                  final json = app.curation.exportJson();
                                  var shared = false;
                                  if (PlateShare.supported) {
                                    final box = bc.findRenderObject() as RenderBox?;
                                    final from = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
                                    try {
                                      shared = await PlateShare.shareText(json, from: from);
                                    } catch (_) {}
                                  }
                                  if (!shared) {
                                    await Clipboard.setData(ClipboardData(text: json));
                                    if (bc.mounted) {
                                      ScaffoldMessenger.of(bc).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                              'Copied curation JSON (${app.curation.curatedCount} species) to clipboard.'),
                                        ),
                                      );
                                    }
                                  }
                                },
                              ),
                            ),
                          // Explicit Scroll / Zoom mode toggle (Zoom mode matches
                          // No pecking order: wheel & touch rail zoom smoothly).
                          PaperSurface(
                            borderRadius: 14,
                            opacity: 0.88,
                            padding: const EdgeInsets.all(2),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _modePill(
                                  icon: Symbols.swap_vert,
                                  label: 'Scroll',
                                  active: !_zoomMode,
                                  onTap: () {
                                    hapticTap();
                                    setState(() => _zoomMode = false);
                                  },
                                ),
                                _modePill(
                                  icon: Symbols.zoom_in,
                                  label: 'Zoom',
                                  active: _zoomMode,
                                  onTap: () {
                                    hapticTap();
                                    setState(() => _zoomMode = true);
                                  },
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 2),
                          IconButton(
                            constraints: const BoxConstraints.tightFor(width: 38, height: 38),
                            padding: EdgeInsets.zero,
                            iconSize: 22,
                            tooltip: 'Close Codex',
                            icon: const AdaptiveContrast(
                              child: Icon(Symbols.close, color: adaptiveInkSource),
                            ),
                            onPressed: () {
                              hapticTap();
                              Navigator.of(context).pop();
                            },
                          ),
                        ],
                      ),
                    ),
                    // Click-outside barrier when filter panel is open
                    if (_filterOpen)
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => setState(() => _filterOpen = false),
                        ),
                      ),
                    // Top-left unified Filters + Count + Active chips + Search + Scope + Multi-Tags + Sort
                    Positioned(
                      left: cornerLeft,
                      top: cornerTop,
                      right: cornerRight + (app.curation.curatedCount > 0 ? 210 : 176),
                      child: SpeciesSortBar(
                        open: _filterOpen,
                        sortKey: _sortKey,
                        ascending: _sortAsc,
                        itemCount: _loading ? null : items.length,
                        showLabels: _showLabels,
                        onToggleLabels: () => setState(() => _showLabels = !_showLabels),
                        searchQuery: _search,
                        onSearchChanged: (v) => setState(() => _search = v),
                        scopeOptions: _codexScopeOptions,
                        selectedScope: _scope.id,
                        onSelectScope: _setScopeById,
                        availableTags: allBirdTags,
                        selectedTagIds: _tagIds,
                        onToggleTag: _toggleTag,
                        showLikely: app.geo.ready,
                        onReset: _resetFilters,
                        adaptiveTrigger: true,
                        onToggleOpen: () => setState(() => _filterOpen = !_filterOpen),
                        onClose: () => setState(() => _filterOpen = false),
                        onSelect: (key) {
                          final opt = speciesSortOptions.firstWhere(
                            (o) => o.key == key,
                            orElse: () => speciesSortOptions.first,
                          );
                          setState(() {
                            _sortKey = opt.key;
                            _sortAsc = opt.defaultAsc;
                            _filterOpen = false;
                          });
                        },
                        onFlipDirection: () => setState(() => _sortAsc = !_sortAsc),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _modePill({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return Material(
      color: active ? ink : Colors.transparent,
      borderRadius: BorderRadius.circular(11),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: active ? paper : ink),
              const SizedBox(width: 3.5),
              Text(
                label,
                style: TextStyle(
                  fontFamily: caps,
                  fontSize: 10.5,
                  letterSpacing: 0.35,
                  color: active ? paper : ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _geoPrompt() {
    final geo = app.geo;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Symbols.my_location, size: 32, color: ink),
              const SizedBox(height: 12),
              Text(
                !geo.installed
                    ? 'Download the 7 MB location model to see which birds are likely near you today.'
                    : geo.loading
                        ? 'Working out which birds are likely in your area today…'
                        : 'Set a location in Settings or record a walk with GPS to see today\'s local birds.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 16, color: sepia),
              ),
              const SizedBox(height: 14),
              if (!geo.installed && !geo.downloading)
                FilledButton.icon(
                  onPressed: () => geo.installModel(),
                  icon: const Icon(Symbols.download, size: 18),
                  label: const Text('Download location model (7 MB)'),
                )
              else if (geo.downloading)
                SizedBox(
                  width: 200,
                  child: LinearProgressIndicator(value: geo.downloadProgress),
                ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => _setScopeById(_CodexScope.all.id),
                child: const Text('Show all species instead'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _scope == _CodexScope.heard && _search.isEmpty && _tagIds.isEmpty
                  ? 'No species heard yet. Record a walk to build your life list.'
                  : 'No species match the active filters.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 16, color: sepia),
            ),
            if (_search.isNotEmpty || _tagIds.isNotEmpty || _scope != _CodexScope.all) ...[
              const SizedBox(height: 10),
              TextButton(onPressed: _resetFilters, child: const Text('Reset filters')),
            ],
          ],
        ),
      ),
    );
  }
}

/// True 2D virtualized zoom-and-pan museum canvas for the Codex.
///
/// Mirrors the *No pecking order* interaction model across 10,000+ birds at
/// 60 fps:
/// - Smooth two-finger pinch & macOS trackpad pinch anchored at focal point
/// - 1-finger drag / mouse drag / scroll-wheel & 2-finger trackpad panning
///   with kinetic momentum
/// - Deep zoom-out (up to 24 columns on desktop / 12 columns on mobile, or all
///   birds on one screen for smaller filtered sets)
/// - Deep optical zoom-in right into a single bird's native full-res PNG
/// - Double-tap to zoom in or reset
class _ZoomableCodexCanvas extends StatefulWidget {
  const _ZoomableCodexCanvas({
    super.key,
    required this.items,
    required this.filterSignature,
    required this.art,
    required this.zoomMode,
    required this.showLabels,
    required this.showLikelihood,
    required this.likelihoodOf,
    required this.onViewportChanged,
    required this.onOpenCard,
  });

  final List<CodexSpecies> items;
  final String filterSignature;
  final Map<String, PlateArt?> art;
  final bool zoomMode;
  final bool showLabels;
  final bool showLikelihood;
  final double? Function(String sci) likelihoodOf;
  final void Function(String key, List<CodexSpecies> visible, List<CodexSpecies> prefetch) onViewportChanged;
  final ValueChanged<CodexSpecies> onOpenCard;

  @override
  State<_ZoomableCodexCanvas> createState() => _ZoomableCodexCanvasState();
}

class _ZoomableCodexCanvasState extends State<_ZoomableCodexCanvas> with SingleTickerProviderStateMixin {
  static const double _cellW = 128.0;
  static const double _cellH = 144.0;
  static const double _padH = 12.0;
  static const double _padTop = 54.0;
  static const double _padBottom = 24.0;

  double _scale = 1.0;
  Offset _pan = Offset.zero;
  bool _initialized = false;
  Size _view = Size.zero;
  int _sheetCols = 8;

  // Gesture state
  double _startScale = 1.0;
  Offset _startPan = Offset.zero;
  Offset _startFocal = Offset.zero;
  Offset _lastTapPos = Offset.zero;

  // Kinetic deceleration after pan flick
  late final Ticker _ticker;
  Offset _velocity = Offset.zero;
  Duration _lastTick = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
  }

  @override
  void didUpdateWidget(_ZoomableCodexCanvas old) {
    super.didUpdateWidget(old);
    if (old.filterSignature != widget.filterSignature || old.items.length != widget.items.length) {
      _stopMomentum();
      _initialized = false;
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _stopMomentum() {
    if (_ticker.isActive) _ticker.stop();
    _velocity = Offset.zero;
  }

  void _onTick(Duration elapsed) {
    final dt = _lastTick == Duration.zero
        ? 0.016
        : ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(0.001, 0.05);
    _lastTick = elapsed;
    if (_velocity.distance < 18) {
      _stopMomentum();
      return;
    }
    final next = _clampPan(_pan + _velocity * dt, _scale, _view);
    final decay = math.pow(0.06, dt).toDouble(); // crisp natural friction
    setState(() {
      _pan = next;
      _velocity = _velocity * decay;
    });
  }

  int _colsFor(int count, Size view) {
    if (count <= 0) return 1;
    final wide = view.width >= 720;
    final maxCols = wide ? 28 : 14;
    final minCols = wide ? 4 : 3;
    final aspect = view.height > 0 ? (view.width / view.height).clamp(0.5, 2.0) : 1.0;
    final ideal = math.sqrt(count * aspect).ceil();
    return ideal.clamp(minCols, maxCols).clamp(1, count);
  }

  int get _sheetRows => widget.items.isEmpty ? 0 : (widget.items.length + _sheetCols - 1) ~/ _sheetCols;
  double get _sheetW => _sheetCols * _cellW;
  double get _sheetH => _sheetRows * _cellH;

  double _minScaleFor(Size view) {
    final availW = math.max(80.0, view.width - _padH * 2);
    final availH = math.max(80.0, view.height - _padTop - _padBottom);
    final fitW = availW / math.max(1.0, _sheetW);
    final fitAll = math.min(fitW, availH / math.max(1.0, _sheetH));
    // Allow fitting all birds on screen when reasonably visible, or zooming way out
    // to the full 14–28 column museum tapestry (~22–28 px per bird minimum).
    final floorPx = view.width >= 720 ? 28.0 : 22.0;
    return math.max(fitAll, math.min(fitW, floorPx / _cellW)).clamp(0.15, 2.0);
  }

  double _defaultScaleFor(Size view) {
    final minS = _minScaleFor(view);
    final availW = math.max(80.0, view.width - _padH * 2);
    final targetCols = view.width >= 1100 ? 9 : (view.width >= 720 ? 6 : 4);
    final cols = math.min(_sheetCols, targetCols);
    final desired = availW / (cols * _cellW);
    return desired.clamp(minS, _maxScaleFor(view));
  }

  double _maxScaleFor(Size view) {
    // Match No pecking order's deep optical zoom so users can inspect feathers,
    // eyes, and engraving brushwork well past full-screen size at native PNG res.
    final maxSide = math.max(view.width, view.height);
    return math.max(14.0, (maxSide * 3.5) / _cellW);
  }

  Offset _clampPan(Offset raw, double scale, Size view) {
    final contentW = _sheetW * scale;
    final contentH = _sheetH * scale;
    final availW = view.width - _padH * 2;
    final availH = view.height - _padTop - _padBottom;

    double x;
    if (contentW <= availW) {
      x = (view.width - contentW) / 2;
    } else {
      final minX = view.width - _padH - contentW;
      const maxX = _padH;
      x = raw.dx.clamp(minX, maxX);
    }

    double y;
    if (contentH <= availH) {
      y = _padTop + (availH - contentH) / 2;
    } else {
      final minY = view.height - _padBottom - contentH;
      const maxY = _padTop;
      y = raw.dy.clamp(minY, maxY);
    }
    return Offset(x, y);
  }

  void _ensureCamera(Size view) {
    final cols = _colsFor(widget.items.length, view);
    final resized = (_view.width - view.width).abs() > 1 || (_view.height - view.height).abs() > 1;
    if (!_initialized || cols != _sheetCols || resized) {
      _view = view;
      _sheetCols = cols;
      if (!_initialized) {
        _scale = _defaultScaleFor(view);
        final contentW = _sheetW * _scale;
        final contentH = _sheetH * _scale;
        final availH = view.height - _padTop - _padBottom;
        _pan = _clampPan(
          Offset(
            (view.width - contentW) / 2,
            contentH <= availH ? _padTop + (availH - contentH) / 2 : _padTop,
          ),
          _scale,
          view,
        );
        _initialized = true;
      } else {
        _scale = _scale.clamp(_minScaleFor(view), _maxScaleFor(view));
        _pan = _clampPan(_pan, _scale, view);
      }
    }
  }

  /// Zoom smoothly about [focal] (defaults to viewport centre).
  void zoomBy(double factor, {Offset? focal}) {
    if (_view.isEmpty) return;
    _stopMomentum();
    final minS = _minScaleFor(_view);
    final maxS = _maxScaleFor(_view);
    final nextScale = (_scale * factor).clamp(minS, maxS);
    if ((nextScale - _scale).abs() < 0.0005) return;
    final anchor = focal ?? Offset(_view.width / 2, _view.height / 2);
    final ratio = nextScale / _scale;
    final nextPan = anchor - (anchor - _pan) * ratio;
    setState(() {
      _scale = nextScale;
      _pan = _clampPan(nextPan, nextScale, _view);
    });
  }

  void _handleDoubleTap() {
    if (_view.isEmpty) return;
    _stopMomentum();
    final defS = _defaultScaleFor(_view);
    final minS = _minScaleFor(_view);
    final maxS = _maxScaleFor(_view);
    final anchor = _lastTapPos == Offset.zero ? Offset(_view.width / 2, _view.height / 2) : _lastTapPos;
    double target;
    if (_scale > defS * 1.25) {
      target = defS;
    } else if (_scale < defS * 0.85) {
      target = defS;
    } else {
      target = (_scale * 2.4).clamp(minS, maxS);
    }
    final ratio = target / _scale;
    final nextPan = anchor - (anchor - _pan) * ratio;
    setState(() {
      _scale = target;
      _pan = _clampPan(nextPan, target, _view);
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final view = Size(box.maxWidth, box.maxHeight);
      if (view.isEmpty) return const SizedBox.shrink();
      _ensureCamera(view);

      final stepX = _cellW * _scale;
      final stepY = _cellH * _scale;
      final totalRows = _sheetRows;
      final c0 = ((-_pan.dx) / stepX).floor().clamp(0, math.max(0, _sheetCols - 1)).toInt();
      final c1 = ((view.width - _pan.dx) / stepX).ceil().clamp(0, math.max(0, _sheetCols - 1)).toInt();
      final r0 = ((-_pan.dy) / stepY).floor().clamp(0, math.max(0, totalRows - 1)).toInt();
      final r1 = ((view.height - _pan.dy) / stepY).ceil().clamp(0, math.max(0, totalRows - 1)).toInt();

      // High-res decode tier matches No pecking order: 0.0 decodes full native PNG!
      final double resScale = stepX >= 250 ? 0.0 : (stepX >= 140 ? 2.0 : 1.0);
      final showLabelNow = widget.showLabels && stepX >= 62;
      final padTile = (stepX * 0.045).clamp(1.0, 8.0);

      final visible = <CodexSpecies>[];
      final prefetch = <CodexSpecies>[];
      final children = <Widget>[];
      for (var r = r0; r <= r1; r++) {
        for (var c = c0; c <= c1; c++) {
          final idx = r * _sheetCols + c;
          if (idx >= widget.items.length) continue;
          final sp = widget.items[idx];
          visible.add(sp);
          final left = _pan.dx + c * stepX;
          final top = _pan.dy + r * stepY;
          children.add(Positioned(
            key: ValueKey(sp.sci),
            left: left + padTile,
            top: top + padTile,
            width: math.max(8.0, stepX - padTile * 2),
            height: math.max(8.0, stepY - padTile * 2),
            child: _CodexTile(
              species: sp,
              art: widget.art[sp.sci],
              loaded: widget.art.containsKey(sp.sci),
              width: math.max(8.0, stepX - padTile * 2),
              resolutionScale: resScale,
              showLabel: showLabelNow,
              likelihood: widget.showLikelihood ? widget.likelihoodOf(sp.sci) : null,
              onTap: () => widget.onOpenCard(sp),
            ),
          ));
        }
      }

      // 2-row lookahead buffer above and below so scrolling reveals ready plates.
      final pr0 = math.max(0, r0 - 2);
      final pr1 = math.min(math.max(0, totalRows - 1), r1 + 2);
      for (var r = pr0; r <= pr1; r++) {
        if (r >= r0 && r <= r1) continue;
        for (var c = c0; c <= c1; c++) {
          final idx = r * _sheetCols + c;
          if (idx < widget.items.length) prefetch.add(widget.items[idx]);
        }
      }
      final vpKey = '${widget.filterSignature}|$r0-$r1|$c0-$c1';
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onViewportChanged(vpKey, visible, prefetch);
      });

      final minS = _minScaleFor(view);
      final maxS = _maxScaleFor(view);
      final logSpan = math.log(maxS / minS);
      final sliderVal = logSpan > 0.001 ? (math.log(_scale / minS) / logSpan).clamp(0.0, 1.0) : 0.0;

      return Stack(
        children: [
          Positioned.fill(
            child: Listener(
              onPointerSignal: (event) {
                if (event is PointerScaleEvent) {
                  zoomBy(event.scale, focal: event.localPosition);
                } else if (event is PointerScrollEvent) {
                  _stopMomentum();
                  final kb = HardwareKeyboard.instance;
                  final shouldZoom = widget.zoomMode || kb.isMetaPressed || kb.isControlPressed;
                  if (shouldZoom) {
                    final factor = math.exp(-event.scrollDelta.dy * 0.0045);
                    zoomBy(factor, focal: event.localPosition);
                  } else {
                    final next = _clampPan(_pan - event.scrollDelta, _scale, _view);
                    if (next != _pan) setState(() => _pan = next);
                  }
                }
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTapDown: (d) => _lastTapPos = d.localPosition,
                onDoubleTap: _handleDoubleTap,
                onScaleStart: (d) {
                  _stopMomentum();
                  _startScale = _scale;
                  _startPan = _pan;
                  _startFocal = d.localFocalPoint;
                },
                onScaleUpdate: (d) {
                  final nextScale = (_startScale * d.scale).clamp(minS, maxS);
                  final ratio = nextScale / _startScale;
                  final focal = d.localFocalPoint;
                  final nextPan = focal - (_startFocal - _startPan) * ratio;
                  setState(() {
                    _scale = nextScale;
                    _pan = _clampPan(nextPan, nextScale, _view);
                  });
                },
                onScaleEnd: (d) {
                  final v = d.velocity.pixelsPerSecond;
                  if (v.distance > 120) {
                    _velocity = Offset(v.dx.clamp(-3200, 3200), v.dy.clamp(-3200, 3200));
                    _lastTick = Duration.zero;
                    if (!_ticker.isActive) _ticker.start();
                  }
                },
                child: ClipRect(
                  child: Stack(
                    fit: StackFit.expand,
                    children: children,
                  ),
                ),
              ),
            ),
          ),
          // Sleek one-handed vertical zoom slider on right edge when in Zoom mode
          if (widget.zoomMode)
            Positioned(
              right: 12,
              top: 0,
              bottom: 0,
              child: Center(
                child: PaperSurface(
                  borderRadius: 16,
                  opacity: 0.90,
                  padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        constraints: const BoxConstraints.tightFor(width: 30, height: 28),
                        padding: EdgeInsets.zero,
                        iconSize: 17,
                        tooltip: 'Zoom in',
                        icon: const Icon(Symbols.add, color: ink),
                        onPressed: () {
                          hapticTap();
                          zoomBy(1.55);
                        },
                      ),
                      SizedBox(
                        height: 150,
                        width: 32,
                        child: RotatedBox(
                          quarterTurns: 3,
                          child: SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: 2.5,
                              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                              activeTrackColor: madder,
                              inactiveTrackColor: rule.withValues(alpha: 0.6),
                              thumbColor: ink,
                            ),
                            child: Slider(
                              value: sliderVal,
                              onChanged: (v) {
                                final target = minS * math.exp(v * logSpan);
                                zoomBy(target / _scale);
                              },
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        constraints: const BoxConstraints.tightFor(width: 30, height: 28),
                        padding: EdgeInsets.zero,
                        iconSize: 17,
                        tooltip: 'Zoom out',
                        icon: const Icon(Symbols.remove, color: ink),
                        onPressed: () {
                          hapticTap();
                          zoomBy(1 / 1.55);
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    });
  }
}

class _CodexTile extends StatelessWidget {
  const _CodexTile({
    required this.species,
    required this.art,
    required this.loaded,
    required this.width,
    required this.resolutionScale,
    required this.showLabel,
    required this.likelihood,
    required this.onTap,
  });

  final CodexSpecies species;
  final PlateArt? art;
  final bool loaded;
  final double width;
  final double resolutionScale;
  final bool showLabel;
  final double? likelihood;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final compact = width < 56;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(
          children: [
            Expanded(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (art != null)
                    PlateImage(art: art!, width: resolutionScale == 0.0 ? 0 : width * resolutionScale)
                  else
                    Center(
                      child: compact
                          ? Container(
                              width: math.max(8, width * 0.55),
                              height: math.max(8, width * 0.42),
                              decoration: BoxDecoration(
                                color: paperDeep.withValues(alpha: loaded ? 0.55 : 0.30),
                                borderRadius: BorderRadius.circular(12),
                              ),
                            )
                          : Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: paperDeep.withValues(alpha: loaded ? 0.45 : 0.25),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(color: rule.withValues(alpha: 0.55)),
                              ),
                              child: Text(
                                species.common,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontFamily: serif,
                                  fontStyle: FontStyle.italic,
                                  fontSize: (width * 0.11).clamp(9.5, 13.0),
                                  color: loaded ? ink : sepia.withValues(alpha: 0.7),
                                ),
                              ),
                            ),
                    ),
                  if (species.heard && !compact)
                    const Positioned(
                      top: 3,
                      right: 3,
                      child: Icon(Symbols.favorite, fill: 1.0, size: 12.5, color: madder),
                    ),
                ],
              ),
            ),
            if (showLabel) ...[
              const SizedBox(height: 2),
              Text(
                species.common,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: serif,
                  fontSize: (width * 0.105).clamp(10.0, 14.0),
                  height: 1.15,
                  color: ink,
                ),
              ),
              if (likelihood != null && width >= 88)
                Text(
                  GeoAdvisor.likelihoodLabel(likelihood!),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: serif,
                    fontStyle: FontStyle.italic,
                    fontSize: 10.5,
                    height: 1.15,
                    color: sepia,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Card source for Codex species that have not been heard locally yet.
class _CodexCard implements CardSource {
  const _CodexCard(this.species);

  final CodexSpecies species;

  @override
  String get sci => species.sci;

  @override
  String get common => species.common;

  @override
  List<(String, String)> get rows => const [('Status', 'Not heard by you yet')];

  @override
  Future<List<(String, String)>> moreRows() async => const [];

  @override
  Future<({List<int> hours, String label})?> hours() async => null;

  @override
  Future<List<({DateTime day, int count})>?> trend() async => null;

  @override
  Future<List<CardRecording>> recordings() async => const [];
}
