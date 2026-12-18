// Compile on the Mac with dart compile exe. Local dependencies live beside
// the executable and are never added to the product repository.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'windows_actions.dart';
import 'windows_portable.dart';

const runtimeName = 'fishport-1.2.52-vc14-windows-x64.zip';
const runtimeSha =
    '7beea000a6380ce66c9f325a3ee51fe3672bd272a89e7bee295e2663ad4e42b3';
const helperName = 'FPPhantomCore.exe';
const helperTree = '499159edfcd54b6cc00c4682338b592dd21c1e60';
const helperSha =
    '6c3c6dbcf6170ed7087b771f0ec83a165da2db0e25b473d9a014e01341d12935';
const _label = 'FlClash-Fishport-windows-x64';
const _encoder = JsonEncoder.withIndent('  ');

String _hash(List<int> data) => sha256.convert(data).toString();

Archive readZip(Uint8List bytes) {
  final decoder = ZipDecoder();
  final zip = decoder.decodeBytes(bytes);
  final headers = decoder.directory.fileHeaders;
  final paths = <String>{};
  var size = 0;
  if (zip.isEmpty || zip.length != headers.length || zip.length > 5000) {
    throw StateError('ZIP 为空、含重复路径或文件数异常。');
  }
  for (final file in zip) {
    final name = file.name;
    final path = name.endsWith('/') ? name.substring(0, name.length - 1) : name;
    size += file.size;
    if (path
            .split('/')
            .any(
              (s) =>
                  s.isEmpty ||
                  s == '.' ||
                  s == '..' ||
                  s.endsWith(' ') ||
                  s.endsWith('.'),
            ) ||
        path.contains(RegExp(r'[\x00-\x1f\\:*?"<>|]')) ||
        !paths.add(path.toLowerCase()) ||
        file.isSymbolicLink ||
        (file.mode & 0xf000) == 0xa000 ||
        file.size < 0 ||
        size > 768 * 1024 * 1024) {
      throw StateError('ZIP 内路径或解压大小不安全。');
    }
  }
  return zip;
}

void _extract(Archive zip, Directory target) {
  target.createSync();
  for (final entry in zip.where((entry) => entry.isFile)) {
    final name = p.basename(entry.name).toLowerCase();
    if (const {'fishport-pass.txt', 'pass-fishport.txt'}.contains(name) ||
        name.endsWith('.yaml') ||
        name.endsWith('.yml')) {
      throw StateError('输入包混入账号或 YAML，已停止。');
    }
    final file = File(p.join(target.path, entry.name));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(entry.content);
  }
}

({Json info, Uint8List payload, Uint8List readme}) verifyActions(
  Uint8List bytes,
  Build build,
) {
  final zip = readZip(bytes);
  final sums = zip.find('SHA256SUMS');
  if (sums == null) throw StateError('缺少构建校验清单。');
  final expected = <String, String>{};
  for (final line in const LineSplitter().convert(utf8.decode(sums.content))) {
    final match = RegExp(r'^([a-f0-9]{64})  ([^/]+)$').firstMatch(line);
    if (match == null || expected.containsKey(match[2])) {
      throw StateError('构建校验清单格式异常。');
    }
    expected[match[2]!] = match[1]!;
  }
  for (final entry in zip.where((f) => f.isFile && f.name != 'SHA256SUMS')) {
    if (expected.remove(entry.name) != _hash(entry.content)) {
      throw StateError('构建文件摘要不匹配。');
    }
  }
  final inner = zip.where(
    (f) => RegExp(
      r'^FlClash-.+-windows-(amd64|x64)\.zip$',
      caseSensitive: false,
    ).hasMatch(f.name),
  );
  final meta = zip.find('BUILD-INFO.json');
  final readme = zip.find('README-CUSTOM.md');
  if (expected.isNotEmpty ||
      meta == null ||
      readme == null ||
      inner.length != 1) {
    throw StateError('Actions 产物结构已变化，请检查 Windows 打包流程。');
  }
  final info = jsonDecode(utf8.decode(meta.content)) as Json;
  if (info['commit'] != build.commit ||
      info['platform'] != 'windows' ||
      !const {'amd64', 'x64'}.contains(info['arch']) ||
      !RegExp(
        r'^[0-9]+\.[0-9]+\.[0-9]+(?:-[\w.-]+)?\+[0-9]+$',
      ).hasMatch(info['version'] as String)) {
    throw StateError('提交、目标平台或版本号与 Windows x64 构建不匹配。');
  }
  return (info: info, payload: inner.single.content, readme: readme.content);
}

Future<String> prepareHelper(
  Directory home,
  Directory work,
  Directory runtime,
  String tree,
  Query query,
) async {
  final output = File(p.join(runtime.path, helperName));
  final local = File(p.join(home.path, helperName));
  if (tree == helperTree &&
      local.existsSync() &&
      _hash(local.readAsBytesSync()) == helperSha) {
    local.copySync(output.path);
    return helperSha;
  }

  // Never compile the user's working tree or run downloaded executables.
  // Fetch only files in the exact helper tree for this Actions commit.
  stdout.writeln('  根据本次构建的助手源码编译 Windows x64 版本…');
  if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(tree)) throw StateError('助手源码标识无效。');
  final src = Directory(p.join(work.path, 'phantom'))..createSync();
  final listing = await query('git/trees/$tree');
  if (listing['truncated'] != false || listing['sha'] != tree) {
    throw StateError('助手源码清单不完整。');
  }
  for (final blob in (listing['tree'] as List).cast<Json>()) {
    final name = blob['path'] as String;
    final sha = blob['sha'] as String;
    if (blob['type'] != 'blob' ||
        blob['mode'] != '100644' ||
        !RegExp(r'^(?:[a-zA-Z0-9_-]+\.go|go\.mod|go\.sum)$').hasMatch(name) ||
        !RegExp(r'^[a-f0-9]{40}$').hasMatch(sha)) {
      throw StateError('助手工程布局已改变，请检查后再打包。');
    }
    if (name.endsWith('_test.go')) continue;
    final value = await query('git/blobs/$sha');
    final data = base64.decode(
      (value['content'] as String).replaceAll('\n', ''),
    );
    if (sha1.convert([
          ...ascii.encode('blob ${data.length}\x00'),
          ...data,
        ]).toString() !=
        sha) {
      throw StateError('助手源码摘要不匹配。');
    }
    File(p.join(src.path, name)).writeAsBytesSync(data);
  }
  final result = await Process.run(
    p.join(home.path, 'go'),
    [
      'build',
      '-mod=readonly',
      '-buildvcs=false',
      '-trimpath',
      '-ldflags=-H=windowsgui -s -w',
      '-o',
      output.path,
      '.',
    ],
    workingDirectory: src.path,
    includeParentEnvironment: false,
    environment: {
      'HOME': work.path,
      'TMPDIR': work.path,
      'GOCACHE': p.join(work.path, 'cache'),
      'GOENV': 'off',
      'GOWORK': 'off',
      'GOPROXY': 'off',
      'GOTOOLCHAIN': 'local',
      'GOMAXPROCS': '4',
      'CGO_ENABLED': '0',
      'GOOS': 'windows',
      'GOARCH': 'amd64',
    },
  );
  if (result.exitCode != 0) throw StateError('助手编译失败，请检查 Go 工具链与依赖。');
  return _hash(output.readAsBytesSync());
}

Future<void> packageLatest(Directory home, Directory downloads) async {
  stdout.writeln('[1/4] 查询 $repo 的最新 Windows x64 构建…');
  final build = await latestWindows(queryGitHub);
  final short = build.commit.substring(0, 8);
  stdout.writeln('  Actions ${build.run} · $short');
  final receipt = File(p.join(home.path, 'build-${build.id}.json'));
  if (receipt.existsSync()) {
    final saved = jsonDecode(receipt.readAsStringSync()) as Json;
    final name = saved['file'] as String;
    final previous = File(p.join(downloads.path, p.basename(name)));
    if (saved['artifactSha256'] == build.digest &&
        saved['commit'] == build.commit &&
        saved['runtimeSha256'] == runtimeSha &&
        name == p.basename(name) &&
        FileSystemEntity.typeSync(previous.path, followLinks: false) ==
            FileSystemEntityType.file &&
        _hash(previous.readAsBytesSync()) == saved['sha256']) {
      stdout.writeln('同一构建的完整包已存在，SHA-256 复核通过。\n${previous.path}');
      return;
    }
  }
  final work = home.createTempSync('pack-');
  try {
    final resources = File(p.join(home.path, runtimeName)).readAsBytesSync();
    if (_hash(resources) != runtimeSha) {
      throw StateError('本机 Fishport 或 VC++ 固定包摘要异常。');
    }
    final runtime = Directory(p.join(work.path, 'runtime'));
    _extract(readZip(resources), runtime);

    stdout.writeln('[2/4] 下载并核对 Actions 原包和内层文件…');
    final payload = verifyActions(await downloadBuild(build), build);
    final app = Directory(p.join(work.path, 'app'));
    _extract(readZip(payload.payload), app);

    stdout.writeln('[3/4] 匹配 Fishport 助手，装配 Fishport 1.2.52 和 VC++ x64…');
    final services =
        await queryGitHub('contents/services?ref=${build.commit}') as List;
    final tree =
        services.singleWhere(
              (f) => f['name'] == 'phantom' && f['type'] == 'dir',
            )['sha']
            as String;
    final helper = await prepareHelper(home, work, runtime, tree, queryGitHub);
    final metadata = {
      ...payload.info,
      'run': build.run,
      'artifact': build.id,
      'artifactSha256': build.digest,
      'fishport': '1.2.52',
      'runtimeSha256': runtimeSha,
      'helperTree': tree,
      'helperSha256': helper,
    };
    File(
      p.join(app.path, 'BUILD-INFO.json'),
    ).writeAsStringSync(_encoder.convert(metadata));
    File(p.join(app.path, 'README-CUSTOM.md')).writeAsBytesSync(payload.readme);

    stdout.writeln('[4/4] 校验内核、TUN 服务、运行库和 ZIP 内所有文件…');
    final zip = File(p.join(work.path, 'portable.zip'));
    packageWindowsPortable(app.path, runtime.path, _label, zip);
    final digest = _hash(zip.readAsBytesSync());
    final number = (payload.info['version'] as String).split('+').last;
    final base = 'FlClash-Fishport-Windows-x64-$number-$short';
    var filename = '$base.zip';
    for (
      var n = 2;
      FileSystemEntity.typeSync(
            p.join(downloads.path, filename),
            followLinks: false,
          ) !=
          FileSystemEntityType.notFound;
      n++
    ) {
      filename = '$base-$n.zip';
    }
    // Both directories are on this Mac's data volume. A hard link publishes
    // the verified ZIP atomically without replacing an existing user file.
    final target = p.join(downloads.path, filename);
    final linked = Process.runSync('/bin/ln', ['-h', zip.path, target]);
    if (linked.exitCode != 0) throw StateError('无法将校验后的 ZIP 写入下载目录。');
    receipt.writeAsStringSync(
      _encoder.convert({...metadata, 'file': filename, 'sha256': digest}),
    );
    stdout.writeln('完成  ${payload.info['version']}\n$target\nSHA-256  $digest');
  } finally {
    work.deleteSync(recursive: true);
  }
}

Future<void> main() async {
  final home = File(Platform.resolvedExecutable).parent;
  final downloads = Directory(
    p.join(Platform.environment['HOME']!, 'Downloads'),
  );
  final lock = File(
    p.join(home.path, 'pack.lock'),
  ).openSync(mode: FileMode.append);
  try {
    try {
      lock.lockSync();
    } on FileSystemException {
      throw StateError('已有打包任务正在运行，请等待它完成。');
    }
    await packageLatest(home, downloads);
  } catch (error) {
    stderr.writeln('打包未完成。${error is FormatException ? '输入格式不符合预期。' : error}');
    exitCode = 1;
  } finally {
    lock.closeSync();
  }
}
