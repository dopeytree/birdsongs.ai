import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../app_state.dart';
import '../main.dart' show caps, ink, paper, sepia, serif;
import '../native/index_view.dart' show thousands;
import 'bird_chime.dart';
import 'home_shell.dart';


/// Toggle between the full-plate quote image splash (`true`) and the
/// Northern Cardinal + quote splash (`false`).
const useImageSplash = false;

/// Height of the cardinal on the loading screen; the iPhone's own launch
/// screen (tool/launch, set by patch_platforms.py) draws it at the same size
/// in the same place, so one hands over to the other without a jump.
const cardinalHeight = 175.0;

/// How far above the middle the cardinal sits (the launch screen matches).
const cardinalLift = 56.0;

/// The northern cardinal and the line from the page's Support section.
class Cardinal extends StatelessWidget {
  const Cardinal({super.key, this.height = cardinalHeight});

  final double height;

  @override
  Widget build(BuildContext context) =>
      Image.asset('assets/app/cardinal.png', height: height, filterQuality: FilterQuality.medium);
}

class SupportQuote extends StatelessWidget {
  const SupportQuote({
    super.key,
    this.size = 17,
    this.speciesCount,
    this.reserveHeartSpace = false,
  });

  final double size;
  final int? speciesCount;
  final bool reserveHeartSpace;

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(fontFamily: serif, color: ink, fontSize: size, height: 1.45);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            'I add my love to\n'
            'beautiful things\n'
            'singing out brilliantly\n'
            'from the wreck of time',
            textAlign: TextAlign.center,
            style: base.copyWith(fontStyle: FontStyle.italic),
          ),
          if (speciesCount != null || reserveHeartSpace) ...[
            const SizedBox(height: 10),
            AnimatedOpacity(
              opacity: speciesCount != null ? 1 : 0,
              duration: const Duration(milliseconds: 600),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const _SplashHeart(),
                  const SizedBox(width: 5),
                  Text(
                    thousands(speciesCount ?? 0),
                    style: const TextStyle(
                      fontFamily: serif,
                      fontSize: 16,
                      height: 1.2,
                      color: ink,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Filled red heart on the splash screen pulsing with the app's 2-second
/// lub-dub heartbeat animation.
class _SplashHeart extends StatefulWidget {
  const _SplashHeart();

  @override
  State<_SplashHeart> createState() => _SplashHeartState();
}

class _SplashHeartState extends State<_SplashHeart> with SingleTickerProviderStateMixin {
  static const _heartRed = Color(0xFFC82820);

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2000),
  );

  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.32).chain(CurveTween(curve: Curves.easeOut)), weight: 7),
    TweenSequenceItem(tween: Tween(begin: 1.32, end: 1.0).chain(CurveTween(curve: Curves.easeIn)), weight: 8),
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.24).chain(CurveTween(curve: Curves.easeOut)), weight: 6),
    TweenSequenceItem(tween: Tween(begin: 1.24, end: 1.0).chain(CurveTween(curve: Curves.easeIn)), weight: 9),
    TweenSequenceItem(tween: ConstantTween(1.0), weight: 15),
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.28).chain(CurveTween(curve: Curves.easeOut)), weight: 7),
    TweenSequenceItem(tween: Tween(begin: 1.28, end: 1.0).chain(CurveTween(curve: Curves.easeIn)), weight: 8),
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.20).chain(CurveTween(curve: Curves.easeOut)), weight: 6),
    TweenSequenceItem(tween: Tween(begin: 1.20, end: 1.0).chain(CurveTween(curve: Curves.easeIn)), weight: 10),
    TweenSequenceItem(tween: ConstantTween(1.0), weight: 24),
  ]).animate(_anim);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _anim.stop();
      _anim.value = 0.0;
    } else if (!_anim.isAnimating) {
      _anim.repeat();
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, child) {
        final s = still ? 1.0 : _scale.value;
        final opacity = still ? 1.0 : (0.68 + 0.32 * ((s - 1.0) / 0.32)).clamp(0.68, 1.0);
        return Transform.scale(
          scale: s,
          child: Opacity(opacity: opacity, child: child),
        );
      },
      child: const Icon(Symbols.favorite, fill: 1.0, size: 17, color: _heartRed),
    );
  }
}

class Splash extends StatelessWidget {
  const Splash({super.key, this.error, this.ready = false, this.speciesCount});

  final Object? error;

  /// The app has started: say that a tap goes in.
  final bool ready;

  /// Lifetime unique species count once app state finishes loading.
  final int? speciesCount;

  @override
  Widget build(BuildContext context) {
    return useImageSplash ? _buildImageSplash(context) : _buildCardinalSplash(context);
  }

  Widget _buildImageSplash(BuildContext context) {
    return Material(
      color: paper,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: Center(
              child: Image.asset(
                'assets/app/splash_plates.jpg',
                fit: BoxFit.contain,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ),
          if (error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                  decoration: BoxDecoration(
                    color: paper.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    'birdsongs.ai could not start:\n$error',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontFamily: serif, color: sepia),
                  ),
                ),
              ),
            )
          else
            SafeArea(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: AnimatedOpacity(
                    opacity: ready ? 1 : 0,
                    duration: const Duration(milliseconds: 900),
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: paper.withValues(alpha: 0.78),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Semantics(
                        label: 'Tap to begin',
                        child: const Icon(Symbols.touch_app, size: 22, color: ink),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCardinalSplash(BuildContext context) {
    // Material, so the text has a proper style (bare text shows Flutter's
    // yellow underline).
    return Material(
      color: paper,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            final birdHeight = (box.maxHeight * 0.30).clamp(150.0, 205.0);
            final titleSize = ((box.maxWidth + 16) * .018).clamp(17.0, 21.0);
            return Stack(
              fit: StackFit.expand,
              children: [
                Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 28),
                    child: Text(
                      'birdsongs.ai',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: caps,
                        fontSize: titleSize,
                        letterSpacing: titleSize * .06,
                        color: sepia,
                        height: 1.1,
                      ),
                    ),
                  ),
                ),
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 36),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 340),
                      child: error == null
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Cardinal(height: birdHeight),
                                const SizedBox(height: 24),
                                SupportQuote(speciesCount: speciesCount, reserveHeartSpace: true),
                              ],
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Cardinal(height: birdHeight),
                                const SizedBox(height: 28),
                                Text('birdsongs.ai could not start:\n$error',
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontFamily: serif, color: sepia)),
                              ],
                            ),
                    ),
                  ),
                ),
                if (error == null)
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 36),
                      child: AnimatedOpacity(
                        opacity: ready ? 1 : 0,
                        duration: const Duration(milliseconds: 900),
                        child: Semantics(
                          label: 'Tap to begin',
                          child: const Icon(
                            Symbols.touch_app,
                            size: 24,
                            color: ink,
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
    );
  }
}

/// Starts the app behind the loading screen, which stays until tapped.
/// The plate is only built after the tap: on macOS the web view draws over
/// anything Flutter puts on top of it, so it can't wait underneath. After the
/// tap the screen stays until the plate has loaded, then fades.
class Boot extends StatefulWidget {
  const Boot({super.key, required this.boot});

  final Future<AppState> boot;

  @override
  State<Boot> createState() => _BootState();
}

class _BootState extends State<Boot> {
  AppState? _app;
  Object? _error;
  bool _tapped = false;
  bool _plateLoaded = false;
  bool _onboarded = true;

  // "Show the welcome again": back to the cardinal first, then the setup.
  void _settingsChanged() {
    final now = _app!.settings.onboarded;
    if (_onboarded && !now && mounted) {
      setState(() {
        _tapped = false;
        _plateLoaded = false;
      });
    }
    _onboarded = now;
  }

  @override
  void dispose() {
    _app?.settings.removeListener(_settingsChanged);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(BirdChime.play(force: true));
    widget.boot.then((a) {
      if (!mounted) return;
      setState(() => _app = a);
      _onboarded = a.settings.onboarded;
      a.settings.addListener(_settingsChanged);
    }, onError: (Object e, StackTrace _) {
      if (mounted) setState(() => _error = e);
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = _app;
    final done = app != null && _tapped && (_plateLoaded || !app.settings.onboarded);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (app != null && _tapped)
          HomeShell(
            app: app,
            onPlateLoaded: () {
              if (mounted && !_plateLoaded) setState(() => _plateLoaded = true);
            },
          ),
        IgnorePointer(
          ignoring: done,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: app == null || _tapped
                ? null
                : () {
                    setState(() => _tapped = true);
                    // Don't hold the screen up for ever if the page stalls.
                    Future.delayed(const Duration(seconds: 6), () {
                      if (mounted && !_plateLoaded) setState(() => _plateLoaded = true);
                    });
                  },
            child: AnimatedOpacity(
              opacity: done ? 0 : 1,
              duration: const Duration(milliseconds: 700),
              curve: Curves.easeOut,
              child: Splash(
                error: _error,
                ready: app != null,
                speciesCount: app?.journal.activeCount(app.settings),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
