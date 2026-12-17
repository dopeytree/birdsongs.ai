import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:birdsong_app/settings.dart';
import 'package:birdsong_app/store/pack_manager.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';

Uint8List _buildUstarArchive(List<({String name, List<int> data, int typeflag})> entries) {
  final bb = BytesBuilder(copy: false);
  for (final e in entries) {
    final hdr = Uint8List(512);
    void writeAscii(int off, String s) {
      for (var i = 0; i < s.length; i++) {
        hdr[off + i] = s.codeUnitAt(i);
      }
    }

    writeAscii(0, e.name);
    writeAscii(100, '0000644\x00');
    writeAscii(108, '0000000\x00');
    writeAscii(116, '0000000\x00');
    writeAscii(124, '${e.data.length.toRadixString(8).padLeft(11, '0')}\x00');
    writeAscii(136, '00000000000\x00');
    for (var i = 148; i < 156; i++) {
      hdr[i] = 0x20;
    }
    hdr[156] = e.typeflag;
    writeAscii(257, 'ustar\x00');
    writeAscii(263, '00');
    var sum = 0;
    for (var i = 0; i < 512; i++) {
      sum += hdr[i];
    }
    writeAscii(148, '${sum.toRadixString(8).padLeft(6, '0')}\x00 ');
    bb.add(hdr);

    if (e.data.isNotEmpty) {
      bb.add(e.data);
      final pad = (512 - (e.data.length % 512)) % 512;
      if (pad > 0) bb.add(Uint8List(pad));
    }
  }
  bb.add(Uint8List(1024));
  return bb.takeBytes();
}

void main() {
  test('PackManager.extractTarFile extracts regular files and blocks path traversal', () async {
    final tmp = await Directory.systemTemp.createTemp('pack_tar_');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    final validTar = File('${tmp.path}/valid.tar')
      ..writeAsBytesSync(_buildUstarArchive([
        (name: 'manifest.json', data: utf8.encode('{"version":1}'), typeflag: 0x30),
        (name: 'sub/strix-aluco.webp', data: [1, 2, 3, 4], typeflag: 0x30),
      ]));

    final outDir = Directory('${tmp.path}/out')..createSync();
    await PackManager.extractTarFile(validTar, outDir);
    expect(File('${outDir.path}/manifest.json').readAsStringSync(), '{"version":1}');
    expect(File('${outDir.path}/sub/strix-aluco.webp').readAsBytesSync(), [1, 2, 3, 4]);

    final evilTar = File('${tmp.path}/evil.tar')
      ..writeAsBytesSync(_buildUstarArchive([
        (name: '../escape.txt', data: utf8.encode('nope'), typeflag: 0x30),
      ]));
    final evilOut = Directory('${tmp.path}/evil_out')..createSync();
    await expectLater(
      PackManager.extractTarFile(evilTar, evilOut),
      throwsFormatException,
    );
    expect(File('${tmp.path}/escape.txt').existsSync(), isFalse);
  });

  test('PackManager downloads via HTTP, verifies sha256, extracts, and removes cleanly', () async {
    final tmp = await Directory.systemTemp.createTemp('pack_http_');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    final tarBytes = _buildUstarArchive([
      (name: 'manifest.json', data: utf8.encode('{"version":1,"species":{"turdus-migratorius":"turdus-migratorius.webp"}}'), typeflag: 0x30),
      (name: 'turdus-migratorius.webp', data: [9, 8, 7, 6], typeflag: 0x30),
    ]);
    final sha = crypto.sha256.convert(tarBytes).toString();

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      if (req.uri.path == '/test_pack.tar') {
        req.response.statusCode = 200;
        req.response.contentLength = tarBytes.length;
        req.response.add(tarBytes);
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });

    final settings = await Settings.load(tmp);
    final packs = PackManager(
      tmp,
      settings,
      baseUrlOverride: 'http://127.0.0.1:${server.port}',
    );
    final spec = PackSpec(
      id: 'test_nonuk',
      title: 'Test Pack',
      subtitle: 'Test',
      filename: 'test_pack.tar',
      targetSubdir: 'sonographs/non_uk',
      bytes: tarBytes.length,
      sha256: sha,
      speciesCount: 1,
    );

    expect(packs.isInstalled(spec), isFalse);
    final ok = await packs.install(spec);
    expect(ok, isTrue, reason: 'error: ${packs.errorFor(spec)}');
    expect(packs.isInstalled(spec), isTrue);
    expect(File('${tmp.path}/sonographs/non_uk/turdus-migratorius.webp').readAsBytesSync(), [9, 8, 7, 6]);
    expect(await packs.installedBytes(spec), greaterThan(0));

    await packs.remove(spec);
    expect(packs.isInstalled(spec), isFalse);
  });

  test('PackManager.resolveUrl prefers Codex server when configured and falls back to GitHub Releases', () async {
    final tmp = await Directory.systemTemp.createTemp('pack_url_');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    final settings = await Settings.load(tmp);
    final packs = PackManager(tmp, settings);
    final spec = mediaPacks.first;
    expect(
      packs.resolveUrl(spec),
      'https://github.com/dopeytree/birdsongs.ai/releases/download/media-packs-v1/${spec.filename}',
    );

    settings.codexServerUrl = 'http://192.168.1.50:8788/';
    expect(
      packs.resolveUrl(spec),
      'http://192.168.1.50:8788/pack/${spec.filename}',
    );
  });

  test('PackManager.extractTarFile preserves exact bytes for entries larger than 64 KiB', () async {
    final tmp = await Directory.systemTemp.createTemp('pack_tar_large_');
    addTearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    final payload = List<int>.generate(150 * 1024 + 17, (i) => (i * 31 + 7) & 0xff);
    final tarFile = File('${tmp.path}/large.tar')
      ..writeAsBytesSync(_buildUstarArchive([
        (name: 'large.bin', data: payload, typeflag: 0x30),
      ]));
    final outDir = Directory('${tmp.path}/out')..createSync();
    await PackManager.extractTarFile(tarFile, outDir);

    final extracted = File('${outDir.path}/large.bin').readAsBytesSync();
    expect(extracted, payload);
  });
}
