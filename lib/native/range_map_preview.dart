import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter_map_vector_tiles/flutter_map_vector_tiles.dart' as vt;

import '../main.dart' show caps, ink, paper, paperDeep, rule, sepia, serif;
import '../ui/paper_surface.dart' show hapticTap;
import 'bird_records.dart';
import 'walk_map.dart' show MiniMapKit, loadMiniMapKit;

/// Compact interactive world seasonal / migration range preview embedded inside
/// [BirdCard], using GBIF v2 seasonal occurrence density tiles rendered in
/// monochrome ink/grey shading & engraving hatching over a paper basemap.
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
  static const double _minZoom = 1.0;
  static const double _maxZoom = 8.0;

  final MapController _mapCtrl = MapController();
  int? _taxonKey;
  bool _loading = true;
  RangeSeason _season = RangeSeason.seasonal;
  MiniMapKit? _kit;

  static const _modes = [RangeSeason.seasonal, RangeSeason.thisMonth, RangeSeason.allYear];

  LatLng get _defaultCenter {
    final loc = widget.userLocation;
    return loc != null ? LatLng(loc.$1.clamp(-60.0, 72.0), loc.$2) : const LatLng(34.0, 12.0);
  }

  // Default 50% zoomed in across the [1.0..8.0] world range when a GPS fix is known.
  double get _defaultZoom => widget.userLocation != null ? 4.5 : 1.85;

  @override
  void initState() {
    super.initState();
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      loadMiniMapKit().then((k) {
        if (mounted) setState(() => _kit = k);
      }).catchError((_) {});
    }
    BirdRecords.keyFor(widget.sci).then((k) {
      if (!mounted) return;
      setState(() {
        _taxonKey = k;
        _loading = false;
      });
    });
  }

  @override
  void dispose() {
    _mapCtrl.dispose();
    super.dispose();
  }

  void _stepZoom(double delta) {
    final cam = _mapCtrl.camera;
    final next = (cam.zoom + delta).clamp(_minZoom, _maxZoom);
    _mapCtrl.move(cam.center, next);
  }

  void _resetView() {
    _mapCtrl.move(_defaultCenter, _defaultZoom);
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
                    mapController: _mapCtrl,
                    options: MapOptions(
                      initialCenter: _defaultCenter,
                      initialZoom: _defaultZoom,
                      minZoom: _minZoom,
                      maxZoom: _maxZoom,
                      backgroundColor: paper,
                      interactionOptions: const InteractionOptions(
                        flags: InteractiveFlag.drag | InteractiveFlag.pinchZoom | InteractiveFlag.doubleTapZoom,
                      ),
                    ),
                    children: [
                      if (_kit != null)
                        vt.VectorTileLayer(
                          theme: _kit!.theme,
                          tileProviders: _kit!.providers,
                          sprites: _kit!.sprites,
                          glyphs: _kit!.glyphs,
                        ),
                      // Engraved monochrome hatching overlay over seasonal density tiles.
                      for (var i = 0; i < layers.length; i++)
                        Opacity(
                          opacity: layers[i].opacity,
                          child: ColorFiltered(
                            colorFilter: ColorFilter.mode(
                              Color(layers[i].tintArgb == 0 ? 0xFF2A241C : layers[i].tintArgb),
                              BlendMode.srcATop,
                            ),
                            child: TileLayer(
                              urlTemplate: layers[i].url,
                              userAgentPackageName: 'uk.co.edstone.birdsongApp',
                            ),
                          ),
                        ),
                      const IgnorePointer(
                        child: SizedBox.expand(
                          child: CustomPaint(painter: _EngravingHatchPainter()),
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
                  // Top-right zoom in, zoom out & reset buttons.
                  Positioned(
                    top: 8,
                    right: 8,
                    child: Container(
                      decoration: BoxDecoration(
                        color: paper.withValues(alpha: 0.90),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: rule.withValues(alpha: 0.65)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _mapCtrlBtn(Symbols.add, 'Zoom in', () => _stepZoom(1.2)),
                          Container(width: 1, height: 14, color: rule.withValues(alpha: 0.55)),
                          _mapCtrlBtn(Symbols.remove, 'Zoom out', () => _stepZoom(-1.2)),
                          Container(width: 1, height: 14, color: rule.withValues(alpha: 0.55)),
                          _mapCtrlBtn(Symbols.refresh, 'Reset view', _resetView),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 8,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: paper.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: rule.withValues(alpha: 0.55)),
                      ),
                      child: switch (_season) {
                        RangeSeason.seasonal => const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _LegendSwatch(Color(0xFF2A241C), _SwatchStyle.solid, 'Breeding'),
                              SizedBox(width: 8),
                              _LegendSwatch(Color(0xFF7B746B), _SwatchStyle.hatched, 'Migration'),
                              SizedBox(width: 8),
                              _LegendSwatch(Color(0xFF4F4A42), _SwatchStyle.cross, 'Winter'),
                            ],
                          ),
                        RangeSeason.thisMonth =>
                          const _LegendSwatch(Color(0xFF2A241C), _SwatchStyle.solid, 'Sightings this month'),
                        RangeSeason.allYear =>
                          const _LegendSwatch(Color(0xFF2A241C), _SwatchStyle.solid, 'All sightings'),
                        RangeSeason.breeding =>
                          const _LegendSwatch(Color(0xFF2A241C), _SwatchStyle.solid, 'Breeding'),
                        RangeSeason.migration =>
                          const _LegendSwatch(Color(0xFF7B746B), _SwatchStyle.hatched, 'Migration'),
                        RangeSeason.winter =>
                          const _LegendSwatch(Color(0xFF4F4A42), _SwatchStyle.cross, 'Winter'),
                      },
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

  Widget _mapCtrlBtn(IconData icon, String tooltip, VoidCallback onTap) => Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () {
            hapticTap();
            onTap();
          },
          child: SizedBox(
            width: 26,
            height: 24,
            child: Icon(icon, size: 15, color: ink),
          ),
        ),
      );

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
              Icon(icon, size: 15, color: accent ? paper : ink),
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

enum _SwatchStyle { solid, hatched, cross }

class _LegendSwatch extends StatelessWidget {
  const _LegendSwatch(this.color, this.style, this.label);

  final Color color;
  final _SwatchStyle style;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CustomPaint(
          size: const Size.square(9),
          painter: _SwatchPainter(color, style),
        ),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontFamily: caps, fontSize: 9.5, letterSpacing: 0.3, color: ink)),
      ],
    );
  }
}

class _SwatchPainter extends CustomPainter {
  const _SwatchPainter(this.color, this.style);

  final Color color;
  final _SwatchStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(2));
    if (style == _SwatchStyle.solid) {
      canvas.drawRRect(rrect, Paint()..color = color);
      return;
    }
    canvas.drawRRect(rrect, Paint()..color = color.withValues(alpha: 0.25));
    canvas.save();
    canvas.clipRRect(rrect);
    final p = Paint()
      ..color = ink.withValues(alpha: 0.85)
      ..strokeWidth = 1.0;
    for (double d = -size.height; d < size.width + size.height; d += 3.0) {
      canvas.drawLine(Offset(d, size.height), Offset(d + size.height, 0), p);
      if (style == _SwatchStyle.cross) {
        canvas.drawLine(Offset(d, 0), Offset(d + size.height, size.height), p);
      }
    }
    canvas.restore();
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = ink.withValues(alpha: 0.65)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7,
    );
  }

  @override
  bool shouldRepaint(_SwatchPainter old) => old.color != color || old.style != style;
}

class _EngravingHatchPainter extends CustomPainter {
  const _EngravingHatchPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0x0D2A241C)
      ..strokeWidth = 0.6;
    for (double y = 0; y < size.height; y += 5.0) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant _EngravingHatchPainter oldDelegate) => false;
}
