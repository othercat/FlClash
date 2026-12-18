import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const repo = 'othercat/FlClash';
const workflow = 'custom-desktop.yaml';
typedef Json = Map<String, dynamic>;
typedef Query = Future<dynamic> Function(String path);
typedef Build = ({int run, String commit, int id, int size, String digest});

final _windows = RegExp(
  r'^FlClash-.+-windows-(amd64|x64)$',
  caseSensitive: false,
);

/// Use gh's existing authentication. Never log raw responses or signed URLs.
Future<Uint8List> _request(String path, {String? range}) async {
  final process = await Process.start(
    'gh',
    [
      'api',
      '--hostname',
      'github.com',
      'repos/$repo/$path',
      if (range != null) ...['-H', 'Range: bytes=$range'],
    ],
    environment: const {
      'GH_PROMPT_DISABLED': '1',
      'GH_NO_UPDATE_NOTIFIER': '1',
    },
  );
  final timer = Timer(
    Duration(seconds: range == null ? 40 : 150),
    process.kill,
  );
  final output = BytesBuilder(copy: false);
  final errors = process.stderr.transform(utf8.decoder).join();
  try {
    await process.stdout.forEach(output.add);
    final message = await errors;
    if (await process.exitCode != 0) {
      if (RegExp(
        r'HTTP (401|403)|gh auth login|not logged in',
      ).hasMatch(message)) {
        throw StateError('GitHub 拒绝读取，请检查 gh 的登录状态、Actions 读取权限和请求限额。');
      }
      throw const HttpException('GitHub 请求失败或超时，请检查网络后重试。');
    }
    return output.takeBytes();
  } finally {
    timer.cancel();
  }
}

Future<dynamic> queryGitHub(String path) async =>
    jsonDecode(utf8.decode(await _request(path)));

/// A macOS failure in the same matrix must not hide a successful Windows job.
Future<Build> latestWindows(Query query) async {
  final runs = await query(
    'actions/workflows/$workflow/runs?status=completed&per_page=100',
  );
  for (final run in (runs['workflow_runs'] as List).cast<Json>()) {
    if (run['path'] != '.github/workflows/$workflow' ||
        run['head_repository']?['full_name'] != repo ||
        !const {'push', 'workflow_dispatch'}.contains(run['event']) ||
        !const {'success', 'failure'}.contains(run['conclusion'])) {
      continue;
    }
    final id = run['id'] as int;
    final sha = run['head_sha'] as String;
    if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(sha)) throw StateError('无效的构建提交。');
    final items = await query('actions/runs/$id/artifacts?per_page=100');
    final candidates = (items['artifacts'] as List).cast<Json>().where(
      (a) => a['expired'] == false && _windows.hasMatch(a['name'] as String),
    );
    if (candidates.isEmpty) continue;
    if (run['conclusion'] != 'success') {
      final jobs = await query('actions/runs/$id/jobs?filter=latest');
      if (!(jobs['jobs'] as List).any(
        (job) =>
            job['name'] == 'windows-amd64' &&
            job['conclusion'] == 'success' &&
            job['head_sha'] == sha,
      )) {
        continue;
      }
    }
    if (candidates.length != 1) throw StateError('同一次构建存在多个 Windows x64 产物。');
    final artifact = candidates.single;
    final digest = artifact['digest'] as String? ?? '';
    final size = artifact['size_in_bytes'] as int;
    if (artifact['workflow_run']?['id'] != id ||
        artifact['workflow_run']?['head_sha'] != sha ||
        !RegExp(r'^sha256:[0-9a-f]{64}$').hasMatch(digest) ||
        size <= 0 ||
        size > 512 * 1024 * 1024) {
      throw StateError('构建来源、文件大小或 SHA-256 信息异常，已停止。');
    }
    return (
      run: id,
      commit: sha,
      id: artifact['id'] as int,
      size: size,
      digest: digest.substring(7),
    );
  }
  throw StateError('没有找到未过期的 Windows x64 成功产物。请检查 Custom desktop 构建记录。');
}

typedef FetchRange = Future<Uint8List> Function(int start, int end);

Future<Uint8List> downloadBuild(Build build, {FetchRange? fetch}) async {
  fetch ??= (start, end) =>
      _request('actions/artifacts/${build.id}/zip', range: '$start-$end');
  const chunk = 4 * 1024 * 1024;
  final buffer = Uint8List(build.size);
  var next = 0;
  var received = 0;
  var stopped = false;
  Future<void> download() async {
    while (!stopped && next < build.size) {
      final start = next;
      next += chunk;
      final end = min(next, build.size) - 1;
      for (var attempt = 1; !stopped; attempt++) {
        try {
          final bytes = await fetch!(start, end);
          if (stopped) return;
          // Some intermediaries ignore Range and return the entire archive.
          if (bytes.length == build.size) {
            stopped = true;
            buffer.setAll(0, bytes);
            return;
          }
          if (bytes.length != end - start + 1) {
            throw const HttpException('下载分片不完整。');
          }
          buffer.setAll(start, bytes);
          received += bytes.length;
          stdout.writeln('  下载进度 ${received * 100 ~/ build.size}%');
          break;
        } on HttpException {
          if (attempt >= 3) {
            stopped = true;
            rethrow;
          }
          await Future<void>.delayed(Duration(seconds: attempt));
        } catch (_) {
          stopped = true;
          rethrow;
        }
      }
    }
  }

  await Future.wait(List.generate(4, (_) => download()));
  if (sha256.convert(buffer).toString() != build.digest) {
    throw StateError('下载的 ZIP 与 GitHub SHA-256 不一致，未生成成品。');
  }
  return buffer;
}
