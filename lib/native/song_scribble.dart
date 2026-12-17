import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../engine/listen_engine.dart';
import '../engine/scribble_trace.dart';
import '../main.dart' show ink, paper, rule, sepia, serif;
import '../ui/paper_surface.dart';
import 'sonograph_grid.dart' show SonographPalette;

/// The live sound visualizer along the bottom of the plate, between the
/// buttons: a high-resolution grayscale sonograph (default unfiltered, or
/// noise-filtered), a sepia pencil scribble, or a lighter black waveform,
/// drifting smoothly to the left, with the latest detected bird shown in a
/// crisp paper ticket (or plain italic text) in the middle gap — consistently
/// for both local and remote.
class SongScribble extends StatefulWidget {
  const SongScribble({
    super.key,
    required this.engine,
    this.showLine = true,
    this.mode = 'scope_unfiltered',
    this.remote = false,
    this.latestName,
    this.showLatest = true,
    this.useTicket = true,
    this.labelOffsetX = 0.0,
    this.onTapLatest,
    this.onTapScope,
  });

  final ListenEngine engine;
  final bool showLine;

  /// `'scope_unfiltered'` (default raw sonograph), `'scope_sharp'` (filtered
  /// sonograph), `'scribble'` (pencil), or `'wave'`.
  final String mode;
  final bool remote;

  /// Latest detected species name in the active local session or remote feed.
  final String? latestName;

  /// Whether to show the latest detected bird along the bottom at all.
  final bool showLatest;

  /// Whether to draw the latest detection inside a paper ticket box.
  final bool useTicket;

  /// Horizontal shift in logical pixels applied to the latest-bird label and
  /// its clearing gap relative to the strip centre.
  final double labelOffsetX;

  /// Optional tap callback to open the latest detected bird's card.
  final VoidCallback? onTapLatest;

  /// Optional tap callback on the sonograph strip to open full-screen mode.
  final VoidCallback? onTapScope;

  @override
  State<SongScribble> createState() => _SongScribbleState();
}

class _SongScribbleState extends State<SongScribble> with SingleTickerProviderStateMixin {
  /// A quiet trace shared by remote views so they draw the exact same resting
  /// line as local mode when not recording.
  static final ScribbleTrace _quiet = ScribbleTrace();

  late final Ticker _ticker = createTicker(_frame);
  final SonographTexture _texture = SonographTexture();
  Duration _last = Duration.zero, _painted = Duration.zero;

  /// The right-hand end of the line, in slices (20 ms for scribble/wave,
  /// 10 ms columns for the HD sonograph): follows the sound smoothly.
  double _head = 0;
  double _sonoHead = 0;

  /// The name's gap, 0 (shut) to 1 (open), and the name in it.
  double _open = 0;
  String? _name;

  // The name's width, kept until the name or the room changes.
  String? _measured;
  double _measuredAt = 0, _nameWidth = 0;

  static const _nameStyle =
      TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 15, height: 1.15, color: ink);

  ScribbleTrace get _trace => widget.remote ? _quiet : widget.engine.scribble;

  String? get _activeLabel {
    if (!widget.showLatest) return null;
    if (!widget.remote && widget.engine.liveName != null) return widget.engine.liveName;
    return widget.latestName;
  }

  @override
  void initState() {
    super.initState();
    _head = _trace.count.toDouble();
    _sonoHead = _trace.sonographCount.toDouble();
    final initial = _activeLabel;
    if (initial != null) {
      _name = initial;
      _open = 1.0;
    }
    widget.engine.addListener(_changed);
    _changed();
  }

  @override
  void didUpdateWidget(SongScribble old) {
    super.didUpdateWidget(old);
    if (old.remote != widget.remote) {
      _head = _trace.count.toDouble();
      _sonoHead = _trace.sonographCount.toDouble();
    }
    if (old.remote != widget.remote ||
        old.latestName != widget.latestName ||
        old.showLatest != widget.showLatest ||
        old.useTicket != widget.useTicket) {
      final target = _activeLabel;
      if (target != null) _name = target;
      _changed();
    }
  }

  @override
  void dispose() {
    widget.engine.removeListener(_changed);
    _ticker.dispose();
    _texture.dispose();
    super.dispose();
  }

  void _changed() {
    final target = _activeLabel;
    final want = target != null ? 1.0 : 0.0;
    final running = !widget.remote && widget.engine.running;
    final needAnim = running || (_open - want).abs() > 0.001;
    if (needAnim && !_ticker.isActive) {
      _last = Duration.zero;
      _head = _trace.count.toDouble();
      _sonoHead = _trace.sonographCount.toDouble();
      _ticker.start();
    } else if (!needAnim && _ticker.isActive) {
      _ticker.stop();
      setState(() {
        _head = _trace.count.toDouble();
        _sonoHead = _trace.sonographCount.toDouble();
        _open = want;
        _name = target;
      });
    } else if (!needAnim) {
      if (mounted) {
        setState(() {
          _open = want;
          _name = target;
        });
      }
    }
  }

  void _frame(Duration t) {
    final dt = _last == Duration.zero ? 0.0 : (t - _last).inMicroseconds / 1e6;
    _last = t;
    final running = !widget.remote && widget.engine.running;
    if (running) {
      final count = widget.engine.scribble.count.toDouble();
      _head = (_head + dt * 1000 / ScribbleTrace.sliceMs).clamp(count - 12, count).toDouble();
      final sCount = widget.engine.scribble.sonographCount.toDouble();
      _sonoHead = (_sonoHead + dt * 1000 / ScribbleTrace.sonographSliceMs).clamp(sCount - 24, sCount).toDouble();
    }
    final target = _activeLabel;
    if (target != null) _name = target;
    final want = target != null ? 1.0 : 0.0;
    _open = (_open + (want > _open ? dt : -dt) / .35).clamp(0.0, 1.0);
    if (_open == 0) _name = null;
    if (!running && (_open - want).abs() <= 0.001) {
      _open = want;
      _ticker.stop();
      setState(() {});
      return;
    }
    // 60 fps for sonograph and pencil scribble, 30 fps for the lighter wave mode
    final frameMs = widget.mode == 'wave' ? 32 : 15;
    if (t - _painted < Duration(milliseconds: frameMs)) return;
    _painted = t;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final trace = _trace;
      final isWave = widget.mode == 'wave';
      final isScribble = widget.mode == 'scribble';
      final isScope = !isWave && !isScribble;
      // 20 ms slices for scribble/wave; 10 ms HD columns (0.75 px/col = same scroll speed) for sonograph.
      final shown = math.min(trace.capacity - 16, math.max(8, (w / ScribbleTrace.unit).round()));
      final from = _head - shown;
      final base = from.floor();
      final sonoShown = math.min(trace.sonographCapacity - 32, math.max(16, (w / 0.75).round()));
      final sonoFrom = _sonoHead - sonoShown;
      final sonoBase = sonoFrom.floor();
      final win = isScope ? null : trace.window(base, shown + 2);
      if (isScope && widget.showLine) {
        _texture.update(
          trace,
          sonoBase,
          sonoShown + 6,
          binStride: 4,
          onReady: () {
            if (mounted && !_ticker.isActive) setState(() {});
          },
        );
      }
      final name = _name;
      final labelExtra = widget.useTicket ? 30.0 : 18.0;
      final maxShift = math.max(0.0, w / 2 - 24);
      final offsetX = widget.labelOffsetX.clamp(-maxShift, maxShift).toDouble();
      final maxLabelWidth = math.max(0.0, math.min(w / 2 + offsetX, w / 2 - offsetX) * 2 - 24);
      var gap = 0.0;
      if (name != null && _open > 0) {
        if (name != _measured || maxLabelWidth != _measuredAt) {
          final tp = TextPainter(
              text: TextSpan(text: name, style: _nameStyle),
              maxLines: 1,
              textDirection: TextDirection.ltr)
            ..layout(maxWidth: maxLabelWidth);
          _measured = name;
          _measuredAt = maxLabelWidth;
          _nameWidth = tp.width;
          tp.dispose();
        }
        gap = (_nameWidth + labelExtra) * Curves.easeInOut.transform(_open);
      }
      final nameStyle = isWave ? _nameStyle.copyWith(color: ink) : _nameStyle.copyWith(color: sepia);
      final linePaint = RepaintBoundary(
        child: CustomPaint(
          painter: isScope
              ? SonographPainter(
                  image: _texture.image,
                  imageBase: _texture.imageBase,
                  imageCols: _texture.imageCols,
                  from: sonoFrom,
                  span: sonoShown.toDouble(),
                  gap: gap,
                  gapOffsetX: offsetX,
                  showBaseline: true,
                  fadeEdges: true,
                  verticalPadding: 3.0,
                )
              : isWave
                  ? SimpleWavePainter(
                      level: win!.level,
                      shift: from - base,
                      gap: gap,
                      gapOffsetX: offsetX,
                    )
                  : SongScribblePainter(
                      level: win!.level,
                      pitch: win.pitch,
                      phase: win.phase,
                      base: base.toDouble(),
                      shift: from - base,
                      gap: gap,
                      gapOffsetX: offsetX,
                    ),
        ),
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          if (widget.showLine)
            if (isScope && widget.onTapScope != null)
              Semantics(
                button: true,
                label: 'Open full-screen sonograph',
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      hapticTap();
                      widget.onTapScope!();
                    },
                    child: linePaint,
                  ),
                ),
              )
            else
              IgnorePointer(child: linePaint),
          if (name != null && _open > 0.01)
            Center(
              child: Transform.translate(
                offset: Offset(offsetX, 0),
                child: Opacity(
                  opacity: Curves.easeIn.transform(_open),
                  child: Semantics(
                    liveRegion: true,
                    button: widget.onTapLatest != null,
                    label: 'Latest detection: $name',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.onTapLatest == null
                          ? null
                          : () {
                              hapticTap();
                              widget.onTapLatest!();
                            },
                      child: MouseRegion(
                        cursor: widget.onTapLatest != null ? SystemMouseCursors.click : SystemMouseCursors.basic,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: maxLabelWidth),
                          child: widget.useTicket
                              ? Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: paper,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: rule),
                                  ),
                                  child: Text(
                                    name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: nameStyle,
                                  ),
                                )
                              : Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                  child: Text(
                                    name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: nameStyle,
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    });
  }
}

List<(double, double)> _visibleBaselineSpans(
  double w, {
  double centerGap = 0,
  double centerOffsetX = 0,
  double? leftGapCenter,
  double leftGapWidth = 0,
}) {
  final centerX = (w / 2 + centerOffsetX).clamp(0.0, w);
  final cuts = <(double, double)>[
    if (leftGapCenter != null && leftGapWidth > 0)
      (math.max(0.0, leftGapCenter - leftGapWidth / 2), math.min(w, leftGapCenter + leftGapWidth / 2)),
    if (centerGap > 0)
      (math.max(0.0, centerX - centerGap / 2), math.min(w, centerX + centerGap / 2)),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  final spans = <(double, double)>[];
  var cursor = 0.0;
  for (final (a, b) in cuts) {
    if (a > cursor) spans.add((cursor, a));
    if (b > cursor) cursor = b;
  }
  if (cursor < w) spans.add((cursor, w));
  return spans;
}

/// A pencil scribble of the sound being heard. Art, not a measurement:
/// louder sound presses harder and loops taller; higher sound makes
/// quicker, tighter marks. Quiet, it is a faint resting line with a tremor.
/// A second, fainter pass runs just off the first, as a pencil gone over
/// twice.
///
/// [level] and [pitch] are 0 to 1 per slice, oldest first; [phase] is the
/// pencil's swing at each (from [ScribbleTrace]; worked out here when not
/// given). Slice [shift] (0 to 1) is at the left edge and the line runs
/// across all but the last; [base] numbers the first slice, so the wobble
/// travels with the sound. [gap] keeps the middle clear for a bird's name;
/// the line eases down to rest either side of it.
class SongScribblePainter extends CustomPainter {
  const SongScribblePainter({
    required this.level,
    required this.pitch,
    this.phase,
    this.base = 0,
    this.shift = 0,
    this.gap = 0,
    this.gapOffsetX = 0.0,
    this.leftGapCenter,
    this.leftGapWidth = 0,
    this.color = sepia,
  });

  final List<double> level;
  final List<double> pitch;
  final List<double>? phase;
  final double base;
  final double shift;
  final double gap;
  final double gapOffsetX;
  final double? leftGapCenter;
  final double leftGapWidth;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || level.length < 3) return;
    final swing = phase ?? _phaseOf();
    _pass(canvas, size, swing, seed: 0, alpha: 1, width: 1, lift: 0);
    _pass(canvas, size, swing, seed: 37.3, alpha: .32, width: .7, lift: .7);
  }

  List<double> _phaseOf() {
    final out = List<double>.filled(level.length, 0);
    for (var k = 1; k < level.length; k++) {
      out[k] = out[k - 1] +
          ScribbleTrace.swing(level[k - 1], pitch[k - 1], (base + k - 1) * ScribbleTrace.unit) *
              ScribbleTrace.unit;
    }
    return out;
  }

  void _pass(Canvas canvas, Size size, List<double> swing,
      {required double seed, required double alpha, required double width, required double lift}) {
    final w = size.width, mid = size.height / 2 + lift;
    final span = level.length - 2;
    final steps = (w * 3).ceil();
    final dx = w / steps;
    final half = gap / 2;
    final pts = <Offset>[];
    final press = <double>[];
    final noise = ScribbleTrace.noise;
    for (var i = 0; i <= steps; i++) {
      final x0 = i * dx;
      final s = shift + x0 / w * span;
      final xa = (base + s) * ScribbleTrace.unit; // where along the sound
      var a = _at(level, s);
      final p = _at(pitch, s);
      final theta = _at(swing, s) + seed;
      // ease down to rest at the ends and either side of the name / icon
      final edge = _smooth(math.min(x0, w - x0) / 14);
      final gapCenter = (w / 2 + gapOffsetX).clamp(0.0, w);
      final fromMid = (x0 - gapCenter).abs();
      final centerClear = gap <= 0 ? 1.0 : _smooth((fromMid - half) / 16);
      final fromLeft = leftGapCenter == null ? double.infinity : (x0 - leftGapCenter!).abs();
      final leftHalf = leftGapWidth / 2;
      final leftClear = (leftGapCenter == null || leftGapWidth <= 0)
          ? 1.0
          : _smooth((fromLeft - leftHalf) / 14);
      a *= edge * centerClear * leftClear;
      if ((gap > 0 && fromMid < half) || (leftGapWidth > 0 && fromLeft < leftHalf)) {
        pts.add(Offset.infinite);
        press.add(0);
        continue;
      }
      final n1 = noise(xa * .072 + seed);
      final n2 = noise(xa * .5 + seed * 2);
      // loops: the pencil runs back on itself when it presses hard; the
      // loops' size and height wander, as a hand's would
      final r = a * (7 - 3.5 * p) * (.55 + .7 * (noise(theta * .21 + seed * .1) * .5 + .5));
      final x = x0 + r * math.cos(theta) + n2 * .35;
      final tall = .9 + a * size.height * .42 * (.5 + .7 * (noise(theta * .37 + 9) * .5 + .5));
      final wander = noise(theta * .13 + 4) * a * 4;
      final y = mid + wander + tall * math.sin(theta) * (a > .04 ? 1 : .55) + n1 * 1.1 + n2 * .35;
      pts.add(Offset(x, y));
      press.add(edge * (.38 + .62 * math.min(1.0, a * 1.4)));
    }
    // short runs, each with its own weight and darkness: pencil grain
    const run = 12;
    final path = Path();
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (var i = 0; i + 1 < pts.length; i += run) {
      path.reset();
      var started = false;
      var sum = 0.0, count = 0;
      for (var j = i; j <= math.min(i + run, pts.length - 1); j++) {
        final q = pts[j];
        if (q == Offset.infinite) {
          started = false;
          continue;
        }
        started ? path.lineTo(q.dx, q.dy) : path.moveTo(q.dx, q.dy);
        started = true;
        sum += press[j];
        count++;
      }
      if (count < 2) continue;
      // grain tied to the sound's place, so it travels with the line
      final g = noise((base + shift + i / steps * span) * .9 + seed * 5);
      final k = sum / count;
      pen
        ..strokeWidth = width * (.55 + .35 * k + .18 * g)
        ..color = color.withValues(alpha: (alpha * k * (.82 + .18 * g)).clamp(0.0, 1.0));
      canvas.drawPath(path, pen);
    }
  }

  static double _at(List<double> v, double s) {
    final f = s.clamp(0.0, v.length - 1.0);
    final i = f.floor(), t = f - i;
    final b = v[math.min(i + 1, v.length - 1)];
    return v[i] + (b - v[i]) * t;
  }

  static double _smooth(double t) {
    final c = t.clamp(0.0, 1.0);
    return c * c * (3 - 2 * c);
  }

  @override
  bool shouldRepaint(SongScribblePainter old) =>
      old.level != level ||
      old.pitch != pitch ||
      old.phase != phase ||
      old.shift != shift ||
      old.gap != gap ||
      old.gapOffsetX != gapOffsetX ||
      old.leftGapCenter != leftGapCenter ||
      old.leftGapWidth != leftGapWidth;
}

/// A lightweight single-pass black waveform for less capable / mobile devices.
/// Draws one [Path] with one [Canvas.drawPath] call and no per-pixel noise.
class SimpleWavePainter extends CustomPainter {
  const SimpleWavePainter({
    required this.level,
    this.shift = 0,
    this.gap = 0,
    this.gapOffsetX = 0.0,
    this.leftGapCenter,
    this.leftGapWidth = 0,
    this.color = ink,
  });

  final List<double> level;
  final double shift;
  final double gap;
  final double gapOffsetX;
  final double? leftGapCenter;
  final double leftGapWidth;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || level.length < 3) return;
    final w = size.width, mid = size.height / 2;
    final span = level.length - 2;
    final half = gap / 2;
    final gapCenter = (w / 2 + gapOffsetX).clamp(0.0, w);
    final leftHalf = leftGapWidth / 2;
    const step = 3.0;
    final path = Path();
    // Resting baseline (split cleanly around the name and left-middle icon gaps)
    for (final (a, b) in _visibleBaselineSpans(
      w,
      centerGap: gap,
      centerOffsetX: gapOffsetX,
      leftGapCenter: leftGapCenter,
      leftGapWidth: leftGapWidth,
    )) {
      path
        ..moveTo(a, mid)
        ..lineTo(b, mid);
    }
    for (var x = 1.5; x < w; x += step) {
      final fromMid = (x - gapCenter).abs();
      if (gap > 0 && fromMid < half) continue;
      final fromLeft = leftGapCenter == null ? double.infinity : (x - leftGapCenter!).abs();
      if (leftGapWidth > 0 && fromLeft < leftHalf) continue;
      final s = shift + x / w * span;
      var a = SongScribblePainter._at(level, s);
      final edge = SongScribblePainter._smooth(math.min(x, w - x) / 14);
      final clear = gap <= 0 ? 1.0 : SongScribblePainter._smooth((fromMid - half) / 16);
      final leftClear = (leftGapCenter == null || leftGapWidth <= 0)
          ? 1.0
          : SongScribblePainter._smooth((fromLeft - leftHalf) / 14);
      a *= edge * clear * leftClear;
      final h = a * size.height * .44;
      if (h > .6) {
        path
          ..moveTo(x, mid - h)
          ..lineTo(x, mid + h);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(SimpleWavePainter old) =>
      old.level != level ||
      old.shift != shift ||
      old.gap != gap ||
      old.gapOffsetX != gapOffsetX ||
      old.leftGapCenter != leftGapCenter ||
      old.leftGapWidth != leftGapWidth ||
      old.color != color;
}

/// Double-buffered RGBA8888 GPU texture builder for [SonographPainter].
/// Packs pure black ink with stepped alpha (0..255) via 32-bit word writes so
/// empty regions show the exact page ground colour with zero white wash, and
/// decodes asynchronously only when [ScribbleTrace.sonographCount] or viewport
/// parameters change.
class SonographTexture {
  ui.Image? image;
  int imageBase = 0;
  int imageCols = 0;

  Uint8List? _bufA;
  Uint8List? _bufB;
  bool _useA = true;
  bool _decoding = false;
  bool _disposed = false;

  int _lastCount = -1;
  int _lastBase = -1;
  int _lastCols = -1;
  int _lastStride = -1;
  SonographPalette? _lastPalette;

  bool _needsRedecode = false;
  ScribbleTrace? _pendingTrace;
  int _pendingBase = 0;
  int _pendingCols = 0;
  int _pendingStride = 1;
  SonographPalette? _pendingPalette;
  VoidCallback? _pendingOnReady;

  void update(
    ScribbleTrace trace,
    int base,
    int cols, {
    int binStride = 1,
    SonographPalette? palette,
    required VoidCallback onReady,
  }) {
    if (_disposed || cols < 2) return;
    final stride = math.max(1, binStride);
    if (trace.sonographCount == _lastCount &&
        base == _lastBase &&
        cols == _lastCols &&
        stride == _lastStride &&
        palette == _lastPalette) {
      return;
    }
    if (_decoding) {
      _needsRedecode = true;
      _pendingTrace = trace;
      _pendingBase = base;
      _pendingCols = cols;
      _pendingStride = stride;
      _pendingPalette = palette;
      _pendingOnReady = onReady;
      return;
    }
    _decode(trace, base, cols, stride: stride, palette: palette, onReady: onReady);
  }

  void _decode(
    ScribbleTrace trace,
    int base,
    int cols, {
    required int stride,
    required SonographPalette? palette,
    required VoidCallback onReady,
  }) {
    _decoding = true;
    _lastCount = trace.sonographCount;
    _lastBase = base;
    _lastCols = cols;
    _lastStride = stride;
    _lastPalette = palette;

    const totalBins = ScribbleTrace.spectrumBins;
    final rows = (totalBins + stride - 1) ~/ stride;
    final byteLen = cols * rows * 4;
    Uint8List buf;
    if (_useA) {
      if (_bufA == null || _bufA!.length != byteLen) _bufA = Uint8List(byteLen);
      buf = _bufA!;
    } else {
      if (_bufB == null || _bufB!.length != byteLen) _bufB = Uint8List(byteLen);
      buf = _bufB!;
    }
    _useA = !_useA;

    final words = buf.buffer.asUint32List(buf.offsetInBytes, cols * rows);
    final spec = trace.spectrumWindow(base, cols);

    if (palette != null) {
      final lut = palette.rgbaLut(transparentZero: true);
      if (stride == 1) {
        for (var y = 0; y < rows; y++) {
          final b = totalBins - 1 - y;
          final rowOff = y * cols;
          var src = b;
          for (var x = 0; x < cols; x++) {
            words[rowOff + x] = lut[spec[src]];
            src += totalBins;
          }
        }
      } else {
        for (var y = 0; y < rows; y++) {
          final bHigh = totalBins - 1 - y * stride;
          final bLow = math.max(0, bHigh - stride + 1);
          final rowOff = y * cols;
          for (var x = 0; x < cols; x++) {
            final colOff = x * totalBins;
            var peak = 0;
            for (var b = bLow; b <= bHigh; b++) {
              final v = spec[colOff + b];
              if (v > peak) peak = v;
            }
            words[rowOff + x] = lut[peak];
          }
        }
      }
    } else {
      // Main-screen strip default: pure black ink with premultiplied alpha.
      final isLittle = Endian.host == Endian.little;
      if (stride == 1) {
        if (isLittle) {
          for (var y = 0; y < rows; y++) {
            final b = totalBins - 1 - y;
            final rowOff = y * cols;
            var src = b;
            for (var x = 0; x < cols; x++) {
              final v = spec[src];
              src += totalBins;
              words[rowOff + x] = v == 0 ? 0 : (((v * 246) ~/ 255) << 24);
            }
          }
        } else {
          for (var y = 0; y < rows; y++) {
            final b = totalBins - 1 - y;
            final rowOff = y * cols;
            var src = b;
            for (var x = 0; x < cols; x++) {
              final v = spec[src];
              src += totalBins;
              words[rowOff + x] = v == 0 ? 0 : ((v * 246) ~/ 255);
            }
          }
        }
      } else {
        for (var y = 0; y < rows; y++) {
          final bHigh = totalBins - 1 - y * stride;
          final bLow = math.max(0, bHigh - stride + 1);
          final rowOff = y * cols;
          for (var x = 0; x < cols; x++) {
            final colOff = x * totalBins;
            var peak = 0;
            for (var b = bLow; b <= bHigh; b++) {
              final v = spec[colOff + b];
              if (v > peak) peak = v;
            }
            final a = peak == 0 ? 0 : (peak * 244) ~/ 255;
            words[rowOff + x] = isLittle ? (a << 24) : a;
          }
        }
      }
    }

    ui.decodeImageFromPixels(
      buf,
      cols,
      rows,
      ui.PixelFormat.rgba8888,
      (ui.Image decoded) {
        if (_disposed) {
          decoded.dispose();
          return;
        }
        image?.dispose();
        image = decoded;
        imageBase = base;
        imageCols = cols;
        _decoding = false;
        onReady();
        if (_needsRedecode) {
          _needsRedecode = false;
          final t = _pendingTrace;
          final cb = _pendingOnReady;
          if (t != null && cb != null) {
            _decode(t, _pendingBase, _pendingCols,
                stride: _pendingStride, palette: _pendingPalette, onReady: cb);
          }
        }
      },
    );
  }

  void dispose() {
    _disposed = true;
    image?.dispose();
    image = null;
  }
}

/// GPU-accelerated high-resolution live sonograph painter using bilinear
/// texture filtering and sub-pixel horizontal `srcRect` scrolling. Renders
/// pure black/charcoal ink directly onto the page's ground colour (no white).
class SonographPainter extends CustomPainter {
  const SonographPainter({
    required this.image,
    required this.imageBase,
    required this.imageCols,
    required this.from,
    required this.span,
    this.gap = 0,
    this.gapOffsetX = 0.0,
    this.leftGapCenter,
    this.leftGapWidth = 0,
    this.showBaseline = true,
    this.fadeEdges = true,
    this.verticalPadding = 3.0,
    this.bandTop,
    this.bandHeight,
  });

  final ui.Image? image;
  final int imageBase;
  final int imageCols;
  final double from;
  final double span;
  final double gap;
  final double gapOffsetX;
  final double? leftGapCenter;
  final double leftGapWidth;
  final bool showBaseline;
  final bool fadeEdges;
  final double verticalPadding;
  final double? bandTop;
  final double? bandHeight;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final w = size.width;
    final h = size.height;
    final mid = h / 2;
    final half = gap / 2;

    if (showBaseline) {
      final basePath = Path();
      for (final (a, b) in _visibleBaselineSpans(
        w,
        centerGap: gap,
        centerOffsetX: gapOffsetX,
        leftGapCenter: leftGapCenter,
        leftGapWidth: leftGapWidth,
      )) {
        basePath
          ..moveTo(a, mid)
          ..lineTo(b, mid);
      }
      canvas.drawPath(
        basePath,
        Paint()
          ..color = const Color(0x38000000)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.75
          ..strokeCap = StrokeCap.round,
      );
    }

    final img = image;
    if (img == null || imageCols < 3) return;

    final maxLeft = math.max(0.0, imageCols - 2.0);
    final srcLeft = (from - imageBase).clamp(0.0, maxLeft).toDouble();
    final srcWidth = span.clamp(1.0, math.max(1.0, imageCols - srcLeft)).toDouble();
    final src = Rect.fromLTWH(srcLeft, 0, srcWidth, img.height.toDouble());
    final dst = bandTop != null && bandHeight != null && bandHeight! > 0
        ? Rect.fromLTWH(0, bandTop!, w, bandHeight!)
        : Rect.fromLTWH(0, verticalPadding, w, math.max(4.0, h - verticalPadding * 2));
    final imgPaint = Paint()..filterQuality = FilterQuality.high;
    final hasLeftGap = leftGapCenter != null && leftGapWidth > 0;

    if (fadeEdges || gap > 0 || hasLeftGap) {
      canvas.saveLayer(dst, Paint());
      canvas.drawImageRect(img, src, dst, imgPaint);

      final edgeFrac = fadeEdges ? (14.0 / w).clamp(0.0, 0.25) : 0.0;
      if (fadeEdges || gap > 0) {
        final List<Color> colors;
        final List<double> stops;
        if (gap > 0) {
          final centerFrac = ((w / 2 + gapOffsetX) / w).clamp(edgeFrac, 1.0 - edgeFrac);
          final halfFrac = (half / w).clamp(0.0, 0.5);
          final clearFrac = (16.0 / w).clamp(0.0, 0.2);
          final gL0 = (centerFrac - halfFrac - clearFrac).clamp(edgeFrac, centerFrac);
          final gL1 = (centerFrac - halfFrac).clamp(gL0, centerFrac);
          final gR0 = (centerFrac + halfFrac).clamp(centerFrac, 1.0 - edgeFrac);
          final gR1 = (centerFrac + halfFrac + clearFrac).clamp(gR0, 1.0 - edgeFrac);
          colors = const [
            Color(0x00000000),
            Color(0xFF000000),
            Color(0xFF000000),
            Color(0x00000000),
            Color(0x00000000),
            Color(0xFF000000),
            Color(0xFF000000),
            Color(0x00000000),
          ];
          stops = [0.0, edgeFrac, gL0, gL1, gR0, gR1, 1.0 - edgeFrac, 1.0];
        } else {
          colors = const [
            Color(0x00000000),
            Color(0xFF000000),
            Color(0xFF000000),
            Color(0x00000000),
          ];
          stops = [0.0, edgeFrac, 1.0 - edgeFrac, 1.0];
        }
        canvas.drawRect(
          dst,
          Paint()
            ..shader = LinearGradient(colors: colors, stops: stops).createShader(dst)
            ..blendMode = BlendMode.dstIn,
        );
      }

      if (hasLeftGap) {
        final cFrac = (leftGapCenter! / w).clamp(0.0, 1.0);
        final halfFrac = (leftGapWidth / 2 / w).clamp(0.0, 0.5);
        final clearFrac = (14.0 / w).clamp(0.0, 0.2);
        final l0 = (cFrac - halfFrac - clearFrac).clamp(0.0, 1.0);
        final l1 = (cFrac - halfFrac).clamp(l0, 1.0);
        final r0 = (cFrac + halfFrac).clamp(l1, 1.0);
        final r1 = (cFrac + halfFrac + clearFrac).clamp(r0, 1.0);
        canvas.drawRect(
          dst,
          Paint()
            ..shader = LinearGradient(
              colors: const [
                Color(0xFF000000),
                Color(0xFF000000),
                Color(0x00000000),
                Color(0x00000000),
                Color(0xFF000000),
                Color(0xFF000000),
              ],
              stops: [0.0, l0, l1, r0, r1, 1.0],
            ).createShader(dst)
            ..blendMode = BlendMode.dstIn,
        );
      }
      canvas.restore();
    } else {
      canvas.save();
      canvas.clipRect(Offset.zero & size);
      canvas.drawImageRect(img, src, dst, imgPaint);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(SonographPainter old) =>
      old.image != image ||
      old.imageBase != imageBase ||
      old.imageCols != imageCols ||
      old.from != from ||
      old.span != span ||
      old.gap != gap ||
      old.gapOffsetX != gapOffsetX ||
      old.leftGapCenter != leftGapCenter ||
      old.leftGapWidth != leftGapWidth ||
      old.showBaseline != showBaseline ||
      old.fadeEdges != fadeEdges ||
      old.verticalPadding != verticalPadding ||
      old.bandTop != bandTop ||
      old.bandHeight != bandHeight;
}
