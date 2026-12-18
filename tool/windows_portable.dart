import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

const fishportAssets = [
  'airport-id',
  'api-transport-bundle.b64',
  'rd.bin',
  'rs.bin',
];
const windowsCrt = [
  'concrt140.dll',
  'msvcp140.dll',
  'msvcp140_1.dll',
  'msvcp140_2.dll',
  'msvcp140_atomic_wait.dll',
  'msvcp140_codecvt_ids.dll',
  'vccorlib140.dll',
  'vcruntime140.dll',
  'vcruntime140_1.dll',
  'vcruntime140_threads.dll',
];

void _checkPe(String name, Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final offset = bytes.length >= 64 ? data.getUint32(60, Endian.little) : 0;
  // The bundled loopback utility is intentionally a 32-bit Windows program.
  final machine = name == 'EnableLoopback.exe' ? 0x14c : 0x8664;
  if (offset < 64 ||
      offset + 6 > bytes.length ||
      data.getUint16(0) != 0x4d5a ||
      data.getUint32(offset) != 0x50450000 ||
      data.getUint16(offset + 4, Endian.little) != machine) {
    throw StateError('Invalid Windows executable or wrong architecture: $name');
  }
}

void packageWindowsPortable(
  String app,
  String runtime,
  String label,
  File output,
) {
  // Use paths relative to the portable directory. Never copy the runtime
  // directory wholesale: it may also contain an installer or local login state.
  final files = <String, File>{
    for (final name in [...fishportAssets, 'nfxcore.dll', 'vcruntime140.dll'])
      'Fishport/$name': File(p.join(runtime, name)),
    for (final name in [...windowsCrt, 'FPPhantomCore.exe'])
      name: File(p.join(runtime, name)),
  };
  final reserved = {
    ...files.keys.map((name) => name.toLowerCase()),
    'sha256sums',
  };
  for (final entry in Directory(
    app,
  ).listSync(recursive: true, followLinks: false)) {
    if (entry is Directory) continue;
    final name = p.split(p.relative(entry.path, from: app)).join('/');
    final key = name.toLowerCase();
    if (entry is! File ||
        !reserved.add(key) ||
        key.startsWith('fishport/') ||
        name.contains(RegExp(r'[\\:\r\n]')) ||
        !_allowedAppFile(key)) {
      throw StateError('Unexpected file in Windows release: $name');
    }
    files[name] = entry;
  }
  for (final name in [
    'FlClash.exe',
    'FlClashCore.exe',
    'FlClashHelperService.exe',
    'flutter_windows.dll',
    'data/app.so',
    'data/icudtl.dat',
  ]) {
    if (!files.containsKey(name)) {
      throw StateError('Missing release file: $name');
    }
  }
  final core = sha256
      .convert(files['FlClashCore.exe']!.readAsBytesSync())
      .toString();
  final hashes = <String, String>{};
  final zip = ZipFileEncoder()..create(output.path, level: 6);
  try {
    for (final name in files.keys.toList()..sort()) {
      final file = files[name]!;
      if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          file.lengthSync() == 0) {
        throw StateError('Missing or empty portable component: $name');
      }
      final bytes = file.readAsBytesSync();
      if (const {'.dll', '.exe'}.contains(p.extension(name).toLowerCase())) {
        _checkPe(name, bytes);
      }
      if ((name == 'data/app.so' || name == 'FlClashHelperService.exe') &&
          !latin1.decode(bytes).contains(core)) {
        throw StateError('FlClashCore.exe SHA-256 mismatch in $name');
      }
      hashes[name] = sha256.convert(bytes).toString();
      zip.addArchiveFile(ArchiveFile.bytes('$label/$name', bytes));
    }
    final sums = hashes.entries.map((e) => '${e.value}  ${e.key}\n').join();
    zip.addArchiveFile(ArchiveFile.string('$label/SHA256SUMS', sums));
    hashes['SHA256SUMS'] = sha256.convert(utf8.encode(sums)).toString();
  } finally {
    zip.closeSync();
  }
  // Read the completed archive back before the caller publishes it.
  final zipped = ZipDecoder().decodeBytes(output.readAsBytesSync());
  for (final file in zipped) {
    if (!file.name.startsWith('$label/') ||
        hashes.remove(file.name.substring(label.length + 1)) !=
            sha256.convert(file.content).toString()) {
      throw StateError('Incorrect ZIP member: ${file.name}');
    }
  }
  if (hashes.isNotEmpty) throw StateError('Incomplete portable ZIP');
}

bool _allowedAppFile(String key) {
  if (key.startsWith('data/flutter_assets/')) {
    return !RegExp(r'\.(ya?ml|key|pem|db|sqlite)$').hasMatch(key);
  }
  if (key.contains('/')) {
    return key == 'data/app.so' || key == 'data/icudtl.dat';
  }
  return key.endsWith('.dll') ||
      key.endsWith('.exe') ||
      key == 'build-info.json' ||
      key == 'readme-custom.md';
}
