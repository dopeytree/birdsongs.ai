import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_symbols_icons/symbols.dart';
import 'package:plate_share/plate_share.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_state.dart';
import '../engine/bird_speech.dart';
import '../engine/listen_engine.dart';
import '../engine/model_catalog.dart';
import '../main.dart' show caps, heartRed, ink, madder, paper, paperDeep, rule, sepia, serif;
import '../native/collage_view.dart' show PlateImage;
import '../native/index_view.dart' show indexHeadingStyles;
import '../native/plate_library.dart' show PlateArt;
import '../native/station_filter.dart';
import '../settings.dart';
import '../store/app_diagnostics.dart';
import '../store/detection_store.dart';
import '../store/pack_manager.dart';
import 'format.dart';
import 'paper_surface.dart';
import 'splash.dart' show Cardinal, SupportQuote;
import 'station_editor.dart';
import 'station_history.dart';

enum _SettingsTab {
  display('Display', Symbols.palette),
  stations('Stations', Symbols.sensors),
  listening('Listening', Symbols.mic),
  models('Models', Symbols.psychology),
  location('Location', Symbols.location_on),
  data('Data', Symbols.storage),
  about('About', Symbols.info);

  const _SettingsTab(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Everything that isn't the plate: where birds come from, listening,
/// models, the location filter and stored data. Opened from the plate's
/// menu button.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.app,
    this.onGoHome,
    this.onOpenMap,
    this.onOpenCalendar,
    this.onOpenSonograph,
    this.onOpenJournal,
    this.onOpenCodex,
    this.onOpenSpotlight,
    this.onOpenGallery,
    this.onOpenBestSession,
    this.onOpenSummary,
    this.onOpenFilters,
    this.filtersActive = false,
    this.labelsOn = false,
    this.onToggleLabels,
    this.onOpenWeather,
    this.onStartBirdWatch,
    this.watchRemaining,
    this.latestBird,
    this.loadLatestArt,
    this.onOpenLatestBird,
  });

  final AppState app;
  final VoidCallback? onGoHome;
  final VoidCallback? onOpenMap;
  final VoidCallback? onOpenCalendar;
  final VoidCallback? onOpenSonograph;
  final VoidCallback? onOpenJournal;
  final VoidCallback? onOpenCodex;
  final VoidCallback? onOpenSpotlight;
  final VoidCallback? onOpenGallery;
  final VoidCallback? onOpenBestSession;
  final VoidCallback? onOpenSummary;
  final VoidCallback? onOpenFilters;
  final bool filtersActive;
  final bool labelsOn;
  final VoidCallback? onToggleLabels;
  final VoidCallback? onOpenWeather;
  final VoidCallback? onStartBirdWatch;
  final Duration? Function()? watchRemaining;
  final ({String sci, String common, PlateArt? art})? latestBird;
  final Future<PlateArt?> Function(String sci, String common)? loadLatestArt;
  final VoidCallback? onOpenLatestBird;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String? _testNotifyStatus;
  late final TextEditingController _lat;
  late final TextEditingController _lon;
  late final TextEditingController _codexUrl;
  late final TextEditingController _verifier;
  final _ignoreAdd = TextEditingController();
  _SettingsTab? _tab;
  bool _settingsOpen = false;
  bool _converting = false;
  String? _convertNote;
  bool _syncingCodex = false;
  String? _codexSyncNote;
  late bool _labelsOn;
  PlateArt? _latestArt;
  Timer? _watchTick;

  bool get _vadDownloading => app.models.isDownloadingFile(sileroVadModel);
  double? get _vadDownloadProgress => app.models.fileProgress(sileroVadModel);
  String? get _vadDownloadError => app.models.fileError(sileroVadModel);

  AppState get app => widget.app;
  Settings get s => app.settings;

  @override
  void initState() {
    super.initState();
    unawaited(app.speech.checkSupported());
    _labelsOn = widget.labelsOn;
    _latestArt = widget.latestBird?.art;
    _loadLatestBirdArt();
    if (widget.watchRemaining != null) {
      _watchTick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
    _lat = TextEditingController(text: s.latitude?.toString() ?? '');
    _lon = TextEditingController(text: s.longitude?.toString() ?? '');
    _codexUrl = TextEditingController(text: s.codexServerUrl);
    _verifier = TextEditingController(text: s.verifierName);
  }

  Future<void> _loadLatestBirdArt() async {
    final bird = widget.latestBird;
    final loader = widget.loadLatestArt;
    if (bird == null || _latestArt != null || loader == null) return;
    try {
      final art = await loader(bird.sci, bird.common);
      if (mounted && art != null) setState(() => _latestArt = art);
    } catch (_) {}
  }

  @override
  void dispose() {
    _watchTick?.cancel();
    _lat.dispose();
    _lon.dispose();
    _codexUrl.dispose();
    _verifier.dispose();
    _ignoreAdd.dispose();
    super.dispose();
  }

  void _saveVerifier() {
    final trimmed = _verifier.text.trim();
    if (trimmed != s.verifierName) {
      s.update((x) => x.verifierName = trimmed);
    }
  }

  void _saveCodexUrl() {
    final raw = _codexUrl.text.trim();
    s.update((x) => x.codexServerUrl = raw);
    setState(() {
      _codexSyncNote = raw.isEmpty ? 'Codex server cleared (using GitHub & Commons).' : 'Saved ${s.codexServerBase}.';
    });
  }

  Future<void> _syncCodexServer() async {
    final url = s.codexServerBase;
    if (_syncingCodex || url.isEmpty) return;
    setState(() {
      _syncingCodex = true;
      _codexSyncNote = 'Syncing curation with $url…';
    });
    final res = await app.curation.syncWithCodexServer(url);
    if (!mounted) return;
    setState(() {
      _syncingCodex = false;
      _codexSyncNote = res.message;
    });
  }

  void _addIgnored() {
    final term = _ignoreAdd.text.trim();
    if (term.isEmpty) return;
    final exists = s.ignoredSpecies.any((x) => x.toLowerCase() == term.toLowerCase());
    if (!exists) {
      s.update((x) => x.ignoredSpecies = [...x.ignoredSpecies, term]);
    }
    _ignoreAdd.clear();
  }

  void _saveLocation() => s.update((x) {
        x.latitude = double.tryParse(_lat.text.trim());
        x.longitude = double.tryParse(_lon.text.trim());
      });

  /// Finds the local session with the highest distinct (non-ignored) species count.
  ({Session session, int species})? _bestLocalSession() {
    final model = s.plateModel;
    Session? best;
    var bestCount = 0;
    for (final ses in app.store.sessions) {
      final count = {
        for (final d in app.store.forPlate(model, session: ses))
          if (!s.isIgnoredSpecies(d.common, d.sci)) d.sci
      }.length;
      if (count > bestCount || (count == bestCount && count > 0 && best != null && ses.start.isAfter(best.start))) {
        best = ses;
        bestCount = count;
      }
    }
    return best == null ? null : (session: best, species: bestCount);
  }

  Widget _quickTogglePill(BuildContext context) {
    final segments = <Widget>[];
    void addSeg({
      required IconData icon,
      required String tooltip,
      required bool active,
      required VoidCallback onTap,
    }) {
      if (segments.isNotEmpty) {
        segments.add(Container(width: 1, height: 14, color: rule.withValues(alpha: 0.55)));
      }
      segments.add(
        Tooltip(
          message: tooltip,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () {
                hapticTap();
                onTap();
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                width: 30,
                height: 28,
                color: active ? ink : Colors.transparent,
                alignment: Alignment.center,
                child: Icon(
                  icon,
                  size: 16.5,
                  fill: active ? 1.0 : 0.0,
                  color: active ? paper : ink,
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (widget.onOpenSummary != null) {
      addSeg(
        icon: Symbols.article,
        tooltip: 'Summary',
        active: false,
        onTap: () {
          Navigator.of(context).pop();
          widget.onOpenSummary!();
        },
      );
    }
    if (widget.onOpenFilters != null) {
      addSeg(
        icon: Symbols.filter_list,
        tooltip: 'Filters',
        active: widget.filtersActive,
        onTap: () {
          Navigator.of(context).pop();
          widget.onOpenFilters!();
        },
      );
    }
    if (widget.onToggleLabels != null) {
      addSeg(
        icon: Symbols.label,
        tooltip: _labelsOn ? 'Hide bird labels' : 'Show bird labels',
        active: _labelsOn,
        onTap: () {
          setState(() => _labelsOn = !_labelsOn);
          widget.onToggleLabels!();
        },
      );
    }
    return Container(
      height: 28,
      decoration: BoxDecoration(
        color: paperDeep.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: rule.withValues(alpha: 0.75)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(mainAxisSize: MainAxisSize.min, children: segments),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasQuickToggles =
        widget.onOpenSummary != null || widget.onOpenFilters != null || widget.onToggleLabels != null;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        centerTitle: true,
        leadingWidth: hasQuickToggles ? 112 : null,
        leading: hasQuickToggles
            ? Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _quickTogglePill(context),
                ),
              )
            : null,
        title: const Text(
          'birdsongs.ai',
          style: TextStyle(fontFamily: caps, fontSize: 18, letterSpacing: 1.0, color: ink),
        ),
        actions: [
          IconButton(
            tooltip: 'Close',
            icon: const Icon(Symbols.close),
            onPressed: () {
              hapticTap();
              Navigator.of(context).pop();
            },
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          // Use the actual panel width (e.g. 420 px inside the desktop sidebar,
          // or full screen on mobile) so sidebar and mobile show the exact same
          // settings without squishing.
          final side = ((constraints.maxWidth - 680) / 2).clamp(16.0, 400.0);
          return ListenableBuilder(
            listenable: Listenable.merge([s, app.engine, app.models, app.store, app.journal, app.updates, app.icloud, app.packs]),
            builder: (context, _) {
              final listen = s.mode == AppMode.listen;
              final best = _bestLocalSession();
              final hideLatestForKeyboard =
                  _settingsOpen && (MediaQuery.viewInsetsOf(context).bottom > 0 || constraints.maxHeight < 420);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.latestBird != null && !hideLatestForKeyboard)
                    _latestBirdCard(
                      context,
                      side,
                      maxWidth: constraints.maxWidth,
                      maxHeight: constraints.maxHeight,
                      expanded: !_settingsOpen,
                    ),
                  if (!_settingsOpen)
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, menuBox) => SingleChildScrollView(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(minHeight: menuBox.maxHeight),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const SizedBox(height: 8),
                                _quickLaunchBar(context, side, best),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                                  child: MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () {
                                        hapticTap();
                                        setState(() {
                                          _settingsOpen = true;
                                          _tab = _SettingsTab.about;
                                        });
                                      },
                                      child: const Padding(
                                        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                        child: Text(
                                          'about',
                                          style: TextStyle(
                                            fontFamily: serif,
                                            fontStyle: FontStyle.italic,
                                            fontSize: 13,
                                            color: sepia,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    )
                  else
                    Expanded(
                      child: Container(
                        margin: EdgeInsets.fromLTRB(side, 2, side, 16),
                        decoration: BoxDecoration(
                          color: paper,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: rule.withValues(alpha: 0.75)),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 10, 6, 4),
                              child: Row(
                                children: [
                                  const Expanded(
                                    child: Text(
                                      'Settings',
                                      style: TextStyle(fontFamily: caps, fontSize: 13, letterSpacing: 0.9, color: ink),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Close settings',
                                    icon: const Icon(Symbols.close, size: 19, color: ink),
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                    onPressed: () {
                                      hapticTap();
                                      setState(() {
                                        _settingsOpen = false;
                                        _tab = null;
                                      });
                                    },
                                  ),
                                ],
                              ),
                            ),
                            _iconBar(12),
                            Divider(height: 1, color: rule.withValues(alpha: 0.45)),
                            Expanded(
                              child: ListView(
                                padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
                                children: _tabBody(context, listen),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _latestBirdCard(
    BuildContext context,
    double side, {
    required double maxWidth,
    required double maxHeight,
    required bool expanded,
  }) {
    final bird = widget.latestBird!;
    final art = _latestArt ?? bird.art;
    final imgW = expanded ? (maxWidth - side * 2 - 24).clamp(240.0, 520.0).toDouble() : 240.0;
    final imgH = expanded ? (maxHeight * 0.36).clamp(190.0, 380.0).toDouble() : 148.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(side, expanded ? 12 : 10, side, expanded ? 8 : 6),
      child: Center(
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          hoverColor: ink.withValues(alpha: 0.05),
          highlightColor: ink.withValues(alpha: 0.08),
          onTap: widget.onOpenLatestBird == null
              ? null
              : () {
                  hapticTap();
                  Navigator.of(context).pop();
                  widget.onOpenLatestBird!();
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: imgW,
                  height: imgH,
                  child: art == null
                      ? const Center(child: Icon(Symbols.flutter_dash, size: 42, color: sepia))
                      : FittedBox(
                          fit: BoxFit.contain,
                          child: PlateImage(
                            art: art,
                            width: imgW,
                            animate: s.nativeAnimatedPlates == 'all',
                          ),
                        ),
                ),
                const SizedBox(height: 6),
                Text(
                  bird.common,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontFamily: serif, fontSize: 18, height: 1.2, color: ink),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _quickLaunchBar(BuildContext context, double side, ({Session session, int species})? best) {
    Widget tile({
      IconData? icon,
      Widget? iconWidget,
      required String label,
      String? badge,
      Color? iconColor,
      bool fillIcon = false,
      required VoidCallback onTap,
    }) {
      return Material(
        color: paperDeep.withValues(alpha: 0.38),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          hoverColor: ink.withValues(alpha: 0.08),
          highlightColor: ink.withValues(alpha: 0.12),
          onTap: () {
            hapticTap();
            onTap();
          },
          child: SizedBox(
            height: 62,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      iconWidget ?? Icon(icon, size: 21, color: iconColor ?? ink, fill: fillIcon ? 1.0 : 0.0),
                      if (badge != null && badge.isNotEmpty) ...[
                        const SizedBox(width: 5),
                        Text(
                          badge,
                          style: const TextStyle(
                            fontFamily: serif,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: ink,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontFamily: caps, fontSize: 11.5, letterSpacing: 0.4, color: ink),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final journalCount = app.journal.activeCount(s);
    final tiles = <Widget>[
      tile(
        icon: Symbols.home,
        label: 'Home',
        onTap: () {
          Navigator.of(context).pop();
          if (widget.onGoHome != null) {
            widget.onGoHome!();
          } else {
            s.update((x) {
              x.plateMode = defaultPlateMode;
              x.nativeSizeBy = x.mode == AppMode.station ? 'calls' : 'time';
            });
          }
        },
      ),
      if (widget.onOpenJournal != null)
        tile(
          icon: Symbols.favorite,
          iconColor: heartRed,
          fillIcon: true,
          badge: journalCount > 0 ? '$journalCount' : null,
          label: 'Field Notes',
          onTap: () {
            Navigator.of(context).pop();
            widget.onOpenJournal!();
          },
        ),
      if (widget.onOpenCalendar != null)
        tile(
          icon: Symbols.calendar_today,
          label: 'Calendar',
          onTap: () {
            Navigator.of(context).pop();
            widget.onOpenCalendar!();
          },
        ),
      if (widget.onOpenSonograph != null)
        tile(
          icon: Symbols.graphic_eq,
          label: 'Sonograph',
          onTap: () {
            Navigator.of(context).pop();
            widget.onOpenSonograph!();
          },
        ),
      if (widget.onOpenSummary != null)
        tile(
          icon: Symbols.article,
          label: 'Summary',
          onTap: () {
            Navigator.of(context).pop();
            widget.onOpenSummary!();
          },
        ),
      if (widget.onOpenGallery != null)
        tile(
          iconWidget: Image.asset(
            'assets/icons/species/species.png',
            width: 22,
            height: 22,
            color: ink,
            colorBlendMode: BlendMode.srcIn,
            filterQuality: FilterQuality.high,
          ),
          label: 'Finds',
          onTap: () {
            Navigator.of(context).pop();
            widget.onOpenGallery!();
          },
        ),
      if (best != null)
        tile(
          icon: Symbols.emoji_events,
          label: 'Best walk',
          onTap: () {
            Navigator.of(context).pop();
            if (widget.onOpenBestSession != null) {
              widget.onOpenBestSession!();
            } else {
              app.store.select(best.session);
              s.update((x) {
                x.mode = AppMode.listen;
                x.plateMode = defaultPlateMode;
                x.nativeSizeBy = 'time';
              });
            }
          },
        ),
      if (widget.onOpenMap != null)
        tile(
          icon: Symbols.map,
          label: 'Map',
          onTap: () {
            Navigator.of(context).pop();
            widget.onOpenMap!();
          },
        ),
      if (widget.onOpenSpotlight != null)
        tile(
          icon: Symbols.workspace_premium,
          label: s.mode == AppMode.station ? 'Most heard' : 'Recent & heard',
          onTap: () {
            Navigator.of(context).pop();
            widget.onOpenSpotlight!();
          },
        ),
      if (widget.onOpenWeather != null)
        tile(
          icon: Symbols.partly_cloudy_day,
          label: 'Weather',
          onTap: () {
            Navigator.of(context).pop();
            widget.onOpenWeather!();
          },
        ),
      if (widget.onStartBirdWatch != null) ...[
        () {
          final rem = widget.watchRemaining?.call();
          return tile(
            icon: Symbols.self_improvement,
            iconColor: rem != null ? heartRed : ink,
            badge: rem != null ? '${math.max(1, rem.inMinutes)}m' : null,
            label: 'Hour',
            onTap: () {
              Navigator.of(context).pop();
              widget.onStartBirdWatch!();
            },
          );
        }(),
      ],
      if (widget.onOpenCodex != null)
        tile(
          icon: Symbols.menu_book,
          label: 'Codex',
          onTap: () {
            Navigator.of(context).pop();
            widget.onOpenCodex!();
          },
        ),
      tile(
        icon: Symbols.settings,
        label: 'Settings',
        onTap: () {
          setState(() {
            _settingsOpen = true;
            _tab ??= _SettingsTab.values.first;
          });
        },
      ),
    ];

    final rows = <List<Widget>>[
      for (var i = 0; i < tiles.length; i += 3)
        tiles.sublist(i, math.min(i + 3, tiles.length)),
    ];

    Widget rowOf(List<Widget> items) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < 3; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(child: i < items.length ? items[i] : const SizedBox.shrink()),
            ],
          ],
        );

    return Padding(
      padding: EdgeInsets.fromLTRB(side, 6, side, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            rowOf(rows[i]),
          ],
        ],
      ),
    );
  }

  Widget _iconBar(double side) {
    return Container(
      color: paper,
      padding: EdgeInsets.symmetric(horizontal: side - 4, vertical: 6),
      child: Wrap(
        spacing: 2,
        runSpacing: 4,
        alignment: WrapAlignment.spaceBetween,
        children: [
          for (final tab in _SettingsTab.values)
            _iconButton(tab),
        ],
      ),
    );
  }

  Widget _iconButton(_SettingsTab tab) {
    final active = _tab == tab;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      hoverColor: ink.withValues(alpha: 0.08),
      highlightColor: ink.withValues(alpha: 0.12),
      onTap: () {
        hapticTap();
        setState(() => _tab = _tab == tab ? null : tab);
      },
      child: Container(
        width: 46,
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        decoration: active
            ? const BoxDecoration(
                border: Border(bottom: BorderSide(color: ink, width: 2)),
              )
            : null,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(tab.icon, size: 20, color: active ? ink : ink.withValues(alpha: 0.55)),
            const SizedBox(height: 2),
            Text(
              tab.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: caps,
                fontSize: 9.5,
                letterSpacing: 0.2,
                color: active ? ink : ink.withValues(alpha: 0.68),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _tabBody(BuildContext context, bool listen) {
    final tab = _tab;
    if (tab == null) return const [];
    return switch (tab) {
        _SettingsTab.display => [
            _flutterDisplaySection(context, open: true),
            const Divider(height: 20, color: rule),
            _section(
              context,
              'Map',
              summary: 'Landmarks, bird pins and style',
              [_mapSection(context, open: true)],
            ),
          ],
        _SettingsTab.stations => [
            _remote(context),
            if (s.stations.isNotEmpty) ...[
              const Divider(height: 24, color: rule),
              _section(
                context,
                'Station history',
                summary: 'Days kept on this device, and the log',
                open: true,
                [StationHistory(root: app.store.root, stations: s.stations)],
              ),
            ],
          ],
        _SettingsTab.listening => [
            _listening(context, open: true),
          ],
        _SettingsTab.models => [
            _models(context, open: true),
          ],
        _SettingsTab.location => [
            _location(context, open: true),
          ],
        _SettingsTab.data => [
            _data(context, open: true),
          ],
        _SettingsTab.about => [
            _support(context, open: true),
            const Divider(height: 16, color: rule),
            _credits(context, listen, open: false),
            const Divider(height: 16, color: rule),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: app.engine.running
                    ? null
                    : () {
                        s.update((x) => x.onboarded = false);
                        Navigator.of(context).pop();
                      },
                child: const Text('Show the welcome again'),
              ),
            ),
          ],
      };
  }

  // ---- sections -------------------------------------------------------------

  Widget _section(BuildContext context, String title, List<Widget> children,
      {bool open = false, String? summary}) {
    final theme = Theme.of(context);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      initiallyExpanded: open,
      shape: const Border(),
      collapsedShape: const Border(),
      title: Text(title, style: theme.textTheme.titleMedium),
      subtitle: summary == null ? null : Text(summary, style: theme.textTheme.bodySmall),
      children: children,
    );
  }

  /// The saved stations: tap one to show it, edit or remove it, add more.
  Widget _remote(BuildContext context) {
    final theme = Theme.of(context);
    final shown = s.station?.id;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final st in s.stations)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Symbols.sensors,
                  color: st.id == shown ? theme.colorScheme.primary : theme.disabledColor),
              title: Text(st.name),
              subtitle: Text(
                '${st.isBirdWeather ? st.kind : st.birdnetUrl} · ${StationWeightingMode.fromKey(st.weightingMode).label}'
                '${!st.isBirdWeather && st.dedupSources ? ' · ${st.dedupWindowSeconds}s dedup' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              selected: st.id == shown,
              onTap: () => s.update((x) {
                x.stationId = st.id;
                x.mode = AppMode.station;
                x.plateMode = defaultPlateMode;
              }),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Edit',
                    icon: const Icon(Symbols.edit),
                    onPressed: () => editStation(context, s, station: st),
                  ),
                  IconButton(
                    tooltip: 'Remove',
                    icon: const Icon(Symbols.delete),
                    onPressed: () => _confirmRemove(context, st),
                  ),
                ],
              ),
            ),
          // each station's past days, kept on this device in the session
          // format (a phone asks first, in the calendar)
          for (final st in s.stations)
            _switch('Keep ${st.name}\'s past days on this device', s.keepPastOf(st) ?? false,
                (v) => s.update((x) => x.stationKeepPast[st.id] = v)),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: () => editStation(context, s),
                icon: const Icon(Symbols.add),
                label: const Text('Add a station'),
              ),
              TextButton.icon(
                onPressed: openBirdWeatherMap,
                icon: const Icon(Symbols.map, size: 18),
                label: const Text('Find one on BirdWeather'),
              ),
            ],
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Future<void> _confirmRemove(BuildContext context, Station st) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Remove ${st.name}?'),
        content: const Text('Only the saved address goes; nothing on the station changes.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(c).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: madder, foregroundColor: paper),
            onPressed: () => Navigator.of(c).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok == true) s.removeStation(st.id);
  }

  Widget _listening(BuildContext context, {bool open = false}) {
    final theme = Theme.of(context);
    final engine = app.engine;
    final locked = engine.running;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (engine.error != null)
          Text(engine.error!, style: TextStyle(color: theme.colorScheme.error)),
        if (engine.running) ...[
          LinearProgressIndicator(
            value: ((engine.levelDb + 70) / 70).clamp(0.0, 1.0).toDouble(),
            minHeight: 6,
          ),
          const SizedBox(height: 8),
          for (final r in engine.reports.values) _report(context, r),
          if (s.humanVoicePrivacy && engine.vadActive) _vadReport(context),
          if (engine.skipped > 0)
            Text('${engine.skipped} windows skipped', style: theme.textTheme.bodySmall),
          const Divider(height: 24),
        ],
        _dropdown('Microphone', s.micSource, microphones, (v) => s.update((x) => x.micSource = v)),
        Text(
          s.micSource == 'headset'
              ? 'Bluetooth headphones send their microphone at call quality, which misses '
                  'the higher songs, and your music drops to call quality while listening. '
                  'A wired headset\'s microphone hears the full range, but rubs on clothes. '
                  'Both work; for the best detections use the phone\'s own.'
              : 'Best for birds: the full range of song, even with headphones plugged in. '
                  'Music and podcasts keep playing, in full quality on Bluetooth headphones.',
          style: theme.textTheme.bodySmall,
        ),
        if (locked)
          Text('A change of microphone applies from the next recording.',
              style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        _slider('Threshold ${(s.threshold * 100).round()}%', s.threshold, 0.05, 0.95, 18,
            (v) => s.update((x) => x.threshold = v)),
        _switch('New species notifications', s.notifyNewSpecies, (v) {
          s.update((x) => x.notifyNewSpecies = v);
          if (v) unawaited(app.notifier.ensurePermission(force: true));
        }),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Human voice privacy', style: TextStyle(fontSize: 15)),
          subtitle: Text(
            () {
              final vadInstalled = app.models.fileFor(sileroVadModel).existsSync();
              if (s.humanVoicePrivacy && engine.running && engine.vadActive) {
                return 'Silero VAD v5 (2.2 MB) active — skips saving audio clips when human speech is detected; bird detections are still kept.';
              }
              if (s.humanVoicePrivacy && _vadDownloading) {
                return 'Downloading Silero VAD v5 (2.2 MB) — audio clips are held back until ready; bird detections are still kept.';
              }
              if (s.humanVoicePrivacy && !vadInstalled) {
                return 'Silero VAD v5 (2.2 MB) not downloaded — audio clips are held back until downloaded; bird detections are still kept.';
              }
              if (vadInstalled) {
                return 'Silero VAD v5 (2.2 MB) installed — enable to skip saving audio clips when human speech is detected; bird detections are still kept.';
              }
              return 'Uses Silero VAD v5 (MIT, 2.2 MB) to block saving audio clips with human speech while keeping bird detections.';
            }(),
          ),
          value: s.humanVoicePrivacy,
          onChanged: (v) {
            s.update((x) => x.humanVoicePrivacy = v);
            if (v) {
              if (!app.models.fileFor(sileroVadModel).existsSync()) {
                _downloadVad();
              } else {
                unawaited(app.engine.syncVadState());
              }
            } else {
              unawaited(app.engine.syncVadState());
            }
          },
        ),
        if (s.humanVoicePrivacy && !app.models.fileFor(sileroVadModel).existsSync())
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _vadDownloading ? null : _downloadVad,
                icon: const Icon(Symbols.download, size: 17),
                label: Text(_vadDownloading ? 'Downloading Silero VAD v5…' : 'Download Silero VAD v5 (2.2 MB)'),
              ),
            ),
          ),
        const Divider(height: 20, color: rule),
        _section(
          context,
          'More listening options',
          summary: 'Format, timing, ignored species and Core ML',
          [
            if (PlateShare.supported) ...[
              _dropdown(
                'Recording format',
                s.clipFormat,
                const {
                  'aac': 'AAC 128 kbps (.m4a, smaller)',
                  'wav': 'WAV (uncompressed)',
                },
                (v) => s.update((x) => x.clipFormat = v),
              ),
              Text(
                'Saved clips include 2 seconds of pre-record before each detection.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
            ],
            _slider('Every ${s.hopSeconds.toStringAsFixed(1)} s', s.hopSeconds, 0.5, 5, 9,
                (v) => s.update((x) => x.hopSeconds = v)),
            _slider('Repeat after ${s.repeatSeconds.round()} s', s.repeatSeconds, 3, 60, 19,
                (v) => s.update((x) => x.repeatSeconds = v)),
            const SizedBox(height: 8),
            _switch('Ignore mammals', s.ignoreMammals,
                (v) => s.update((x) => x.ignoreMammals = v)),
            _switch('Ignore amphibians', s.ignoreAmphibians,
                (v) => s.update((x) => x.ignoreAmphibians = v)),
            _switch('Ignore insects', s.ignoreInsects,
                (v) => s.update((x) => x.ignoreInsects = v)),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: Text('Ignored species', style: theme.textTheme.titleSmall)),
                if (s.ignoredSpecies.join('\u0000') != Settings.defaultIgnoredSpecies.join('\u0000'))
                  TextButton(
                    onPressed: () => s.update((x) => x.ignoredSpecies = List<String>.of(Settings.defaultIgnoredSpecies)),
                    child: const Text('Reset defaults'),
                  ),
              ],
            ),
            Text(
              'Detections matching these names are ignored while listening and hidden from the plate.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            if (s.ignoredSpecies.isNotEmpty)
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final term in s.ignoredSpecies)
                    InputChip(
                      label: Text(term),
                      visualDensity: VisualDensity.compact,
                      onDeleted: () => s.update((x) => x.ignoredSpecies = [
                            for (final item in x.ignoredSpecies)
                              if (item != term) item,
                          ]),
                    ),
                ],
              ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _ignoreAdd,
                    decoration: const InputDecoration(
                      hintText: 'Add species or sound to ignore',
                      isDense: true,
                    ),
                    onSubmitted: (_) => _addIgnored(),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(onPressed: _addIgnored, child: const Text('Add')),
              ],
            ),
            const SizedBox(height: 8),
            if (Platform.isIOS || Platform.isMacOS)
              _switch('Core ML (GPU / Neural Engine)', s.useCoreMl,
                  locked ? null : (v) => s.update((x) => x.useCoreMl = v)),
          ],
        ),
      ],
    );
  }

  Widget _report(BuildContext context, ModelReport r) {
    final theme = Theme.of(context);
    final top = r.top.take(3).map((e) => '${e.$1} ${(e.$2 * 100).round()}%').join(', ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${r.spec.family} · ${r.millis} ms · ${r.backend}', style: theme.textTheme.bodySmall),
          Text(r.error ?? (top.isEmpty ? '…' : top),
              style: r.error != null ? TextStyle(color: theme.colorScheme.error) : null),
        ],
      ),
    );
  }

  Widget _vadReport(BuildContext context) {
    final theme = Theme.of(context);
    final e = app.engine;
    final pct = (e.vadProb * 100).round();
    final blocked = e.vadBlockedClips > 0 ? ' · ${e.vadBlockedClips} blocked' : '';
    final statusText = e.vadError ??
        (e.vadSpeech ? 'Human speech detected · $pct%' : 'Clear · $pct% speech');
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Silero VAD v5 · ${e.vadMillis} ms · CPU$blocked',
            style: theme.textTheme.bodySmall,
          ),
          Text(
            statusText,
            style: e.vadError != null
                ? TextStyle(color: theme.colorScheme.error)
                : e.vadSpeech
                    ? const TextStyle(color: madder, fontWeight: FontWeight.w500)
                    : null,
          ),
          const SizedBox(height: 3),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: e.vadProb.clamp(0.0, 1.0),
              minHeight: 3,
              color: e.vadSpeech ? madder : sepia,
              backgroundColor: rule.withValues(alpha: 0.35),
            ),
          ),
        ],
      ),
    );
  }

  Widget _models(BuildContext context, {bool open = false}) {
    final theme = Theme.of(context);
    final m = app.models;
    final specs = effectiveCatalog(s.modelOverrides);
    final installed = [for (final spec in specs) if (m.isInstalled(spec)) spec];
    final locked = app.engine.running;
    final plateIds = ['all', for (final spec in installed) spec.id];
    return _section(
      context,
      'Models',
      summary: '${s.activeModels.where((id) => installed.any((x) => x.id == id)).length} listening'
          ' · ${installed.length} downloaded',
      open: open || installed.isEmpty,
      [
        if (locked)
          Text('Stop listening to change models.', style: theme.textTheme.bodySmall),
        for (final spec in specs) _modelRow(context, spec),
        _vadModelRow(context),
        _voiceModelRow(context),
        if (locked && s.humanVoicePrivacy && app.engine.vadActive) ...[
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 48, right: 8),
            child: _vadReport(context),
          ),
        ],
        const SizedBox(height: 8),
        if (installed.length > 1)
          Row(
            children: [
              const Text('Plate shows'),
              const SizedBox(width: 12),
              DropdownButton<String>(
                value: plateIds.contains(s.plateModel) ? s.plateModel : 'all',
                items: [
                  for (final id in plateIds)
                    DropdownMenuItem(
                        value: id,
                        child: Text(id == 'all'
                            ? 'All models'
                            : effectiveById(id, s.modelOverrides)!.family)),
                ],
                onChanged: (v) => s.update((x) => x.plateModel = v ?? 'all'),
              ),
            ],
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: app.updates.checking ? null : () => app.updates.checkIfDue(force: true),
            child: const Text('Check now'),
          ),
        ),
      ],
    );
  }

  void _downloadVad() {
    if (_vadDownloading) return;
    unawaited(
      app.models.installFile(sileroVadModel).then((ok) {
        if (ok) return app.engine.syncVadState();
      }),
    );
  }

  Widget _vadModelRow(BuildContext context) {
    final theme = Theme.of(context);
    final m = app.models;
    final file = m.fileFor(sileroVadModel);
    final installed = file.existsSync();
    final downloading = _vadDownloading;
    final locked = app.engine.running;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 48,
                child: !installed
                    ? null
                    : Checkbox(
                        value: s.humanVoicePrivacy,
                        onChanged: locked
                            ? null
                            : (v) {
                                s.update((x) => x.humanVoicePrivacy = v == true);
                                unawaited(app.engine.syncVadState());
                              },
                      ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Silero VAD v5'),
                    Text(
                      '${megabytes(sileroVadModel.bytes)} · MIT · human voice privacy',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              if (downloading)
                const SizedBox(
                  width: 48,
                  child: Center(
                    child: SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else if (installed)
                IconButton(
                  tooltip: 'Delete',
                  icon: const Icon(Symbols.delete),
                  onPressed: locked
                      ? null
                      : () async {
                          try {
                            await file.delete();
                          } catch (_) {}
                          if (mounted) setState(() {});
                        },
                )
              else
                IconButton(
                  tooltip: 'Download',
                  icon: const Icon(Symbols.download),
                  onPressed: _downloadVad,
                ),
            ],
          ),
          if (downloading)
            Padding(
              padding: const EdgeInsets.only(left: 48, right: 8),
              child: LinearProgressIndicator(value: _vadDownloadProgress),
            ),
          if (_vadDownloadError != null)
            Padding(
              padding: const EdgeInsets.only(left: 48),
              child: Text(_vadDownloadError!, style: TextStyle(color: theme.colorScheme.error)),
            ),
        ],
      ),
    );
  }

  Widget _voiceModelRow(BuildContext context) {
    final theme = Theme.of(context);
    final speech = app.speech;
    return ListenableBuilder(
      listenable: speech,
      builder: (context, _) {
        if (speech.isSupportedCached == false) {
          return const SizedBox.shrink();
        }
        final installed = speech.isInstalled;
        final installing = speech.isInstalling;
        final compiling = speech.phase == SpeechPhase.compiling;
        final err = speech.phase == SpeechPhase.error ? speech.error : null;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SizedBox(
                    width: 48,
                    child: Icon(
                      Symbols.record_voice_over,
                      size: 20,
                      color: installed ? ink : sepia,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Laura voice (Phonon 31m)'),
                        Text(
                          compiling
                              ? 'Preparing Neural Engine voice…'
                              : '${megabytes(BirdSpeech.bundleZipBytes)} · Apache 2.0 · tap-to-speak on bird cards',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (installing)
                    const SizedBox(
                      width: 48,
                      child: Center(
                        child: SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    )
                  else if (installed)
                    IconButton(
                      tooltip: 'Delete',
                      icon: const Icon(Symbols.delete),
                      onPressed: () => unawaited(speech.removeBundle()),
                    )
                  else
                    IconButton(
                      tooltip: 'Download',
                      icon: const Icon(Symbols.download),
                      onPressed: () {
                        s.update((x) => x.voiceOfferSkipped = false);
                        unawaited(speech.install(prewarm: true));
                      },
                    ),
                ],
              ),
              if (installing)
                Padding(
                  padding: const EdgeInsets.only(left: 48, right: 8),
                  child: LinearProgressIndicator(
                    value: compiling ? null : speech.downloadProgress,
                  ),
                ),
              if (err != null)
                Padding(
                  padding: const EdgeInsets.only(left: 48),
                  child: Text(err, style: TextStyle(color: theme.colorScheme.error)),
                ),
            ],
          ),
        );
      },
    );
  }

  /// The catalogue name, with the installed build's version after it.
  String _modelTitle(ModelSpec spec) {
    final label = s.modelOverrides[spec.id]?['label'];
    if (label is! String || label.isEmpty) return spec.name;
    return '${spec.name} · ${label.split(',').first.trim()}';
  }

  Widget _modelRow(BuildContext context, ModelSpec spec) {
    final theme = Theme.of(context);
    final m = app.models;
    final installed = m.isInstalled(spec);
    final downloading = m.isDownloading(spec);
    final locked = app.engine.running;
    final active = s.activeModels.contains(spec.id);
    final offer = app.updates.offerFor(spec.id);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(
              width: 48,
              child: !installed
                  ? null
                  : Checkbox(
                value: active,
                onChanged: locked
                    ? null
                    : (v) => s.update((x) {
                          x.activeModels = v == true
                              ? {...x.activeModels, spec.id}
                              : ({...x.activeModels}..remove(spec.id));
                          // A model that listens alone is the one the plate draws.
                          if (x.activeModels.length == 1) x.plateModel = x.activeModels.first;
                        }),
                    ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_modelTitle(spec)),
                  Text(
                      '${megabytes(spec.totalBytes)} · ${spec.licence}'
                      '${spec.releaseOk ? '' : ' · testing only'}',
                      style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            if (downloading)
              const SizedBox(
                  width: 48, child: Center(child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))))
            else if (installed)
              IconButton(
                tooltip: 'Delete',
                icon: const Icon(Symbols.delete),
                onPressed: locked ? null : () => m.remove(spec),
              )
            else
              IconButton(
                tooltip: 'Download',
                icon: const Icon(Symbols.download),
                onPressed: () => m.install(spec),
              ),
          ],
        ),
        if (downloading)
          Padding(
            padding: const EdgeInsets.only(left: 48, right: 8),
            child: LinearProgressIndicator(value: m.progress[spec.id]),
          ),
        if (m.errors[spec.id] != null)
          Padding(
            padding: const EdgeInsets.only(left: 48),
            child: Text(m.errors[spec.id]!, style: TextStyle(color: theme.colorScheme.error)),
          ),
        if (offer != null)
          Padding(
            padding: const EdgeInsets.only(left: 48),
            child: Text(
              'Newer build ready: ${offer.label}',
              style: const TextStyle(
                fontFamily: serif,
                fontStyle: FontStyle.italic,
                fontSize: 14,
                color: sepia,
              ),
            ),
          ),
      ],
      ),
    );
  }

  Widget _location(BuildContext context, {bool open = false}) {
    final m = app.models;
    final locked = app.engine.running;
    final geoReady = m.isInstalled(geomodel);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _switch('Drop species unlikely here', s.useGeomodel,
            locked ? null : (v) => s.update((x) => x.useGeomodel = v)),
        _switch('Note the weather (MET Norway)', s.recordWeather,
            (v) => s.update((x) => x.recordWeather = v)),
        if (!geoReady)
          m.isDownloading(geomodel)
              ? LinearProgressIndicator(value: m.progress[geomodel.id])
              : TextButton.icon(
                  onPressed: () => m.install(geomodel),
                  icon: const Icon(Symbols.download),
                  label: Text('Geomodel, ${megabytes(geomodel.totalBytes)}'),
                ),
        const Divider(height: 20, color: rule),
        _section(
          context,
          'More location options',
          summary: 'Manual coordinates and threshold',
          [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _lat,
                    decoration: const InputDecoration(labelText: 'Latitude', hintText: 'GPS'),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                    onSubmitted: (_) => _saveLocation(),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _lon,
                    decoration: const InputDecoration(labelText: 'Longitude', hintText: 'GPS'),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                    onSubmitted: (_) => _saveLocation(),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(onPressed: _saveLocation, child: const Text('Save')),
              ],
            ),
            _slider('Above ${(s.geoThreshold * 100).toStringAsFixed(0)}% likely', s.geoThreshold,
                0.01, 0.2, 19, (v) => s.update((x) => x.geoThreshold = v)),
          ],
        ),
      ],
    );
  }

  Future<void> _batchConvert() async {
    if (_converting || !PlateShare.supported) return;
    setState(() {
      _converting = true;
      _convertNote = 'Converting WAV recordings to AAC…';
    });
    final res = await app.store.batchConvertWavToAac(
      (wav, m4a) => PlateShare.encodeAac(wav, m4a, bitrate: 128000),
      onProgress: (done, total) {
        if (!mounted) return;
        setState(() => _convertNote = 'Converting $done of $total…');
      },
    );
    if (!mounted) return;
    setState(() {
      _converting = false;
      if (res.converted == 0 && res.failed == 0) {
        _convertNote = 'No uncompressed WAV recordings found.';
      } else {
        final saved = megabytes(res.savedBytes);
        _convertNote = 'Converted ${res.converted} recordings (saved $saved)'
            '${res.failed > 0 ? ' · ${res.failed} failed' : ''}.';
      }
    });
  }

  List<Widget> _offlineMediaPacks(BuildContext context) {
    final theme = Theme.of(context);
    final packs = app.packs;
    return [
      Text('Offline media packs', style: theme.textTheme.titleSmall),
      const SizedBox(height: 2),
      Text(
        'Optional packs for instant offline sonographs and reference audio · Source: ${packs.sourceLabel()}',
        style: theme.textTheme.bodySmall,
      ),
      const SizedBox(height: 6),
      for (final spec in mediaPacks) _packRow(context, spec),
      const Divider(height: 24, color: rule),
    ];
  }

  Widget _packRow(BuildContext context, PackSpec spec) {
    final theme = Theme.of(context);
    final packs = app.packs;
    final installed = packs.isInstalled(spec);
    final downloading = packs.isDownloading(spec);
    final progress = packs.progressFor(spec);
    final error = packs.errorFor(spec);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(spec.title),
                    Text(
                      '${spec.subtitle} · ${megabytes(spec.bytes)}${installed ? ' · Installed' : ''}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              if (downloading)
                const SizedBox(
                  width: 48,
                  child: Center(
                    child: SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else if (installed)
                IconButton(
                  tooltip: 'Delete',
                  icon: const Icon(Symbols.delete, color: ink),
                  onPressed: () => unawaited(packs.remove(spec)),
                )
              else
                IconButton(
                  tooltip: 'Download',
                  icon: const Icon(Symbols.download, color: ink),
                  onPressed: () => unawaited(packs.install(spec)),
                ),
            ],
          ),
          if (downloading)
            Padding(
              padding: const EdgeInsets.only(top: 4, right: 8),
              child: LinearProgressIndicator(value: progress),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(error, style: TextStyle(color: theme.colorScheme.error, fontSize: 12)),
            ),
        ],
      ),
    );
  }

  Widget _data(BuildContext context, {bool open = false}) {
    final theme = Theme.of(context);
    final store = app.store;
    final icloud = app.icloud;
    return _section(
      context,
      'Data',
      open: open,
      summary: '${store.sessions.length} sessions · ${store.all.length} detections',
      [
        TextField(
          controller: _verifier,
          decoration: const InputDecoration(
            labelText: 'Recorder / verifier name',
            hintText: 'Initials or full name (optional)',
          ),
          textCapitalization: TextCapitalization.words,
          onChanged: (_) => _saveVerifier(),
          onSubmitted: (_) => _saveVerifier(),
        ),
        const SizedBox(height: 4),
        Text(
          'Used for detection reviews and ecological CSV exports.',
          style: theme.textTheme.bodySmall,
        ),
        const Divider(height: 24, color: rule),
        FutureBuilder<int>(
          future: app.engine.clipBytes(),
          builder: (context, snap) =>
              Text('Recordings ${megabytes(snap.data ?? 0)}', style: theme.textTheme.bodySmall),
        ),
        const Divider(height: 24, color: rule),
        ..._offlineMediaPacks(context),
        if (PlateShare.supported) ...[
          const SizedBox(height: 12),
          FutureBuilder<int>(
            future: store.wavClipCount(),
            builder: (context, snap) {
              final count = snap.data ?? 0;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  OutlinedButton.icon(
                    onPressed: _converting || app.engine.running || count == 0 ? null : _batchConvert,
                    icon: const Icon(Symbols.compress),
                    label: Text(count > 0
                        ? 'Convert $count WAV recordings to AAC'
                        : 'All recordings compressed'),
                  ),
                  if (_convertNote != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(_convertNote!, style: theme.textTheme.bodySmall),
                    ),
                ],
              );
            },
          ),
          const Divider(height: 24, color: rule),
          _switch('iCloud sync', s.icloudSync, (v) {
            s.update((x) => x.icloudSync = v);
            if (v) icloud.syncNow(manual: true);
          }),
          Text(
            'Syncs sessions, recordings, chosen bird plates, saved map pins, settings, remote stations and logs '
            'via iCloud Drive across your iPhone, iPad and Mac.',
            style: theme.textTheme.bodySmall,
          ),
          if (s.icloudSync) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: icloud.syncing ? null : () => icloud.syncNow(manual: true),
                  icon: icloud.syncing
                      ? const SizedBox.square(
                          dimension: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Symbols.cloud_sync, size: 18),
                  label: Text(icloud.syncing ? 'Syncing…' : 'Sync now'),
                ),
              ],
            ),
            if (icloud.syncing)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(value: icloud.progress, minHeight: 3),
                ),
              ),
            if (icloud.status != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(icloud.status!, style: theme.textTheme.bodySmall),
              ),
            if (icloud.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(icloud.error!, style: TextStyle(color: theme.colorScheme.error, fontSize: 12)),
              ),
            const SizedBox(height: 6),
            _section(
              context,
              'iCloud sync log',
              summary: 'Recent uploads and downloads',
              [
                FutureBuilder<List<String>>(
                  future: icloud.readLogLines(),
                  builder: (context, snap) {
                    final lines = snap.data ?? const <String>[];
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          constraints: const BoxConstraints(maxHeight: 160),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: paperDeep.withValues(alpha: 0.42),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: lines.isEmpty
                              ? Text('No sync activity yet.', style: theme.textTheme.bodySmall)
                              : ListView.builder(
                                  shrinkWrap: true,
                                  itemCount: lines.length,
                                  itemBuilder: (_, idx) => Text(
                                    lines[idx],
                                    style: const TextStyle(fontFamily: 'Menlo', fontSize: 11, height: 1.35, color: ink),
                                  ),
                                ),
                        ),
                        if (lines.isNotEmpty)
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: TextButton.icon(
                              onPressed: () async {
                                await Clipboard.setData(ClipboardData(text: lines.join('\n')));
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context)
                                      .showSnackBar(const SnackBar(content: Text('Sync log copied.')));
                                }
                              },
                              icon: const Icon(Symbols.content_copy, size: 16),
                              label: const Text('Copy log'),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ],
        ],
        const Divider(height: 24, color: rule),
        Text('Codex server (Unraid / LAN)', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(
          'Optional home server caching all 10,000+ plates, thumbnails, and species curation. '
          'Checked first on your LAN; falls back automatically when away from home.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _codexUrl,
                decoration: const InputDecoration(
                  hintText: 'http://192.168.1.50:8090',
                  isDense: true,
                ),
                keyboardType: TextInputType.url,
                onSubmitted: (_) => _saveCodexUrl(),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(onPressed: _saveCodexUrl, child: const Text('Save')),
          ],
        ),
        if (s.codexServerBase.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: _syncingCodex ? null : _syncCodexServer,
                icon: _syncingCodex
                    ? const SizedBox.square(
                        dimension: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Symbols.sync, size: 18),
                label: Text(_syncingCodex ? 'Syncing…' : 'Sync curation'),
              ),
              TextButton.icon(
                onPressed: () => launchUrl(
                  Uri.parse('${s.codexServerBase}/review'),
                  mode: LaunchMode.externalApplication,
                ),
                icon: const Icon(Symbols.open_in_new, size: 16),
                label: const Text('Open Review UI'),
              ),
            ],
          ),
        ],
        if (_codexSyncNote != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_codexSyncNote!, style: theme.textTheme.bodySmall),
          ),
        const Divider(height: 24, color: rule),
        OutlinedButton.icon(
          onPressed: app.engine.running ? null : () => _confirmClear(context),
          icon: const Icon(Symbols.delete_sweep),
          label: const Text('Forget everything heard'),
        ),
      ],
    );
  }

  static const _sizeBy = {
    'calls': 'Noisiest species',
    'time': 'Recent ramblings',
    'equal': 'Finds',
  };

  static const _markAt = {
    'centre': 'A dot over its centre',
    'below': 'A dot below it',
    'fade': 'The rest faded',
    'none': 'Nothing',
  };

  /// The plate's Display options: core everyday controls upfront,
  /// fine-grained tweaks tucked cleanly under "More display options".
  Widget _flutterDisplaySection(BuildContext context, {bool open = false}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _switch('Fit on one screen', s.nativeFit, (v) => s.update((x) => x.nativeFit = v)),
          _slider(
            'Centre size ${s.nativeCollageScale == 0 ? 'even' : s.nativeCollageScale.toStringAsFixed(2)}',
            s.nativeCollageScale,
            0.0,
            0.60,
            12,
            (v) => s.update((x) => x.nativeCollageScale = double.parse(v.toStringAsFixed(2))),
          ),
          _dropdown(
              'Song scribble',
              s.songScribbleMode,
              const {
                'scope_unfiltered': 'Sonograph (default)',
                'scribble': 'Pencil scribble',
                'wave': 'Simple wave (black, lighter)',
                'off': 'Off',
              },
              (v) => s.update((x) => x.songScribbleMode = v)),
          _switch('Show latest detection', s.nativeShowLatestDetection,
              (v) => s.update((x) => x.nativeShowLatestDetection = v)),
          if (s.nativeShowLatestDetection)
            _switch('Latest detection ticket', s.nativeBottomTicket,
                (v) => s.update((x) => x.nativeBottomTicket = v)),
          _switch('Name tickets on all birds', s.nativeAllNameTickets,
              (v) => s.update((x) => x.nativeAllNameTickets = v)),
          _switch('Show bird info on hover', s.nativeHoverInfo, (v) => s.update((x) => x.nativeHoverInfo = v)),
          _switch('Vertical source pill under menu', s.verticalSourcePill,
              (v) => s.update((x) => x.verticalSourcePill = v)),
          _switch('Always show summary', s.autoShowSummary,
              (v) => s.update((x) => x.autoShowSummary = v)),
          _dropdown(
            'Menu latest bird',
            s.menuLatestBirdSource,
            const {
              'blend': 'Blend (local & remote)',
              'local': 'Local only',
              'remote': 'Remote only',
            },
            (v) => s.update((x) => x.menuLatestBirdSource = v),
          ),
          _dropdown(
            'Index species marker',
            '${s.indexCountMarker.clamp(0, indexHeadingStyles.length - 1)}',
            {
              '10': 'Number only (default)',
              for (var i = 0; i < 10; i++) '$i': indexHeadingStyles[i].name,
            },
            (v) {
              final idx = int.tryParse(v);
              if (idx != null) s.update((x) => x.indexCountMarker = idx);
            },
          ),
          _switch('Notify for any species (test)', s.notifyAllSpecies, (v) {
            s.update((x) => x.notifyAllSpecies = v);
            if (v) unawaited(app.notifier.ensurePermission(force: true));
          }),
          if (PlateShare.supported)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () async {
                  final ok = await app.notifier.sendTestNotification();
                  if (!mounted) return;
                  setState(() {
                    _testNotifyStatus = ok
                        ? 'Test notification sent.'
                        : 'Notifications are off for birdsongs.ai — enable them in System Settings > Notifications.';
                  });
                },
                icon: const Icon(Symbols.notifications_active, size: 16),
                label: const Text('Send test notification'),
              ),
            ),
          if (_testNotifyStatus != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                _testNotifyStatus!,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          _dropdown(
            'Animated plates',
            s.nativeAnimatedPlates,
            const {
              'all': 'On (all available)',
              'center': 'Largest (centred) only',
              'off': 'Off (normal images)',
            },
            (v) => s.update((x) => x.nativeAnimatedPlates = v),
          ),
          _dropdown(
              'Limit species',
              '${s.nativeLimit}',
              {
                '0': 'All',
                for (final n in const [5, 10, 15, 20, 30, 40]) '$n': 'The $n most heard',
                if (!const [0, 5, 10, 15, 20, 30, 40].contains(s.nativeLimit))
                  '${s.nativeLimit}': 'The ${s.nativeLimit} most heard',
              },
              (v) => s.update((x) => x.nativeLimit = int.tryParse(v) ?? 0)),
          const Divider(height: 20, color: rule),
          _section(
            context,
            'More display options',
            summary: 'Heading, plates and markers',
            [
              _switch('Title', s.nativeShowTitle, (v) => s.update((x) => x.nativeShowTitle = v)),
              _switch('Date', s.nativeShowDate, (v) => s.update((x) => x.nativeShowDate = v)),
              _switch('Species and calls under the date', s.nativeTotals, (v) => s.update((x) => x.nativeTotals = v)),
              _switch('Heading in small capitals', s.nativeTitleCaps, (v) => s.update((x) => x.nativeTitleCaps = v)),
              _dropdown('Heading lines', s.nativeHeadingInk ? 'ink' : 'sepia',
                  const {'ink': 'Black, as the title (default)', 'sepia': 'Sepia'},
                  (v) => s.update((x) => x.nativeHeadingInk = v == 'ink')),
              _dropdown('Latest marked by', s.nativeMarkAt, _markAt,
                  (v) => s.update((x) => x.nativeMarkAt = v)),
              _dropdown('Size by', s.nativeSizeBy, _sizeBy, (v) => s.update((x) => x.nativeSizeBy = v)),
              _dropdown(
                  'Plates on paper',
                  s.nativePlateStyle,
                  const {
                    'cutout': 'Cut out off the paper',
                    'tint': 'Tinted into the page',
                    'plain': 'As they come',
                  },
                  (v) => s.update((x) => x.nativePlateStyle = v)),
              _switch('Skulls, wings and eggs', s.nativeParts, (v) => s.update((x) => x.nativeParts = v)),
            ],
          ),
        ],
      );

  /// Which microphone listens (Settings.micSource).
  static const microphones = {
    'phone': "The phone's own",
    'headset': "Headphones' or headset's (wired or Bluetooth)",
  };

  /// The map of the walk (the map button on the plate switches to it).
  static const mapBirds = {
    'first': 'Where each was first heard',
    'all': 'Every call',
  };

  Widget _mapSection(BuildContext context, {bool open = false}) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _switch('Landmarks, heritage and nature sites', s.mapExtras,
            (v) => s.update((x) => x.mapExtras = v)),
        _dropdown('Bird pins', s.mapBirds, mapBirds, (v) => s.update((x) => x.mapBirds = v)),
        const Divider(height: 20, color: rule),
        _section(
          context,
          'More map options',
          summary: 'Button style, descriptions and privacy',
          [
            _dropdown(
              'Map buttons',
              s.mapButtonStyle,
              const {
                'ink': 'All black icons (default)',
                'paper': 'Paper circle, madder icons',
                'madder': 'Solid madder',
              },
              (v) => s.update((x) => x.mapButtonStyle = v),
            ),
            if (s.mapExtras)
              _switch('Descriptions in Passed on the way', s.mapPassedAbout,
                  (v) => s.update((x) => x.mapPassedAbout = v)),
            if (kDebugMode)
              _switch('Timing readout on the map (debug)', s.mapDebugReadout,
                  (v) => s.update((x) => x.mapDebugReadout = v)),
            const SizedBox(height: 6),
            Text(
              'The map is drawn from OpenFreeMap and open elevation data, so the area of each walk '
              'is sent to them. Landmarks also send it to Historic England, Natural England and '
              'Wikipedia, and list what the walk passed above the map.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ],
    );
  }

  Widget _link(String label, String url) => TextButton(
        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
        onPressed: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
        child: Text(label),
      );

  /// As the page's own Credits.
  Widget _credits(BuildContext context, bool listen, {bool open = false}) {
    final theme = Theme.of(context);
    final detections = listen
        ? 'BirdNET, run on this device (${effectiveById(s.plateModel, s.modelOverrides)?.family ?? 'the chosen model'})'
        : s.stationDigits.isNotEmpty
            ? 'BirdWeather'
            : 'BirdNET-Go';
    return _section(context, 'Credits', open: open, [
      Text(
        'birdsongs.ai. Created by Ed Stone. '
        'Detections by $detections. Bird cut-outs from the Fugleramme project by '
        'Arne Giacomo, after Gould, the von Wright brothers, Audubon and others, used under '
        'CC BY-SA 4.0. Bat cut-outs by Dr. Rose Pipistrelle. '
        'Descriptions from Wikipedia, CC BY-SA. Weather from MET Norway, CC BY 4.0. '
        'Maps from OpenFreeMap and OpenStreetMap contributors (ODbL); '
        'heights from the Mapzen Terrain Tiles. Names of woods and heaths from OS Open Names: '
        'contains OS data \u00a9 Crown copyright and database right 2026 (OGL). Further plates from '
        'Nederlandsche Vogelen (Nozeman & Sepp, Amsterdam, 1770\u20131829), digitised by the '
        'Koninklijke Bibliotheek, with others from public-domain works held on Wikimedia Commons.',
        style: theme.textTheme.bodyMedium,
      ),
      const SizedBox(height: 4),
      Wrap(
        children: [
          _link('Ed Stone', 'https://ed-stone.co.uk'),
          _link('Fugleramme', 'https://github.com/arnegiacomo/fugleramme'),
          _link('BirdNET', 'https://birdnet.cornell.edu'),
          _link('Privacy policy', 'https://birdsongs.ai/privacy'),
        ],
      ),
    ]);
  }

  /// Support section in About.
  Widget _support(BuildContext context, {bool open = false}) {
    final theme = Theme.of(context);
    return _section(context, 'Support', open: open, [
      const Center(child: Cardinal(height: 110)),
      const SizedBox(height: 12),
      const SupportQuote(size: 15),
      const SizedBox(height: 16),
      Text(
        'One hopes you are enjoying birdsongs.ai. If something is amiss, or it does not yet do '
        'what you want of it, say so on GitHub.',
        style: theme.textTheme.bodyMedium,
      ),
      _link('GitHub', 'https://github.com/dopeytree/birdsongs.ai/issues'),
      const SizedBox(height: 6),
      Builder(
        builder: (bc) => Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Symbols.ios_share, size: 17),
            label: const Text('Share anonymised diagnostics'),
            onPressed: () => _shareDiagnostics(bc),
          ),
        ),
      ),
    ]);
  }

  Future<void> _shareDiagnostics(BuildContext context) async {
    final report = AppDiagnostics.instance.buildReport(
      appVersion: '0.1.0+1',
      platform: Platform.operatingSystem,
      osVersion: Platform.operatingSystemVersion,
      summary: {
        'mode': s.mode.name,
        'active_models': s.activeModels.isEmpty ? 'none' : s.activeModels.join(', '),
        'icloud_sync': s.icloudSync,
        'sessions': app.store.sessions.length,
      },
    );
    var shared = false;
    if (PlateShare.supported) {
      final box = context.findRenderObject() as RenderBox?;
      final from = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
      try {
        shared = await PlateShare.shareText(report, from: from);
      } catch (_) {}
    }
    if (!shared) {
      await Clipboard.setData(ClipboardData(text: report));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Copied anonymised diagnostics to clipboard.')),
        );
      }
    }
  }

  Widget _dropdown(String label, String value, Map<String, String> items,
          ValueChanged<String> onChanged) =>
      Row(
        children: [
          SizedBox(width: 120, child: Text(label)),
          const SizedBox(width: 8),
          Expanded(
            child: DropdownButton<String>(
              isExpanded: true,
              value: value,
              items: [
                for (final e in items.entries)
                  DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (v) => v == null ? null : onChanged(v),
            ),
          ),
        ],
      );

  // ---- bits -----------------------------------------------------------------

  Widget _switch(String label, bool value, ValueChanged<bool>? onChanged) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(label),
        value: value,
        onChanged: onChanged,
      );

  Widget _slider(String label, double value, double min, double max, int divisions,
      ValueChanged<double> onChanged) {
    return Row(
      children: [
        SizedBox(width: 130, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }

  Future<void> _confirmClear(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Forget everything heard?'),
        content: const Text('Deletes all sessions, detections and recordings. Models stay.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: madder, foregroundColor: paper),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) await app.store.clear();
  }
}
