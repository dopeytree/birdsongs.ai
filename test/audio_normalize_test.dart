import 'dart:math' as math;
import 'dart:typed_data';

import 'package:birdsong_app/store/media.dart';
import 'package:flutter_test/flutter_test.dart';

Float32List _sine(double freqHz, int sampleRate, double seconds, {double amp = 0.5}) {
  final n = (sampleRate * seconds).round();
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = (amp * math.sin(2 * math.pi * freqHz * i / sampleRate)).toDouble();
  }
  return out;
}

double _rms(Float32List s) {
  var sum = 0.0;
  for (var i = 0; i < s.length; i++) {
    sum += s[i] * s[i];
  }
  return math.sqrt(sum / math.max(1, s.length));
}

double _peak(Float32List s) {
  var p = 0.0;
  for (var i = 0; i < s.length; i++) {
    final a = s[i].abs();
    if (a > p) p = a;
  }
  return p;
}

void main() {
  const sr = 48000;

  test('highPassFilter attenuates 50 Hz rumble while preserving 2 kHz bird song', () {
    final rumble = _sine(50.0, sr, 0.5, amp: 0.4);
    final filteredRumble = highPassFilter(rumble, sr, cutoffHz: 120.0);
    // Steady-state after first 20 ms: expect heavy attenuation (> 14 dB).
    final tailRumble = Float32List.sublistView(filteredRumble, 2400);
    expect(_rms(tailRumble) / _rms(Float32List.sublistView(rumble, 2400)), lessThan(0.22));

    final song = _sine(2000.0, sr, 0.5, amp: 0.4);
    final filteredSong = highPassFilter(song, sr, cutoffHz: 120.0);
    final tailSong = Float32List.sublistView(filteredSong, 2400);
    expect(_rms(tailSong) / _rms(Float32List.sublistView(song, 2400)), greaterThan(0.98));
  });

  test('normalizeClipAudio boosts quiet clips toward -22 LUFS and caps peak at -1 dBFS', () {
    // Quiet 2 kHz tone (~ -49 dBFS RMS) -> should receive +24 dB max gain boost.
    final quiet = _sine(2000.0, sr, 1.0, amp: 0.005);
    final normQuiet = normalizeClipAudio(quiet, sr);
    expect(_rms(normQuiet), greaterThan(_rms(quiet) * 4.0));
    expect(_peak(normQuiet), lessThanOrEqualTo(0.895));

    // Moderate sharp impulse + quiet tail -> peak limiter prevents clipping above -1 dBFS.
    final spiky = _sine(2000.0, sr, 1.0, amp: 0.02);
    spiky[24000] = 0.98;
    final normSpiky = normalizeClipAudio(spiky, sr);
    expect(_peak(normSpiky), lessThanOrEqualTo(0.895));

    // Hot loud signal -> attenuated cleanly below -1 dBFS / target LUFS.
    final hot = _sine(2000.0, sr, 1.0, amp: 0.95);
    final normHot = normalizeClipAudio(hot, sr);
    expect(_rms(normHot), lessThan(_rms(hot)));
    expect(_peak(normHot), lessThanOrEqualTo(0.895));

    // Digital silence stays silent (no noise pumping).
    final silence = Float32List(sr);
    final normSilence = normalizeClipAudio(silence, sr);
    expect(_peak(normSilence), 0.0);

    // Short clips (< 400 ms) normalise safely without dividing by zero.
    final shortClip = _sine(2400.0, sr, 0.2, amp: 0.02);
    final normShort = normalizeClipAudio(shortClip, sr);
    expect(_rms(normShort), greaterThan(_rms(shortClip)));
    expect(_peak(normShort), lessThanOrEqualTo(0.895));
  });
}
