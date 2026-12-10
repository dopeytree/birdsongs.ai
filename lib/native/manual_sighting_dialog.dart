import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../app_state.dart';
import '../main.dart' show caps, ink, madder, paper, paperDeep, rule, sepia, serif;
import '../store/detection_store.dart';
import '../ui/paper_surface.dart' show hapticTap;
import '../ui/plate_buttons.dart' show SourcePill;
import 'codex_catalog.dart';

/// Vintage paper dialog for manually logging a local bird sighting (seen,
/// heard, or both) with an optional field note.
class LogSightingDialog extends StatefulWidget {
  const LogSightingDialog({
    super.key,
    required this.app,
    this.initialSession,
  });

  final AppState app;
  final Session? initialSession;

  static Future<Detection?> show(
    BuildContext context, {
    required AppState app,
    Session? initialSession,
  }) =>
      showDialog<Detection?>(
        context: context,
        barrierColor: const Color(0x8C2A241C),
        builder: (_) => LogSightingDialog(app: app, initialSession: initialSession),
      );

  @override
  State<LogSightingDialog> createState() => _LogSightingDialogState();
}

class _LogSightingDialogState extends State<LogSightingDialog> {
  final TextEditingController _speciesCtrl = TextEditingController();
  final TextEditingController _noteCtrl = TextEditingController();

  List<CodexSpecies> _catalog = const [];
  List<CodexSpecies> _matches = const [];
  CodexSpecies? _selected;
  String _evidence = 'seen';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadCatalog());
  }

  @override
  void dispose() {
    _speciesCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCatalog() async {
    try {
      final loaded = await CodexCatalog.load(
        models: widget.app.models,
        store: widget.app.store,
        allowDownloadLabels: false,
      );
      if (!mounted) return;
      setState(() {
        _catalog = loaded;
        _updateMatches(_speciesCtrl.text);
      });
    } catch (_) {}
  }

  void _updateMatches(String raw) {
    final q = raw.trim().toLowerCase();
    if (q.isEmpty) {
      _matches = const [];
      return;
    }
    final starts = <CodexSpecies>[];
    final contains = <CodexSpecies>[];
    for (final sp in _catalog) {
      final c = sp.common.toLowerCase();
      final s = sp.sci.toLowerCase();
      if (c.startsWith(q) || s.startsWith(q)) {
        starts.add(sp);
      } else if (c.contains(q) || s.contains(q)) {
        contains.add(sp);
      }
      if (starts.length >= 8) break;
    }
    _matches = [...starts, ...contains].take(8).toList();
  }

  Future<void> _submit() async {
    final raw = _speciesCtrl.text.trim();
    if (_saving || (raw.isEmpty && _selected == null)) return;
    setState(() => _saving = true);
    hapticTap();

    final sci = _selected?.sci ?? raw;
    final common = _selected?.common ?? raw;
    final note = _noteCtrl.text.trim();
    final targetSession = widget.initialSession ?? widget.app.store.selected;
    final now = DateTime.now();
    final DateTime at;
    if (targetSession != null && !targetSession.live) {
      final end = targetSession.end ?? targetSession.start;
      at = now.isBefore(targetSession.start)
          ? targetSession.start
          : (now.isAfter(end) ? end : now);
    } else {
      at = (targetSession != null && now.isBefore(targetSession.start))
          ? targetSession.start
          : now;
    }

    final det = await widget.app.store.add(
      model: 'manual',
      sci: sci,
      common: common,
      confidence: 1.0,
      at: at,
      session: targetSession,
      source: 'manual',
      evidence: _evidence,
      note: note.isEmpty ? null : note,
      lat: targetSession?.lat,
      lon: targetSession?.lon,
    );
    final ses = widget.app.store.sessionOf(det) ?? targetSession;
    widget.app.journal.recordLiveDetection(
      det,
      settings: widget.app.settings,
      placeName: ses?.placeName,
    );
    if (!mounted) return;
    Navigator.of(context).pop(det);
  }

  Widget _evidenceOption(String value, String label, BorderRadius radius) {
    final active = _evidence == value;
    return Material(
      color: active ? ink : Colors.transparent,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          hapticTap();
          setState(() => _evidence = value);
        },
        hoverColor: ink.withValues(alpha: 0.08),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: SizedBox(
            height: SourcePill.height,
            child: Center(
              child: Text(
                label,
                style: TextStyle(
                  fontFamily: caps,
                  fontSize: 12,
                  letterSpacing: 0.4,
                  color: active ? paper : ink.withValues(alpha: 0.78),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canSubmit = !_saving && (_selected != null || _speciesCtrl.text.trim().isNotEmpty);
    return Dialog(
      backgroundColor: paper,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: rule),
        borderRadius: BorderRadius.circular(6),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Text(
                    'Log sighting',
                    style: TextStyle(fontFamily: caps, fontSize: 16, letterSpacing: 0.8, color: ink),
                  ),
                  const Spacer(),
                  IconButton(
                    constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                    padding: EdgeInsets.zero,
                    iconSize: 18,
                    tooltip: 'Close',
                    icon: const Icon(Symbols.close, color: ink),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _speciesCtrl,
                autofocus: true,
                style: const TextStyle(fontFamily: serif, fontSize: 15, color: ink),
                decoration: InputDecoration(
                  labelText: 'Species (common or scientific name)',
                  labelStyle: const TextStyle(fontFamily: serif, fontSize: 13, color: sepia),
                  filled: true,
                  fillColor: paperDeep.withValues(alpha: 0.35),
                  isDense: true,
                  border: const OutlineInputBorder(borderSide: BorderSide(color: rule)),
                  enabledBorder: const OutlineInputBorder(borderSide: BorderSide(color: rule)),
                  focusedBorder: const OutlineInputBorder(borderSide: BorderSide(color: ink)),
                  suffixIcon: _speciesCtrl.text.isEmpty
                      ? null
                      : IconButton(
                          iconSize: 17,
                          icon: const Icon(Symbols.close, color: sepia),
                          onPressed: () => setState(() {
                            _speciesCtrl.clear();
                            _selected = null;
                            _matches = const [];
                          }),
                        ),
                ),
                onChanged: (v) {
                  setState(() {
                    if (_selected != null && v.trim() != _selected!.common) {
                      _selected = null;
                    }
                    _updateMatches(v);
                  });
                },
                onSubmitted: (_) => unawaited(_submit()),
              ),
              if (_matches.isNotEmpty && _selected == null) ...[
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 190),
                  child: Container(
                    decoration: BoxDecoration(
                      color: paperDeep.withValues(alpha: 0.30),
                      border: Border.all(color: rule),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _matches.length,
                      separatorBuilder: (_, __) => const Divider(height: 1, color: rule),
                      itemBuilder: (_, i) {
                        final sp = _matches[i];
                        return InkWell(
                          onTap: () {
                            hapticTap();
                            setState(() {
                              _selected = sp;
                              _speciesCtrl.text = sp.common;
                              _matches = const [];
                            });
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    sp.common,
                                    style: const TextStyle(fontFamily: serif, fontSize: 14, color: ink),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  sp.sci,
                                  style: const TextStyle(
                                    fontFamily: serif,
                                    fontStyle: FontStyle.italic,
                                    fontSize: 12,
                                    color: sepia,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  const Text('Evidence', style: TextStyle(fontFamily: serif, fontSize: 13.5, color: sepia)),
                  const Spacer(),
                  Container(
                    height: SourcePill.height,
                    decoration: BoxDecoration(
                      color: paper.withValues(alpha: 0.85),
                      border: Border.all(color: ink.withValues(alpha: 0.45)),
                      borderRadius: BorderRadius.circular(SourcePill.height / 2 + 1),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _evidenceOption(
                          'seen',
                          'Seen',
                          const BorderRadius.horizontal(left: Radius.circular(SourcePill.height / 2)),
                        ),
                        _evidenceOption('heard', 'Heard', BorderRadius.zero),
                        _evidenceOption(
                          'heard_and_seen',
                          'Both',
                          const BorderRadius.horizontal(right: Radius.circular(SourcePill.height / 2)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _noteCtrl,
                style: const TextStyle(fontFamily: serif, fontSize: 14, color: ink),
                decoration: InputDecoration(
                  labelText: 'Field note (optional)',
                  hintText: 'Perched on oak branch',
                  labelStyle: const TextStyle(fontFamily: serif, fontSize: 13, color: sepia),
                  hintStyle: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, color: sepia.withValues(alpha: 0.6)),
                  filled: true,
                  fillColor: paperDeep.withValues(alpha: 0.35),
                  isDense: true,
                  border: const OutlineInputBorder(borderSide: BorderSide(color: rule)),
                  enabledBorder: const OutlineInputBorder(borderSide: BorderSide(color: rule)),
                  focusedBorder: const OutlineInputBorder(borderSide: BorderSide(color: ink)),
                ),
                onSubmitted: (_) => unawaited(_submit()),
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _saving ? null : () => Navigator.of(context).pop(),
                    child: const Text('Cancel', style: TextStyle(fontFamily: serif, color: sepia)),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: canSubmit ? () => unawaited(_submit()) : null,
                    child: Text(
                      _saving ? 'Saving…' : 'Log sighting',
                      style: TextStyle(
                        fontFamily: caps,
                        letterSpacing: 0.4,
                        color: canSubmit ? madder : sepia.withValues(alpha: 0.45),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
