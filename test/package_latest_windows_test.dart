import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../tool/package_latest_windows.dart' as pack;
import '../tool/windows_actions.dart';

final commit = 'b' * 40;
final artifact = (
  run: 12,
  commit: commit,
  id: 30,
  size: 5,
  digest: sha256.convert(utf8.encode('hello')).toString(),
);

Json run(int id, {String result = 'success', String source = repo}) => {
  'id': id,
  'head_sha': commit,
  'conclusion': result,
  'event': 'push',
  'path': '.github/workflows/$workflow',
  'head_repository': {'full_name': source},
};

Json item(int id, {bool expired = false, String target = 'windows-amd64'}) => {
  'id': artifact.id,
  'expired': expired,
  'name': 'FlClash-0.8.94-othercat-yaml4-$target',
  'workflow_run': {'id': id, 'head_sha': commit},
  'digest': 'sha256:${artifact.digest}',
  'size_in_bytes': artifact.size,
};

Uint8List zip(Map<String, String> members) {
  final archive = Archive();
  members.forEach(
    (path, value) => archive.add(ArchiveFile.string(path, value)),
  );
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  test('selects unexpired custom Windows x64 even if Mac failed', () async {
    final result = await latestWindows((path) async {
      if (path.startsWith('actions/workflows/')) {
        return {
          'workflow_runs': [
            run(14, source: 'untrusted/fork'),
            run(13),
            run(12, result: 'failure'),
          ],
        };
      }
      if (path.startsWith('actions/runs/13/')) {
        return {
          'artifacts': [
            item(13, expired: true),
            item(13, target: 'windows-arm64'),
          ],
        };
      }
      if (path.startsWith('actions/runs/12/artifacts')) {
        return {
          'artifacts': [item(12, target: 'macos-arm64'), item(12)],
        };
      }
      if (path.startsWith('actions/runs/12/jobs')) {
        return {
          'jobs': [
            {
              'name': 'windows-amd64',
              'head_sha': commit,
              'conclusion': 'success',
            },
          ],
        };
      }
      fail('Unexpected query $path');
    });
    expect(result, artifact);
  });

  test(
    'refuses a mismatched artifact rather than choosing an older run',
    () async {
      await expectLater(
        latestWindows(
          (path) async => path.startsWith('actions/workflows/')
              ? {
                  'workflow_runs': [run(12), run(11)],
                }
              : {
                  'artifacts': [item(11)],
                },
        ),
        throwsStateError,
      );
    },
  );

  test('checks GitHub digest after downloading', () async {
    await expectLater(
      downloadBuild(
        artifact,
        fetch: (_, _) async => Uint8List.fromList(utf8.encode('other')),
      ),
      throwsStateError,
    );
  });

  test('reassembles ranges even when returned out of order', () async {
    final bytes = Uint8List(4 * 1024 * 1024 + 3)..last = 132;
    final result = await downloadBuild(
      (
        run: 1,
        commit: commit,
        id: 2,
        size: bytes.length,
        digest: sha256.convert(bytes).toString(),
      ),
      fetch: (start, end) async {
        if (start == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        return bytes.sublist(start, end + 1);
      },
    );
    expect(result.last, 132);
  });

  test('rejects traversal and case collisions before unpacking', () {
    for (final path in ['../bad', '/bad', r'data\bad', 'X:/bad', 'ok.exe']) {
      expect(
        () => pack.readZip(zip({'OK.exe': 'ok', path: 'bad'})),
        throwsStateError,
      );
    }
  });

  test('validates both inner hashes and embedded source identity', () {
    const inner = 'FlClash-example-windows-amd64.zip';
    final members = {
      'BUILD-INFO.json': jsonEncode({
        'version': '0.8.94+123',
        'platform': 'windows',
        'arch': 'amd64',
        'commit': commit,
      }),
      'README-CUSTOM.md': 'example',
      inner: 'binary',
    };
    String sums() => members.entries
        .map((e) => '${sha256.convert(utf8.encode(e.value))}  ${e.key}\r\n')
        .join();
    final expected = sums();
    final input = zip({...members, 'SHA256SUMS': expected});
    expect(pack.verifyActions(input, artifact).info['version'], '0.8.94+123');
    expect(
      () => pack.verifyActions(
        zip({...members, inner: 'changed', 'SHA256SUMS': expected}),
        artifact,
      ),
      throwsStateError,
    );
    members['BUILD-INFO.json'] = members['BUILD-INFO.json']!.replaceFirst(
      commit,
      'c' * 40,
    );
    expect(
      () =>
          pack.verifyActions(zip({...members, 'SHA256SUMS': sums()}), artifact),
      throwsStateError,
    );
  });
}
