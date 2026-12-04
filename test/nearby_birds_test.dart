import 'package:birdsong_app/native/bird_records.dart';
import 'package:birdsong_app/native/nearby_birds.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  test('BirdRecords.seasonalLayers generates seasonal, current-month and all-year tile URLs', () {
    final composite = BirdRecords.seasonalLayers(2490719, RangeSeason.seasonal);
    expect(composite.length, 3);
    expect(composite[0].url, contains('month=3,4,9,10'));
    expect(composite[1].url, contains('month=12,1,2'));
    expect(composite[2].url, contains('month=5,6,7'));

    final nowLayer = BirdRecords.seasonalLayers(2490719, RangeSeason.thisMonth, currentMonth: 11);
    expect(nowLayer.single.url, contains('month=11'));

    final allYear = BirdRecords.seasonalLayers(2490719, RangeSeason.allYear);
    expect(allYear.single.url, isNot(contains('month=')));
  });

  test('NearbyBirds parses sightings, deduplicates nearby duplicates, and builds Birdingplaces.eu URL', () {
    const center = LatLng(51.34, -2.62);
    final url = NearbyBirds.birdingplacesUrl(center, zoom: 12);
    expect(url.toString(), 'https://www.birdingplaces.eu/en/find-a-birdingplace?lat=51.3400&lng=-2.6200&zoom=12');

    final inat = NearbyBirds.parseInatSightings(
      {
        'results': [
          {
            'observed_on': '2026-11-10',
            'place_guess': 'Chew Valley Lake',
            'uri': 'https://www.inaturalist.org/observations/1',
            'geojson': {
              'coordinates': [-2.618, 51.342],
            },
            'user': {'name': 'Alice'},
          },
        ],
      },
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      center: center,
    );
    final gbif = NearbyBirds.parseGbifSightings(
      {
        'results': [
          {
            'key': 999,
            'decimalLatitude': 51.3421,
            'decimalLongitude': -2.6181,
            'eventDate': '2026-11-10',
            'locality': 'Chew Valley Lake',
          },
          {
            'key': 1000,
            'decimalLatitude': 51.40,
            'decimalLongitude': -2.70,
            'eventDate': '2026-11-25',
            'locality': 'Leigh Woods',
          },
        ],
      },
      sci: 'Erithacus rubecula',
      common: 'European Robin',
      center: center,
    );

    final deduped = NearbyBirds.deduplicateAndSort([...inat, ...gbif]);
    expect(deduped.length, 2);
    expect(deduped.first.placeName, 'Leigh Woods');
    expect(deduped.last.placeName, 'Chew Valley Lake');
    expect(NearbyBirds.distanceKm(center, const LatLng(51.34, -2.62)), closeTo(0, 0.001));
  });
}
