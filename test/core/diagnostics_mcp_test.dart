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
