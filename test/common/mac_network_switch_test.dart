import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxy/macos_transaction.dart';

void main() {
  for (final missing in ['iPhone USB USB 2', 'Wi-Fi']) {
    test('unavailable $missing cannot block the other service', () async {
      final active = missing == 'Wi-Fi' ? 'iPhone USB USB 2' : 'Wi-Fi';
      final state = <(String, String), bool>{};
      final bypass = <String, List<String>>{};
      var offline = false;
      Future<ProcessResult> run(String cmd, List<String> args) async {
        final op = args.first;
        final service = args[1];
        if (offline && service == missing) {
          return ProcessResult(0, 1, '', 'unavailable');
        }
        final key = (
          service,
          op.substring(4).replaceFirst(RegExp('state\$'), ''),
        );
        var text = '';
        if (key.$2 == 'proxybypassdomains') {
          if (op.startsWith('-get')) {
            text = (bypass[service] ?? []).join('\n');
          } else {
            bypass[service] = args[2] == 'Empty' ? [] : args.sublist(2);
          }
        } else if (op.startsWith('-get')) {
          text =
              'Enabled: ${state[key] == true ? "Yes" : "No"}\nServer: 127.0.0.1\nPort: 7890\nAuthenticated Proxy Enabled: 0';
        } else {
          state[key] = !op.endsWith('state') || args[2] == 'on';
        }
        return ProcessResult(0, 0, text, '');
      }

      final tx = MacProxyTransaction(run);
      expect(await tx.start([missing], '127.0.0.1', 7890, ['local']), isTrue);
      offline = true;
      expect(await tx.stop(), isFalse);
      // A restarted client has no in-memory state. Do not let the last
      // unavailable service roll back a successful first service either.
      final next = MacProxyTransaction(run);
      await next.start([active, missing], '127.0.0.1', 7890, ['local']);
      expect(state[(active, 'webproxy')], isTrue);
      await next.stop();
      expect(state[(active, 'webproxy')], isFalse);
      await tx.start([missing, active], '127.0.0.1', 7890, ['local']);
      expect(state[(active, 'webproxy')], isTrue);
      expect(bypass[active], ['local']);
      expect(await tx.stop(), isFalse);
      expect(state[(active, 'webproxy')], isFalse);
      offline = false;
      expect(await tx.stop(), isTrue);
      expect(state[(missing, 'webproxy')], isFalse);
    });
  }
}
