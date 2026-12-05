import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_symbols_icons/symbols.dart';

import '../app_state.dart';
import '../main.dart' show paper, rule;
import 'paper_surface.dart';
import 'plate_buttons.dart';
import 'settings_screen.dart';

/// The plate's menu button. Slides Settings in cleanly from the right:
/// a 420 px sidebar on desktop / iPad (so the plate stays visible and updates
/// live beside it), or full screen on phones.
class SettingsButton extends StatelessWidget {
  const SettingsButton({
    super.key,
    required this.app,
    required this.color,
    this.adaptiveContrast = false,
    this.onGoHome,
    this.onOpenMap,
    this.onOpenCalendar,
    this.onOpenSonograph,
    this.onLogSighting,
    this.onOpenJournal,
    this.onOpenCodex,
    this.onOpenBestSession,
  });

  final AppState app;
  final Color color;
  final bool adaptiveContrast;
  final VoidCallback? onGoHome;
  final VoidCallback? onOpenMap;
  final VoidCallback? onOpenCalendar;
  final VoidCallback? onOpenSonograph;
  final VoidCallback? onLogSighting;
  final VoidCallback? onOpenJournal;
  final VoidCallback? onOpenCodex;
  final VoidCallback? onOpenBestSession;

  void _open(BuildContext context) {
    Navigator.of(context).push(PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: true,
      barrierColor: const Color(0x382A241C),
      barrierLabel: 'Close settings',
      transitionDuration: const Duration(milliseconds: 240),
      reverseTransitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (context, _, __) {
        final wide = MediaQuery.sizeOf(context).width >= 820;
        final sheet = CallbackShortcuts(
          bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).maybePop()},
          child: Focus(
            autofocus: true,
            child: SettingsScreen(
              app: app,
              onGoHome: onGoHome,
              onOpenMap: onOpenMap,
              onOpenCalendar: onOpenCalendar,
              onOpenSonograph: onOpenSonograph,
              onLogSighting: onLogSighting,
              onOpenJournal: onOpenJournal,
              onOpenCodex: onOpenCodex,
              onOpenBestSession: onOpenBestSession,
            ),
          ),
        );
        if (!wide) return sheet;
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            width: 420,
            decoration: const BoxDecoration(
              color: paper,
              border: Border(left: BorderSide(color: rule)),
              boxShadow: [BoxShadow(color: Color(0x3D2A241C), blurRadius: 24, offset: Offset(-4, 0))],
            ),
            child: sheet,
          ),
        );
      },
      transitionsBuilder: (context, anim, _, child) => SlideTransition(
        position: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero)
            .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic)),
        child: child,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final glyph = Icon(Symbols.menu, color: adaptiveContrast ? adaptiveInkSource : color);
    return IconButton(
      tooltip: 'Settings',
      constraints: const BoxConstraints.tightFor(
          width: SourcePill.rowHeight, height: SourcePill.rowHeight),
      icon: adaptiveContrast ? AdaptiveContrast(child: glyph) : glyph,
      color: color,
      onPressed: () {
        hapticTap();
        _open(context);
      },
    );
  }
}
