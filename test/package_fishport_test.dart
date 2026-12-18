import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../tool/package_fishport.dart' as pack;
import '../tool/windows_portable.dart';

Uint8List _pe({int machine = 0x8664, String payload = ''}) {
  final bytes = Uint8List(80 + payload.length);
  ByteData.sublistView(bytes)
    ..setUint16(0, 0x4d5a)
    ..setUint32(60, 64, Endian.little)
    ..setUint32(64, 0x50450000)
    ..setUint16(68, machine, Endian.little);
  bytes.setAll(80, ascii.encode(payload));
  return bytes;
}

void main() {
  late Directory base;
  late Directory app;
  late Directory runtime;
  late File out;
  File asset(String name) => File(p.join(runtime.path, name));
  File release(String name) => File(p.join(app.path, name));
  void build() => pack.main([
    '--platform',
    'windows-x64',
    '--app',
    app.path,
    '--runtime',
    runtime.path,
    '--out',
    out.path,
  ]);

  setUp(() {
    base = Directory.systemTemp.createTempSync('FlClash portable ');
    app = Directory(p.join(base.path, 'app'))..createSync();
    runtime = Directory(p.join(base.path, 'runtime'))..createSync();
    out = File(p.join(base.path, 'portable.zip'));
    Directory(p.join(app.path, 'data')).createSync();
    final core = _pe(payload: 'test core');
    final digest = sha256.convert(core).toString();
    release('FlClash.exe').writeAsBytesSync(_pe());
    release('FlClashCore.exe').writeAsBytesSync(core);
    release('FlClashHelperService.exe').writeAsBytesSync(_pe(payload: digest));
    release('flutter_windows.dll').writeAsBytesSync(_pe());
    release('data/app.so').writeAsStringSync(digest);
    release('data/icudtl.dat').writeAsStringSync('icu');
    for (final name in ['FPPhantomCore.exe', 'nfxcore.dll', ...windowsCrt]) {
      asset(name).writeAsBytesSync(_pe(payload: name));
    }
    for (final name in fishportAssets) {
      asset(name).writeAsStringSync(name);
    }
  });
  tearDown(() => base.deleteSync(recursive: true));

  test(
    'single portable folder includes app-local CRT, vendor CRT and hashes',
    () {
      asset('fishport-pass.txt').writeAsStringSync('not a runtime input');
      build();
      const root = 'FlClash-Fishport-windows-x64/';
      final zip = ZipDecoder().decodeBytes(out.readAsBytesSync());
      expect(zip.every((entry) => entry.name.startsWith(root)), isTrue);
      final names = zip.map((entry) => entry.name.substring(root.length));
      expect(
        names,
        containsAll([
          'FlClash.exe',
          'FPPhantomCore.exe',
          'Fishport/nfxcore.dll',
          'Fishport/vcruntime140.dll',
          'Fishport/airport-id',
          'Fishport/api-transport-bundle.b64',
          'Fishport/rd.bin',
          'Fishport/rs.bin',
          'msvcp140_atomic_wait.dll',
          'msvcp140_codecvt_ids.dll',
          'vcruntime140_threads.dll',
          'vcruntime140.dll',
          'SHA256SUMS',
        ]),
      );
      expect(names, hasLength(6 + 17 + 1));
      expect(names, isNot(contains('fishport-pass.txt')));
      final sums = utf8.decode(zip.find('${root}SHA256SUMS')!.content);
      for (final file in zip.where(
        (item) => !item.name.endsWith('/SHA256SUMS'),
      )) {
        expect(
          sums,
          contains(
            '${sha256.convert(file.content)}  ${file.name.substring(root.length)}\n',
          ),
        );
      }
      expect(build, throwsStateError);
    },
  );

  for (final missing in [
    'vcruntime140_threads.dll',
    'FPPhantomCore.exe',
    'rs.bin',
  ]) {
    test('does not publish a ZIP without $missing', () {
      asset(missing).deleteSync();
      expect(build, throwsStateError);
      expect(base.listSync().whereType<File>(), isEmpty);
    });
  }

  test('rejects a non-x64 helper', () {
    asset('FPPhantomCore.exe').writeAsBytesSync(_pe(machine: 0xaa64));
    expect(build, throwsStateError);
    expect(out.existsSync(), isFalse);
  });

  test('rejects a TUN helper built for a different core', () {
    release('FlClashHelperService.exe').writeAsBytesSync(_pe(payload: 'other'));
    expect(build, throwsStateError);
    expect(out.existsSync(), isFalse);
  });

  for (final file in [
    'FISHPORT-PASS.txt',
    'profile.yaml',
    'FPPhantomCore.exe',
  ]) {
    test('rejects unexpected application input $file', () {
      release(file).writeAsStringSync('unexpected');
      expect(build, throwsStateError);
      expect(out.existsSync(), isFalse);
    });
  }
}
