import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_symbols_icons/symbols.dart';

import '../app_state.dart';
import '../engine/geo_advisor.dart';
import '../main.dart' show caps, ink, madder, paper, paperDeep, rule, sepia, serif;
import '../ui/paper_surface.dart';
import 'bird_card.dart';
import 'bird_tags.dart';
import 'codex_catalog.dart';
import 'collage_view.dart' show PaperBackground, PlateImage;
import 'index_view.dart' show thousands;
import 'plate_library.dart';
import 'species_sort.dart';
import 'species_traits.dart';

enum _CodexScope {
  likely('Likely today'),
  heard('Heard by me'),
  plates('Vintage plates'),
  all('All species');

  const _CodexScope(this.label);
  final String label;
}

/// Full species database museum gallery ("Codex"), opened from the Menu.
///
/// Renders up to 10,000+ species smoothly at 60 fps via a virtualized
/// museum grid with adjustable zoom density, lazy viewport plate loading,
/// per-view Search + Sort + Labels + Bird Tags, and on-device "Likely today"
/// ranking powered by [GeoAdvisor].
class CodexScreen extends StatefulWidget {
  const CodexScreen({
    super.key,
    required this.app,
    required this.lib,
    required this.traits,
    this.initialTagId,
    this.extraSpecies = const [],
    this.stationPlace,
    this.stationName,
  });

  final AppState app;
  final PlateLibrary lib;
  final SpeciesTraits traits;
  final String? initialTagId;
  final List<({String sci, String common, int count, DateTime? last})> extraSpecies;
  final (double, double)? stationPlace;
  final String? stationName;

  static Future<void> open(
    BuildContext context, {
    required AppState app,
    required PlateLibrary lib,
    required SpeciesTraits traits,
    String? initialTagId,
    List<({String sci, String common, int count, DateTime? last})> extraSpecies = const [],
    (double, double)? stationPlace,
    String? stationName,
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
        extraSpecies: extraSpecies,
        stationPlace: stationPlace,
        stationName: stationName,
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
  String? _tagId;
  bool _showLabels = true;
  late String _sortKey;
  late bool _sortAsc;

  /// Responsive column density offset (-2 = larger birds, +3 = denser wall).
  int _densityOffset = 0;

  // Lazy viewport plate cache & concurrency-capped queue.
  final Map<String, PlateArt?> _art = {};
  final Set<String> _queued = {};
  final List<CodexSpecies> _queue = [];
  int _inFlight = 0;
  static const _maxConcurrentPlates = 6;

  AppState get app => widget.app;
  PlateStyle get _style => PlateStyle.named(app.settings.nativePlateStyle);

  @override
  void initState() {
    super.initState();
    _tagId = widget.initialTagId;
    if (_tagId == 'likely') {
      _scope = _CodexScope.likely;
      _sortKey = 'likely';
      _sortAsc = false;
    } else if (_tagId == 'heard') {
      _scope = _CodexScope.heard;
      _sortKey = 'calls';
      _sortAsc = false;
    } else if (app.geo.ready && _tagId == null) {
      _scope = _CodexScope.likely;
      _sortKey = 'likely';
      _sortAsc = false;
    } else {
      _scope = _tagId != null ? _CodexScope.all : _CodexScope.plates;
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
      // If user opened Codex with no specific tag and GeoAdvisor finished
      // loading today's probabilities, land straight on Likely today.
      if (widget.initialTagId == null && app.geo.ready && _scope == _CodexScope.plates) {
        _scope = _CodexScope.likely;
        _sortKey = 'likely';
        _sortAsc = false;
      } else if (_scope == _CodexScope.plates && widget.lib.cutoutCount == 0) {
        _scope = _CodexScope.all;
      }
    });
  }

  void _requestPlate(CodexSpecies sp) {
    if (_art.containsKey(sp.sci) || !_queued.add(sp.sci)) return;
    // Keep queue bounded to nearby viewport items so fast scrolling stays snappy.
    if (_queue.length > 48) {
      final dropped = _queue.removeAt(0);
      _queued.remove(dropped.sci);
    }
    _queue.add(sp);
    _drainPlates();
  }

  void _drainPlates() {
    while (_inFlight < _maxConcurrentPlates && _queue.isNotEmpty) {
      final sp = _queue.removeLast(); // LIFO prioritizes what is currently on screen
      _inFlight++;
      widget.lib.plateFor(sp.sci, sp.common, _style).then((art) {
        _inFlight--;
        _queued.remove(sp.sci);
        if (mounted) setState(() => _art[sp.sci] = art);
        _drainPlates();
      });
    }
  }

  void _resetFilters() {
    setState(() {
      _search = '';
      _tagId = null;
      _showLabels = true;
      _sortKey = _scope == _CodexScope.likely && app.geo.ready ? 'likely' : 'name';
      _sortAsc = _sortKey != 'likely';
    });
  }

  void _setScope(_CodexScope next) {
    hapticTap();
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

  List<CodexSpecies> _visibleSpecies() {
    final geo = app.geo;
    // 1. Scope filter
    Iterable<CodexSpecies> list = switch (_scope) {
      _CodexScope.likely => geo.ready
          ? _all.where((s) => (geo.likelihoodToday(s.sci) ?? 0) >= 0.03)
          : const <CodexSpecies>[],
      _CodexScope.heard => _all.where((s) => s.heard),
      _CodexScope.plates => _all.where((s) => widget.lib.hasCutout(s.sci)),
      _CodexScope.all => _all,
    };

    // 2. Tag filter
    if (_tagId != null) {
      list = list.where((s) => speciesMatchesTag(
            tagId: _tagId!,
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

    BirdCard.show(
      context,
      BirdCard(
        lib: widget.lib,
        style: _style,
        source: source,
        art: _art[sp.sci],
        traits: widget.traits,
        geo: app.geo,
        heardByMe: sp.heard,
        stationPlace: widget.stationPlace,
        stationName: widget.stationName,
        onSelectTag: (tag) {
          if (!mounted) return;
          setState(() {
            _tagId = tag.id;
            if (tag.id == 'likely') _scope = _CodexScope.likely;
            if (tag.id == 'heard') _scope = _CodexScope.heard;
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
    final cornerBottom = pad.bottom > 0 ? 18.0 : 12.0;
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
              listenable: Listenable.merge([app.geo, app.models, widget.traits]),
              builder: (context, _) {
                final items = _visibleSpecies();
                final activeTag = birdTagById(_tagId);
                return Stack(
                  children: [
                    // Main virtualized museum gallery
                    Positioned.fill(
                      child: LayoutBuilder(builder: (context, box) {
                        if (_loading) {
                          return const Center(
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
                          );
                        }
                        if (_scope == _CodexScope.likely && !app.geo.ready) {
                          return _geoPrompt();
                        }
                        if (items.isEmpty) {
                          return _emptyState();
                        }
                        final baseCols = box.maxWidth >= 1200
                            ? 8
                            : box.maxWidth >= 860
                                ? 6
                                : box.maxWidth >= 560
                                    ? 4
                                    : 3;
                        final cols = (baseCols + _densityOffset).clamp(2, 11);
                        final tileWidth = (box.maxWidth - 24) / cols;
                        return GridView.builder(
                          padding: EdgeInsets.fromLTRB(12, cornerTop + 58, 12, cornerBottom + 56),
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: cols,
                            mainAxisSpacing: 10,
                            crossAxisSpacing: 8,
                            childAspectRatio: _showLabels ? 0.78 : 0.90,
                          ),
                          itemCount: items.length,
                          itemBuilder: (context, idx) {
                            final sp = items[idx];
                            _requestPlate(sp);
                            return _CodexTile(
                              species: sp,
                              art: _art[sp.sci],
                              loaded: _art.containsKey(sp.sci),
                              width: tileWidth,
                              showLabel: _showLabels,
                              likelihood: _scope == _CodexScope.likely ? app.geo.likelihoodToday(sp.sci) : null,
                              onTap: () => _openCard(sp),
                            );
                          },
                        );
                      }),
                    ),
                    // Top-center scope bar
                    Positioned(
                      top: cornerTop + 2,
                      left: cornerLeft + 46,
                      right: cornerRight + 116,
                      child: Center(
                        child: PaperSurface(
                          borderRadius: 14,
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final sc in _CodexScope.values) _scopeTab(sc),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Top-right density zoom + close controls (auto-inverting over art)
                    Positioned(
                      top: cornerTop,
                      right: cornerRight,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            constraints: const BoxConstraints.tightFor(width: 34, height: 36),
                            padding: EdgeInsets.zero,
                            iconSize: 19,
                            tooltip: 'Larger birds',
                            icon: AdaptiveContrast(
                              child: Icon(Symbols.zoom_in, color: adaptiveInkSource),
                            ),
                            onPressed: _densityOffset > -2
                                ? () {
                                    hapticTap();
                                    setState(() => _densityOffset--);
                                  }
                                : null,
                          ),
                          IconButton(
                            constraints: const BoxConstraints.tightFor(width: 34, height: 36),
                            padding: EdgeInsets.zero,
                            iconSize: 19,
                            tooltip: 'More birds per row',
                            icon: AdaptiveContrast(
                              child: Icon(Symbols.zoom_out, color: adaptiveInkSource),
                            ),
                            onPressed: _densityOffset < 3
                                ? () {
                                    hapticTap();
                                    setState(() => _densityOffset++);
                                  }
                                : null,
                          ),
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
                    // Top-left per-view Filters + Search + Bird Tags
                    Positioned(
                      left: cornerLeft,
                      top: cornerTop,
                      right: cornerRight + 48,
                      child: SpeciesSortBar(
                        open: _filterOpen,
                        sortKey: _sortKey,
                        ascending: _sortAsc,
                        showLabels: _showLabels,
                        onToggleLabels: () => setState(() => _showLabels = !_showLabels),
                        searchQuery: _search,
                        onSearchChanged: (v) => setState(() => _search = v),
                        availableTags: allBirdTags,
                        selectedTagId: _tagId,
                        onSelectTag: (id) => setState(() => _tagId = id),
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
                    // Bottom subtle count + active tag pill
                    if (!_loading)
                      Positioned(
                        left: cornerLeft,
                        right: cornerRight,
                        bottom: cornerBottom,
                        child: IgnorePointer(
                          ignoring: activeTag == null && _search.trim().isEmpty,
                          child: Center(
                            child: PaperSurface(
                              borderRadius: 14,
                              opacity: 0.88,
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Codex - ${thousands(items.length)}',
                                    style: const TextStyle(
                                      fontFamily: caps,
                                      fontSize: 12,
                                      letterSpacing: 0.5,
                                      color: ink,
                                    ),
                                  ),
                                  if (activeTag != null) ...[
                                    const SizedBox(width: 8),
                                    GestureDetector(
                                      onTap: () {
                                        hapticTap();
                                        setState(() => _tagId = null);
                                      },
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(activeTag.icon, size: 13.5, color: madder),
                                          const SizedBox(width: 3),
                                          Text(
                                            activeTag.label,
                                            style: const TextStyle(
                                              fontFamily: caps,
                                              fontSize: 11.5,
                                              color: madder,
                                            ),
                                          ),
                                          const SizedBox(width: 2),
                                          const Icon(Symbols.close, size: 13, color: madder),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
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

  Widget _scopeTab(_CodexScope sc) {
    final on = _scope == sc;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      hoverColor: ink.withValues(alpha: 0.08),
      onTap: () => _setScope(sc),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: on
            ? const BoxDecoration(border: Border(bottom: BorderSide(color: madder, width: 1.8)))
            : null,
        child: Text(
          sc.label,
          style: TextStyle(
            fontFamily: caps,
            fontSize: 11.5,
            letterSpacing: 0.4,
            color: on ? ink : sepia,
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
                onPressed: () => _setScope(_CodexScope.plates),
                child: const Text('Browse vintage plates instead'),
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
              _scope == _CodexScope.heard && _search.isEmpty && _tagId == null
                  ? 'No species heard yet. Record a walk to build your life list.'
                  : 'No species match the current filter.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 16, color: sepia),
            ),
            if (_search.isNotEmpty || _tagId != null) ...[
              const SizedBox(height: 10),
              TextButton(onPressed: _resetFilters, child: const Text('Reset filters')),
            ],
          ],
        ),
      ),
    );
  }
}

class _CodexTile extends StatelessWidget {
  const _CodexTile({
    required this.species,
    required this.art,
    required this.loaded,
    required this.width,
    required this.showLabel,
    required this.likelihood,
    required this.onTap,
  });

  final CodexSpecies species;
  final PlateArt? art;
  final bool loaded;
  final double width;
  final bool showLabel;
  final double? likelihood;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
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
                    AnimatedOpacity(
                      opacity: 1.0,
                      duration: const Duration(milliseconds: 220),
                      child: PlateImage(art: art!, width: width),
                    )
                  else
                    Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: paperDeep.withValues(alpha: loaded ? 0.45 : 0.25),
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(color: rule.withValues(alpha: 0.6)),
                        ),
                        child: Text(
                          species.common,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: serif,
                            fontStyle: FontStyle.italic,
                            fontSize: 12,
                            color: loaded ? ink : sepia.withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                    ),
                  if (species.heard)
                    Positioned(
                      top: 2,
                      right: 2,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: paper.withValues(alpha: 0.85),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Symbols.favorite, fill: 1.0, size: 11, color: madder),
                      ),
                    ),
                ],
              ),
            ),
            if (showLabel) ...[
              const SizedBox(height: 3),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: paper.withValues(alpha: 0.90),
                  border: Border.all(color: rule.withValues(alpha: 0.75), width: 0.8),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  likelihood != null
                      ? '${species.common} · ${(likelihood! * 100).round()}%'
                      : species.common,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: serif,
                    fontStyle: FontStyle.italic,
                    fontSize: 11.5,
                    height: 1.15,
                    color: ink,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Particulars for a Codex species the user has not heard locally yet.
class _CodexCard implements CardSource {
  _CodexCard(this.sp);

  final CodexSpecies sp;

  @override
  String get sci => sp.sci;
  @override
  String get common => sp.common;
  @override
  List<(String, String)> get rows => const [
        ('Status', 'Not yet heard on your walks'),
      ];
  @override
  Future<List<(String, String)>> moreRows() async => const [];
  @override
  Future<({List<int> hours, String label})?> hours() async => null;
  @override
  Future<List<({DateTime day, int count})>?> trend() async => null;
  @override
  Future<List<CardRecording>> recordings() async => const [];
}
