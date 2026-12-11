import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../app_state.dart';
import '../main.dart' show caps, heartRed, ink, paper, paperDeep, rule, sepia, serif;
import '../ui/paper_surface.dart';
import 'collage_view.dart' show PlateImage;
import 'plate_library.dart' show PlateArt;

/// Serene, meditative 1-hour stationary Bird Watch experience (`Hour` mode).
///
/// Opens as a centred popup card on desktop (`screen.width > 720`) and full-screen
/// on mobile, featuring a Blue Jay hero plate, concise instructions, and fading
/// away cleanly to the main plate with a top-left countdown once begun.
class BirdWatchScreen extends StatefulWidget {
  const BirdWatchScreen({
    super.key,
    required this.app,
    required this.watchEndsAt,
    required this.onStartWatch,
    required this.onStopWatch,
    this.blueJayArt,
    this.blueJayFuture,
    this.asDialog = false,
  });

  final AppState app;
  final DateTime? Function() watchEndsAt;
  final Future<void> Function() onStartWatch;
  final Future<void> Function() onStopWatch;
  final PlateArt? blueJayArt;
  final Future<PlateArt?>? blueJayFuture;
  final bool asDialog;

  static Future<void> open(
    BuildContext context, {
    required AppState app,
    required DateTime? Function() watchEndsAt,
    required Future<void> Function() onStartWatch,
    required Future<void> Function() onStopWatch,
    PlateArt? blueJayArt,
    Future<PlateArt?>? blueJayFuture,
  }) {
    final isDesktop = MediaQuery.sizeOf(context).width > 720;
    if (isDesktop) {
      return showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Hour',
        barrierColor: ink.withValues(alpha: 0.42),
        transitionDuration: const Duration(milliseconds: 220),
        transitionBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
        pageBuilder: (_, __, ___) => Center(
          child: Material(
            color: Colors.transparent,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560, maxHeight: 780),
              child: BirdWatchScreen(
                app: app,
                watchEndsAt: watchEndsAt,
                onStartWatch: onStartWatch,
                onStopWatch: onStopWatch,
                blueJayArt: blueJayArt,
                blueJayFuture: blueJayFuture,
                asDialog: true,
              ),
            ),
          ),
        ),
      );
    }
    return Navigator.of(context).push(PageRouteBuilder<void>(
      fullscreenDialog: true,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
      pageBuilder: (_, __, ___) => BirdWatchScreen(
        app: app,
        watchEndsAt: watchEndsAt,
        onStartWatch: onStartWatch,
        onStopWatch: onStopWatch,
        blueJayArt: blueJayArt,
        blueJayFuture: blueJayFuture,
      ),
    ));
  }

  @override
  State<BirdWatchScreen> createState() => _BirdWatchScreenState();
}

class _BirdWatchScreenState extends State<BirdWatchScreen> {
  Timer? _tick;
  bool _starting = false;
  bool _wasActive = false;
  bool _autoClosing = false;
  PlateArt? _blueJayArt;

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    _wasActive = app.engine.running && widget.watchEndsAt() != null;
    _blueJayArt = widget.blueJayArt;
    if (_blueJayArt == null && widget.blueJayFuture != null) {
      unawaited(widget.blueJayFuture!.then((art) {
        if (mounted && art != null) setState(() => _blueJayArt = art);
      }));
    }
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final endsAt = widget.watchEndsAt();
      final active = app.engine.running && endsAt != null;
      if (active) _wasActive = true;
      if (_wasActive && !active && !_starting && !_autoClosing) {
        // The 1hr timer stopped recording from outside; dismiss so Summary shows.
        _autoClosing = true;
        Navigator.of(context).maybePop();
        return;
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  int _sessionSpeciesCount() {
    final ses = app.engine.session ?? app.store.selected;
    if (ses == null) return 0;
    return {
      for (final d in app.store.forPlate(app.settings.plateModel, session: ses))
        if (!app.settings.isIgnoredSpecies(d.common, d.sci)) d.sci,
    }.length;
  }

  String _formatRemaining(Duration d) {
    final s = math.max(0, d.inSeconds);
    final m = s ~/ 60;
    final remS = s % 60;
    return '${m.toString().padLeft(2, '0')}:${remS.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.paddingOf(context);
    final dialogMode = widget.asDialog;

    final bodyContent = ListenableBuilder(
      listenable: Listenable.merge([app.engine, app.store]),
      builder: (context, _) {
        final endsAt = widget.watchEndsAt();
        final active = app.engine.running && endsAt != null;
        final remaining = active ? endsAt.difference(DateTime.now()) : Duration.zero;
        final speciesCount = _sessionSpeciesCount();

        final screen = MediaQuery.sizeOf(context);
        final heroWidth = (dialogMode ? 480.0 : (screen.width - 48.0)).clamp(240.0, 520.0).toDouble();
        final heroHeight = (screen.height * 0.36).clamp(220.0, 360.0).toDouble();
        final circleSize = dialogMode ? 90.0 : 106.0;

        final mainColumn = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (_blueJayArt != null) ...[
              SizedBox(
                width: heroWidth,
                height: heroHeight,
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: PlateImage(art: _blueJayArt!, width: heroWidth),
                ),
              ),
              const SizedBox(height: 12),
            ] else
              SizedBox(height: dialogMode ? 12 : 28),
            Text(
              'Hour',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: caps,
                fontSize: dialogMode ? 24 : 26,
                letterSpacing: 1.4,
                color: ink,
              ),
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Text(
                active
                    ? 'Listening quietly while you sit in stillness. When the hour completes, recording stops gently before a soft cuckoo calls you back.'
                    : 'Set your device down somewhere quiet for an hour and see how many bird species you can hear.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: serif,
                  fontSize: dialogMode ? 15.5 : 16.5,
                  height: 1.48,
                  color: sepia,
                ),
              ),
            ),
            const SizedBox(height: 24),
            if (active) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 18),
                decoration: BoxDecoration(
                  color: paperDeep.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: rule.withValues(alpha: 0.7)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _formatRemaining(remaining),
                      style: TextStyle(
                        fontFamily: serif,
                        fontSize: dialogMode ? 40 : 46,
                        letterSpacing: 1.5,
                        color: ink,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      speciesCount == 1
                          ? 'Listening quietly · 1 species heard'
                          : 'Listening quietly · $speciesCount species heard',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: serif,
                        fontStyle: FontStyle.italic,
                        fontSize: 14.5,
                        color: sepia,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: heartRed,
                  side: BorderSide(color: heartRed.withValues(alpha: 0.65)),
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
                ),
                onPressed: () {
                  hapticTap();
                  _autoClosing = true;
                  if (context.mounted) Navigator.of(context).pop();
                  unawaited(widget.onStopWatch());
                },
                icon: const Icon(Symbols.stop, fill: 1.0, size: 18),
                label: const Text(
                  'Finish early',
                  style: TextStyle(fontFamily: caps, fontSize: 13.5, letterSpacing: 0.6),
                ),
              ),
            ] else ...[
              Material(
                color: paperDeep.withValues(alpha: 0.45),
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  hoverColor: ink.withValues(alpha: 0.08),
                  onTap: _starting
                      ? null
                      : () async {
                          hapticTap();
                          setState(() => _starting = true);
                          try {
                            await widget.onStartWatch();
                            if (context.mounted && app.engine.running && widget.watchEndsAt() != null) {
                              Navigator.of(context).pop();
                            }
                          } finally {
                            if (mounted) setState(() => _starting = false);
                          }
                        },
                  child: Container(
                    width: circleSize,
                    height: circleSize,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: ink.withValues(alpha: 0.45), width: 1.2),
                    ),
                    alignment: Alignment.center,
                    child: _starting
                        ? const SizedBox.square(
                            dimension: 24,
                            child: CircularProgressIndicator(strokeWidth: 2, color: ink),
                          )
                        : Icon(Symbols.self_improvement, size: dialogMode ? 38 : 42, color: ink),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Begin hour',
                style: TextStyle(
                  fontFamily: caps,
                  fontSize: 14.5,
                  letterSpacing: 0.9,
                  color: ink,
                ),
              ),
            ],
            SizedBox(height: dialogMode ? 24 : 32),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Text(
                'All anonymised wildlife observations collected during this session may be used for ecological research purposes.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: serif,
                  fontStyle: FontStyle.italic,
                  fontSize: 12,
                  height: 1.4,
                  color: sepia.withValues(alpha: 0.85),
                ),
              ),
            ),
          ],
        );

        final closeButton = Positioned(
          top: dialogMode ? 10 : (pad.top > 24 ? 8 : 10),
          right: dialogMode ? 10 : 12,
          child: IconButton(
            tooltip: 'Close',
            icon: const Icon(Symbols.close, size: 22, color: ink),
            onPressed: () {
              hapticTap();
              Navigator.of(context).pop();
            },
          ),
        );

        if (dialogMode) {
          return Stack(
            children: [
              SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(32, 24, 32, 24),
                child: SizedBox(width: double.infinity, child: mainColumn),
              ),
              closeButton,
            ],
          );
        }

        return Stack(
          children: [
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 52, 24, 24),
                child: SizedBox(width: double.infinity, child: mainColumn),
              ),
            ),
            closeButton,
          ],
        );
      },
    );

    if (dialogMode) {
      return Container(
        decoration: BoxDecoration(
          color: paper,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: rule.withValues(alpha: 0.9)),
          boxShadow: [
            BoxShadow(
              color: ink.withValues(alpha: 0.22),
              blurRadius: 28,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: bodyContent,
      );
    }

    return Scaffold(
      backgroundColor: paper,
      body: SafeArea(child: bodyContent),
    );
  }
}
