import 'dart:collection';

import 'package:flutter/foundation.dart' show visibleForTesting;

/// In-memory ring buffer of anonymised diagnostic events for user-initiated
/// bug reports (Settings → About → Share anonymised diagnostics).
///
/// Nothing is persisted to disk or transmitted automatically.
class AppDiagnostics {
  AppDiagnostics._();

  static final AppDiagnostics instance = AppDiagnostics._();

  static const int maxEntries = 120;

  final ListQueue<String> _entries = ListQueue<String>();

  /// Unmodifiable snapshot of the recorded anonymised lines.
  List<String> get entries => List<String>.unmodifiable(_entries);

  @visibleForTesting
  void clear() => _entries.clear();

  /// Scrubs identifying details (LAN IPs, `.local` mDNS hostnames, GPS-like
  /// coordinates, user/container file paths, and URL query strings) from [input].
  static String anonymise(String input) {
    if (input.isEmpty) return input;
    var out = input;

    // 1. Scrub URL query strings (may contain coordinates, tokens, station IDs).
    out = out.replaceAllMapped(
      RegExp(r'(https?://[^\s\)\]>"\x27?]+)\?[^\s\)\]>"\x27]+'),
      (m) => '${m.group(1)}?<redacted>',
    );

    // 2. Scrub macOS / iOS user & app-container paths.
    out = out.replaceAll(
      RegExp(r'(?:/private)?/var/mobile/Containers/Data/Application/[^/\s]+'),
      '<user-path>',
    );
    out = out.replaceAll(
      RegExp(r'/Users/[^/\s]+'),
      '<user-path>',
    );

    // 3. Scrub IPv4 addresses (with optional :port).
    out = out.replaceAll(
      RegExp(r'\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?\b'),
      '<ip>',
    );

    // 3b. Scrub IPv6 addresses (bracketed [addr]:port, compressed :: forms, and full 8-group forms).
    out = out.replaceAll(
      RegExp(
        r'\[[0-9a-fA-F:]+(?:%[^\]]+)?\](?::\d+)?'
        r'|(?<![0-9a-fA-F:])(?:[0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}(?:%[^\s/\])>"]+)?(?![0-9a-fA-F:])'
        r'|(?<![0-9a-fA-F:])(?:(?:[0-9a-fA-F]{1,4}:){1,7}:|:(?::[0-9a-fA-F]{1,4}){1,7}|(?:[0-9a-fA-F]{1,4}:){1,6}:[0-9a-fA-F]{1,4}|(?:[0-9a-fA-F]{1,4}:){1,5}(?::[0-9a-fA-F]{1,4}){1,2}|(?:[0-9a-fA-F]{1,4}:){1,4}(?::[0-9a-fA-F]{1,4}){1,3}|(?:[0-9a-fA-F]{1,4}:){1,3}(?::[0-9a-fA-F]{1,4}){1,4}|(?:[0-9a-fA-F]{1,4}:){1,2}(?::[0-9a-fA-F]{1,4}){1,5}|[0-9a-fA-F]{1,4}:(?::[0-9a-fA-F]{1,4}){1,6}|::)(?:%[^\s/\])>"]+)?(?![0-9a-fA-F:])',
      ),
      '<ip>',
    );

    // 4. Scrub .local mDNS hostnames (with optional :port).
    out = out.replaceAll(
      RegExp(r'\b[\w-]+\.local(?::\d+)?\b', caseSensitive: false),
      '<local-host>',
    );

    // 5. Scrub decimal lat,lng coordinate pairs (3+ decimal places).
    out = out.replaceAll(
      RegExp(r'-?\d{1,2}\.\d{3,}\s*,\s*-?\d{1,3}\.\d{3,}'),
      '<coords>',
    );

    return out;
  }

  /// Records a single anonymised event line with a UTC timestamp.
  void record(String area, String message, {DateTime? now}) {
    final t = (now ?? DateTime.now()).toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp = '${two(t.hour)}:${two(t.minute)}:${two(t.second)}Z';
    final cleanArea = anonymise(area.trim().isEmpty ? 'app' : area.trim());
    final cleanMsg = anonymise(message.replaceAll(RegExp(r'\s+'), ' ').trim());
    _entries.addLast('[$stamp] [$cleanArea] $cleanMsg');
    while (_entries.length > maxEntries) {
      _entries.removeFirst();
    }
  }

  /// Builds a plain-text diagnostic report ready for user review and sharing.
  String buildReport({
    required String appVersion,
    required String platform,
    required String osVersion,
    Map<String, Object?> summary = const {},
  }) {
    final buf = StringBuffer()
      ..writeln('birdsongs.ai anonymised diagnostics')
      ..writeln('version: ${anonymise(appVersion)}')
      ..writeln('platform: ${anonymise(platform)} (${anonymise(osVersion)})');

    for (final entry in summary.entries) {
      final k = anonymise(entry.key);
      final v = anonymise('${entry.value ?? ''}');
      buf.writeln('$k: $v');
    }

    buf.writeln('');
    buf.writeln('recent events (${_entries.length}):');
    if (_entries.isEmpty) {
      buf.writeln('No recent events.');
    } else {
      for (final line in _entries) {
        buf.writeln(line);
      }
    }
    return buf.toString().trimRight();
  }
}
