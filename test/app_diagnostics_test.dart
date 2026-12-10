import 'package:flutter_test/flutter_test.dart';

import 'package:birdsong_app/store/app_diagnostics.dart';

void main() {
  setUp(() => AppDiagnostics.instance.clear());

  test('anonymise scrubs IPs, .local hosts, coords, user paths, and URL queries', () {
    const raw =
        'Station http://192.168.1.50:8090/api?lat=51.5074&lon=-0.1278 '
        'and http://birdpi.local:8080/live failed at 51.5074, -0.1278 '
        'reading /Users/ed/Library/Application Support/test.m4a '
        'and /var/mobile/Containers/Data/Application/ABC-123/Documents/walk.json';

    final clean = AppDiagnostics.anonymise(raw);

    expect(clean, isNot(contains('192.168.1.50')));
    expect(clean, isNot(contains('8090')));
    expect(clean, isNot(contains('birdpi.local')));
    expect(clean, isNot(contains('51.5074')));
    expect(clean, isNot(contains('-0.1278')));
    expect(clean, isNot(contains('/Users/ed')));
    expect(clean, isNot(contains('ABC-123')));
    expect(clean, isNot(contains('lat=')));

    expect(clean, contains('http://<ip>/api?<redacted>'));
    expect(clean, contains('http://<local-host>/live'));
    expect(clean, contains('<coords>'));
    expect(clean, contains('<user-path>/Library'));
    expect(clean, contains('<user-path>/Documents'));
  });

  test('anonymise scrubs IPv6 addresses without corrupting timestamps', () {
    const raw =
        'Connect to http://[fe80::1%en0]:8080/api and 2001:db8:85a3::8a2e:370:7334 and ::1 failed';
    final clean = AppDiagnostics.anonymise(raw);
    expect(clean, isNot(contains('fe80')));
    expect(clean, isNot(contains('2001:db8')));
    expect(clean, isNot(contains('8080')));
    expect(clean, contains('http://<ip>/api'));
    expect(clean, contains('and <ip> and <ip> failed'));

    AppDiagnostics.instance.record('sync', 'failed at 2001:db8::1', now: DateTime.utc(2026, 12, 5, 9, 4, 3));
    expect(AppDiagnostics.instance.entries.single, '[09:04:03Z] [sync] failed at <ip>');
  });

  test('ring buffer caps at maxEntries and keeps newest events', () {
    final diag = AppDiagnostics.instance;
    for (var i = 0; i < AppDiagnostics.maxEntries + 15; i++) {
      diag.record('test', 'event $i');
    }

    expect(diag.entries.length, AppDiagnostics.maxEntries);
    expect(diag.entries.first, contains('event 15'));
    expect(diag.entries.last, contains('event ${AppDiagnostics.maxEntries + 14}'));
  });

  test('buildReport formats header, anonymised summary, and empty or populated events', () {
    final diag = AppDiagnostics.instance;
    final emptyReport = diag.buildReport(
      appVersion: '0.1.0+1',
      platform: 'ios',
      osVersion: '18.1',
      summary: {'mode': 'listen', 'station': 'http://10.0.0.5:8080'},
    );

    expect(emptyReport, contains('birdsongs.ai anonymised diagnostics'));
    expect(emptyReport, contains('version: 0.1.0+1'));
    expect(emptyReport, contains('platform: ios (18.1)'));
    expect(emptyReport, contains('station: http://<ip>'));
    expect(emptyReport, contains('No recent events.'));

    diag.record('engine', 'Model load failed at /Users/alice/models/foo.onnx', now: DateTime.utc(2026, 12, 5, 9, 4, 3));
    final populated = diag.buildReport(
      appVersion: '0.1.0+1',
      platform: 'ios',
      osVersion: '18.1',
    );
    expect(populated, contains('[09:04:03Z] [engine] Model load failed at <user-path>/models/foo.onnx'));
    expect(populated, isNot(contains('No recent events.')));
  });
}
