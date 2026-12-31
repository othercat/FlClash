import 'dart:io';
import 'package:proxy/macos_transaction.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Map<String, String> servers;
  late List<String> bypass;
  late String failure;
  var ignored = '';
  var disconnectAfterWrite = false;
  late MacProxyTransaction tx;
  setUp(() {
    servers = {
      for (final type in ['webproxy', 'securewebproxy', 'socksfirewallproxy'])
        type: 'off old 8118',
    };
    bypass = ['original'];
    failure = '';
    ignored = '';
    disconnectAfterWrite = false;
    tx = MacProxyTransaction((cmd, args) async {
      final op = args[0];
      if (op == ignored) return ProcessResult(0, 0, '', '');
      if (op == failure) return ProcessResult(0, 1, '', '');
      final field = op.substring(4).replaceFirst(RegExp(r'state$'), '');
      var text = '';
      if (field == 'proxybypassdomains') {
        if (op.startsWith('-get')) {
          text = bypass.join('\n');
        } else {
          bypass = args[2] == 'Empty' ? [] : args.sublist(2);
        }
      } else {
        final values = servers[field]!.split(' ');
        if (op.startsWith('-get')) {
          text =
              'Enabled: ${values.first == 'on' ? 'Yes' : 'No'}\nServer: ${values[1]}\nPort: ${values[2]}\nAuthenticated Proxy Enabled: 0';
        } else if (op.endsWith('state')) {
          servers[field] = '${args[2]} ${values[1]} ${values[2]}';
        } else {
          servers[field] = 'on ${args[2]} ${args[3]}';
          if (disconnectAfterWrite && field == 'webproxy') {
            failure = '-getwebproxy';
          }
        }
      }
      return ProcessResult(1, 0, text, '');
    });
  });
  test('recreated USB after failed stop gets fresh settings', () async {
    final initial = Map.of(servers);
    expect(await tx.start(['USB'], '127.0.0.1', 7890, ['local']), isTrue);
    failure = '-getwebproxy';
    expect(await tx.stop(), isFalse);
    failure = '';
    servers = Map.of(initial);
    expect(await tx.start(['USB'], '127.0.0.1', 7890, ['local']), isTrue);
    expect(servers['webproxy'], 'on 127.0.0.1 7890');
    expect(await tx.stop(), isTrue);
    expect(servers, initial);
  });
  test('midway failure restores previous endpoints and state', () async {
    servers['webproxy'] = 'on existing 1234';
    final old = Map.of(servers);
    failure = '-setsocksfirewallproxy';
    expect(await tx.start(['USB'], '127.0.0.1', 7890, []), isFalse);
    expect(servers, old);
  });
  test('stopping preserves user edits and restores owned exceptions', () async {
    expect(await tx.start(['USB'], '127.0.0.1', 7890, ['local']), isTrue);
    servers['securewebproxy'] = 'on user 1234';
    expect(await tx.stop(), isTrue);
    expect(servers['securewebproxy'], 'on user 1234');
    expect(servers['webproxy'], 'off old 8118');
    expect(bypass, ['original']);
  });
  test('retry respects user changes after failed restore', () async {
    expect(await tx.start(['USB'], '127.0.0.1', 7890, ['local']), isTrue);
    failure = '-getwebproxy';
    expect(await tx.stop(), isFalse);
    failure = '';
    servers['webproxy'] = 'on user 1234';
    expect(await tx.start(['USB'], '127.0.0.1', 7890, ['local']), isFalse);
    expect(servers['webproxy'], 'on user 1234');
    expect(await tx.stop(), isTrue);
    expect(servers['webproxy'], 'on user 1234');
  });

  test('disabled empty endpoints are disabled again after stop', () async {
    servers.updateAll((_, _) => 'off  0');
    bypass = [];
    expect(await tx.start(['Wi-Fi'], '127.0.0.1', 7890, ['local']), isTrue);
    ignored = '-setwebproxystate';
    expect(await tx.stop(), isFalse);
    ignored = '';
    expect(await tx.stop(), isTrue);
    expect(servers.values, everyElement(startsWith('off ')));
    expect(bypass, isEmpty);
  });

  test(
    'a successful exit code cannot discard the original proxy or bypass',
    () async {
      servers['webproxy'] = 'on previous 8080';
      servers['socksfirewallproxy'] = 'on socks 1080';
      final original = Map.of(servers);
      await tx.start(['Wi-Fi'], '127.0.0.1', 7890, ['local']);
      ignored = '-setwebproxy';
      expect(await tx.stop(), isFalse);
      ignored = '';
      expect(await tx.stop(), isTrue);
      expect(servers, original);
      expect(bypass, ['original']);
      await tx.start(['Wi-Fi'], '127.0.0.1', 7890, ['local']);
      ignored = '-setproxybypassdomains';
      expect(await tx.stop(), isFalse);
      ignored = '';
      expect(await tx.stop(), isTrue);
      expect(bypass, ['original']);
    },
  );

  test(
    'immediate stop waits for pending apply and preserves mixed settings',
    () async {
      servers['webproxy'] = 'on other 2020';
      final initial = Map.of(servers);
      final start = tx.start(['Wi-Fi'], '127.0.0.1', 7890, ['local']);
      final stop = tx.stop();
      expect(await start, isTrue);
      expect(await stop, isTrue);
      expect(servers, initial);
      expect(bypass, ['original']);
    },
  );

  test(
    'interrupted verification cannot leave the old disabled proxy on',
    () async {
      final old = Map.of(servers);
      await tx.start(['USB'], '127.0.0.1', 7890, ['local']);
      disconnectAfterWrite = true;
      expect(await tx.stop(), isFalse);
      expect(servers['webproxy'], 'on old 8118');
      failure = '';
      expect(await tx.stop(), isTrue);
      expect(servers, old);
    },
  );
}
