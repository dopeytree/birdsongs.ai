import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../main.dart' show ink, paper, sepia, serif;
import '../store/codex_curation.dart';
import '../ui/paper_surface.dart' show AdaptiveContrast, adaptiveInkSource, hapticTap;
import '../ui/plate_buttons.dart' show PlateNote;
import 'collage_view.dart' show PlateImage;
import 'plate_library.dart' show PlateArt;
import 'reference_audio.dart';

typedef _ColorStop = (double pos, int r, int g, int b);

/// Six colour styles for spectrogram cards and the full-screen viewer:
/// pure white-on-black ([dark], default matching generated 2K sonographs),
/// original warm ink-on-paper dark ([warmDark], 2nd), warm paper ([light]),
/// plus three classic multi-stop bioacoustic palettes ([magma], [viridis], [ocean]).
enum SonographPalette {
  dark,
  warmDark,
  light,
  magma,
  viridis,
  ocean;

  String get label => switch (this) {
        SonographPalette.dark => 'Dark',
        SonographPalette.warmDark => 'Warm Dark',
        SonographPalette.light => 'Light',
        SonographPalette.magma => 'Magma',
        SonographPalette.viridis => 'Viridis',
        SonographPalette.ocean => 'Ocean',
      };

  bool get isDark => this != SonographPalette.light;

  Color get background => switch (this) {
        SonographPalette.dark => const Color(0xFF000000),
        SonographPalette.warmDark => ink,
        SonographPalette.light => const Color(0xFFEFE9D8),
        SonographPalette.magma => const Color(0xFF000004),
        SonographPalette.viridis => const Color(0xFF100920),
        SonographPalette.ocean => const Color(0xFF06111C),
      };

  Color get accentColor => switch (this) {
        SonographPalette.dark => const Color(0xFFFFFFFF),
        SonographPalette.warmDark => paper,
        SonographPalette.light => ink,
        SonographPalette.magma => const Color(0xFFFFA53E),
        SonographPalette.viridis => const Color(0xFF8CE870),
        SonographPalette.ocean => const Color(0xFF73E8FF),
      };

  SonographPalette get next => SonographPalette.values[(index + 1) % SonographPalette.values.length];

  List<_ColorStop> get _stops => switch (this) {
        SonographPalette.dark => const [
            (0.0, 0, 0, 0),
            (1.0, 255, 255, 255),
          ],
        SonographPalette.warmDark => const [
            (0.0, 42, 36, 28),
            (1.0, 239, 233, 216),
          ],
        SonographPalette.light => const [
            (0.0, 239, 233, 216),
            (1.0, 42, 36, 28),
          ],
        // BirdNET-Go / SoX / Matplotlib Magma: black -> violet -> magenta -> orange -> cream
        SonographPalette.magma => const [
            (0.00, 0, 0, 4),
            (0.18, 29, 17, 71),
            (0.38, 81, 18, 124),
            (0.56, 182, 54, 121),
            (0.74, 251, 135, 97),
            (0.90, 254, 204, 143),
            (1.00, 252, 253, 191),
          ],
        // Matplotlib Viridis: deep indigo -> blue -> teal -> emerald -> bright yellow
        SonographPalette.viridis => const [
            (0.00, 16, 9, 32),
            (0.18, 68, 1, 84),
            (0.38, 59, 82, 139),
            (0.58, 33, 145, 140),
            (0.78, 94, 201, 98),
            (1.00, 253, 231, 37),
          ],
        // Ocean: midnight navy -> deep sea -> cerulean -> cyan -> ice white
        SonographPalette.ocean => const [
            (0.00, 6, 17, 28),
            (0.22, 11, 57, 84),
            (0.46, 0, 126, 167),
            (0.70, 72, 202, 228),
            (0.88, 168, 236, 247),
            (1.00, 242, 254, 255),
          ],
      };

  static final Map<SonographPalette, Uint32List> _rgbTableCache = {};
  static final Map<SonographPalette, Uint32List> _rgbaOpaqueCache = {};
  static final Map<SonographPalette, Uint32List> _rgbaTransparentCache = {};

  Uint32List _rgbTable() => _rgbTableCache[this] ??= _buildRgbTable(_stops);

  static Uint32List _buildRgbTable(List<_ColorStop> stops) {
    final out = Uint32List(256);
    var seg = 0;
    for (var i = 0; i < 256; i++) {
      final t = i / 255.0;
      while (seg + 1 < stops.length - 1 && t > stops[seg + 1].$1) {
        seg++;
      }
      final a = stops[seg];
      final b = stops[math.min(stops.length - 1, seg + 1)];
      final span = b.$1 - a.$1;
      final f = span <= 1e-6 ? 0.0 : ((t - a.$1) / span).clamp(0.0, 1.0);
      final r = (a.$2 + (b.$2 - a.$2) * f).round().clamp(0, 255);
      final g = (a.$3 + (b.$3 - a.$3) * f).round().clamp(0, 255);
      final bl = (a.$4 + (b.$4 - a.$4) * f).round().clamp(0, 255);
      out[i] = (r << 16) | (g << 8) | bl;
    }
    return out;
  }

  /// True multi-stop RGB colour for intensity [v] (`0..255`).
  (int r, int g, int b) rgbAt(int v) {
    final c = _rgbTable()[v.clamp(0, 255)];
    return ((c >> 16) & 0xFF, (c >> 8) & 0xFF, c & 0xFF);
  }

  /// Endian-correct 256-entry premultiplied `RGBA8888` pixel LUT suitable for
  /// `ui.decodeImageFromPixels`. When [transparentZero] is true, intensity 0
  /// stays completely transparent `(0, 0, 0, 0)` so underlying frequency grids
  /// show cleanly without additive tinting.
  Uint32List rgbaLut({bool transparentZero = false}) {
    final cache = transparentZero ? _rgbaTransparentCache : _rgbaOpaqueCache;
    return cache[this] ??= _buildRgbaLut(transparentZero: transparentZero);
  }

  Uint32List _buildRgbaLut({required bool transparentZero}) {
    final out = Uint32List(256);
    final isLittle = Endian.host == Endian.little;
    final table = _rgbTable();
    for (var v = 0; v < 256; v++) {
      final int r;
      final int g;
      final int b;
      final int a;
      if (transparentZero) {
        if (this == SonographPalette.dark) {
          r = 255;
          g = 255;
          b = 255;
          a = v;
        } else if (this == SonographPalette.warmDark) {
          r = 239;
          g = 233;
          b = 216;
          a = v == 0 ? 0 : (v * 246) ~/ 255;
        } else if (this == SonographPalette.light) {
          r = 42;
          g = 36;
          b = 28;
          a = v == 0 ? 0 : (v * 246) ~/ 255;
        } else {
          final c = table[v];
          r = (c >> 16) & 0xFF;
          g = (c >> 8) & 0xFF;
          b = c & 0xFF;
          a = v == 0 ? 0 : (v < 28 ? (v * 255) ~/ 28 : 255);
        }
      } else {
        final c = table[v];
        r = (c >> 16) & 0xFF;
        g = (c >> 8) & 0xFF;
        b = c & 0xFF;
        a = 255;
      }
      final pr = (r * a) ~/ 255;
      final pg = (g * a) ~/ 255;
      final pb = (b * a) ~/ 255;
      out[v] = isLittle
          ? (a << 24) | (pb << 16) | (pg << 8) | pr
          : (pr << 24) | (pg << 16) | (pb << 8) | a;
    }
    return out;
  }

  /// Alpha-preserving 4x5 colour matrix fallback for [ColorFilter.matrix], or
  /// null when the source image already matches this palette cleanly.
  List<double>? colorMatrix({required bool isFile}) {
    switch (this) {
      case SonographPalette.dark:
        return isFile ? SpectrogramBand._paperToPureMatrix : null;
      case SonographPalette.warmDark:
        return isFile ? SpectrogramBand._warmInvertMatrix : SpectrogramBand._pureToInkMatrix;
      case SonographPalette.light:
        return isFile ? null : SpectrogramBand._warmInvertMatrix;
      case SonographPalette.magma:
      case SonographPalette.viridis:
      case SonographPalette.ocean:
        final bg = background;
        final hi = accentColor;
        final bgR = bg.r * 255.0;
        final bgG = bg.g * 255.0;
        final bgB = bg.b * 255.0;
        final dR = hi.r * 255.0 - bgR;
        final dG = hi.g * 255.0 - bgG;
        final dB = hi.b * 255.0 - bgB;
        // Local BMP: ink (~36) on paper (~232); Remote PNG: bright (~245) on dark (~20).
        final double invSpan = isFile ? (-1.0 / 196.0) : (1.0 / 225.0);
        final double zeroAnchor = isFile ? (232.0 / 196.0) : (-20.0 / 225.0);
        final sR = dR * invSpan;
        final sG = dG * invSpan;
        final sB = dB * invSpan;
        return <double>[
          sR * 0.299, sR * 0.587, sR * 0.114, 0, bgR + dR * zeroAnchor,
          sG * 0.299, sG * 0.587, sG * 0.114, 0, bgG + dG * zeroAnchor,
          sB * 0.299, sB * 0.587, sB * 0.114, 0, bgB + dB * zeroAnchor,
          0,          0,          0,          1, 0,
        ];
    }
  }

  ColorFilter? colorFilter({required bool isFile}) {
    if (this == SonographPalette.dark) {
      return isFile ? SpectrogramBand.paperToPureFilter : null;
    }
    if (this == SonographPalette.warmDark) {
      return isFile ? SpectrogramBand.warmInvertFilter : SpectrogramBand.pureToInkFilter;
    }
    if (this == SonographPalette.light) {
      return isFile ? null : SpectrogramBand.warmInvertFilter;
    }
    final m = colorMatrix(isFile: isFile);
    return m == null ? null : ColorFilter.matrix(m);
  }
}

/// Remaps an uncompressed 24-bit BMP spectrogram through [palette]'s true
/// multi-stop 256-entry RGB LUT, auto-detecting light-on-dark vs dark-on-light
/// background polarity from its top border row.
Uint8List? remapSpectrogramBmp(Uint8List srcBytes, SonographPalette palette) {
  if (srcBytes.length < 54 || srcBytes[0] != 0x42 || srcBytes[1] != 0x4D) return null;
  final bd = ByteData.sublistView(srcBytes);
  final dataOffset = bd.getUint32(10, Endian.little);
  final width = bd.getInt32(18, Endian.little);
  final rawHeight = bd.getInt32(22, Endian.little);
  final bpp = bd.getUint16(28, Endian.little);
  final compression = bd.getUint32(30, Endian.little);
  if (width <= 0 || rawHeight == 0 || bpp != 24 || compression != 0) return null;
  final absH = rawHeight.abs();
  final rowBytes = ((width * 3 + 3) ~/ 4) * 4;
  if (dataOffset < 54 || dataOffset + rowBytes * absH > srcBytes.length) return null;

  // Estimate background luminance from the top-most visual frequency row.
  final topRow = rawHeight > 0 ? absH - 1 : 0;
  final step = math.max(1, width ~/ 64);
  final samples = <int>[];
  final topOff = dataOffset + topRow * rowBytes;
  for (var x = 0; x < width; x += step) {
    final i = topOff + x * 3;
    final b = srcBytes[i];
    final g = srcBytes[i + 1];
    final r = srcBytes[i + 2];
    samples.add((299 * r + 587 * g + 114 * b) ~/ 1000);
  }
  samples.sort();
  final bgLum = samples.isEmpty ? 232 : samples[samples.length ~/ 2];
  final darkOnLight = bgLum > 128;
  final span = darkOnLight ? math.max(1, bgLum - 28) : math.max(1, 245 - bgLum);

  final out = Uint8List.fromList(srcBytes);
  final rgb = palette._rgbTable();
  for (var y = 0; y < absH; y++) {
    final rowOff = dataOffset + y * rowBytes;
    for (var x = 0; x < width; x++) {
      final i = rowOff + x * 3;
      final b = srcBytes[i];
      final g = srcBytes[i + 1];
      final r = srcBytes[i + 2];
      final lum = (299 * r + 587 * g + 114 * b) ~/ 1000;
      final idx = darkOnLight
          ? (((bgLum - lum) * 255) ~/ span).clamp(0, 255)
          : (((lum - bgLum) * 255) ~/ span).clamp(0, 255);
      final c = rgb[idx];
      out[i] = c & 0xFF;
      out[i + 1] = (c >> 8) & 0xFF;
      out[i + 2] = (c >> 16) & 0xFF;
    }
  }
  return out;
}

Uint8List _encodeRgbBmp(Uint8List rgba, int width, int height, SonographPalette palette) {
  final step = math.max(1, width ~/ 64);
  final samples = <int>[];
  for (var x = 0; x < width; x += step) {
    final i = x * 4;
    samples.add((299 * rgba[i] + 587 * rgba[i + 1] + 114 * rgba[i + 2]) ~/ 1000);
  }
  samples.sort();
  final bgLum = samples.isEmpty ? 20 : samples[samples.length ~/ 2];
  final darkOnLight = bgLum > 128;
  final span = darkOnLight ? math.max(1, bgLum - 28) : math.max(1, 245 - bgLum);

  final rowBytes = ((width * 3 + 3) ~/ 4) * 4;
  final pixelBytes = rowBytes * height;
  final out = Uint8List(54 + pixelBytes);
  final bd = ByteData.sublistView(out);
  bd.setUint8(0, 0x42);
  bd.setUint8(1, 0x4D);
  bd.setUint32(2, 54 + pixelBytes, Endian.little);
  bd.setUint32(10, 54, Endian.little);
  bd.setUint32(14, 40, Endian.little);
  bd.setInt32(18, width, Endian.little);
  bd.setInt32(22, height, Endian.little);
  bd.setUint16(26, 1, Endian.little);
  bd.setUint16(28, 24, Endian.little);
  bd.setUint32(34, pixelBytes, Endian.little);
  bd.setInt32(38, 2835, Endian.little);
  bd.setInt32(42, 2835, Endian.little);

  final rgb = palette._rgbTable();
  for (var y = 0; y < height; y++) {
    final dstRow = (height - 1 - y) * rowBytes + 54;
    final srcRow = y * width * 4;
    for (var x = 0; x < width; x++) {
      final s = srcRow + x * 4;
      final lum = (299 * rgba[s] + 587 * rgba[s + 1] + 114 * rgba[s + 2]) ~/ 1000;
      final idx = darkOnLight
          ? (((bgLum - lum) * 255) ~/ span).clamp(0, 255)
          : (((lum - bgLum) * 255) ~/ span).clamp(0, 255);
      final c = rgb[idx];
      final d = dstRow + x * 3;
      out[d] = c & 0xFF;
      out[d + 1] = (c >> 8) & 0xFF;
      out[d + 2] = (c >> 16) & 0xFF;
    }
  }
  return out;
}

/// Display mode for the Field Notes / Finds sonograph toggle (`Symbols.graphic_eq`):
/// `off` (normal bird plates) -> `dark` -> `warmDark` -> `light` -> `magma` -> `viridis` -> `ocean` -> `off`.
enum SonographGridMode {
  off,
  dark,
  warmDark,
  light,
  magma,
  viridis,
  ocean;

  SonographGridMode get next => switch (this) {
        SonographGridMode.off => SonographGridMode.dark,
        SonographGridMode.dark => SonographGridMode.warmDark,
        SonographGridMode.warmDark => SonographGridMode.light,
        SonographGridMode.light => SonographGridMode.magma,
        SonographGridMode.magma => SonographGridMode.viridis,
        SonographGridMode.viridis => SonographGridMode.ocean,
        SonographGridMode.ocean => SonographGridMode.off,
      };

  SonographPalette? get palette => switch (this) {
        SonographGridMode.off => null,
        SonographGridMode.dark => SonographPalette.dark,
        SonographGridMode.warmDark => SonographPalette.warmDark,
        SonographGridMode.light => SonographPalette.light,
        SonographGridMode.magma => SonographPalette.magma,
        SonographGridMode.viridis => SonographPalette.viridis,
        SonographGridMode.ocean => SonographPalette.ocean,
      };

  String get notificationLabel => switch (this) {
        SonographGridMode.off => 'Sonograph: Off',
        SonographGridMode.dark => 'Sonograph: Dark',
        SonographGridMode.warmDark => 'Sonograph: Warm Dark',
        SonographGridMode.light => 'Sonograph: Light',
        SonographGridMode.magma => 'Sonograph: Magma',
        SonographGridMode.viridis => 'Sonograph: Viridis',
        SonographGridMode.ocean => 'Sonograph: Ocean',
      };
}

/// Toggle pill `Symbols.graphic_eq` matching Finds & Field Notes across all styles:
/// - `off`: bare `Symbols.graphic_eq` glyph (adaptive over dark artwork when [adaptive] is true)
/// - `light`: outlined `paper` circle with `ink` icon
/// - `dark` / `warmDark` / `magma` / `viridis` / `ocean`: circle filled with the
///   palette's dark surface and tinted with its accent colour
class SonographModeButton extends StatelessWidget {
  const SonographModeButton({
    super.key,
    required this.mode,
    required this.onTap,
    this.adaptive = true,
  });

  final SonographGridMode mode;
  final VoidCallback onTap;
  final bool adaptive;

  @override
  Widget build(BuildContext context) {
    final pal = mode.palette;
    final active = pal != null;
    final isLightMode = mode == SonographGridMode.light;
    final tooltip = mode.next.notificationLabel;
    final glyph = Icon(
      Symbols.graphic_eq,
      size: 19,
      color: pal != null
          ? pal.accentColor
          : (adaptive ? adaptiveInkSource : ink),
    );
    return Tooltip(
      message: tooltip,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () {
            hapticTap();
            onTap();
          },
          child: Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: active
                ? BoxDecoration(
                    color: pal.background,
                    border: isLightMode ? Border.all(color: ink, width: 1.2) : null,
                    borderRadius: BorderRadius.circular(14),
                  )
                : null,
            child: !active && adaptive ? AdaptiveContrast(child: glyph) : glyph,
          ),
        ),
      ),
    );
  }
}

/// Spectrogram band either uninverted (dark ink on warm paper), pure dark
/// (`#FFFFFF` on `#000000` when [darkBackground] is true or [palette] is
/// [SonographPalette.dark]), warm-dark (`#EFE9D8` on `#2A241C`), or a
/// multi-stop bioacoustic palette.
/// Uses [BoxFit.contain] with matching backing so spectrograms render
/// crisp and unstretched. When [allowFullscreen] is true, tapping opens
/// [showFullScreenSpectrogram]. Optional [onToggleInvert] shows a compact
/// style cycle switch in the top-left corner.
class SpectrogramBand extends StatelessWidget {
  const SpectrogramBand({
    super.key,
    this.file,
    this.url,
    this.audioFile,
    this.audioUrl,
    this.audioClip,
    this.loadAudio,
    this.speciesName,
    this.sciName,
    this.art,
    this.height = 112,
    this.padding = const EdgeInsets.only(bottom: 4.8),
    this.darkBackground = false,
    this.palette,
    this.allowFullscreen = true,
    this.showPlayButton = false,
    this.imageAlignment = Alignment.bottomCenter,
    this.onToggleInvert,
    this.onTap,
    this.canPlay,
  });

  final File? file;
  final String? url;
  final File? audioFile;
  final String? audioUrl;
  final (double, double)? audioClip;
  final Future<({File? file, String? url})?> Function()? loadAudio;
  final String? speciesName;
  final String? sciName;
  final PlateArt? art;
  final double height;
  final EdgeInsetsGeometry padding;
  final bool darkBackground;
  final SonographPalette? palette;
  final bool allowFullscreen;
  final bool showPlayButton;
  final AlignmentGeometry imageAlignment;
  final VoidCallback? onToggleInvert;
  final VoidCallback? onTap;
  final bool Function()? canPlay;

  // Maps warm paper (239, 233, 216) <-> dark ink (42, 36, 28) while keeping
  // alpha untouched (avoids macOS Impeller saveLayer bleed).
  static const List<double> _warmInvertMatrix = <double>[
    -1,  0,  0, 0, 281,
     0, -1,  0, 0, 269,
     0,  0, -1, 0, 244,
     0,  0,  0, 1,   0,
  ];
  static const ColorFilter warmInvertFilter = ColorFilter.matrix(_warmInvertMatrix);

  // Maps pure black (0, 0, 0) -> warm paper (239, 233, 216) and pure white
  // (255, 255, 255) -> dark ink (42, 36, 28) for Light mode on bundled WebPs.
  static const List<double> _pureToPaperMatrix = <double>[
    -197 / 255, 0, 0, 0, 239,
    0, -197 / 255, 0, 0, 233,
    0, 0, -188 / 255, 0, 216,
    0, 0, 0, 1, 0,
  ];
  static const ColorFilter pureToPaperFilter = ColorFilter.matrix(_pureToPaperMatrix);

  // Maps warm paper (239, 233, 216) -> pure black (0, 0, 0) and dark ink
  // (42, 36, 28) -> pure white (255, 255, 255) for default Dark mode on BMPs.
  static const List<double> _paperToPureMatrix = <double>[
    -255 / 197, 0, 0, 0, 239 * 255 / 197,
    0, -255 / 197, 0, 0, 233 * 255 / 197,
    0, 0, -255 / 188, 0, 216 * 255 / 188,
    0, 0, 0, 1, 0,
  ];
  static const ColorFilter paperToPureFilter = ColorFilter.matrix(_paperToPureMatrix);

  // Maps pure black (0, 0, 0) -> dark ink (42, 36, 28) and pure white
  // (255, 255, 255) -> warm paper (239, 233, 216) for Warm Dark on WebPs/remote.
  static const List<double> _pureToInkMatrix = <double>[
    197 / 255, 0, 0, 0, 42,
    0, 197 / 255, 0, 0, 36,
    0, 0, 188 / 255, 0, 28,
    0, 0, 0, 1, 0,
  ];
  static const ColorFilter pureToInkFilter = ColorFilter.matrix(_pureToInkMatrix);

  bool get _isLightOnDarkFile => file != null && file!.path.toLowerCase().endsWith('.webp');
  bool get _isDarkOnLightSource => file != null && !_isLightOnDarkFile;

  static final LinkedHashMap<String, Uint8List> _lutBmpCache = LinkedHashMap<String, Uint8List>();
  static const int _maxLutCache = 48;

  static void _putLutCache(String key, Uint8List bytes) {
    _lutBmpCache.remove(key);
    if (_lutBmpCache.length >= _maxLutCache) {
      _lutBmpCache.remove(_lutBmpCache.keys.first);
    }
    _lutBmpCache[key] = bytes;
  }

  bool get _needsLutRemap =>
      palette == SonographPalette.magma ||
      palette == SonographPalette.viridis ||
      palette == SonographPalette.ocean;

  @override
  Widget build(BuildContext context) {
    if (file == null && (url == null || url!.isEmpty)) return const SizedBox.shrink();
    final isDarkOnLight = _isDarkOnLightSource;
    final effectivePalette = palette ?? (darkBackground ? SonographPalette.dark : SonographPalette.light);
    final Widget imageWidget;
    if (_needsLutRemap) {
      imageWidget = _LutSpectrogramImage(
        file: file,
        url: url,
        palette: effectivePalette,
        height: height,
        alignment: imageAlignment,
        fallbackBuilder: () => _buildRawFiltered(isFile: isDarkOnLight, effectivePalette: effectivePalette),
      );
    } else {
      imageWidget = _buildRawFiltered(isFile: isDarkOnLight, effectivePalette: effectivePalette);
    }
    final surface = effectivePalette.background;
    Widget band = SizedBox(
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(6),
          border: effectivePalette.isDark ? null : Border.all(color: ink.withValues(alpha: 0.16)),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: ColoredBox(
            color: surface,
            child: imageWidget,
          ),
        ),
      ),
    );
    if (onTap != null || allowFullscreen) {
      final tap = onTap ??
          () => showFullScreenSpectrogram(
                context,
                file: file,
                url: url,
                audioFile: audioFile,
                audioUrl: audioUrl,
                audioClip: audioClip,
                loadAudio: loadAudio,
                speciesName: speciesName,
                sciName: sciName,
                art: art,
                darkBackground: effectivePalette.isDark,
                palette: effectivePalette,
                canPlay: canPlay,
              );
      band = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            hapticTap();
            tap();
          },
          child: band,
        ),
      );
    }
    final hasPlayable = showPlayButton &&
        (audioFile != null || (audioUrl != null && audioUrl!.isNotEmpty) || loadAudio != null);
    if (onToggleInvert != null || hasPlayable) {
      band = Stack(
        children: [
          band,
          if (onToggleInvert != null)
            Positioned(
              top: 4,
              left: 4,
              child: Tooltip(
                message: 'Style: ${effectivePalette.label} — tap for ${effectivePalette.next.label}',
                child: Material(
                  color: effectivePalette.background.withValues(alpha: 0.82),
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () {
                      hapticTap();
                      onToggleInvert!();
                    },
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: Icon(
                        Symbols.contrast,
                        size: 14,
                        color: effectivePalette.accentColor,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (hasPlayable)
            Positioned(
              left: 4,
              bottom: 4,
              child: _InlineBandPlayButton(
                audioFile: audioFile,
                audioUrl: audioUrl,
                audioClip: audioClip,
                loadAudio: loadAudio,
                canPlay: canPlay,
                backgroundColor: effectivePalette.background.withValues(alpha: 0.82),
                iconColor: effectivePalette.accentColor,
              ),
            ),
        ],
      );
    }
    return Padding(
      padding: padding,
      child: band,
    );
  }

  Widget _buildRawFiltered({
    required bool isFile,
    required SonographPalette effectivePalette,
  }) {
    final isLocalFile = file != null;
    final img = isLocalFile
        ? Image.file(
            file!,
            fit: BoxFit.fitWidth,
            alignment: imageAlignment,
            width: double.infinity,
            height: height,
            filterQuality: FilterQuality.high,
            errorBuilder: (_, __, ___) => const SizedBox(),
          )
        : Image.network(
            url!,
            fit: BoxFit.fitWidth,
            alignment: imageAlignment,
            width: double.infinity,
            height: height,
            filterQuality: FilterQuality.high,
            errorBuilder: (_, __, ___) => const SizedBox(),
          );
    final ColorFilter? filter = (effectivePalette == SonographPalette.light && _isLightOnDarkFile)
        ? SpectrogramBand.pureToPaperFilter
        : effectivePalette.colorFilter(isFile: isFile);
    return filter != null ? ColorFiltered(colorFilter: filter, child: img) : img;
  }
}

class _LutSpectrogramImage extends StatefulWidget {
  const _LutSpectrogramImage({
    required this.file,
    required this.url,
    required this.palette,
    required this.height,
    required this.alignment,
    required this.fallbackBuilder,
  });

  final File? file;
  final String? url;
  final SonographPalette palette;
  final double height;
  final AlignmentGeometry alignment;
  final Widget Function() fallbackBuilder;

  @override
  State<_LutSpectrogramImage> createState() => _LutSpectrogramImageState();
}

class _LutSpectrogramImageState extends State<_LutSpectrogramImage> {
  static final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  Uint8List? _mapped;
  String? _activeKey;

  String get _sourceKey => '${widget.file?.path ?? widget.url ?? ''}|${widget.palette.name}';

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _LutSpectrogramImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file?.path != widget.file?.path ||
        oldWidget.url != widget.url ||
        oldWidget.palette != widget.palette) {
      _resolve();
    }
  }

  void _resolve() {
    final key = _sourceKey;
    _activeKey = key;
    final cached = SpectrogramBand._lutBmpCache.remove(key);
    if (cached != null) {
      SpectrogramBand._lutBmpCache[key] = cached;
      _mapped = cached;
      return;
    }
    _mapped = null;
    final file = widget.file;
    if (file != null && file.existsSync()) {
      try {
        final raw = file.readAsBytesSync();
        final remapped = remapSpectrogramBmp(raw, widget.palette);
        if (remapped != null) {
          SpectrogramBand._putLutCache(key, remapped);
          _mapped = remapped;
          return;
        }
        unawaited(_remapViaCodec(raw, key, widget.palette));
        return;
      } catch (_) {}
    }
    final url = widget.url;
    if (url != null && url.isNotEmpty) {
      unawaited(_downloadAndRemap(url, key, widget.palette));
    }
  }

  Future<void> _remapViaCodec(Uint8List raw, String key, SonographPalette palette) async {
    ui.Codec? codec;
    ui.FrameInfo? frame;
    try {
      codec = await ui.instantiateImageCodec(raw);
      frame = await codec.getNextFrame();
      final img = frame.image;
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return;
      final bmp = _encodeRgbBmp(data.buffer.asUint8List(), img.width, img.height, palette);
      SpectrogramBand._putLutCache(key, bmp);
      if (mounted && _activeKey == key) {
        setState(() => _mapped = bmp);
      }
    } catch (_) {
    } finally {
      frame?.image.dispose();
      codec?.dispose();
    }
  }

  Future<void> _downloadAndRemap(String url, String key, SonographPalette palette) async {
    try {
      final uri = Uri.tryParse(url);
      if (uri == null || !uri.hasScheme) return;
      final req = await _http.getUrl(uri).timeout(const Duration(seconds: 6));
      final res = await req.close().timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) {
        await res.drain<void>().catchError((_) {});
        return;
      }
      final bb = BytesBuilder(copy: false);
      await for (final chunk in res.timeout(const Duration(seconds: 8))) {
        bb.add(chunk);
        if (bb.length > 8 * 1024 * 1024) return;
      }
      final raw = bb.takeBytes();
      final fastBmp = remapSpectrogramBmp(raw, palette);
      if (fastBmp != null) {
        SpectrogramBand._putLutCache(key, fastBmp);
        if (mounted && _activeKey == key) setState(() => _mapped = fastBmp);
        return;
      }
      await _remapViaCodec(raw, key, palette);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final mapped = _mapped;
    if (mapped == null) {
      return widget.fallbackBuilder();
    }
    return Image.memory(
      mapped,
      fit: BoxFit.fitWidth,
      alignment: widget.alignment,
      width: double.infinity,
      height: widget.height,
      gaplessPlayback: true,
      filterQuality: FilterQuality.high,
      errorBuilder: (_, __, ___) => widget.fallbackBuilder(),
    );
  }
}

class _InlineBandPlayButton extends StatefulWidget {
  const _InlineBandPlayButton({
    this.audioFile,
    this.audioUrl,
    this.audioClip,
    this.loadAudio,
    this.canPlay,
    required this.backgroundColor,
    required this.iconColor,
  });

  final File? audioFile;
  final String? audioUrl;
  final (double, double)? audioClip;
  final Future<({File? file, String? url})?> Function()? loadAudio;
  final bool Function()? canPlay;
  final Color backgroundColor;
  final Color iconColor;

  @override
  State<_InlineBandPlayButton> createState() => _InlineBandPlayButtonState();
}

class _InlineBandPlayButtonState extends State<_InlineBandPlayButton> {
  AudioPlayer? _player;
  StreamSubscription<void>? _doneSub;
  StreamSubscription<Duration>? _posSub;
  bool _playing = false;
  bool _loading = false;

  @override
  void dispose() {
    _doneSub?.cancel();
    _posSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _stop() async {
    _doneSub?.cancel();
    _posSub?.cancel();
    try {
      await _player?.stop();
    } catch (_) {}
    if (mounted) setState(() => _playing = false);
  }

  Future<void> _toggle() async {
    if (_playing) {
      await _stop();
      return;
    }
    if (_loading) return;
    if (widget.canPlay?.call() == false) return;
    File? file = widget.audioFile;
    String? url = widget.audioUrl;
    if (file == null && (url == null || url.isEmpty) && widget.loadAudio != null) {
      setState(() => _loading = true);
      try {
        final resolved = await widget.loadAudio!();
        file = resolved?.file;
        url = resolved?.url;
      } catch (_) {} finally {
        if (mounted) setState(() => _loading = false);
      }
    }
    if (!mounted) return;
    if (widget.canPlay?.call() == false) return;
    if (file == null && (url == null || url.isEmpty)) return;
    try {
      final player = _player ??= AudioPlayer();
      _doneSub?.cancel();
      _posSub?.cancel();
      _doneSub = player.onPlayerComplete.listen((_) {
        if (mounted) setState(() => _playing = false);
      });
      final clip = widget.audioClip;
      if (clip != null) {
        final stopAtMs = (clip.$2 * 1000).round();
        _posSub = player.onPositionChanged.listen((pos) {
          if (pos.inMilliseconds >= stopAtMs && _playing) {
            unawaited(_stop());
          }
        });
      }
      await player.stop();
      final pos = clip != null && clip.$1 > 0
          ? Duration(milliseconds: (clip.$1 * 1000).round())
          : null;
      if (file != null && file.existsSync()) {
        await player.play(DeviceFileSource(file.path), position: pos);
      } else if (url != null && url.isNotEmpty) {
        await player.play(UrlSource(url), position: pos);
      } else {
        return;
      }
      if (mounted) setState(() => _playing = true);
    } catch (_) {
      if (mounted) setState(() => _playing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: _playing ? 'Stop call' : 'Play call',
      child: Material(
        color: widget.backgroundColor,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            hapticTap();
            unawaited(_toggle());
          },
          child: SizedBox(
            width: 24,
            height: 24,
            child: Center(
              child: _loading
                  ? SizedBox.square(
                      dimension: 12,
                      child: CircularProgressIndicator(strokeWidth: 1.5, color: widget.iconColor),
                    )
                  : Icon(
                      _playing ? Symbols.stop : Symbols.play_arrow,
                      fill: 1.0,
                      size: 15,
                      color: widget.iconColor,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Full-screen spectrogram lightbox maximising the HD sonograph cleanly, with
/// pinch/wheel zoom, common & Latin names underneath, optional left bird image,
/// top-left dark/light toggle over the sonograph, and top-right `X`.
Future<void> showFullScreenSpectrogram(
  BuildContext context, {
  File? file,
  String? url,
  File? audioFile,
  String? audioUrl,
  (double, double)? audioClip,
  Future<({File? file, String? url})?> Function()? loadAudio,
  String? speciesName,
  String? sciName,
  PlateArt? art,
  Future<PlateArt?>? artFuture,
  VoidCallback? onOpenSpecies,
  bool darkBackground = false,
  SonographPalette? palette,
  bool Function()? canPlay,
}) {
  return Navigator.of(context).push(PageRouteBuilder<void>(
    fullscreenDialog: true,
    transitionDuration: const Duration(milliseconds: 180),
    reverseTransitionDuration: const Duration(milliseconds: 140),
    transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
    pageBuilder: (context, _, __) => _FullScreenSpectrogramPage(
      file: file,
      url: url,
      audioFile: audioFile,
      audioUrl: audioUrl,
      audioClip: audioClip,
      loadAudio: loadAudio,
      speciesName: speciesName,
      sciName: sciName,
      art: art,
      artFuture: artFuture,
      onOpenSpecies: onOpenSpecies,
      darkBackground: darkBackground,
      palette: palette,
      canPlay: canPlay,
    ),
  ));
}

class _FullScreenSpectrogramPage extends StatefulWidget {
  const _FullScreenSpectrogramPage({
    this.file,
    this.url,
    this.audioFile,
    this.audioUrl,
    this.audioClip,
    this.loadAudio,
    this.speciesName,
    this.sciName,
    this.art,
    this.artFuture,
    this.onOpenSpecies,
    this.darkBackground = false,
    this.palette,
    this.canPlay,
  });

  final File? file;
  final String? url;
  final File? audioFile;
  final String? audioUrl;
  final (double, double)? audioClip;
  final Future<({File? file, String? url})?> Function()? loadAudio;
  final String? speciesName;
  final String? sciName;
  final PlateArt? art;
  final Future<PlateArt?>? artFuture;
  final VoidCallback? onOpenSpecies;
  final bool darkBackground;
  final SonographPalette? palette;
  final bool Function()? canPlay;

  @override
  State<_FullScreenSpectrogramPage> createState() => _FullScreenSpectrogramPageState();
}

class _FullScreenSpectrogramPageState extends State<_FullScreenSpectrogramPage> {
  late SonographPalette _palette =
      widget.palette ?? (widget.darkBackground ? SonographPalette.dark : SonographPalette.light);
  late PlateArt? _art = widget.art;
  AudioPlayer? _player;
  StreamSubscription<void>? _doneSub;
  StreamSubscription<Duration>? _posSub;
  bool _playing = false;
  bool _loadingAudio = false;
  String? _styleNote;
  Timer? _styleNoteTimer;

  bool get _hasAudioSource =>
      widget.audioFile != null ||
      (widget.audioUrl != null && widget.audioUrl!.isNotEmpty) ||
      widget.loadAudio != null;

  @override
  void initState() {
    super.initState();
    if (_art == null && widget.artFuture != null) {
      widget.artFuture!.then((loaded) {
        if (mounted && loaded != null) {
          setState(() => _art = loaded);
        }
      }).catchError((_) {});
    }
  }

  @override
  void dispose() {
    _styleNoteTimer?.cancel();
    _doneSub?.cancel();
    _posSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  void _cycleStyle() {
    final next = _palette.next;
    _styleNoteTimer?.cancel();
    setState(() {
      _palette = next;
      _styleNote = 'Sonograph: ${next.label}';
    });
    _styleNoteTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _styleNote = null);
    });
  }

  Future<void> _stopPlayback() async {
    _doneSub?.cancel();
    _posSub?.cancel();
    try {
      await _player?.stop();
    } catch (_) {}
    if (mounted) setState(() => _playing = false);
  }

  Future<void> _togglePlay() async {
    if (_playing) {
      await _stopPlayback();
      return;
    }
    if (_loadingAudio) return;
    if (widget.canPlay?.call() == false) return;
    File? file = widget.audioFile;
    String? url = widget.audioUrl;
    if (file == null && (url == null || url.isEmpty) && widget.loadAudio != null) {
      setState(() => _loadingAudio = true);
      try {
        final resolved = await widget.loadAudio!();
        file = resolved?.file;
        url = resolved?.url;
      } catch (_) {} finally {
        if (mounted) setState(() => _loadingAudio = false);
      }
    }
    if (!mounted) return;
    if (widget.canPlay?.call() == false) return;
    if (file == null && (url == null || url.isEmpty)) return;
    try {
      final player = _player ??= AudioPlayer();
      _doneSub?.cancel();
      _posSub?.cancel();
      _doneSub = player.onPlayerComplete.listen((_) {
        if (mounted) setState(() => _playing = false);
      });
      final clip = widget.audioClip;
      if (clip != null) {
        final stopAtMs = (clip.$2 * 1000).round();
        _posSub = player.onPositionChanged.listen((pos) {
          if (pos.inMilliseconds >= stopAtMs && _playing) {
            unawaited(_stopPlayback());
          }
        });
      }
      await player.stop();
      final pos = clip != null && clip.$1 > 0
          ? Duration(milliseconds: (clip.$1 * 1000).round())
          : null;
      if (file != null && file.existsSync()) {
        await player.play(DeviceFileSource(file.path), position: pos);
      } else if (url != null && url.isNotEmpty) {
        await player.play(UrlSource(url), position: pos);
      } else {
        return;
      }
      if (mounted) setState(() => _playing = true);
    } catch (_) {
      if (mounted) setState(() => _playing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.paddingOf(context);
    final hasCommon = widget.speciesName != null && widget.speciesName!.trim().isNotEmpty;
    final hasSci = widget.sciName != null && widget.sciName!.trim().isNotEmpty;
    final hasArt = _art != null;
    final hasFooterContent = hasCommon || hasSci || hasArt || _hasAudioSource;
    final isDarkPage = _palette.isDark;
    final fg = isDarkPage ? paper : ink;
    final subFg = isDarkPage ? paper.withValues(alpha: 0.72) : sepia;
    return Scaffold(
      backgroundColor: isDarkPage ? _palette.background : paper,
      body: Stack(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              math.max(16.0, pad.left + 16.0),
              pad.top + 48,
              math.max(16.0, pad.right + 16.0),
              math.max(20.0, pad.bottom + 16.0),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: _palette.background,
                      border: Border.all(
                        color: isDarkPage ? paper.withValues(alpha: 0.16) : ink.withValues(alpha: 0.22),
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        LayoutBuilder(
                          builder: (_, box) => InteractiveViewer(
                            minScale: 1.0,
                            maxScale: 4.0,
                            child: SpectrogramBand(
                              file: widget.file,
                              url: widget.url,
                              palette: _palette,
                              darkBackground: isDarkPage,
                              height: math.max(160.0, box.maxHeight),
                              padding: EdgeInsets.zero,
                              imageAlignment: Alignment.center,
                              allowFullscreen: false,
                            ),
                          ),
                        ),
                        Positioned(
                          left: 10,
                          top: 10,
                          child: Tooltip(
                            message: 'Style: ${_palette.label} — tap for ${_palette.next.label}',
                            child: Material(
                              color: _palette.background.withValues(alpha: 0.82),
                              borderRadius: BorderRadius.circular(14),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                onTap: () {
                                  hapticTap();
                                  _cycleStyle();
                                },
                                child: SizedBox(
                                  width: 28,
                                  height: 28,
                                  child: Icon(
                                    Symbols.contrast,
                                    size: 16,
                                    color: fg,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (hasFooterContent) ...[
                  const SizedBox(height: 16),
                  Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (_hasAudioSource) ...[
                          Tooltip(
                            message: _playing ? 'Stop call' : 'Play call',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(18),
                              onTap: () {
                                hapticTap();
                                unawaited(_togglePlay());
                              },
                              child: Padding(
                                padding: const EdgeInsets.all(6),
                                child: _loadingAudio
                                    ? SizedBox.square(
                                        dimension: 18,
                                        child: CircularProgressIndicator(strokeWidth: 1.8, color: fg),
                                      )
                                    : Icon(
                                        _playing ? Symbols.stop : Symbols.play_arrow,
                                        fill: 1.0,
                                        size: 26,
                                        color: fg,
                                      ),
                              ),
                            ),
                          ),
                          if (hasCommon || hasSci || hasArt) const SizedBox(width: 10),
                        ],
                        if (hasCommon || hasSci || hasArt)
                          Flexible(
                            child: () {
                              final footer = Row(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  if (hasArt) ...[
                                    if (isDarkPage)
                                      Container(
                                        width: 64,
                                        height: 64,
                                        padding: const EdgeInsets.all(4),
                                        decoration: BoxDecoration(
                                          color: paper,
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: PlateImage(art: _art!, width: 56),
                                      )
                                    else
                                      SizedBox(
                                        width: 64,
                                        height: 64,
                                        child: PlateImage(art: _art!, width: 64),
                                      ),
                                    if (hasCommon || hasSci) const SizedBox(width: 14),
                                  ],
                                  if (hasCommon || hasSci)
                                    Flexible(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment: hasArt ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                                        children: [
                                          if (hasCommon)
                                            Text(
                                              widget.speciesName!.trim(),
                                              textAlign: hasArt ? TextAlign.left : TextAlign.center,
                                              style: TextStyle(
                                                fontFamily: serif,
                                                fontSize: 24,
                                                height: 1.2,
                                                color: fg,
                                              ),
                                            ),
                                          if (hasSci) ...[
                                            const SizedBox(height: 3),
                                            Text(
                                              widget.sciName!.trim(),
                                              textAlign: hasArt ? TextAlign.left : TextAlign.center,
                                              style: TextStyle(
                                                fontFamily: serif,
                                                fontStyle: FontStyle.italic,
                                                fontSize: 16,
                                                height: 1.25,
                                                color: subFg,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                ],
                              );
                              if (widget.onOpenSpecies == null) return footer;
                              return MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () {
                                    hapticTap();
                                    widget.onOpenSpecies!();
                                  },
                                  child: footer,
                                ),
                              );
                            }(),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (_styleNote != null)
            Positioned.fill(
              child: IgnorePointer(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: Color(0x3D2A241C)),
                    Center(
                      child: PlateNote(
                        alignment: Alignment.center,
                        text: _styleNote!,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Positioned(
            right: math.max(12.0, pad.right + 12.0),
            top: math.max(12.0, pad.top + 8.0),
            child: IconButton(
              tooltip: 'Close',
              icon: Icon(Symbols.close, size: 22, color: fg),
              onPressed: () {
                hapticTap();
                Navigator.of(context).pop();
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Fit-to-screen centred grid dimensions computed by [computeSonographGridLayout].
class SonographGridLayout {
  const SonographGridLayout({
    required this.fitsOnScreen,
    required this.columns,
    required this.rows,
    required this.tileWidth,
    required this.tileHeight,
  });

  final bool fitsOnScreen;
  final int columns;
  final int rows;
  final double tileWidth;
  final double tileHeight;
}

/// Computes whether [count] sonograph tiles fit cleanly inside ([maxWidth], [maxHeight])
/// in a balanced centred grid (e.g. `2×2` for 4 species, `2×1` for 2) without scrolling.
SonographGridLayout computeSonographGridLayout({
  required int count,
  required double maxWidth,
  required double maxHeight,
  double gap = 16.0,
  double aspect = 2.15,
}) {
  if (count <= 0 || maxWidth <= 0 || maxHeight <= 0) {
    return const SonographGridLayout(
      fitsOnScreen: false,
      columns: 1,
      rows: 1,
      tileWidth: 280,
      tileHeight: 130,
    );
  }
  final landscape = maxWidth > maxHeight;
  final minW = maxWidth < 500 ? 180.0 : 210.0;
  const minH = 96.0;
  SonographGridLayout? best;
  double bestScore = -1;
  final maxCols = math.min(count, 6);
  for (var c = 1; c <= maxCols; c++) {
    final r = (count / c).ceil();
    var tw = math.min(
      (maxWidth - (c - 1) * gap) / c,
      ((maxHeight - (r - 1) * gap) / r) * aspect,
    );
    if (count == 1) tw = math.min(tw, 680.0);
    final th = tw / aspect;
    if (tw < minW || th < minH) continue;
    if (r * th + (r - 1) * gap > maxHeight + 0.5) continue;
    final balanced = landscape ? (c >= r) : (r >= c);
    final score = tw * th * (balanced ? 1.8 : 1.0);
    if (score > bestScore) {
      bestScore = score;
      best = SonographGridLayout(
        fitsOnScreen: true,
        columns: c,
        rows: r,
        tileWidth: tw,
        tileHeight: th,
      );
    }
  }
  return best ??
      const SonographGridLayout(
        fitsOnScreen: false,
        columns: 1,
        rows: 1,
        tileWidth: 280,
        tileHeight: 130,
      );
}

/// One species entry rendered in [SonographSpeciesGrid].
class SonographGridItem {
  const SonographGridItem({
    required this.sci,
    required this.common,
    this.fallbackFile,
    this.fallbackUrl,
    this.fallbackAudioFile,
    this.fallbackAudioUrl,
  });

  final String sci;
  final String common;
  final File? fallbackFile;
  final String? fallbackUrl;
  final File? fallbackAudioFile;
  final String? fallbackAudioUrl;
}

/// Responsive grid of HD reference sonographs in dark (`darkBackground == true`)
/// or light (`darkBackground == false`) mode, with contrasting species labels
/// underneath. Tapping a tile opens [showFullScreenSpectrogram].
class SonographSpeciesGrid extends StatefulWidget {
  const SonographSpeciesGrid({
    super.key,
    required this.items,
    this.referenceAudio,
    this.loadSonogram,
    this.curation,
    this.artOf,
    this.loadArt,
    this.showLabels = true,
    this.darkBackground = true,
    this.palette,
    this.topPadding = 12,
    this.bottomPadding = 56,
    this.onTapItem,
  });

  final List<SonographGridItem> items;
  final ReferenceAudio? referenceAudio;
  final Future<File?> Function(String sci)? loadSonogram;
  final CodexCurationStore? curation;
  final PlateArt? Function(String sci)? artOf;
  final Future<PlateArt?> Function(String sci, String common)? loadArt;
  final bool showLabels;
  final bool darkBackground;
  final SonographPalette? palette;
  final double topPadding;
  final double bottomPadding;
  final ValueChanged<SonographGridItem>? onTapItem;

  @override
  State<SonographSpeciesGrid> createState() => _SonographSpeciesGridState();
}

class _SonographSpeciesGridState extends State<SonographSpeciesGrid> {
  static const int _maxConcurrent = 4;
  static const Duration _retryCooldown = Duration(seconds: 30);

  final Map<String, File?> _loaded = {};
  final Map<String, DateTime> _failedAt = {};
  final Map<String, ({File? audioFile, String? audioUrl})> _loadedAudio = {};
  final Set<String> _enqueued = {};
  final Queue<String> _queue = Queue<String>();
  int _inFlight = 0;
  bool _disposed = false;
  AudioPlayer? _player;
  StreamSubscription<void>? _doneSub;
  String? _playingSci;
  String? _loadingAudioSci;
  int _playSeq = 0;

  @override
  void dispose() {
    _disposed = true;
    _playSeq++;
    _doneSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _stopGridPlayback() async {
    _playSeq++;
    _doneSub?.cancel();
    try {
      await _player?.stop();
    } catch (_) {}
    if (mounted) {
      setState(() {
        _playingSci = null;
        _loadingAudioSci = null;
      });
    }
  }

  Future<void> _toggleTilePlay(
    SonographGridItem item, {
    File? audioFile,
    String? audioUrl,
  }) async {
    if (_playingSci == item.sci) {
      await _stopGridPlayback();
      return;
    }
    if (_loadingAudioSci == item.sci) return;
    if (_failedAt.remove(item.sci) != null) {
      _ensureRequested(item.sci);
    }
    final seq = ++_playSeq;
    File? file = audioFile;
    String? url = audioUrl;
    if (file == null && (url == null || url.isEmpty) && widget.referenceAudio != null) {
      setState(() => _loadingAudioSci = item.sci);
      try {
        final resolved = await widget.referenceAudio!.primaryAudioFor(item.sci, curation: widget.curation);
        file = resolved?.file;
        url = resolved?.url;
        if (mounted && (file != null || (url != null && url.isNotEmpty))) {
          _loadedAudio[item.sci] = (audioFile: file, audioUrl: url);
        }
      } catch (_) {} finally {
        if (mounted && _loadingAudioSci == item.sci) {
          setState(() => _loadingAudioSci = null);
        }
      }
    }
    if (_disposed || !mounted || seq != _playSeq) return;
    if (file == null && (url == null || url.isEmpty)) return;
    try {
      final player = _player ??= AudioPlayer();
      _doneSub?.cancel();
      _doneSub = player.onPlayerComplete.listen((_) {
        if (!_disposed && mounted && seq == _playSeq) {
          setState(() => _playingSci = null);
        }
      });
      await player.stop();
      if (_disposed || !mounted || seq != _playSeq) return;
      if (file != null && file.existsSync()) {
        await player.play(DeviceFileSource(file.path));
      } else if (url != null && url.isNotEmpty) {
        await player.play(UrlSource(url));
      } else {
        return;
      }
      if (!_disposed && mounted && seq == _playSeq) {
        setState(() => _playingSci = item.sci);
      }
    } catch (_) {
      if (!_disposed && mounted && seq == _playSeq) {
        setState(() => _playingSci = null);
      }
    }
  }

  void _ensureRequested(String sci) {
    if (_loaded.containsKey(sci) || _enqueued.contains(sci) || _disposed) return;
    final failedAt = _failedAt[sci];
    if (failedAt != null && DateTime.now().difference(failedAt) < _retryCooldown) return;
    _enqueued.add(sci);
    _queue.add(sci);
    _drain();
  }

  void _drain() {
    while (_inFlight < _maxConcurrent && _queue.isNotEmpty && !_disposed) {
      final sci = _queue.removeFirst();
      _inFlight++;
      if (widget.loadSonogram == null && widget.referenceAudio != null) {
        widget.referenceAudio!
            .primaryMediaFor(sci, curation: widget.curation)
            .then((media) {
          _inFlight--;
          _enqueued.remove(sci);
          if (_disposed || !mounted) return;
          setState(() {
            _failedAt.remove(sci);
            _loaded[sci] = media?.sonogram;
            if (media != null) {
              _loadedAudio[sci] = (audioFile: media.audioFile, audioUrl: media.audioUrl);
            }
          });
          _drain();
        }).catchError((Object _) {
          _inFlight--;
          _enqueued.remove(sci);
          if (_disposed || !mounted) return;
          setState(() => _failedAt[sci] = DateTime.now());
          _drain();
        });
      } else {
        final fut = widget.loadSonogram != null
            ? widget.loadSonogram!(sci)
            : Future<File?>.value(null);
        fut.then((file) {
          _inFlight--;
          _enqueued.remove(sci);
          if (_disposed || !mounted) return;
          setState(() {
            _failedAt.remove(sci);
            _loaded[sci] = file;
          });
          _drain();
        }).catchError((Object _) {
          _inFlight--;
          _enqueued.remove(sci);
          if (_disposed || !mounted) return;
          setState(() => _failedAt[sci] = DateTime.now());
          _drain();
        });
      }
    }
  }

  Widget _buildTile(BuildContext context, SonographGridItem item) {
    final resolved = _loaded.containsKey(item.sci);
    final refFile = _loaded[item.sci];
    if (!resolved) {
      _ensureRequested(item.sci);
    }
    final refAudio = _loadedAudio[item.sci];
    final showingRefMedia = refFile != null && refAudio != null;
    final activeFile = refFile ?? item.fallbackFile;
    final activeUrl = activeFile == null ? item.fallbackUrl : null;
    final File? activeAudioFile = showingRefMedia ? refAudio.audioFile : item.fallbackAudioFile;
    final String? activeAudioUrl = showingRefMedia ? refAudio.audioUrl : item.fallbackAudioUrl;
    final canPlay = activeAudioFile != null ||
        (activeAudioUrl != null && activeAudioUrl.isNotEmpty) ||
        widget.referenceAudio != null;
    final isPlayingThis = _playingSci == item.sci;
    final isLoadingThis = _loadingAudioSci == item.sci;
    final hasSonogram = activeFile != null || (activeUrl != null && activeUrl.isNotEmpty);
    final effectivePalette =
        widget.palette ?? (widget.darkBackground ? SonographPalette.dark : SonographPalette.light);
    final dark = effectivePalette.isDark;
    final fg = dark ? paper : ink;
    final mutedFg = dark ? paper.withValues(alpha: 0.72) : sepia;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: effectivePalette.background,
        borderRadius: BorderRadius.circular(10),
        border: dark ? null : Border.all(color: ink.withValues(alpha: 0.25)),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              hapticTap();
              unawaited(_stopGridPlayback());
              if (hasSonogram) {
                final existingArt = widget.artOf?.call(item.sci);
                final futureArt = existingArt == null && widget.loadArt != null
                    ? widget.loadArt!(item.sci, item.common)
                    : null;
                showFullScreenSpectrogram(
                  context,
                  file: activeFile,
                  url: activeUrl,
                  audioFile: activeAudioFile,
                  audioUrl: activeAudioUrl,
                  loadAudio: widget.referenceAudio == null
                      ? null
                      : () => widget.referenceAudio!.primaryAudioFor(item.sci, curation: widget.curation),
                  speciesName: item.common,
                  sciName: item.sci,
                  art: existingArt,
                  artFuture: futureArt,
                  onOpenSpecies: widget.onTapItem == null ? null : () => widget.onTapItem!(item),
                  darkBackground: dark,
                  palette: effectivePalette,
                );
              } else {
                widget.onTapItem?.call(item);
              }
            },
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: hasSonogram
                        ? LayoutBuilder(
                            builder: (_, box) => SpectrogramBand(
                              file: activeFile,
                              url: activeUrl,
                              darkBackground: dark,
                              palette: effectivePalette,
                              height: math.max(40.0, box.maxHeight),
                              padding: EdgeInsets.zero,
                              allowFullscreen: false,
                            ),
                          )
                        : Center(
                            child: resolved
                                ? Text(
                                    'No sonograph',
                                    style: TextStyle(
                                      fontFamily: serif,
                                      fontStyle: FontStyle.italic,
                                      fontSize: 12.5,
                                      color: mutedFg,
                                    ),
                                  )
                                : SizedBox.square(
                                    dimension: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.6,
                                      color: mutedFg,
                                    ),
                                  ),
                          ),
                  ),
                  if (widget.showLabels) ...[
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (canPlay)
                          Tooltip(
                            message: isPlayingThis ? 'Stop call' : 'Play call',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () {
                                hapticTap();
                                unawaited(_toggleTilePlay(
                                  item,
                                  audioFile: activeAudioFile,
                                  audioUrl: activeAudioUrl,
                                ));
                              },
                              child: Padding(
                                padding: const EdgeInsets.only(right: 5, left: 2, top: 2, bottom: 2),
                                child: isLoadingThis
                                    ? SizedBox.square(
                                        dimension: 14,
                                        child: CircularProgressIndicator(strokeWidth: 1.5, color: fg),
                                      )
                                    : Icon(
                                        isPlayingThis ? Symbols.stop : Symbols.play_arrow,
                                        fill: 1.0,
                                        size: 16,
                                        color: fg,
                                      ),
                              ),
                            ),
                          ),
                        Flexible(
                          child: Text(
                            item.common,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: serif,
                              fontSize: 14,
                              height: 1.2,
                              color: fg,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final hPad = screenW <= 600 ? 14.0 : 28.0;
    const gap = 16.0;
    const aspect = 2.15;
    return LayoutBuilder(
      builder: (context, box) {
        final availW = math.max(0.0, box.maxWidth - hPad * 2);
        final availH = math.max(0.0, box.maxHeight - widget.topPadding - widget.bottomPadding);
        final layout = computeSonographGridLayout(
          count: widget.items.length,
          maxWidth: availW,
          maxHeight: availH,
          gap: gap,
          aspect: aspect,
        );
        if (layout.fitsOnScreen) {
          final groupW = layout.columns * layout.tileWidth + (layout.columns - 1) * gap;
          return Padding(
            padding: EdgeInsets.fromLTRB(hPad, widget.topPadding, hPad, widget.bottomPadding),
            child: Center(
              child: SizedBox(
                width: groupW,
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final item in widget.items)
                      SizedBox(
                        width: layout.tileWidth,
                        height: layout.tileHeight,
                        child: _buildTile(context, item),
                      ),
                  ],
                ),
              ),
            ),
          );
        }
        return GridView.builder(
          padding: EdgeInsets.fromLTRB(hPad, widget.topPadding, hPad, widget.bottomPadding),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 340,
            mainAxisSpacing: gap,
            crossAxisSpacing: 18,
            childAspectRatio: aspect,
          ),
          itemCount: widget.items.length,
          itemBuilder: (context, idx) => _buildTile(context, widget.items[idx]),
        );
      },
    );
  }
}
