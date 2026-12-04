import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import 'labels.dart';
import 'model_catalog.dart';

/// ONNX Runtime 1.23+ routes fp32 GEMM on arm64 through Arm KleidiAI kernels,
/// which crashed and misbehaved on some Android phones. BirdNET Live turns
/// them off with this key on every session; so do we.
const _sessionConfigs = {'mlas.disable_kleidiai': '1'};

OrtSessionOptions sessionOptions({bool coreMl = false}) => OrtSessionOptions(
      providers: coreMl
          ? const [OrtProvider.CORE_ML, OrtProvider.CPU]
          : const [OrtProvider.CPU],
      sessionConfigs: _sessionConfigs,
    );

class Score {
  const Score(this.index, this.value);
  final int index;
  final double value;
}

class Prediction {
  const Prediction(this.scores, this.millis);

  /// One 0..1 score per label.
  final Float32List scores;

  /// Time spent inside ONNX Runtime, in milliseconds.
  final int millis;

  List<Score> top(int k, {bool Function(int index)? keep}) {
    final out = <Score>[];
    for (var i = 0; i < scores.length; i++) {
      if (keep != null && !keep(i)) continue;
      final v = scores[i];
      if (out.length < k) {
        out.add(Score(i, v));
        out.sort((a, b) => b.value.compareTo(a.value));
      } else if (v > out.last.value) {
        out[out.length - 1] = Score(i, v);
        out.sort((a, b) => b.value.compareTo(a.value));
      }
    }
    return out;
  }
}

/// One audio model, loaded and ready.
class LoadedModel {
  LoadedModel._(this.spec, this._session, this.labels, this._inputName);

  final ModelSpec spec;
  final OrtSession _session;
  final List<SpeciesLabel> labels;
  final String _inputName;

  static Future<LoadedModel> load({
    required ModelSpec spec,
    required File modelFile,
    required File labelsFile,
    Map<String, String> names = const {},
    bool coreMl = false,
  }) async {
    var labels = parseLabels(await labelsFile.readAsString());
    if (names.isNotEmpty) {
      labels = [
        for (final l in labels)
          (l.common == l.sci && names[l.sci] != null)
              ? l.withCommon(names[l.sci]!)
              : l,
      ];
    }
    final session = await OnnxRuntime()
        .createSession(modelFile.path, options: sessionOptions(coreMl: coreMl));
    final input = session.inputNames.isNotEmpty ? session.inputNames.first : 'input';
    return LoadedModel._(spec, session, labels, input);
  }

  int get windowSamples => spec.windowSamples;

  Future<Prediction> predict(Float32List audio) async {
    final sw = Stopwatch()..start();
    final input = await OrtValue.fromList(audio, [1, audio.length]);
    Map<String, OrtValue>? outputs;
    try {
      outputs = await _session.run({_inputName: input});
      // Pick the output with one value per label: v3.0 graphs also return
      // embeddings, Perch returns embeddings and a spectrogram too.
      OrtValue? chosen;
      for (final v in outputs.values) {
        if (v.shape.isNotEmpty && v.shape.last == labels.length) {
          chosen = v;
          break;
        }
      }
      if (chosen == null) {
        final shapes = outputs.map((k, v) => MapEntry(k, v.shape));
        throw StateError(
            '${spec.name}: no output has ${labels.length} values $shapes');
      }
      final raw = await chosen.asFlattenedList();
      final scores = Float32List(labels.length);
      for (var i = 0; i < scores.length; i++) {
        scores[i] = (raw[i] as num).toDouble();
      }
      _activate(scores);
      sw.stop();
      return Prediction(scores, sw.elapsedMilliseconds);
    } finally {
      await input.dispose();
      if (outputs != null) {
        for (final v in outputs.values) {
          await v.dispose();
        }
      }
    }
  }

  void _activate(Float32List s) {
    switch (spec.activation) {
      case Activation.auto:
        var inRange = true;
        for (final v in s) {
          if (v < 0 || v > 1 || v.isNaN) {
            inRange = false;
            break;
          }
        }
        if (!inRange) _sigmoid(s);
      case Activation.sigmoid:
        _sigmoid(s);
      case Activation.softmax:
        _softmax(s, spec.restLogit);
    }
  }

  static void _sigmoid(Float32List s) {
    for (var i = 0; i < s.length; i++) {
      final v = s[i];
      s[i] = v.isFinite ? 1 / (1 + math.exp(-v)) : 0.0;
    }
  }

  static void _softmax(Float32List s, double? rest) {
    var mx = (rest != null && rest.isFinite) ? rest : double.negativeInfinity;
    for (final v in s) {
      if (v.isFinite && v > mx) mx = v;
    }
    if (!mx.isFinite) {
      for (var i = 0; i < s.length; i++) {
        s[i] = 0.0;
      }
      return;
    }
    var sum = (rest != null && rest.isFinite) ? math.exp(rest - mx) : 0.0;
    final e = Float64List(s.length);
    for (var i = 0; i < s.length; i++) {
      final v = s[i];
      e[i] = v.isFinite ? math.exp(v - mx) : 0.0;
      sum += e[i];
    }
    if (!sum.isFinite || sum <= 0) {
      for (var i = 0; i < s.length; i++) {
        s[i] = 0.0;
      }
      return;
    }
    for (var i = 0; i < s.length; i++) {
      s[i] = e[i] / sum;
    }
  }

  Future<void> close() => _session.close();
}

/// The geomodel: likely species at a place and week.
class GeoFilter {
  GeoFilter._(this._session, this._labels, this._input);

  final OrtSession _session;
  final List<SpeciesLabel> _labels;
  final String _input;

  static Future<GeoFilter> load(File modelFile, File labelsFile) async {
    final labels = parseLabels(await labelsFile.readAsString());
    final session =
        await OnnxRuntime().createSession(modelFile.path, options: sessionOptions());
    final input = session.inputNames.isNotEmpty ? session.inputNames.first : 'input';
    return GeoFilter._(session, labels, input);
  }

  /// BirdNET's 48-week year: four weeks to a month.
  static int weekOf(DateTime d) => (d.month - 1) * 4 + math.min((d.day - 1) ~/ 7 + 1, 4);

  /// Scientific name to occurrence score, 0..1, for [when].
  Future<Map<String, double>> scores(double lat, double lon, DateTime when) =>
      scoresForWeek(lat, lon, weekOf(when));

  /// Scientific name to occurrence score, 0..1, for BirdNET week [week] (1..48).
  Future<Map<String, double>> scoresForWeek(double lat, double lon, int week) async {
    final w = week.clamp(1, 48).toDouble();
    final input = await OrtValue.fromList(Float32List.fromList([lat, lon, w]), [1, 3]);
    Map<String, OrtValue>? outputs;
    try {
      outputs = await _session.run({_input: input});
      final out = outputs.values.firstWhere(
          (v) => v.shape.isNotEmpty && v.shape.last == _labels.length,
          orElse: () => outputs!.values.first);
      final raw = await out.asFlattenedList();
      final map = <String, double>{};
      final n = math.min(raw.length, _labels.length);
      for (var i = 0; i < n; i++) {
        map[_labels[i].sci] = (raw[i] as num).toDouble();
      }
      return map;
    } finally {
      await input.dispose();
      if (outputs != null) {
        for (final v in outputs.values) {
          await v.dispose();
        }
      }
    }
  }

  /// Twelve mid-month occurrence scores (Jan..Dec, weeks 2, 6, ..., 46) for
  /// every species in the geomodel at ([lat], [lon]).
  Future<Map<String, List<double>>> monthlyScores(double lat, double lon) async {
    const midWeeks = [2, 6, 10, 14, 18, 22, 26, 30, 34, 38, 42, 46];
    final out = <String, List<double>>{};
    for (var m = 0; m < 12; m++) {
      final weekScores = await scoresForWeek(lat, lon, midWeeks[m]);
      for (final e in weekScores.entries) {
        final list = out[e.key] ??= List<double>.filled(12, 0.0);
        list[m] = e.value;
      }
    }
    return out;
  }

  Future<void> close() => _session.close();
}
