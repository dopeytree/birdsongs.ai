import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../main.dart' show caps, ink, madder, paper, paperDeep, rule, sepia, serif;
import '../ui/paper_surface.dart' show hapticTap;
import 'bird_records.dart';

/// Compact interactive world seasonal / migration range preview embedded inside
/// [BirdCard], using GBIF v2 seasonal occurrence density tiles over a quiet
/// paper-toned basemap.
class RangeMapPreview extends StatefulWidget {
  const RangeMapPreview({
    super.key,
    required this.sci,
    required this.common,
    this.userLocation,
    this.onOpenNearby,
    this.onOpenFullMap,
  });

  final String sci;
  final String common;
  final (double, double)? userLocation;
  final VoidCallback? onOpenNearby;
  final ValueChanged<RangeSeason>? onOpenFullMap;

  @override
  State<RangeMapPreview> createState() => _RangeMapPreviewState();
}

class _RangeMapPreviewState extends State<RangeMapPreview> {
  int? _taxonKey;
  bool _loading = true;
  RangeSeason _season = RangeSeason.seasonal;

  static const _modes = [RangeSeason.seasonal, RangeSeason.thisMonth, RangeSeason.allYear];

  @override
  void initState() {
    super.initState();
    BirdRecords.keyFor(widget.sci).then((k) {
      if (!mounted) return;
      setState(() {
        _taxonKey = k;
        _loading = false;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Row(
          children: [
            const SizedBox.square(dimension: 13, child: CircularProgressIndicator(strokeWidth: 1.5, color: sepia)),
            const SizedBox(width: 8),
            Text(
              'Loading world range…',
              style: TextStyle(fontFamily: serif, fontStyle: FontStyle.italic, fontSize: 13.5, color: sepia),
            ),
          ],
        ),
      );
    }
    final key = _taxonKey;
    if (key == null) return const SizedBox.shrink();

    final layers = BirdRecords.seasonalLayers(key, _season);
    final loc = widget.userLocation;
    final initialCenter = loc != null ? LatLng(loc.$1.clamp(-45.0, 62.0), loc.$2) : const LatLng(34.0, 12.0);

    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'World range & migration',
                  style: TextStyle(fontFamily: caps, fontSize: 13, letterSpacing: 0.9, color: sepia),
                ),
              ),
              for (final m in _modes) ...[
                const SizedBox(width: 4),
                _modeChip(m),
              ],
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Container(
              height: 184,
              decoration: BoxDecoration(
                color: paperDeep.withValues(alpha: 0.45),
                border: Border.all(color: rule.withValues(alpha: 0.55)),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Stack(
                children: [
                  FlutterMap(
                    options: MapOptions(
                      initialCenter: initialCenter,
                      initialZoom: 1.85,
                      minZoom: 1.0,
                      maxZoom: 8.0,
                      backgroundColor: paper,
                      interactionOptions: const InteractionOptions(
                        flags: InteractiveFlag.drag | InteractiveFlag.pinchZoom | InteractiveFlag.doubleTapZoom,
                      ),
                    ),
                    children: [
                      // Soft sepia/paper-tinted Carto Positron no-labels world basemap
                      ColorFiltered(
                        colorFilter: const ColorFilter.mode(paper, BlendMode.multiply),
                        child: TileLayer(
                          urlTemplate: 'https://basemaps.cartocdn.com/light_nolabels/{z}/{x}/{y}.png',
                          userAgentPackageName: 'uk.co.edstone.birdsongApp',
                        ),
                      ),
                      // Seasonal / migration GBIF occurrence density layers
                      for (final layer in layers)
                        Opacity(
                          opacity: layer.opacity,
                          child: layer.tintArgb != 0
                              ? ColorFiltered(
                                  colorFilter: ColorFilter.mode(Color(layer.tintArgb), BlendMode.srcATop),
                                  child: TileLayer(
                                    urlTemplate: layer.url,
                                    userAgentPackageName: 'uk.co.edstone.birdsongApp',
                                  ),
                                )
                              : TileLayer(
                                  urlTemplate: layer.url,
                                  userAgentPackageName: 'uk.co.edstone.birdsongApp',
                                ),
                        ),
                      if (loc != null)
                        MarkerLayer(
                          markers: [
                            Marker(
                              point: LatLng(loc.$1, loc.$2),
                              width: 16,
                              height: 16,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: ink,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: paper, width: 2),
                                ),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                  if (_season == RangeSeason.seasonal)
                    Positioned(
                      left: 8,
                      bottom: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: paper.withValues(alpha: 0.90),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _LegendDot(Color(0xFFB8452A), 'Breeding'),
                            SizedBox(width: 8),
                            _LegendDot(Color(0xFFC58B2B), 'Migration'),
                            SizedBox(width: 8),
                            _LegendDot(Color(0xFF3A6082), 'Winter'),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (widget.onOpenNearby != null)
                _actionPill(
                  icon: Symbols.near_me,
                  label: 'Nearby sightings',
                  accent: true,
                  onTap: widget.onOpenNearby!,
                ),
              if (widget.onOpenFullMap != null)
                _actionPill(
                  icon: Symbols.public,
                  label: 'Open on map',
                  onTap: () => widget.onOpenFullMap!(_season),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _modeChip(RangeSeason mode) {
    final on = _season == mode;
    return Material(
      color: on ? ink : paperDeep.withValues(alpha: 0.50),
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          hapticTap();
          setState(() => _season = mode);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
          child: Text(
            mode.label,
            style: TextStyle(
              fontFamily: caps,
              fontSize: 10.5,
              letterSpacing: 0.35,
              color: on ? paper : ink,
            ),
          ),
        ),
      ),
    );
  }

  Widget _actionPill({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool accent = false,
  }) {
    return Material(
      color: accent ? ink : paperDeep.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          hapticTap();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: accent ? paper : madder),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontFamily: caps,
                  fontSize: 11.5,
                  letterSpacing: 0.45,
                  color: accent ? paper : ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot(this.color, this.label);

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontFamily: caps, fontSize: 9.5, letterSpacing: 0.3, color: ink)),
      ],
    );
  }
}
