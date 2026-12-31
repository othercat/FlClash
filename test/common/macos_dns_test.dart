import 'dart:io';

import 'package:fl_clash/common/macos_dns.dart';
import 'package:flutter_test/flutter_test.dart';

const order = '''
An asterisk (*) denotes that a network service is disabled.
(1) Wrong prefix
(Hardware Port: USB, Device: en280)
(*) Inactive
(Hardware Port: USB, Device: en28)
(4) iPhone USB 2
(Hardware Port: iPhone USB, Device: en28)
(5) Office Wi-Fi
(Hardware Port: Wi-Fi, Device: en0)
''';

class TestNetwork {
  String device = 'en28';
  final servers = <String, List<String>>{
    'iPhone USB 2': [],
    'Office Wi-Fi': ['1.1.1.1', '2606:4700:4700::1111'],
  };
  final writes = <List<String>>[];
  bool failRead = false;
  bool failWrite = false;
  bool invalidRead = false;

  Future<ProcessResult> run(String cmd, List<String> args) async {
    ProcessResult result(String output, [int status = 0]) =>
        ProcessResult(1, status, output, '');
    if (cmd == '/sbin/route') return result(' interface:    $device\n');
    expect(cmd, '/usr/sbin/networksetup');
    if (args.first == '-listnetworkserviceorder') return result(order);
    final service = args[1];
    expect(servers, contains(service));
    if (args.first == '-getdnsservers') {
      if (failRead) return result('read error', 1);
      if (invalidRead) return result('not a DNS server');
      final values = servers[service]!;
      return result(
        values.isEmpty
            ? "There aren't any DNS Servers set on $service."
            : values.join('\n'),
      );
    }
    expect(args.first, '-setdnsservers');
    if (failWrite) return result('failure', 1);
    writes.add(args.sublist(1));
    servers[service] = args[2] == 'Empty' ? [] : args.sublist(2);
    return result('');
  }
}

void main() {
  late TestNetwork net;
  late MacOSDns dns;
  setUp(() {
    net = TestNetwork();
    dns = MacOSDns(run: net.run);
  });
  test('unreadable previous USB service does not block Wi-Fi DNS', () async {
    var absent = false;
    final client = MacOSDns(run: (cmd, args) async {
      if (absent && args.contains('iPhone USB 2')) {
        return ProcessResult(0, 1, '', 'missing');
      }
      return net.run(cmd, args);
    });
    await client.updateDns(false);
    absent = true;
    net.device = 'en0';
    await client.updateDns(false);
    expect(net.servers['Office Wi-Fi']!.last, '223.5.5.5');
    await client.updateDns(true);
    expect(net.servers['Office Wi-Fi'], ['1.1.1.1', '2606:4700:4700::1111']);
    absent = false;
    await client.updateDns(true);
    expect(net.servers['iPhone USB 2'], isEmpty);
  });
  test(
    'matches complete enabled device and service including spaces',
    () async {
      expect(await dns.defaultServiceName, 'iPhone USB 2');
      expect(MacOSDns.serviceForDevice(order, 'en2'), isNull);
      expect(
        MacOSDns.serviceForDevice(order.replaceAll('\n', '\r\n'), 'en0'),
        'Office Wi-Fi',
      );
      net.device = 'utun5';
      await dns.updateDns(false);
      expect(net.writes, isEmpty);
    },
  );
  test(
    'serializes toggles and restores DHCP on the original interface',
    () async {
      await Future.wait([
        dns.updateDns(false),
        dns.updateDns(false),
        dns.updateDns(true),
      ]);
      expect(net.writes, [
        ['iPhone USB 2', '223.5.5.5'],
        ['iPhone USB 2', 'Empty'],
      ]);
      await dns.updateDns(false);
      net.device = 'en0';
      await dns.updateDns(true);
      expect(net.writes.last, ['iPhone USB 2', 'Empty']);
      expect(net.servers['Office Wi-Fi'], hasLength(2));
    },
  );
  test(
    'switches services without corrupting manual DNS or its order',
    () async {
      await dns.updateDns(false);
      net.device = 'en0';
      await dns.updateDns(false);
      expect(net.servers['iPhone USB 2'], isEmpty);
      expect(net.servers['Office Wi-Fi'], [
        '1.1.1.1',
        '2606:4700:4700::1111',
        '223.5.5.5',
      ]);
      await dns.updateDns(true);
      expect(net.servers['Office Wi-Fi'], ['1.1.1.1', '2606:4700:4700::1111']);
    },
  );
  test(
    'preserves DNS changes by a different client and existing resolver',
    () async {
      await dns.updateDns(false);
      net.servers['iPhone USB 2'] = ['114.114.114.114', '223.5.5.5'];
      await dns.updateDns(true);
      await dns.updateDns(false);
      await dns.updateDns(true);
      expect(net.writes, hasLength(1));
    },
  );
  test(
    'skips unreadable data and retries failed restore only after a successful write',
    () async {
      net.failRead = true;
      await dns.updateDns(false);
      net.failRead = false;
      net.invalidRead = true;
      await dns.updateDns(false);
      net.invalidRead = false;
      net.failWrite = true;
      await dns.updateDns(false);
      net.failWrite = false;
      await dns.updateDns(true);
      expect(net.writes, isEmpty);
      await dns.updateDns(false);
      net.failWrite = true;
      await dns.updateDns(true);
      net.failWrite = false;
      await dns.updateDns(true);
      expect(net.writes.last, ['iPhone USB 2', 'Empty']);
    },
  );

  test(
    'restore retains the snapshot when a successful write has no effect',
    () async {
      var ignore = false;
      final client = MacOSDns(
        run: (cmd, args) async {
          if (ignore && args.first == '-setdnsservers') {
            return ProcessResult(1, 0, '', '');
          }
          return net.run(cmd, args);
        },
      );
      await client.updateDns(false);
      ignore = true;
      expect(await client.restoreDns(), isFalse);
      ignore = false;
      expect(await client.restoreDns(), isTrue);
      expect(net.servers['iPhone USB 2'], isEmpty);
    },
  );
}
