import 'dart:io';
import 'package:proxy/macos_transaction.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Map<String, String> servers;
  late List<String> bypass;
  late String failure;
  late MacProxyTransaction tx;
  setUp(() {
    servers = {
      for (final type in ['webproxy', 'securewebproxy', 'socksfirewallproxy'])
        type: 'off old 8118',
    };
    bypass = ['original'];
    failure = '';
    tx = MacProxyTransaction((cmd, args) async {
      final op = args[0];
      if (op == failure) return ProcessResult(0, 1, '', '');
      final field = op.substring(4).replaceFirst(RegExp(r'state$'), '');
      var text = '';
      if (field == 'proxybypassdomains') {
        if (op.startsWith('-get')) {
          text = bypass.join('\n');
        } else {
          bypass = args.sublist(2);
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
}
