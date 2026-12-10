import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../main.dart' show caps, ink, madder, paper, paperDeep, rule, sepia, serif;
import '../native/station_filter.dart';
import '../settings.dart';

/// BirdWeather's map of public stations. A station's page address ends in
/// its number (app.birdweather.com/stations/1234), which the editor reads.
const birdweatherMap = 'https://app.birdweather.com/';

/// Opens BirdWeather's map over the app where the system allows it (a sheet
/// on iPhone and iPad, a custom tab on Android), else in the browser.
Future<void> openBirdWeatherMap() async {
  final uri = Uri.parse(birdweatherMap);
  final inApp = await supportsLaunchMode(LaunchMode.inAppBrowserView);
  await launchUrl(uri, mode: inApp ? LaunchMode.inAppBrowserView : LaunchMode.externalApplication);
}

/// Adds a station, or edits [station]; saving switches the plate to it.
Future<void> editStation(BuildContext context, Settings s, {Station? station}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _StationDialog(s: s, station: station),
  );
}

class _StationDialog extends StatefulWidget {
  const _StationDialog({required this.s, this.station});

  final Settings s;
  final Station? station;

  @override
  State<_StationDialog> createState() => _StationDialogState();
}

class _StationDialogState extends State<_StationDialog> {
  late final _name = TextEditingController(text: widget.station?.name ?? '');
  late final _where = TextEditingController(text: widget.station?.input ?? '');
  late bool _dedupSources = widget.station?.dedupSources ?? true;
  late int _dedupWindowSeconds = widget.station?.dedupWindowSeconds ?? 12;
  late StationWeightingMode _weightingMode =
      StationWeightingMode.fromKey(widget.station?.weightingMode);
  late int _manualBatCap = widget.station?.manualBatCap ?? 50;

  @override
  void dispose() {
    _name.dispose();
    _where.dispose();
    super.dispose();
  }

  Station? get _parsed => _where.text.trim().isEmpty
      ? null
      : Station.fromInput(
          _name.text,
          _where.text,
          id: widget.station?.id,
          dedupSources: _dedupSources,
          dedupWindowSeconds: _dedupWindowSeconds,
          weightingMode: _weightingMode.key,
          manualBatCap: _manualBatCap,
        );

  void _save() {
    final st = _parsed;
    if (st == null) return;
    widget.s.putStation(st);
    Navigator.of(context).pop();
  }

  Widget _choiceChip(String label, bool selected, VoidCallback onTap) {
    return Material(
      color: selected ? madder : paperDeep.withValues(alpha: 0.6),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Text(
            label,
            style: TextStyle(
              fontFamily: caps,
              fontSize: 12,
              letterSpacing: 0.35,
              color: selected ? paper : ink,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final st = _parsed;
    return AlertDialog(
      backgroundColor: paper,
      title: Text(widget.station == null ? 'Add a station' : 'Edit station'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Name', hintText: 'Garden'),
                textCapitalization: TextCapitalization.words,
                onChanged: (_) => setState(() {}),
              ),
              TextField(
                controller: _where,
                decoration: const InputDecoration(
                  labelText: 'BirdNET-Go address or BirdWeather station',
                  hintText: 'http://192.168.1.50:8080 or 1234',
                ),
                keyboardType: TextInputType.url,
                autocorrect: false,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _save(),
              ),
              const SizedBox(height: 8),
              Text(
                st == null ? 'Paste a BirdWeather station page to use its number.' : st.kind,
                style: theme.textTheme.bodySmall?.copyWith(color: sepia),
              ),
              const SizedBox(height: 4),
              TextButton.icon(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: openBirdWeatherMap,
                icon: const Icon(Symbols.map, size: 18),
                label: const Text('Find a station on BirdWeather'),
              ),
              const Divider(height: 24, color: rule),
              const Text(
                'Plate balance & filtering',
                style: TextStyle(fontFamily: caps, fontSize: 13, letterSpacing: 0.5, color: ink),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final m in StationWeightingMode.values)
                    _choiceChip(
                      m.label,
                      _weightingMode == m,
                      () => setState(() => _weightingMode = m),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                _weightingMode.summary,
                style: const TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 13, color: sepia),
              ),
              if (_weightingMode == StationWeightingMode.manualCap) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    const Text(
                      'Max bat size',
                      style: TextStyle(fontFamily: serif, fontSize: 13.5, color: ink),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final cap in const [25, 50, 100, 200])
                            _choiceChip(
                              '$cap',
                              _manualBatCap == cap,
                              () => setState(() => _manualBatCap = cap),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
              if (st == null || !st.isBirdWeather) ...[
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text(
                    'Merge multi-mic repeats',
                    style: TextStyle(fontFamily: serif, fontSize: 15, color: ink),
                  ),
                  subtitle: const Text(
                    'Counts one bird heard on several mics as a single call.',
                    style: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 12.5, color: sepia),
                  ),
                  value: _dedupSources,
                  onChanged: (v) => setState(() => _dedupSources = v),
                ),
                if (_dedupSources) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      const Text(
                        'Window',
                        style: TextStyle(fontFamily: serif, fontSize: 13.5, color: ink),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final sec in const [10, 12, 15, 20])
                              _choiceChip(
                                '${sec}s',
                                _dedupWindowSeconds == sec,
                                () => setState(() => _dedupWindowSeconds = sec),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(onPressed: st == null ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
