import 'dart:math' as math;
import 'dart:typed_data';

import '../store/media.dart' show fft;

/// The sound's shape for the bottom visualizer (native/song_scribble.dart) and
/// full-screen HD sonograph (native/sonograph_screen.dart):
/// - per [sliceMs] (20 ms): loudness, rough pitch, and pencil swing phase.
/// - per [sonographSliceMs] (10 ms, 77% overlap on a 2048-pt Hann FFT):
///   [spectrumBins] (464) native 1:1 frequency bins across ~140 Hz..11 kHz.
///
/// Both rings start full of quiet so there is always a resting view to draw.
class ScribbleTrace {
  ScribbleTrace({this.capacity = 800, int? sonographCapacity, this.sampleRate = 48000})
      : sonographCapacity = sonographCapacity ?? (capacity == 800 ? 6000 : capacity * 2),
        _level = Float32List(capacity),
        _pitch = Float32List(capacity),
        _phase = Float64List(capacity),
        _spectrum = Uint8List((sonographCapacity ?? (capacity == 800 ? 6000 : capacity * 2)) * spectrumBins) {
    reset();
  }

  static const sliceMs = 20;

  /// High-resolution sonograph column hop in milliseconds (100 columns/sec).
  static const sonographSliceMs = 10;

  /// The pencil's travel per [sliceMs], in drawing units.
  static const unit = 1.5;

  /// Native 1:1 FFT bins per sonograph column (`k = _firstBin .. _firstBin + spectrumBins - 1`).
  /// At 48 kHz with a 2048-pt FFT (23.4375 Hz/bin), 464 bins span ~141 Hz..11.0 kHz.
  static const int spectrumBins = 464;

  static const int _fftSize = 2048;
  static const int _firstBin = 6; // 6 * 48000 / 2048 = 140.625 Hz
  static const double minHz = _firstBin * 48000.0 / _fftSize;
  static const double maxHz = (_firstBin + spectrumBins) * 48000.0 / _fftSize;
  static const double _floorDb = -74.0;
  static const double _rangeDb = 44.0;

  static final Float64List _hann = Float64List.fromList([
    for (var i = 0; i < _fftSize; i++) 0.5 - 0.5 * math.cos(2 * math.pi * i / (_fftSize - 1)),
  ]);

  final int capacity;
  final int sonographCapacity;
  final int sampleRate;
  final Float32List _level, _pitch;
  final Float64List _phase;
  final Uint8List _spectrum;

  final Float32List _ring = Float32List(_fftSize);
  int _ringPos = 0;
  final Float64List _fftRe = Float64List(_fftSize);
  final Float64List _fftIm = Float64List(_fftSize);

  /// 20 ms scribble slices made so far, including the quiet it starts with.
  int count = 0;

  /// 10 ms HD sonograph columns made so far, including the quiet it starts with.
  int sonographCount = 0;

  double _floor = -60;
  double _sum = 0, _prev = 0;
  int _n = 0, _sonoN = 0, _crossings = 0;

  int get _sliceSamples => sampleRate * sliceMs ~/ 1000;
  int get _sonoSamples => sampleRate * sonographSliceMs ~/ 1000;

  /// Back to quiet.
  void reset() {
    count = 0;
    sonographCount = 0;
    _floor = -60;
    _sum = 0;
    _n = 0;
    _sonoN = 0;
    _crossings = 0;
    _ring.fillRange(0, _fftSize, 0);
    _ringPos = 0;
    _spectrum.fillRange(0, _spectrum.length, 0);
    for (var i = 0; i < capacity; i++) {
      _push(0, .3);
    }
    sonographCount = sonographCapacity;
  }

  void add(Float32List samples) {
    final per = _sliceSamples;
    final sonoPer = _sonoSamples;
    for (final x in samples) {
      _sum += x * x;
      if ((x >= 0) != (_prev >= 0)) _crossings++;
      _prev = x;
      _ring[_ringPos] = x;
      _ringPos = (_ringPos + 1) & (_fftSize - 1);
      if (++_sonoN == sonoPer) _closeSonograph();
      if (++_n == per) _close();
    }
  }

  void _close() {
    final rms = math.sqrt(_sum / _n);
    final db = rms <= 0 ? -90.0 : 20 * math.log(rms) / math.ln10;
    // the floor drops at once to quiet and rises only slowly, so a steady
    // hum settles to the resting line and a song stands out above it
    _floor = db < _floor ? db : _floor + (db - _floor) * .004;
    final level = ((db - _floor - 6) / 30).clamp(0.0, 1.0);
    final hz = _crossings / 2 / (_n / sampleRate);
    final pitch = ((hz - 800) / 6000).clamp(0.0, 1.0);
    _sum = 0;
    _n = 0;
    _crossings = 0;
    _push(level, pitch);
  }

  void _closeSonograph() {
    _sonoN = 0;
    for (var i = 0; i < _fftSize; i++) {
      final s = _ring[(_ringPos + i) & (_fftSize - 1)];
      _fftRe[i] = s * _hann[i];
      _fftIm[i] = 0.0;
    }
    fft(_fftRe, _fftIm);

    final off = (sonographCount % sonographCapacity) * spectrumBins;
    const invN2 = 1.0 / (_fftSize * _fftSize);
    const invLn10 = 10.0 / math.ln10;
    final maxBin = _fftSize ~/ 2;
    for (var b = 0; b < spectrumBins; b++) {
      final k = _firstBin + b;
      if (k >= maxBin) {
        _spectrum[off + b] = 0;
        continue;
      }
      final re = _fftRe[k];
      final im = _fftIm[k];
      final p = (re * re + im * im) * invN2;
      final db = math.log(p + 1e-12) * invLn10;
      final lin = ((db - _floorDb) / _rangeDb).clamp(0.0, 1.0);
      // Slight gamma keeps faint floor clean while making bird harmonics crisp and dark.
      final norm = lin > 0 ? math.pow(lin, 1.15).toDouble() : 0.0;
      _spectrum[off + b] = (norm * 255).round();
    }
    sonographCount++;
  }

  void _push(double level, double pitch) {
    final i = count % capacity;
    final before = count == 0 ? 0.0 : _phase[(count - 1) % capacity];
    final lastL = count == 0 ? 0.0 : _level[(count - 1) % capacity];
    final lastP = count == 0 ? .3 : _pitch[(count - 1) % capacity];
    _level[i] = level;
    _pitch[i] = pitch;
    _phase[i] = before + swing(lastL, lastP, (count - 1) * unit) * unit;
    count++;
  }

  /// How fast the pencil swings at a place [x] along: quicker for higher
  /// and louder sound, with an uneven hand.
  static double swing(double level, double pitch, double x) =>
      (.22 + .95 * pitch) * (.6 + .8 * level) * (.65 + .7 * (noise(x * .03) * .5 + .5));

  /// [n] slices from slice [from]: loudness, pitch and swing. Slices no
  /// longer kept (or not yet made) are quiet.
  ({List<double> level, List<double> pitch, List<double> phase}) window(int from, int n) {
    final level = List<double>.filled(n, 0), pitch = List<double>.filled(n, .3);
    final phase = List<double>.filled(n, 0);
    final oldest = math.max(0, count - capacity);
    for (var k = 0; k < n; k++) {
      final s = (from + k).clamp(oldest, count - 1);
      final i = s % capacity;
      if (s == from + k) {
        level[k] = _level[i];
        pitch[k] = _pitch[i];
      }
      phase[k] = _phase[i] + (from + k - s) * .3 * unit;
    }
    return (level: level, pitch: pitch, phase: phase);
  }

  /// [n] HD sonograph columns from column [from] (in [sonographCount] units),
  /// laid out flat (`k * spectrumBins + b`, low-to-high frequency, 0..255).
  /// Out-of-range columns are 0.
  Uint8List spectrumWindow(int from, int n) {
    final out = Uint8List(n * spectrumBins);
    final oldest = math.max(0, sonographCount - sonographCapacity);
    for (var k = 0; k < n; k++) {
      final target = from + k;
      if (target < oldest || target >= sonographCount) continue;
      final srcOff = (target % sonographCapacity) * spectrumBins;
      final dstOff = k * spectrumBins;
      out.setRange(dstOff, dstOff + spectrumBins, _spectrum, srcOff);
    }
    return out;
  }

  /// Direct read of column [col] (in [sonographCount] units), bin [bin], or 0
  /// if out of range. Avoids intermediate buffer copies during texture packing.
  int spectrumAt(int col, int bin) {
    final oldest = math.max(0, sonographCount - sonographCapacity);
    if (col < oldest || col >= sonographCount) return 0;
    return _spectrum[(col % sonographCapacity) * spectrumBins + bin];
  }

  /// Smooth value noise, -1 to 1.
  static double noise(double x) {
    final i = x.floor(), t = x - i;
    double h(int n) {
      final s = math.sin(n * 127.1 + 311.7) * 43758.5453;
      return (s - s.floor()) * 2 - 1;
    }

    final s = t * t * (3 - 2 * t);
    return h(i) + (h(i + 1) - h(i)) * s;
  }
}
