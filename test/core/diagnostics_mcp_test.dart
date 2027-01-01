import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/core/diagnostics_mcp.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final changes = <bool>[];
  late DiagnosticTools tools;
  const entry =
      '[TCP timing] 11:22:33.444Z no_reply #12345678 '
      'target=1234abde route=00000001 exit=00000002 dns=0ms(ok,stale) '
      'pre=1ms match=2ms attempts=1 setup=3ms first_up=0ms total=3000ms';
  setUp(() {
    changes.clear();
    tools = DiagnosticTools(
      status: () => {'core': 'connected'},
      captureChanged: changes.add,
    );
  });
  tearDown(() => tools.dispose());

  test('accepts only private IPv4 endpoints', () {
    for (final ip in [
      '0.0.0.0',
      '127.0.0.1',
      '::',
      '::1',
      '203.0.113.5',
      '172.32.1.2',
    ]) {
      expect(DiagnosticsServer.isPrivateV4(InternetAddress(ip)), isFalse);
    }
    expect(
      DiagnosticsServer.isPrivateV4(InternetAddress('172.17.1.2')),
      isTrue,
    );
  });

  test('negotiation, discovery and no mutation from notifications', () {
    Fields send(String method, [Fields? params]) => tools.dispatch({
      'id': 1,
      'jsonrpc': '2.0',
      'method': method,
      'params': ?params,
    })!;
    expect(
      jsonEncode(send('initialize', {'protocolVersion': '2025-06-18'})),
      contains('2025-06-18'),
    );
    expect((send('tools/list')['result'] as Fields)['tools'], hasLength(4));
    expect(send('invalid')['error'], isNotNull);
    expect(send('tools/call', {'name': 'shell'})['error'], isNotNull);
    expect(
      tools.dispatch({
        'jsonrpc': '2.0',
        'method': 'tools/call',
        'params': {'name': 'flclash_capture_start'},
      }),
      isNull,
    );
    expect(changes, isEmpty);
    expect(
      send('tools/call', {'name': 'flclash_status'}).toString(),
      contains('connected'),
    );
  });

  test('wake markers and fast socket phases use a bounded allowlist', () {
    const marker =
        '[Wake timing] 11:22:33.444Z wake elapsed=101ms route=true up=true '
        'running=true ipv4=true media=active changed=false';
    tools.record(marker);
    tools.call('flclash_capture_start', {});
    tools.record('$marker secret');
    tools.record(marker.replaceFirst('active', 'invalid'));
    expect(tools.call('flclash_status', {})['wakeRecords'], 0);
    for (var i = 0; i < 70; i++) {
      tools.record(marker);
    }
    tools.record(
      '${entry.replaceFirst('[TCP timing]', '[Wake TCP]')} '
      'sockets=1 socket_kind=external socket_result=connected budget_wait=1ms '
      'socket_start=2ms socket=33ms after_connect=4ms socks_handshake=3ms '
      'redial=won redial_start=12ms redial_decision=23ms',
    );
    final sample = tools.call('flclash_timings', {});
    final tcp = (sample['timings'] as List).single as Fields;
    expect(tcp['socket_ms'], 33);
    expect(tcp['budget_wait_ms'], 1);
    expect(tcp['socketKind'], 'external');
    expect(tcp['socks_handshake_ms'], 3);
    expect(tcp['redial'], 'won');
    expect(tcp['redial_start_ms'], 12);
    expect(tcp['redial_decision_ms'], 23);
    expect(parseTcpTiming('$entry redial=secret')!['redial'], isNull);
    expect(sample['wake'], hasLength(64));
    tools.call('flclash_capture_stop', {});
    tools.call('flclash_capture_start', {});
    expect(tools.call('flclash_timings', {})['wake'], isEmpty);
  });

  test('records the extra socket independently of the winning one', () {
    const pick = '$entry redial=original redial_decision=868ms';
    final timing = parseTcpTiming(
      '$pick winner_peer=0000000a fresh_status=canceled fresh_stop=race_end '
      'fresh_peer=0000000b fresh_delay=204us fresh_elapsed=868010us '
      'fresh_budget=999980us redial_decision=868180us secret=hidden',
    )!;
    expect(timing['fresh_status'], 'canceled');
    expect(timing['fresh_stop'], 'race_end');
    expect(timing['fresh_delay_us'], 204);
    expect(timing['fresh_elapsed_us'], 868010);
    expect(timing['fresh_budget_us'], 999980);
    expect(timing['redial_decision_us'], 868180);
    expect(timing['redial_decision_ms'], 868);
    expect(timing['winner_peer'], '0000000a');
    expect(timing['fresh_peer'], '0000000b');
    expect(timing.toString(), isNot(contains('hidden')));
    final bad = parseTcpTiming(
      '$pick fresh_status=unknown fresh_stop=hidden fresh_peer=private',
    )!;
    expect(bad.containsKey('fresh_status'), isFalse);
    expect(bad.containsKey('fresh_peer'), isFalse);
  });

  test('bounded input and no arbitrary commands', () {
    for (final args in [
      <String, dynamic>{'seconds': 0},
      {'seconds': 601},
      {'seconds': true},
      {'seconds': '9'},
      {'extra': 'x'},
    ]) {
      expect(
        () => tools.call('flclash_capture_start', args),
        throwsFormatException,
      );
    }
    expect(changes, isEmpty);
  });

  test('captures only timing fields, caps history and respects stop', () {
    tools.record(entry);
    tools.call('flclash_capture_start', {});
    tools.call('flclash_capture_start', {});
    tools.record('unrelated');
    tools.record('$entry full=private.example');
    final filtered = jsonEncode(tools.call('flclash_timings', {}));
    expect(filtered, isNot(contains('private.example')));
    expect(filtered, isNot(contains('12345678')));
    expect(filtered, contains('stale'));
    for (int i = 0; i < 290; i++) {
      tools.record(entry);
    }
    expect(tools.call('flclash_status', {})['records'], 256);
    tools.call('flclash_capture_stop', {});
    tools.record(entry);
    final rows = tools.call('flclash_timings', {'limit': 2})['timings'] as List;
    expect(rows, hasLength(2));
    expect(rows.last['sequence'], 291);
    expect(changes, [true, false]);
  });

  testWidgets('lease ends automatically and records expire', (tester) async {
    tools.call('flclash_capture_start', {'seconds': 2});
    tools.record(entry);
    await tester.pump(const Duration(seconds: 3));
    expect(tools.capturing, isFalse);
    expect(changes, [true, false]);
    await tester.pump(const Duration(minutes: 11));
    expect(tools.call('flclash_status', {})['records'], 0);
  });
}
