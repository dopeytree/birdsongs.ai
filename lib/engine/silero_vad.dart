import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import 'classifier.dart' show sessionOptions;
import 'resampler.dart';

/// Dedicated Silero VAD v5 (`silero_vad_v5.onnx`) speech detector matching
/// BirdNET-Go's audio privacy filter.
///
/// Runs independently of BirdNET/Perch species scores over 512-sample (32 ms)
/// frames at 16 kHz with a 64-sample lookback context window and `[2, 1, 128]`
/// LSTM state, skipping clip storage whenever human speech is detected.
class SileroVad {
  SileroVad._(this._session);

  static const sampleRate = 16000;
  static const frameSamples = 512;
  static const contextSamples = 64;
  static const _stateLen = 2 * 1 * 128;

  final OrtSession _session;

  /// Downsamples audio from [inRate] (typically 48 kHz) to 16 kHz for Silero VAD v5.
  @visibleForTesting
  static Float32List resampleTo16k(Float32List pcm, {int inRate = 48000}) {
    if (inRate == sampleRate || pcm.isEmpty) return pcm;
    return Resampler(inRate, sampleRate).process(pcm);
  }

  /// True when at least [minConsecutive] back-to-back 32 ms frames meet [threshold],
  /// filtering transient single-frame pops/clicks while catching spoken words.
  @visibleForTesting
  static bool hasSpeechRun(
    List<double> probs, {
    double threshold = 0.45,
    int minConsecutive = 2,
  }) {
    var run = 0;
    for (final p in probs) {
      if (p >= threshold) {
        run++;
        if (run >= minConsecutive) return true;
      } else {
        run = 0;
      }
    }
    return false;
  }

  static Future<SileroVad> load(File modelFile) async {
    final session = await OnnxRuntime().createSession(
      modelFile.path,
      options: sessionOptions(coreMl: false),
    );
    return SileroVad._(session);
  }

  /// Evaluates [pcm] (at [sampleRate]) using fresh zero-initialised state so
  /// long continuous stream noise cannot drift the LSTM hidden state.
  Future<bool> containsSpeech(
    Float32List pcm, {
    required int sampleRate,
    double threshold = 0.45,
    int minConsecutive = 2,
  }) async {
    final res = await evaluate(
      pcm,
      sampleRate: sampleRate,
      threshold: threshold,
      minConsecutive: minConsecutive,
      earlyExit: true,
    );
    return res.hasSpeech;
  }

  /// Runs Silero VAD v5 over [pcm] (at [sampleRate]) and returns the peak
  /// frame probability, whether speech met [threshold] for [minConsecutive]
  /// consecutive 32 ms frames, and total inference time in milliseconds.
  Future<({double maxProb, bool hasSpeech, int millis})> evaluate(
    Float32List pcm, {
    required int sampleRate,
    double threshold = 0.45,
    int minConsecutive = 2,
    bool earlyExit = false,
  }) async {
    final sw = Stopwatch()..start();
    final audio16k = resampleTo16k(pcm, inRate: sampleRate);
    if (audio16k.length < frameSamples) {
      sw.stop();
      return (maxProb: 0.0, hasSpeech: false, millis: sw.elapsedMilliseconds);
    }

    final sr = await OrtValue.fromList(Int64List.fromList([SileroVad.sampleRate]), [1]);
    var state = Float32List(_stateLen);
    var context = Float32List(contextSamples);
    final frameInput = Float32List(contextSamples + frameSamples);
    var consecutive = 0;
    var maxProb = 0.0;
    var hasSpeech = false;

    try {
      for (var off = 0; off + frameSamples <= audio16k.length; off += frameSamples) {
        frameInput.setRange(0, contextSamples, context);
        frameInput.setRange(contextSamples, contextSamples + frameSamples, audio16k, off);

        final inVal = await OrtValue.fromList(frameInput, [1, contextSamples + frameSamples]);
        final stateVal = await OrtValue.fromList(state, [2, 1, 128]);
        Map<String, OrtValue>? outputs;
        try {
          outputs = await _session.run({
            'input': inVal,
            'state': stateVal,
            'sr': sr,
          });
          final outVal = outputs['output'] ??
              outputs.values.firstWhere(
                (v) => v.shape.length <= 2,
                orElse: () => outputs!.values.first,
              );
          final nextStateVal = outputs['stateN'] ??
              outputs.values.firstWhere(
                (v) => v.shape.length == 3,
                orElse: () => outputs!.values.last,
              );

          final probRaw = await outVal.asFlattenedList();
          final prob = probRaw.isEmpty ? 0.0 : (probRaw.first as num).toDouble();
          if (prob > maxProb) maxProb = prob;
          if (prob >= threshold) {
            consecutive++;
            if (consecutive >= minConsecutive) {
              hasSpeech = true;
              if (earlyExit) break;
            }
          } else {
            consecutive = 0;
          }

          final nextStateRaw = await nextStateVal.asFlattenedList();
          if (nextStateRaw.length >= _stateLen) {
            final updated = Float32List(_stateLen);
            for (var i = 0; i < _stateLen; i++) {
              updated[i] = (nextStateRaw[i] as num).toDouble();
            }
            state = updated;
          }
          context.setRange(
            0,
            contextSamples,
            audio16k,
            off + frameSamples - contextSamples,
          );
        } finally {
          await inVal.dispose();
          await stateVal.dispose();
          if (outputs != null) {
            for (final v in outputs.values) {
              await v.dispose();
            }
          }
        }
      }
      sw.stop();
      return (maxProb: maxProb, hasSpeech: hasSpeech, millis: sw.elapsedMilliseconds);
    } finally {
      await sr.dispose();
    }
  }

  Future<void> close() => _session.close();
}
