// Dates and places in plain words, without a locale package.

import 'package:flutter/widgets.dart' show IconData;
import 'package:material_symbols_icons/symbols.dart';

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _two(int n) => n.toString().padLeft(2, '0');

String clock(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';

/// "Wed 18 Nov", with the year when it isn't this one.
String day(DateTime t) {
  final now = DateTime.now();
  final y = t.year == now.year ? '' : ' ${t.year}';
  return '${_days[t.weekday - 1]} ${t.day} ${_months[t.month - 1]}$y';
}

/// "20 Nov".
String dayMonth(DateTime t) => '${t.day} ${_months[t.month - 1]}';

bool sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

/// "13m", "1hr32", "2hr"; "<1m".
String lasting(Duration d) {
  final m = d.inMinutes;
  if (m < 1) return '<1m';
  if (m < 60) return '${m}m';
  final r = m % 60;
  return '${m ~/ 60}hr${r == 0 ? '' : _two(r)}';
}

/// "Wed 18 Nov.  22:19 ~ 13m", or "~ 1hr32".
String span(DateTime from, DateTime to) =>
    '${day(from)}.  ${clock(from)} ~ ${lasting(to.difference(from))}';

/// "51.454° N, 2.588° W"
String place(double lat, double lon) =>
    '${lat.abs().toStringAsFixed(3)}° ${lat >= 0 ? 'N' : 'S'}, '
    '${lon.abs().toStringAsFixed(3)}° ${lon >= 0 ? 'E' : 'W'}';

String megabytes(int bytes) =>
    bytes <= 0 ? 'size unknown' : '${(bytes / 1048576).toStringAsFixed(0)} MB';

/// "8°C, light rain": the session's weather in a few words, or "".
String weatherWords(Map<String, dynamic>? w) {
  if (w == null) return '';
  final t = (w['temperatureC'] as num?)?.round();
  final sym = w['symbol'] as String?;
  final sky = sym
          ?.replaceAll(RegExp(r'_(day|night|polartwilight)$'), '')
          .replaceAll('_', ' ')
          .replaceAll('lightrain', 'light rain')
          .replaceAll('heavyrain', 'heavy rain')
          .replaceAll('lightsnow', 'light snow')
          .replaceAll('heavysnow', 'heavy snow')
          .replaceAll('lightsleet', 'light sleet')
          .replaceAll('heavysleet', 'heavy sleet')
          .replaceAll('rainshowers', 'rain showers')
          .replaceAll('snowshowers', 'snow showers')
          .replaceAll('sleetshowers', 'sleet showers')
          .replaceAll('partlycloudy', 'partly cloudy')
          .replaceAll('clearsky', 'clear')
          .replaceAll('andthunder', ' and thunder');
  return [if (t != null) '$t°C', if (sky != null && sky.isNotEmpty) sky].join(', ');
}

/// A picture for MET Norway's weather symbol ("partlycloudy_day",
/// "lightrainshowers_night", ...), from Google's Material Symbols pack.
IconData weatherIcon(String symbol) {
  final s = symbol.toLowerCase(), night = s.endsWith('_night');
  if (s.contains('thunder')) return Symbols.thunderstorm;
  if (s.contains('snow') || s.contains('sleet')) return Symbols.ac_unit;
  if (s.contains('rain')) return Symbols.water_drop;
  if (s.startsWith('fog')) return Symbols.foggy;
  if (s.startsWith('cloudy')) return Symbols.cloud;
  if (s.startsWith('partlycloudy')) return night ? Symbols.partly_cloudy_night : Symbols.partly_cloudy_day;
  // clear sky, fair
  return night ? Symbols.nights_stay : Symbols.wb_sunny;
}
