import 'dart:convert';
import 'dart:io';

/// Seasonal view modes for GBIF occurrence density tiles.
enum RangeSeason {
  seasonal('Seasonal'),
  thisMonth('This month'),
  allYear('All year'),
  breeding('Breeding'),
  migration('Migration'),
  winter('Winter');

  const RangeSeason(this.label);
  final String label;
}

/// GBIF's number for a species, from its scientific name (GBIF's species
/// match), for its world seasonal/migration range maps and sound lookups.
/// Kept for the run; null when GBIF has no confident match.
class BirdRecords {
  static final Map<String, Future<int?>> _keys = {};

  static Future<int?> keyFor(String sci) => _keys[sci] ??= _match(sci).catchError((Object _) {
        _keys.remove(sci); // ask again next time
        return null;
      });

  static Future<int?> _match(String sci) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.https('api.gbif.org', '/v1/species/match', {'name': sci, 'kingdom': 'Animalia'}));
      req.headers.set(HttpHeaders.userAgentHeader, 'Birdsong/0.1 github.com/dopeytree/birdsong');
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) throw HttpException('${res.statusCode}');
      return keyOf(jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>);
    } finally {
      client.close();
    }
  }

  /// The species' number from GBIF's match answer: its accepted name's, or
  /// its own; null when the match is only a guess (NONE, or not a species).
  static int? keyOf(Map<String, dynamic> j) {
    if (j['matchType'] == 'NONE' || j['matchType'] == null) return null;
    final rank = j['rank'];
    if (rank != null && rank != 'SPECIES' && rank != 'SUBSPECIES') return null;
    return (j['speciesKey'] ?? j['acceptedUsageKey'] ?? j['usageKey']) as int?;
  }

  /// GBIF's map tiles of where species [key] has been recorded: hexagons,
  /// darker where there are more records. Optional [months] restricts the
  /// density map to specific calendar months (`1..12`), e.g. `5,6,7` for
  /// breeding or `12,1,2` for winter.
  static String tiles(int key, {List<int>? months, String style = 'classic-noborder.poly'}) {
    final monthParam = (months == null || months.isEmpty) ? '' : '&month=${months.join(',')}';
    return 'https://api.gbif.org/v2/map/occurrence/density/{z}/{x}/{y}@1x.png'
        '?taxonKey=$key&bin=hex&hexPerTile=48&style=$style$monthParam';
  }

  /// Tile URL(s) with warm natural-history tint styles for [season].
  ///
  /// For [RangeSeason.seasonal], stacks three seasonal layers (Breeding in
  /// warm madder/terracotta, Migration in ochre-amber, Non-breeding/Winter in
  /// cool slate blue) so year-round areas naturally show as deep blended
  /// plum/sepia where breeding and winter overlap.
  static List<({String url, int tintArgb, double opacity})> seasonalLayers(
    int key,
    RangeSeason season, {
    int? currentMonth,
  }) {
    final nowM = currentMonth ?? DateTime.now().month;
    return switch (season) {
      RangeSeason.allYear => [
          (url: tiles(key), tintArgb: 0x00000000, opacity: 0.72),
        ],
      RangeSeason.thisMonth => [
          (url: tiles(key, months: [nowM], style: 'purpleHeat.point'), tintArgb: 0xFF8C3B2A, opacity: 0.78),
        ],
      RangeSeason.breeding => [
          (url: tiles(key, months: const [5, 6, 7], style: 'fire.point'), tintArgb: 0xFFB8452A, opacity: 0.74),
        ],
      RangeSeason.migration => [
          (url: tiles(key, months: const [3, 4, 9, 10], style: 'orange.marker'), tintArgb: 0xFFC58B2B, opacity: 0.68),
        ],
      RangeSeason.winter => [
          (url: tiles(key, months: const [12, 1, 2], style: 'blue.marker'), tintArgb: 0xFF3A6082, opacity: 0.72),
        ],
      RangeSeason.seasonal => [
          // Migration (ochre/amber) underneath, Winter (slate blue), Breeding (terracotta/madder) on top
          (url: tiles(key, months: const [3, 4, 9, 10]), tintArgb: 0xFFC58B2B, opacity: 0.42),
          (url: tiles(key, months: const [12, 1, 2]), tintArgb: 0xFF3A6082, opacity: 0.50),
          (url: tiles(key, months: const [5, 6, 7]), tintArgb: 0xFFB8452A, opacity: 0.54),
        ],
    };
  }
}
