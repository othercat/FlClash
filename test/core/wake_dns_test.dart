import 'dart:convert';

import 'package:fl_clash/core/diagnostics_mcp.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const msg =
      '[Wake DNS] 23:59:55.001Z wake 7 apple a tun_udp sent raw stale none 202 -1200 0 0 1 30 false 0';
  test('Strict DNS timing schema, negative answers and redaction', () {
    final parsed = parseWakeDns(msg)!;
    expect(parsed['remainingMs'], -1200);
    expect(parsed['addresses'], 0);
    expect(parsed['aliases'], 1);
    final refresh = parseWakeDns(msg.replaceFirst('sent', 'refresh_shared'));
    expect(refresh?['step'], 'refresh_shared');
    expect(refresh?['id'], parsed['id']);
    for (final s in [
      '$msg extra',
      msg.replaceFirst('apple', 'private.example'),
      msg.replaceFirst('stale', 'invalid'),
      msg.replaceFirst(' 202 ', ' -20 '),
    ]) {
      expect(parseWakeDns(s), isNull);
    }
  });
  test('DarkWake distinguishes merged datagrams from actual writes', () {
    for (final step in [
      'dark_track',
      'dark_join',
      'dark_merged',
      'dark_wait',
      'dark_done',
      'dark_budget',
      'dark_stop',
    ]) {
      final row = msg
          .replaceFirst('sent', step)
          .replaceFirst('wake 7', 'sleep 7');
      expect(parseWakeDns(row)?['step'], step);
      expect(parseWakeDns('$row secret'), isNull);
    }
    expect(parseWakeDns(msg.replaceFirst('sent', 'dark_other')), isNull);
  });
  test('Alias completion survives internal traffic and has a wall clock', () {
    final t = DiagnosticTools(status: () => {}, captureChanged: (_) {});
    addTearDown(t.dispose);
    t.call('flclash_capture_start', {});
    const end = '00:00:00.123456Z';
    for (var i = 0; i < 360; i++) {
      if (i == 96) {
        t.record(
          '${msg.replaceFirst('apple', 'apple_alias').replaceFirst('sent', 'retry_done')} $end',
        );
      }
      t.record(
        msg
            .replaceFirst('tun_udp', 'internal')
            .replaceFirst('sent', 'resolved'),
      );
    }
    final rows = t.call('flclash_timings', {})['dns'] as List;
    final row = rows.singleWhere((e) => e['step'] == 'retry_done');
    expect(row['endUtc'], end);
    expect(row['id'], 7);
    expect(parseWakeDns('$msg $end extra'), isNull);
  });
  test('curl mDNS joins use request number only in memory', () {
    final parser = MacDnsAnswers(DateTime.utc(2026, 12, 31, 15, 19, 35, 220));
    void row(String time, String message) => parser.consume(
      jsonEncode({
        'timestamp': '2026-12-31 23:19:35.$time+0800',
        'eventMessage': message,
      }),
    );
    row(
      '222000',
      '[R33] DNSServiceQueryRecord START -- qname: hidden.example, qtype: A, client pid: 83452 (curl)',
    );
    row(
      '222004',
      '[R77] DNSServiceQueryRecord START -- qtype: A, client pid: 6 (other)',
    );
    row(
      '222007',
      '[R78] DNSServiceQueryRecord START -- qtype: AAAA, client pid: 6 (curl)',
    );
    row(
      '222013',
      '[R33->Q999] DNSServiceQueryRecord RESULT -- expired: no, type: CNAME, rdata: private',
    );
    row(
      '222421',
      '[R33->Q999] DNSServiceQueryRecord RESULT -- expired: no, type: A, rdata: <none>',
    );
    row(
      '222552',
      '[R77->Q9] DNSServiceQueryRecord RESULT -- type: A, rdata: <private>',
    );
    expect(parser.rows.single, {
      'offsetUs': 2000,
      'addresses': 0,
      'empty': 1,
      'aliases': 1,
      'expired': false,
      'delayUs': 421,
    });
    row(
      '224000',
      '[R89] DNSServiceQueryRecord START -- qtype: A, client pid: 7 (curl)',
    );
    row(
      '224032',
      '[R89->Q78] DNSServiceQueryRecord RESULT -- expired: yes, type: A, rdata: <private>',
    );
    expect(parser.rows.last['addresses'], 1);
    expect(parser.rows.last['expired'], isTrue);
    expect(
      jsonEncode(parser.rows),
      isNot(matches('hidden|private|83452|Q999')),
    );
  });
  test(
    'Resolver evidence reports changes without retaining raw addresses in output',
    () {
      final state = MacResolverState();
      const example =
          'resolver #1\n nameserver[0] : 192.0.2.1\n flags : Request A records\n reach : 0x00000002 (Reachable)\nresolver #2\n nameserver[0] : 192.0.2.2';
      expect(state.parse(example)['changed'], false);
      final next = state.parse(example.replaceFirst('192.0.2.1', '127.0.0.1'));
      expect(next['changed'], true);
      expect(next['loopback'], true);
      expect(next['primary'], 1);
      expect(next['reachable'], true);
      expect(jsonEncode(next), isNot(contains('127.0')));
      expect(state.parse('')['primary'], 0);
    },
  );
  test('Capture, bounded queues, stdio limit, expiry, and new capture', () {
    final tools = DiagnosticTools(status: () => {}, captureChanged: (_) {});
    addTearDown(tools.dispose);
    tools.record(msg);
    expect(tools.call('flclash_status', {})['dnsRecords'], 0);
    tools.call('flclash_capture_start', {});
    for (var i = 0; i < 230; i++) {
      tools.record(msg.replaceFirst('wake 7', 'wake $i'));
      tools.record(
        '[Wake TCP] 00:00:00.000Z reply attempts=1 total=3000ms pre=1ms dns=2ms(ok,hit) match=1ms dial=100ms incl_dns=1ms retry_wait=0ms peek=2ms early=1ms setup=12ms first_up=12ms first_down=12ms reply_wait=0ms budget_wait=0ms socket_start=3ms socket=100ms after_connect=4ms redial=won redial_start=1ms redial_decision=10ms',
      );
    }
    final reply = tools.dispatch({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {
        'name': 'flclash_timings',
        'arguments': {'limit': 128},
      },
    })!;
    expect(utf8.encode(jsonEncode(reply)).length, lessThan(262144));
    expect(reply['result'], isNotNull);
    tools.call('flclash_capture_stop', {});
    final items = tools.call('flclash_timings', {});
    expect(items['dnsEvicted'], 38);
    expect((items['dns'] as List).first['id'], 0);
    expect((items['dns'] as List).last['id'], 229);
    tools.call('flclash_capture_start', {});
    expect(tools.call('flclash_timings', {})['dns'], isEmpty);
  });
  test('Core node references stay bounded and preserve chain order', () {
    final m = parseWakeDns('$msg 00:00:02.000123Z node=1 at=9999/3/5/4')!;
    expect(m['nodeRef'], 1);
    expect(m['captureUs'], 9999);
    expect(m['chainRefs'], [3, 5, 4]);
    for (final s in [
      '35 at=9',
      '1 at=4/35',
      '1 at=5/secret',
      '1 at=6/2/2/2/2/2/2/2/2/2',
    ]) {
      expect(parseWakeDns('$msg node=$s'), isNull);
    }
  });

  test('Join a DarkWake error, repeated empty A, then the same owner requery', () {
    final wake = DateTime.utc(2027);
    final p = MacDnsAnswers(wake, lookbackMs: 180000);
    void add(int ms, String s) => p.consume(
      jsonEncode({
        'timestamp': wake.add(Duration(milliseconds: ms)).toIso8601String(),
        'eventMessage': s,
      }),
    );
    const ref = '<AA:AlIaS1>';
    const root = '<AA:rOoT32>';
    const other = '<AA:Other2>';
    const send =
        '[Q555] Sent 32-byte query #1 to hidden over UDP -- id: 0xaaaa, flags: 0 (Q/Query, NoError), counts: 1/0/0/0, $ref IN A';
    const received =
        '[Q555] Received 32-byte response from hidden -- id: 0xaaaa, flags: 0 (R/Query, ServFail), counts: 1/0/0/0, $ref IN A';
    add(-190000, send);
    add(-41000, send);
    add(-40000, send.replaceFirst('#1', '#2'));
    add(-39000, send.replaceFirst(ref, other));
    add(-36000, received);
    add(
      -35999,
      '[R888->Q555] getaddrinfo result -- name: $ref, type: A, rdata: <none>, reason: server error',
    );
    add(
      -35998,
      '[R888->Q555] mDNSCoreReceiveNoUnicastAnswers: Renewing negative TTL from 60 to 120',
    );
    add(
      -35000,
      '[R889->Q555] mDNSCoreReceiveNoUnicastAnswers: Renewing negative TTL from 2 to 4',
    );
    add(-20000, send.replaceFirst('IN A', 'IN AAAA'));
    add(-18000, send.replaceFirst(ref, '<private>'));
    add(-14000, send.replaceFirst(ref, 'hidden.example'));
    for (final i in [0, 1, 37]) {
      add(
        i * 1000,
        '[R$i] DNSServiceQueryRecord START -- qtype: A, client pid: 4567 (curl), name hash: $root',
      );
      add(
        i * 1000,
        '[R$i->Q88] DNSServiceQueryRecord result -- name hash: $root, type: CNAME, rdata: <private>',
      );
      if (i == 37) {
        add(37001, send.replaceFirst('555', '556'));
        add(
          37002,
          received
              .replaceFirst('555', '556')
              .replaceFirst('ServFail', 'NoError'),
        );
      }
      add(
        i * 1000 + 3,
        '[R$i->Q88] DNSServiceQueryRecord result -- name hash: $ref, type: A, rdata: ${i == 37 ? '<private>' : '<none>'}',
      );
    }
    final h = p.history();
    expect(h.map((v) => v['step']), [
      'send',
      'send',
      'receive',
      'negative',
      'renew',
      'send',
      'receive',
    ]);
    expect(h[1]['attempt'], 2);
    expect(h[2]['rcode'], 'servfail');
    expect(h[3]['reason'], 'server_error');
    expect(h[4]['newTtl'], 120);
    expect(h[4]['byQuestion'], true);
    expect(h.last['rcode'], 'noerror');
    expect(h.first['questionRef'], isNot(h.last['questionRef']));
    expect(h.every((v) => v['nameRef'] == p.rows.first['answerRef']), isTrue);
    expect(p.rows.map((v) => v['empty']), [1, 1, 0]);
    expect(p.rows.last['aliasRefs'], [p.rows.last['rootRef']]);
    expect(
      jsonEncode([p.rows, h]),
      isNot(matches('555|888|4567|AlIaS|private|hidden|0xaaaa|Other2|rOoT')),
    );
  });

  test('No cross attribution for a reused question or a hidden name', () {
    final wake = DateTime.utc(2027);
    final p = MacDnsAnswers(wake);
    for (final message in [
      '[Q51] Sent 1-byte query #1 to private -- flags: 0, <ZZ:Root01> IN A',
      '[Q51] Sent 1-byte query #1 to private -- flags: 0, <ZZ:Other1> IN A',
      '[Q51] GenerateNegativeResponse: for question',
      '[R1] DNSServiceQueryRecord START -- qtype: A, (curl), name hash: <ZZ:Root01>',
      '[R1->Q51] DNSServiceQueryRecord result -- name hash: <private>, type: A, rdata: <none>',
      '[R2] DNSServiceQueryRecord START -- qtype: A, (other), name hash: <ZZ:Other1>',
    ]) {
      p.consume(
        jsonEncode({
          'eventMessage': message,
          'timestamp': wake.toIso8601String(),
        }),
      );
    }
    expect(p.history().single['step'], 'send');
    expect(p.rows.single['answerRef'], isNull);
    expect(p.unlinked, 1);
  });
  test('Bounded history and direct question-only suppression', () {
    final wake = DateTime.utc(2027);
    final p = MacDnsAnswers(wake);
    void record(String s) => p.consume(
      jsonEncode({'timestamp': wake.toIso8601String(), 'eventMessage': s}),
    );
    record(
      '[R1] DNSServiceQueryRecord START -- qtype: A, (curl), name hash: <ZZ:Root01>',
    );
    record('[Q9] DetermineUnicastQuerySuppression: Query suppressed for name');
    record(
      '[R1->Q9] DNSServiceQueryRecord result -- name hash: <ZZ:Root01>, type: A, rdata: <none>',
    );
    for (var i = 0; i < 150; i++) {
      record(
        '[Q10] Sent 20-byte query #1 to private -- flags: 0, <ZZ:Root01> IN A',
      );
    }
    final history = p.history();
    expect(history.first['step'], 'suppressed');
    expect(history.first['byQuestion'], true);
    expect(history.length, 144);
    expect(p.historyOmitted, 7);
  });
}
