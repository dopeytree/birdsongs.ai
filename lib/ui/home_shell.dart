import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../engine/bird_speech.dart';
import '../engine/model_manager.dart';
import '../engine/model_updates.dart';
import '../main.dart' show caps, ink, madder, sepia, serif;
import '../settings.dart';
import '../native/native_plate.dart';
import 'onboarding_screen.dart';
import 'paper_surface.dart';
import 'settings_screen.dart';

/// The plate fills the app; everything else is under its menu button.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.app, this.onPlateLoaded});

  final AppState app;

  /// Called when the plate page has loaded, to lift the loading screen.
  final VoidCallback? onPlateLoaded;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  Timer? _checkTimer;
  var _checked = false;

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkTimer = Timer.periodic(const Duration(hours: 3), (_) => _check());
  }

  @override
  void dispose() {
    _checkTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _check();
      if (app.settings.icloudSync) unawaited(app.icloud.syncNow(manual: false));
    }
  }

  /// Once the welcome is done, and again whenever the app comes forward or
  /// has been open for three hours. The check itself waits 24 hours.
  void _check() {
    if (!mounted || !app.settings.onboarded) return;
    unawaited(app.updates.checkIfDue());
    unawaited(app.speech.checkSupported());
  }

  void _openSettings() => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => SettingsScreen(app: app)));

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app.settings,
      builder: (context, _) {
        if (app.settings.onboarded && !_checked) {
          _checked = true;
          WidgetsBinding.instance.addPostFrameCallback((_) => _check());
        }
        if (!app.settings.onboarded) {
          return OnboardingScreen(app: app, onDone: (_) {});
        }
        return Scaffold(
          // Edge to edge: the plate's paper runs under the status bar, the
          // Dynamic Island and the home indicator; NativePlate pads its
          // content clear of them instead.
          // The update notice sits here, outside the plate's RepaintBoundary,
          // so a download's progress does not redraw the plate.
          body: Stack(
            fit: StackFit.expand,
            children: [
              NativePlate(
                app: app,
                openSettings: _openSettings,
                onLoaded: widget.onPlateLoaded,
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: ModelNotice(app: app),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A slim paper strip along the top when a newer model build or offline
/// voice is ready.
@visibleForTesting
class ModelNotice extends StatelessWidget {
  ModelNotice({super.key, required AppState app})
      : updates = app.updates,
        models = app.models,
        speech = app.speech,
        settings = app.settings;

  @visibleForTesting
  const ModelNotice.parts({
    super.key,
    required this.updates,
    required this.models,
    required this.speech,
    required this.settings,
  });

  final ModelUpdates updates;
  final ModelManager models;
  final BirdSpeech speech;
  final Settings settings;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([updates, models, speech, settings]),
      builder: (context, _) {
        final failed = updates.failed;
        final busy = updates.busy;
        final offer = updates.notice;
        if (failed != null) {
          return _strip(
            'The download failed. It will be offered again.',
            [_act('Close', sepia, updates.dismissFailure)],
          );
        }
        if (busy != null) {
          final pct = ((models.progress[busy.spec.id] ?? 0) * 100).round();
          return _strip('Downloading ${busy.spec.name}… $pct%', const []);
        }
        if (offer != null) {
          final mb = (offer.model.bytes / 1e6).round();
          return _strip(
            'A newer ${offer.spec.name} is ready (${offer.label}, $mb MB).',
            [
              _act('Download', madder, () => unawaited(updates.accept(offer))),
              _act('Skip', sepia, () => updates.skip(offer)),
            ],
          );
        }

        if (speech.noticeError != null) {
          return _strip(
            'The voice download failed. It will be offered again.',
            [_act('Close', sepia, speech.dismissNoticeError)],
          );
        }
        if (speech.isInstalling) {
          if (speech.phase == SpeechPhase.compiling) {
            return _strip("Preparing Laura's voice…", const []);
          }
          final pct = (speech.downloadProgress * 100).round();
          return _strip("Downloading Laura's voice… $pct%", const []);
        }
        if (speech.isSupportedCached == true &&
            !speech.isInstalled &&
            !speech.noticeHeld &&
            !settings.voiceOfferSkipped) {
          final mb = (BirdSpeech.bundleZipBytes / 1e6).round();
          return _strip(
            "Laura's offline voice is ready to download ($mb MB).",
            [
              _act(
                'Download',
                ink,
                () => unawaited(speech.install(prewarm: true, fromNotice: true)),
              ),
              _act(
                'Skip',
                sepia,
                () => settings.update((x) => x.voiceOfferSkipped = true),
              ),
            ],
          );
        }
        return const SizedBox.shrink();
      },
    );
  }

  /// The sentence is one line inside the 600-wide strip; Download and Skip
  /// take the line under it, set well apart.
  Widget _strip(String text, List<Widget> actions) {
    final message = Text(
      text,
      textAlign: TextAlign.center,
      style: const TextStyle(
        fontFamily: serif,
        fontStyle: FontStyle.italic,
        fontSize: 16,
        color: ink,
      ),
    );
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
          child: PaperSurface(
            borderRadius: 14,
            opacity: 0.92,
            padding: EdgeInsets.fromLTRB(14, 6, actions.length == 1 ? 6 : 14, 6),
            child: actions.isEmpty
                ? message
                : actions.length == 1
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(child: message),
                          actions.single,
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          message,
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 40,
                            alignment: WrapAlignment.center,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: actions,
                          ),
                        ],
                      ),
          ),
        ),
      ),
    );
  }

  Widget _act(String label, Color color, VoidCallback onTap) {
    return TextButton(
      style: TextButton.styleFrom(
        foregroundColor: color,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(
          fontFamily: caps,
          fontSize: 15,
          fontWeight: FontWeight.w400,
        ),
      ),
      onPressed: onTap,
      child: Text(label),
    );
  }
}
