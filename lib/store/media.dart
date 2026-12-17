import 'dart:math' as math;
import 'dart:typed_data';

/// 16-bit mono WAV.
Uint8List encodeWav(Float32List samples, int sampleRate) {
  final dataLen = samples.length * 2;
  final b = ByteData(44 + dataLen);
  void ascii(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  b.setUint32(4, 36 + dataLen, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little); // PCM
  b.setUint16(22, 1, Endian.little); // mono
  b.setUint32(24, sampleRate, Endian.little);
  b.setUint32(28, sampleRate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  b.setUint32(40, dataLen, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    final v = (samples[i].clamp(-1.0, 1.0) * 32767).round();
    b.setInt16(44 + i * 2, v, Endian.little);
  }
  return b.buffer.asUint8List();
}

/// In-place radix-2 FFT. [re] and [im] must be the same power-of-two length.
void fft(Float64List re, Float64List im) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; (j & bit) != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final tr = re[i];
      re[i] = re[j];
      re[j] = tr;
      final ti = im[i];
      im[i] = im[j];
      im[j] = ti;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final ang = -2 * math.pi / len;
    final wr = math.cos(ang), wi = math.sin(ang);
    for (var i = 0; i < n; i += len) {
      var cr = 1.0, ci = 0.0;
      for (var k = 0; k < len ~/ 2; k++) {
        final ar = re[i + k], ai = im[i + k];
        final br = re[i + k + len ~/ 2] * cr - im[i + k + len ~/ 2] * ci;
        final bi = re[i + k + len ~/ 2] * ci + im[i + k + len ~/ 2] * cr;
        re[i + k] = ar + br;
        im[i + k] = ai + bi;
        re[i + k + len ~/ 2] = ar - br;
        im[i + k + len ~/ 2] = ai - bi;
        final ncr = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = ncr;
      }
    }
  }
}

/// A spectrogram as a 24-bit BMP: ink on Birdsong's paper colour, low
/// frequencies at the bottom, 0 to [maxHz] tall, with per-frequency stationary
/// noise-floor subtraction and bilinear resampling.
Uint8List spectrogramBmp(Float32List samples, int sampleRate,
    {int fftSize = 1024, int maxHz = 15000, int maxWidth = 640, int height = 200}) {
  final hop = math.max(128, fftSize ~/ (maxWidth >= 1000 ? 8 : 4));
  final frames = samples.length < fftSize ? 1 : 1 + (samples.length - fftSize) ~/ hop;
  final bins = math.min(fftSize ~/ 2, math.max(1, (maxHz / sampleRate * fftSize).round()));
  final window = Float64List(fftSize);
  for (var i = 0; i < fftSize; i++) {
    window[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / (fftSize - 1));
  }

  // Power in dB per frame and bin.
  final db = List.generate(frames, (_) => Float64List(bins));
  final re = Float64List(fftSize), im = Float64List(fftSize);
  for (var f = 0; f < frames; f++) {
    for (var i = 0; i < fftSize; i++) {
      final s = f * hop + i;
      re[i] = s < samples.length ? samples[s] * window[i] : 0.0;
      im[i] = 0.0;
    }
    fft(re, im);
    for (var k = 0; k < bins; k++) {
      final p = re[k] * re[k] + im[k] * im[k];
      db[f][k] = 10 * math.log(p + 1e-12) / math.ln10;
    }
  }

  // Per-frequency-bin 22nd-percentile stationary noise floor (matches pure_clean).
  final totalCells = frames * bins;
  final sampleStep = math.max(1, totalCells ~/ 16384);
  final binFloor = Float64List(bins);
  final colBuf = Float64List(frames);
  final floorIdx = ((frames - 1) * 0.22).floor().clamp(0, frames - 1);
  for (var k = 0; k < bins; k++) {
    for (var f = 0; f < frames; f++) {
      colBuf[f] = db[f][k];
    }
    colBuf.sort();
    binFloor[k] = colBuf[floorIdx];
  }

  // Subtract stationary floor and estimate 99.95th percentile peak SNR.
  final snrSamples = <double>[];
  var flatIdx = 0;
  for (var f = 0; f < frames; f++) {
    final row = db[f];
    for (var k = 0; k < bins; k++) {
      final s = row[k] - binFloor[k];
      row[k] = s;
      if (flatIdx % sampleStep == 0) {
        snrSamples.add(s);
      }
      flatIdx++;
    }
  }
  snrSamples.sort();
  final peakSnr = snrSamples.isEmpty
      ? 0.0
      : snrSamples[((snrSamples.length - 1) * 0.9995).round().clamp(0, snrSamples.length - 1)];

  const lo = 5.5;
  final hi = math.max(34.0, peakSnr);
  final invSpan = 1.0 / (hi - lo);
  final silent = peakSnr <= lo;

  final width = math.min(frames, maxWidth);
  const paper = [216, 233, 239]; // BGR of #efe9d8
  const ink = [28, 36, 42]; // BGR of #2a241c
  final rowBytes = ((width * 3 + 3) ~/ 4) * 4;
  final pixelBytes = rowBytes * height;
  final b = ByteData(54 + pixelBytes);
  b.setUint8(0, 0x42);
  b.setUint8(1, 0x4D);
  b.setUint32(2, 54 + pixelBytes, Endian.little);
  b.setUint32(10, 54, Endian.little);
  b.setUint32(14, 40, Endian.little);
  b.setInt32(18, width, Endian.little);
  b.setInt32(22, height, Endian.little); // positive: bottom-up rows
  b.setUint16(26, 1, Endian.little);
  b.setUint16(28, 24, Endian.little);
  b.setUint32(34, pixelBytes, Endian.little);
  b.setInt32(38, 2835, Endian.little);
  b.setInt32(42, 2835, Endian.little);

  for (var y = 0; y < height; y++) {
    final fy = height <= 1 ? 0.0 : (y / (height - 1)) * (bins - 1);
    final k0 = fy.floor().clamp(0, bins - 1);
    final k1 = math.min(bins - 1, k0 + 1);
    final dk = fy - k0;
    for (var x = 0; x < width; x++) {
      final double t;
      if (silent) {
        t = 0.0;
      } else {
        final fx = width <= 1 ? 0.0 : (x / (width - 1)) * (frames - 1);
        final f0 = fx.floor().clamp(0, frames - 1);
        final f1 = math.min(frames - 1, f0 + 1);
        final df = fx - f0;
        final s00 = db[f0][k0];
        final s10 = db[f1][k0];
        final s01 = db[f0][k1];
        final s11 = db[f1][k1];
        final s0 = s00 + (s10 - s00) * df;
        final s1 = s01 + (s11 - s01) * df;
        final snrVal = s0 + (s1 - s0) * dk;
        final norm = ((snrVal - lo) * invSpan).clamp(0.0, 1.0);
        t = norm <= 0.0 ? 0.0 : math.pow(norm, 0.85).toDouble();
      }
      final at = 54 + y * rowBytes + x * 3;
      for (var c = 0; c < 3; c++) {
        b.setUint8(at + c, (paper[c] + (ink[c] - paper[c]) * t).round());
      }
    }
  }
  return b.buffer.asUint8List();
}

/// 2nd-order Butterworth high-pass filter (`Q = 1/sqrt(2)`) removing low-frequency
/// wind, handling, and traffic rumble below [cutoffHz] without affecting bird
/// vocalisations. Returns a new [Float32List]; never mutates [samples].
Float32List highPassFilter(
  Float32List samples,
  int sampleRate, {
  double cutoffHz = 120.0,
}) {
  if (samples.isEmpty || sampleRate <= 0 || cutoffHz <= 0 || cutoffHz >= sampleRate * 0.45) {
    return Float32List.fromList(samples);
  }
  final w0 = 2.0 * math.pi * cutoffHz / sampleRate;
  final cosW0 = math.cos(w0);
  final alpha = math.sin(w0) / (2.0 * math.sqrt1_2);
  final a0 = 1.0 + alpha;
  final b0 = (1.0 + cosW0) * 0.5 / a0;
  final b1 = -(1.0 + cosW0) / a0;
  final b2 = b0;
  final a1 = (-2.0 * cosW0) / a0;
  final a2 = (1.0 - alpha) / a0;

  final out = Float32List(samples.length);
  var z1 = 0.0;
  var z2 = 0.0;
  for (var i = 0; i < samples.length; i++) {
    final x = samples[i];
    final y = b0 * x + z1;
    z1 = b1 * x - a1 * y + z2;
    z2 = b2 * x - a2 * y;
    out[i] = y;
  }
  return out;
}

/// Normalises a saved audio clip with a gentle high-pass rumble filter
/// ([highPassHz]) followed by ITU-R BS.1770-4 / EBU R128 K-weighted gated
/// loudness normalisation toward [targetLufs] (default `-22 LUFS`) with a
/// linear true-peak ceiling at [peakCeilingDbfs] (default `-1 dBFS`) and
/// [maxGainDb] boost cap so quiet digital silence is never amplified into hiss.
Float32List normalizeClipAudio(
  Float32List samples,
  int sampleRate, {
  double highPassHz = 120.0,
  double targetLufs = -22.0,
  double peakCeilingDbfs = -1.0,
  double maxGainDb = 24.0,
}) {
  if (samples.isEmpty) return Float32List(0);
  final hpf = highPassFilter(samples, sampleRate, cutoffHz: highPassHz);
  final n = hpf.length;

  var sumSqRaw = 0.0;
  var peak = 0.0;
  for (var i = 0; i < n; i++) {
    final s = hpf[i];
    final absS = s.abs();
    if (absS > peak) peak = absS;
    sumSqRaw += s * s;
  }
  final rms = math.sqrt(sumSqRaw / n);
  if (rms < 1e-5 || peak < 1e-5) {
    return hpf;
  }

  // ITU-R BS.1770-4 mono K-weighting on a measurement copy:
  // Stage 1: high-shelf pre-filter (+4 dB around 1682 Hz).
  // Stage 2: RLB high-pass (~38.1 Hz).
  final kWeighted = Float64List(n);
  if (sampleRate >= 8000) {
    const f0Pre = 1681.9744509555319;
    const gDb = 3.999843853973347;
    const qPre = 0.7071752369554193;
    final kPre = math.tan(math.pi * f0Pre / sampleRate);
    final vh = math.pow(10.0, gDb / 20.0).toDouble();
    final vb = math.pow(vh, 0.4996667741545416).toDouble();
    final a0Pre = 1.0 + kPre / qPre + kPre * kPre;
    final b0Pre = (vh + vb * kPre / qPre + kPre * kPre) / a0Pre;
    final b1Pre = 2.0 * (kPre * kPre - vh) / a0Pre;
    final b2Pre = (vh - vb * kPre / qPre + kPre * kPre) / a0Pre;
    final a1Pre = 2.0 * (kPre * kPre - 1.0) / a0Pre;
    final a2Pre = (1.0 - kPre / qPre + kPre * kPre) / a0Pre;

    const f0Rlb = 38.13547087602444;
    const qRlb = 0.5003270373253953;
    final kRlb = math.tan(math.pi * f0Rlb / sampleRate);
    final a0Rlb = 1.0 + kRlb / qRlb + kRlb * kRlb;
    final b0Rlb = 1.0 / a0Rlb;
    final b1Rlb = -2.0 / a0Rlb;
    final b2Rlb = 1.0 / a0Rlb;
    final a1Rlb = 2.0 * (kRlb * kRlb - 1.0) / a0Rlb;
    final a2Rlb = (1.0 - kRlb / qRlb + kRlb * kRlb) / a0Rlb;

    var pZ1 = 0.0, pZ2 = 0.0;
    var rZ1 = 0.0, rZ2 = 0.0;
    for (var i = 0; i < n; i++) {
      final x = hpf[i].toDouble();
      final s1 = b0Pre * x + pZ1;
      pZ1 = b1Pre * x - a1Pre * s1 + pZ2;
      pZ2 = b2Pre * x - a2Pre * s1;
      final s2 = b0Rlb * s1 + rZ1;
      rZ1 = b1Rlb * s1 - a1Rlb * s2 + rZ2;
      rZ2 = b2Rlb * s1 - a2Rlb * s2;
      kWeighted[i] = s2;
    }
  } else {
    for (var i = 0; i < n; i++) {
      kWeighted[i] = hpf[i].toDouble();
    }
  }

  // Integrated gated loudness over 400 ms blocks stepped by 100 ms.
  final blockLen = math.max(1, (sampleRate * 0.4).round());
  final hopLen = math.max(1, (sampleRate * 0.1).round());
  double integratedLufs;
  if (n >= blockLen) {
    final blocks = <double>[];
    var sumAbs = 0.0;
    var absCount = 0;
    for (var start = 0; start + blockLen <= n; start += hopLen) {
      var ms = 0.0;
      for (var i = start; i < start + blockLen; i++) {
        final v = kWeighted[i];
        ms += v * v;
      }
      ms /= blockLen;
      final lufs = ms <= 1e-12 ? -120.0 : -0.691 + 10.0 * (math.log(ms) / math.ln10);
      if (lufs > -70.0) {
        blocks.add(ms);
        sumAbs += ms;
        absCount++;
      }
    }
    if (absCount > 0) {
      final ungatedMs = sumAbs / absCount;
      final relGateLufs = -0.691 + 10.0 * (math.log(ungatedMs) / math.ln10) - 10.0;
      final relGateMs = math.pow(10.0, (relGateLufs + 0.691) / 10.0).toDouble();
      var sumRel = 0.0;
      var relCount = 0;
      for (final ms in blocks) {
        if (ms > relGateMs) {
          sumRel += ms;
          relCount++;
        }
      }
      final gatedMs = relCount > 0 ? sumRel / relCount : ungatedMs;
      integratedLufs = -0.691 + 10.0 * (math.log(math.max(1e-12, gatedMs)) / math.ln10);
    } else {
      var totalMs = 0.0;
      for (var i = 0; i < n; i++) {
        totalMs += kWeighted[i] * kWeighted[i];
      }
      totalMs /= n;
      integratedLufs = totalMs <= 1e-12 ? -120.0 : -0.691 + 10.0 * (math.log(totalMs) / math.ln10);
    }
  } else {
    var totalMs = 0.0;
    for (var i = 0; i < n; i++) {
      totalMs += kWeighted[i] * kWeighted[i];
    }
    totalMs /= n;
    integratedLufs = totalMs <= 1e-12 ? -120.0 : -0.691 + 10.0 * (math.log(totalMs) / math.ln10);
  }

  final gainDb = (targetLufs - integratedLufs).clamp(-12.0, maxGainDb);
  var gain = math.pow(10.0, gainDb / 20.0).toDouble();
  final peakCeiling = math.pow(10.0, peakCeilingDbfs / 20.0).toDouble();
  if (peak * gain > peakCeiling) {
    gain = peakCeiling / peak;
  }

  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = (hpf[i] * gain).clamp(-1.0, 1.0);
  }
  return out;
}
