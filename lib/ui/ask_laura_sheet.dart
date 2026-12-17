import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:phonon_speech/phonon_speech.dart';

import '../app_state.dart';
import '../engine/bird_guide.dart';
import '../engine/bird_speech.dart';
import '../engine/geo_advisor.dart';
import '../main.dart' show caps, heartRed, ink, paper, paperDeep, rule, sepia, serif;
import '../native/species_traits.dart';
import '../store/detection_store.dart';
import 'paper_surface.dart';

/// Opens the vintage paper conversational **Ask Laura** dialog over [context].
Future<void> showAskLauraSheet(
  BuildContext context, {
  required AppState app,
  SpeciesTraits? traits,
  GuideSpeciesRef? initialSpecies,
  void Function(String sci, String common)? onOpenSpecies,
  BirdGuide? guideOverride,
}) {
  return showDialog<void>(
    context: context,
    useSafeArea: false,
    barrierColor: const Color(0x8C2A241C),
    builder: (dialogContext) => AskLauraSheet(
      app: app,
      traits: traits,
      initialSpecies: initialSpecies,
      onOpenSpecies: onOpenSpecies == null
          ? null
          : (sci, common) {
              Navigator.of(dialogContext).pop();
              onOpenSpecies(sci, common);
            },
      guideOverride: guideOverride,
    ),
  );
}

/// Conversational voice & text bird-guide dialog grounded in local species
/// traits, walk recordings, seasonality, and nearby sightings.
class AskLauraSheet extends StatefulWidget {
  AskLauraSheet({
    super.key,
    required AppState app,
    this.traits,
    this.initialSpecies,
    this.onOpenSpecies,
    this.guideOverride,
    this.canGenerateReplyOverride,
    this.startListeningOverride,
    this.stopListeningOverride,
  })  : speech = app.speech,
        store = app.store,
        geo = app.geo,
        isListeningBlocked = (() => app.engine.running || app.engine.starting);

  @visibleForTesting
  const AskLauraSheet.parts({
    super.key,
    required this.speech,
    required this.store,
    required this.geo,
    this.isListeningBlocked,
    this.traits,
    this.initialSpecies,
    this.onOpenSpecies,
    this.guideOverride,
    this.canGenerateReplyOverride,
    this.startListeningOverride,
    this.stopListeningOverride,
  });

  final BirdSpeech speech;
  final DetectionStore store;
  final GeoAdvisor geo;
  final bool Function()? isListeningBlocked;
  final SpeciesTraits? traits;
  final GuideSpeciesRef? initialSpecies;
  final void Function(String sci, String common)? onOpenSpecies;
  final BirdGuide? guideOverride;
  final Future<bool> Function()? canGenerateReplyOverride;
  final Future<bool> Function()? startListeningOverride;
  final Future<void> Function()? stopListeningOverride;

  @override
  State<AskLauraSheet> createState() => _AskLauraSheetState();
}

class _AskLauraSheetState extends State<AskLauraSheet> {
  late final BirdGuide _guide;
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();

  bool _thinking = false;
  bool _listening = false;
  bool _autoSpeak = true;
  bool _localAiAvailable = false;
  String _partialTranscript = '';
  String? _statusNote;
  String? _speakingTurnKey;

  BirdSpeech get _speech => widget.speech;

  @override
  void initState() {
    super.initState();
    _guide = widget.guideOverride ??
        BirdGuide(
          store: widget.store,
          geo: widget.geo,
          getTraits: () => widget.traits ?? SpeciesTraits.active,
          initialSpecies: widget.initialSpecies,
        );
    _autoSpeak = _speech.isInstalled;
    _speech.addListener(_onSpeechChanged);
    PhononSpeech.setOnTranscript(_handleTranscript);
    PhononSpeech.setOnListenError(_handleListenError);
    unawaited(_checkLocalAi());
  }

  Future<void> _checkLocalAi() async {
    final ok = await (widget.canGenerateReplyOverride ?? PhononSpeech.canGenerateReply)();
    if (mounted) setState(() => _localAiAvailable = ok);
  }

  void _onSpeechChanged() {
    if (!mounted) return;
    if (_speech.phase != SpeechPhase.speaking && _speakingTurnKey != null) {
      setState(() => _speakingTurnKey = null);
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    if (_listening) {
      unawaited((widget.stopListeningOverride ?? PhononSpeech.stopListening)());
    }
    PhononSpeech.setOnTranscript(null);
    PhononSpeech.setOnListenError(null);
    _speech.removeListener(_onSpeechChanged);
    unawaited(_speech.stop());
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _handleTranscript({required String text, required bool isFinal}) {
    if (!mounted) return;
    setState(() => _partialTranscript = text);
    if (isFinal && _listening) {
      final finalText = text.trim();
      setState(() => _listening = false);
      if (finalText.isNotEmpty) {
        unawaited(_submit(finalText));
      }
    }
  }

  void _handleListenError(String message) {
    if (!mounted) return;
    setState(() {
      _listening = false;
      _statusNote = message;
    });
  }

  Future<void> _toggleMic() async {
    hapticTap();
    if (_listening) {
      final captured = _partialTranscript.trim();
      setState(() => _listening = false);
      await (widget.stopListeningOverride ?? PhononSpeech.stopListening)();
      if (captured.isNotEmpty && !_thinking) {
        unawaited(_submit(captured));
      }
      return;
    }

    if (widget.isListeningBlocked?.call() == true) {
      setState(() {
        _statusNote = 'Stop bird listening to use the mic, or type your question.';
      });
      return;
    }

    await _speech.stop();
    if (!mounted) return;
    setState(() {
      _statusNote = null;
      _partialTranscript = '';
      _listening = true;
    });

    try {
      final started = await (widget.startListeningOverride ??
          () => PhononSpeech.startListening(
                locale: 'en-GB',
                contextualStrings: _guide.speechVocabularyHints(),
              ))();
      if (!started && mounted) {
        setState(() {
          _listening = false;
          _statusNote = 'Voice questions require an Apple device with Speech enabled.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _listening = false;
          _statusNote = e.toString().replaceFirst('PlatformException(', '').replaceAll(')', '');
        });
      }
    }
  }

  Future<void> _submit(String rawText) async {
    final question = rawText.trim();
    if (question.isEmpty || _thinking) return;
    _input.clear();
    setState(() {
      _thinking = true;
      _statusNote = null;
      _partialTranscript = '';
    });
    _scrollToBottom();

    try {
      final answer = await _guide.ask(question);
      if (!mounted) return;
      setState(() => _thinking = false);
      _scrollToBottom();
      if (_autoSpeak && _speech.isInstalled && answer.spokenText.isNotEmpty) {
        final key = 'guide:${_guide.history.length - 1}';
        setState(() => _speakingTurnKey = key);
        await _speech.toggleSpeak(key: key, text: answer.spokenText);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _thinking = false;
          _statusNote = 'Could not answer right now: $e';
        });
      }
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      unawaited(_scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      ));
    });
  }

  List<String> get _starterPrompts {
    final sp = widget.initialSpecies ?? _guide.activeSpecies;
    if (sp != null) {
      return [
        'Tell me about ${sp.common}',
        'Where can I hear one?',
        'What does it eat?',
        'Have I heard one?',
      ];
    }
    return const [
      'Tell me about Tawny Owls',
      'Where can I hear a Barn Owl?',
      'What have I heard most?',
      'Tell me about European Robin',
    ];
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final narrow = size.width < 640;

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(narrow, pad.top),
        const Divider(height: 1, color: rule),
        _buildVoiceDownloadBar(),
        Expanded(
          child: _guide.history.isEmpty && !_listening && !_thinking
              ? _buildEmptyState()
              : _buildHistoryList(),
        ),
        if (_listening) _buildListeningBanner(),
        if (_statusNote != null) _buildStatusBanner(_statusNote!),
        const Divider(height: 1, color: rule),
        _buildComposer(narrow ? pad.bottom : 0),
      ],
    );

    if (narrow) {
      return Dialog.fullscreen(
        backgroundColor: paper,
        child: body,
      );
    }

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 580,
          maxHeight: math.min(680, size.height * 0.86),
        ),
        child: PaperSurface(
          borderRadius: 16,
          opacity: 0.98,
          padding: EdgeInsets.zero,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: body,
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(bool narrow, double topPad) {
    return Padding(
      padding: EdgeInsets.fromLTRB(18, narrow ? math.max(12.0, topPad) : 14, 10, 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Ask Laura',
                  style: TextStyle(fontFamily: caps, fontSize: 18, letterSpacing: 0.9, color: ink),
                ),
                Text(
                  _localAiAvailable
                      ? 'On-device field guide · Apple Intelligence'
                      : 'Offline field guide',
                  style: const TextStyle(
                    fontFamily: serif,
                    fontStyle: FontStyle.italic,
                    fontSize: 13,
                    color: sepia,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: _autoSpeak ? 'Mute Laura replies' : 'Speak Laura replies aloud',
            icon: Icon(_autoSpeak ? Symbols.volume_up : Symbols.volume_off, size: 20, color: ink),
            onPressed: () {
              hapticTap();
              setState(() => _autoSpeak = !_autoSpeak);
              if (!_autoSpeak) unawaited(_speech.stop());
            },
          ),
          IconButton(
            tooltip: 'Close',
            icon: const Icon(Symbols.close, color: ink),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _buildVoiceDownloadBar() {
    if (_speech.isInstalled) return const SizedBox.shrink();
    if (_speech.isInstalling) {
      final msg = _speech.phase == SpeechPhase.compiling
          ? "Preparing Laura's voice…"
          : "Downloading Laura's voice… ${(_speech.downloadProgress * 100).round()}%";
      return Container(
        color: paperDeep.withValues(alpha: 0.7),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Text(
          msg,
          style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 13, color: ink),
        ),
      );
    }
    if (_speech.isSupportedCached != true) return const SizedBox.shrink();
    return Container(
      color: paperDeep.withValues(alpha: 0.7),
      padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
      child: Row(
        children: [
          const Expanded(
            child: Text(
              "Laura's offline voice isn't downloaded yet — replies still show in text.",
              style: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 13, color: sepia),
            ),
          ),
          TextButton(
            onPressed: () => unawaited(_speech.install(prewarm: true)),
            child: const Text('Download'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Symbols.record_voice_over, size: 32, color: sepia.withValues(alpha: 0.8)),
            const SizedBox(height: 10),
            const Text(
              "Ask about any bird, where and when to hear it, or what you've recorded on your walks.",
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: serif,
                fontStyle: FontStyle.italic,
                fontSize: 15.5,
                height: 1.4,
                color: sepia,
              ),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                for (final prompt in _starterPrompts)
                  Material(
                    color: paperDeep.withValues(alpha: 0.65),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: const BorderSide(color: rule, width: 0.8),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () {
                        hapticTap();
                        unawaited(_submit(prompt));
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                        child: Text(
                          prompt,
                          style: const TextStyle(fontFamily: serif, fontSize: 14, color: ink),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryList() {
    final turns = _guide.history;
    return ListView.separated(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      itemCount: turns.length + (_thinking ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (_, idx) {
        if (idx >= turns.length) {
          return const Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text(
                'Checking the field notes…',
                style: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 14, color: sepia),
              ),
            ),
          );
        }
        final turn = turns[idx];
        if (turn.role == 'user') {
          return Align(
            alignment: Alignment.centerRight,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: paperDeep,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: rule, width: 0.8),
                ),
                child: Text(
                  turn.text,
                  style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 15, color: ink),
                ),
              ),
            ),
          );
        }

        final key = 'guide:$idx';
        final isPlaying = _speakingTurnKey == key && _speech.phase == SpeechPhase.speaking;
        final sp = turn.species;
        return Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 470),
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 11, 10, 10),
              decoration: BoxDecoration(
                color: paper,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: rule),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (turn.correctedFrom != null && sp != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        'Heard “${turn.correctedFrom}” · showing ${sp.common}',
                        style: const TextStyle(
                          fontFamily: serif,
                          fontStyle: FontStyle.italic,
                          fontSize: 12,
                          color: sepia,
                        ),
                      ),
                    ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          turn.text,
                          style: const TextStyle(fontFamily: serif, fontSize: 15.5, height: 1.45, color: ink),
                        ),
                      ),
                      if (_speech.isInstalled)
                        IconButton(
                          tooltip: isPlaying ? 'Stop speaking' : 'Read aloud',
                          constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                          padding: EdgeInsets.zero,
                          icon: Icon(isPlaying ? Symbols.stop_circle : Symbols.volume_up, size: 19, color: ink),
                          onPressed: () {
                            hapticTap();
                            setState(() => _speakingTurnKey = isPlaying ? null : key);
                            unawaited(_speech.toggleSpeak(
                              key: key,
                              text: formatGuideReplyForSpeech(turn.text),
                            ));
                          },
                        ),
                    ],
                  ),
                  if (turn.suggestions.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final sug in turn.suggestions)
                          Material(
                            color: paperDeep.withValues(alpha: 0.7),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                              side: const BorderSide(color: rule, width: 0.8),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: _thinking
                                  ? null
                                  : () {
                                      hapticTap();
                                      unawaited(_submit('Tell me about ${sug.common}'));
                                    },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                child: Text(
                                  sug.common,
                                  style: const TextStyle(fontFamily: serif, fontSize: 13.5, color: ink),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                  if (turn.sources.isNotEmpty || (sp != null && widget.onOpenSpecies != null)) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (sp != null && widget.onOpenSpecies != null)
                          Material(
                            color: paperDeep.withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(10),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => widget.onOpenSpecies!(sp.sci, sp.common),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      sp.common,
                                      style: const TextStyle(fontFamily: caps, fontSize: 12, color: ink),
                                    ),
                                    const SizedBox(width: 4),
                                    const Icon(Symbols.open_in_new, size: 13, color: sepia),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        if (turn.sources.isNotEmpty)
                          Text(
                            turn.sources.join(' · '),
                            style: const TextStyle(
                              fontFamily: serif,
                              fontStyle: FontStyle.italic,
                              fontSize: 12,
                              color: sepia,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildListeningBanner() {
    return Container(
      color: paperDeep.withValues(alpha: 0.85),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(color: heartRed, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _partialTranscript.isEmpty ? 'Listening… speak your question' : _partialTranscript,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 14, color: ink),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBanner(String note) {
    return Container(
      color: paperDeep.withValues(alpha: 0.65),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Text(
        note,
        style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 13, color: sepia),
      ),
    );
  }

  Widget _buildComposer(double bottomPad) {
    return Padding(
      padding: EdgeInsets.fromLTRB(12, 8, 10, math.max(10.0, bottomPad + 6)),
      child: Row(
        children: [
          IconButton(
            tooltip: _listening ? 'Stop listening' : 'Speak a question',
            icon: Icon(
              _listening ? Symbols.stop_circle : Symbols.mic,
              size: 22,
              color: _listening ? heartRed : ink,
            ),
            onPressed: _toggleMic,
          ),
          Expanded(
            child: TextField(
              controller: _input,
              textInputAction: TextInputAction.send,
              style: const TextStyle(fontFamily: serif, fontSize: 15.5, color: ink),
              decoration: InputDecoration(
                hintText: 'Ask about a bird or your walks…',
                hintStyle: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, color: sepia.withValues(alpha: 0.75)),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                filled: true,
                fillColor: paperDeep.withValues(alpha: 0.45),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: rule, width: 0.8),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: rule, width: 0.8),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: ink, width: 1.0),
                ),
              ),
              onSubmitted: _submit,
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: 'Ask',
            icon: const Icon(Symbols.arrow_upward, size: 20, color: ink),
            onPressed: _thinking ? null : () => unawaited(_submit(_input.text)),
          ),
        ],
      ),
    );
  }
}
