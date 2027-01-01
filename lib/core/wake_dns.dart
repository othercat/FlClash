part of 'diagnostics_mcp.dart';

/// Strict wire grammar. Never export payload fragments or DNS names.
final _dnsLine = RegExp(
  r'^\[Wake DNS\] (\d{2}:\d{2}:\d{2}\.\d{3}Z) (armed|sleep|wake) (\d{1,10}) '
  r'(apple|google|apple_alias|google_alias) (a|aaaa|https) '
  r'(tun_udp|tun_tcp|listener|relay|internal) '
  r'(in|resolved|upstream|shared|refresh_shared|dark_track|dark_join|dark_merged|dark_wait|dark_done|dark_budget|dark_stop|retry_wait|retry|retry_join|retry_done|retry_budget|retry_skip|retry_limit|sent|packed|pack_failed|write_failed) '
  r'(none|raw|host|fakeip|local) (none|miss|hit|stale) '
  r'(none|canceled|timeout|no_address|network|closed|servfail|refused|other) (\d{1,12}) (-?\d{1,14}) '
  r'(-?\d{1,5}) (\d{1,5}) (\d{1,5}) (\d{1,10}) (true|false) (\d{1,10})(?: (\d{2}:\d{2}:\d{2}\.\d{6}Z))?'
  r'(?: node=([1-9]|[12]\d|3[0-4]) at=(\d{1,12})((?:/(?:[1-9]|[12]\d|3[0-4])){0,8}))?$',
);

Fields? parseWakeDns(String payload) {
  final m = _dnsLine.firstMatch(payload);
  if (m == null) return null;
  int number(int i) => int.parse(m[i]!);
  return {
    'utc': m[1],
    'phase': m[2],
    'id': number(3),
    'target': m[4],
    'type': m[5],
    'path': m[6],
    'step': m[7],
    'source': m[8],
    'cache': m[9],
    'error': m[10],
    'us': number(11),
    'remainingMs': number(12),
    'rcode': number(13),
    'addresses': number(14),
    'aliases': number(15),
    'ttl': number(16),
    'truncated': m[17] == 'true',
    'drops': number(18),
    if (m[19] != null) 'endUtc': m[19],
    if (m[20] != null) 'nodeRef': number(20),
    if (m[21] != null) 'captureUs': number(21),
    if (m[22] != null && m[22]!.isNotEmpty)
      'chainRefs': m[22]!.substring(1).split('/').map(int.parse).toList(),
  };
}

/// Only opaque, local name tokens observed on curl A questions or their
/// results can authorize a history row. Never return a system identifier.
/// The two streams have separate reference spaces (OS name vs core node).
class MacDnsAnswers {
  MacDnsAnswers(this.wake, {this.lookbackMs = 0});
  final DateTime wake;
  final int lookbackMs;
  final _pending = <String, Fields>{};
  final _refs = <String, int>{};
  final _history = <({String? token, String q, Fields row})>[];
  int omitted = 0;
  int unlinked = 0;
  int historyOmitted = 0;

  static final _event = RegExp(
    r'^\[R(\d+)(?:->Q(\d+))?\] DNSServiceQueryRecord (START|RESULT) ',
    caseSensitive: false,
  );
  // The daemon uses the same ephemeral token for the owner of a result,
  // the wire question, and the getaddrinfo result. A generic <private>
  // placeholder, a clear name, or an unfamiliar encoding cannot be joined.
  static const _opaque = r'<[A-Za-z0-9]{2}:[A-Za-z0-9+/=_-]{6}>';
  static final _owner = RegExp('name hash: ($_opaque)(?:,|\$)');
  static final _addressName = RegExp('name: ($_opaque)(?:,| )');
  static final _question = RegExp(r'^\[(?:R\d+->)?Q(\d+)\] ');
  static final _wireName = RegExp(', ($_opaque) IN A\\b');
  static final _send = RegExp(r' query #(\d{1,4}) to ');
  static final _rcode = RegExp(
    r'\b(NOERROR|SERVFAIL|NXDOMAIN|REFUSED|FORMERR)\b',
    caseSensitive: false,
  );
  static final _renew = RegExp(
    r'Renewing negative TTL from (\d{1,10}) to (\d{1,10})\b',
  );

  int? _ref(String? token) {
    if (token == null) return null;
    if (!_refs.containsKey(token) && _refs.length >= 32) {
      omitted++;
      return null;
    }
    return _refs.putIfAbsent(token, () => _refs.length + 1);
  }

  void consume(String line) {
    final row = jsonDecode(line);
    if (row is! Map) return;
    final message = row['eventMessage'];
    final stamp = row['timestamp'];
    if (message is! String || stamp is! String) return;
    final t = DateTime.tryParse(stamp);
    if (t == null) return;
    final us = t.difference(wake).inMicroseconds;
    if (us < -lookbackMs * 1000 - 10000 || us > 55000000) return;
    final match = _event.firstMatch(message);
    if (match == null) {
      _consumeHistory(message, us);
      return;
    }
    if (us < -10000) return;
    final key = match[1]!;
    if (match[3]!.toUpperCase() == 'START') {
      if (!message.contains('qtype: A,') || !message.contains('(curl)')) return;
      if (_pending.length >= 96) {
        omitted++;
        return;
      }
      final root = _ref(_owner.firstMatch(message)?[1]);
      if (root == null) unlinked++;
      _pending[key] = <String, Object?>{
        'offsetUs': us,
        'addresses': 0,
        'empty': 0,
        'aliases': 0,
        'expired': false,
        'rootRef': ?root,
      };
      return;
    }
    final item = _pending[key];
    if (item == null) return;
    void add(String k) => item[k] = (item[k] as int) + 1;
    if (message.contains('type: CNAME,')) {
      add('aliases');
      final owner = _ref(_owner.firstMatch(message)?[1]);
      if (owner != null) {
        final aliases = (item['aliasRefs'] ??= <int>[]) as List<int>;
        if (aliases.length < 8) {
          aliases.add(owner);
        } else {
          omitted++;
        }
      }
    }
    if (!message.contains('type: A,') || !message.contains('rdata:')) return;
    final token = _owner.firstMatch(message)?[1];
    final answer = _ref(token);
    final question = match[2];
    if (token != null && question != null && _history.length < 2048) {
      _history.add((token: token, q: question, row: {'offsetUs': us}));
    }
    if (answer != null) {
      if (item.containsKey('answerRef') && item['answerRef'] != answer) {
        item['multipleOwners'] = true;
      }
      item['answerRef'] ??= answer;
    } else {
      unlinked++;
    }
    if (message.contains('rdata: <none>')) {
      add('empty');
    } else {
      add('addresses');
    }
    if (message.contains('expired: yes')) item['expired'] = true;
    item['delayUs'] ??= us - (item['offsetUs'] as int);
  }

  void _consumeHistory(String m, int us) {
    final q = _question.firstMatch(m)?[1];
    if (q == null) return;
    final row = <String, Object?>{'offsetUs': us};
    String? token;
    if (m.contains(' getaddrinfo result ') &&
        m.contains('type: A,') &&
        m.contains('rdata: <none>')) {
      token = _addressName.firstMatch(m)?[1];
      if (token == null) return;
      row['step'] = 'negative';
      row['reason'] = m.contains('reason: server error')
          ? 'server_error'
          : m.contains('reason: no data')
          ? 'no_data'
          : m.contains('reason: no such name')
          ? 'no_name'
          : m.contains('reason: suppressed')
          ? 'suppressed'
          : 'unknown';
    } else if (m.contains('Renewing negative TTL')) {
      final renewal = _renew.firstMatch(m);
      if (renewal == null) return;
      row['step'] = 'renew';
      row['oldTtl'] = int.parse(renewal[1]!);
      row['newTtl'] = int.parse(renewal[2]!);
    } else if (m.contains('GenerateNegativeResponse:')) {
      row['step'] = 'generated';
    } else if (m.contains('Query suppressed for')) {
      row['step'] = 'suppressed';
    } else {
      if (!m.contains('flags:')) return;
      token = _wireName.firstMatch(m)?[1];
      if (token == null) return;
      final send = _send.firstMatch(m);
      if (m.contains('] Sent ') && send != null) {
        row['step'] = 'send';
        row['attempt'] = int.parse(send[1]!);
      } else if (m.contains('] Received ') && m.contains(' response from ')) {
        row['step'] = 'receive';
        row['rcode'] = _rcode.firstMatch(m)?[1]?.toLowerCase() ?? 'other';
      } else {
        return;
      }
    }
    if (_history.length >= 2048) {
      historyOmitted++;
      return;
    }
    _history.add((token: token, q: q, row: row));
  }

  // Query numbers can be reused. Attribute a nameless daemon signal only
  // to a unique, nearby wire or result event for the same question.
  List<Fields> history() {
    final result = <Fields>[];
    final nearby = <String, List<({int us, String token})>>{};
    for (final e in _history) {
      if (e.token != null) {
        (nearby[e.q] ??= []).add((
          us: e.row['offsetUs'] as int,
          token: e.token!,
        ));
      }
    }
    final queries = <String, int>{};
    for (final e in _history) {
      if (!e.row.containsKey('step')) continue;
      var token = e.token;
      if (token == null) {
        final at = e.row['offsetUs'] as int;
        final names = nearby[e.q]
            ?.where((v) => (v.us - at).abs() <= 100000)
            .map((v) => v.token)
            .toSet();
        if (names == null || names.length != 1) continue;
        token = names.single;
      }
      final ref = _refs[token];
      if (ref == null) continue;
      if (result.length >= 144) {
        historyOmitted++;
        continue;
      }
      final turn = queries.putIfAbsent('$ref/${e.q}', () => queries.length + 1);
      result.add({
        ...e.row,
        'nameRef': ref,
        'questionRef': turn,
        if (e.token == null) 'byQuestion': true,
      });
    }
    return result;
  }

  List<Fields> get rows => _pending.values.toList();
}

class MacResolverState {
  List<String>? _baseline;
  Fields parse(String text) {
    final main = text.split(RegExp(r'^resolver #2\b', multiLine: true)).first;
    final servers = RegExp(
      r'nameserver\[\d+\]\s*:\s*(\S+)',
    ).allMatches(main).map((m) => m[1]!).toList();
    if (servers.isNotEmpty) _baseline ??= servers;
    final prior = _baseline;
    final changed =
        prior != null &&
        (prior.length != servers.length ||
            Iterable<int>.generate(
              servers.length,
            ).any((i) => prior[i] != servers[i]));
    final reach = RegExp(
      r'reach\s*:\s*0x[0-9a-fA-F]+\s*\(([^)]*)\)',
    ).firstMatch(main);
    return {
      'primary': servers.length,
      'changed': changed,
      'loopback': servers.any((s) => s.startsWith('127.') || s == '::1'),
      'reachable': reach == null
          ? null
          : RegExp(r'(^|,\s*)Reachable(,|$)').hasMatch(reach[1]!),
      'ipv4': main.contains('Request A records'),
      'tunnel': RegExp(r'if_index\s*:.*\(utun\d+\)').hasMatch(main),
      'scoped': text.contains('for scoped queries'),
    };
  }
}

/// Local, unprivileged observation only. No lookups, cache flushes, live
/// log-level changes, or network operations. Stop invalidates all callbacks.
class _MacDnsWindow {
  final _timers = <Timer>[];
  final _children = <Process>{};
  final _state = MacResolverState();
  final snapshots = <Fields>[];
  List<Fields> answers = [];
  DateTime? _wake;
  DateTime? _sleep;
  List<Fields> events = [];
  int lookbackMs = 0;
  int historyOmitted = 0;
  int unlinked = 0;
  int _generation = 0;
  int coveredMs = 0;
  int omitted = 0;
  int readErrors = 0;
  bool _running = false;

  void stop() {
    _generation++;
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
    for (final child in _children) {
      child.kill();
    }
    _children.clear();
    _running = false;
  }

  void observe(Fields row) {
    final phase = row['phase'];
    if (phase == 'wake' && _running) return;
    stop();
    final gen = _generation;
    if (phase == 'armed') {
      unawaited(_snapshot(gen));
      return;
    }

    final now = DateTime.now().toUtc();
    final day = now.toIso8601String().split('T').first;
    var stamp = DateTime.tryParse('${day}T${row['utc']}');
    if (stamp == null) return;
    if (stamp.difference(now).inHours > 12) {
      stamp = stamp.subtract(const Duration(days: 1));
    }
    if (now.difference(stamp).inHours > 12) {
      stamp = stamp.add(const Duration(days: 1));
    }
    final anchor = stamp.subtract(
      Duration(milliseconds: row['elapsed_ms'] as int),
    );
    if (phase == 'sleep') {
      _sleep = anchor;
      return;
    }
    if (phase != 'wake') return;
    _running = true;
    answers = [];
    snapshots.removeWhere((s) => s['phase'] == 'wake');
    coveredMs = 0;
    omitted = 0;
    readErrors = 0;
    _wake = anchor;
    events = [];
    historyOmitted = 0;
    unlinked = 0;
    lookbackMs = 0;
    for (final sec in [
      0,
      1,
      3,
      5,
      6,
      7,
      8,
      10,
      15,
      20,
      25,
      30,
      35,
      37,
      40,
      45,
      51,
    ]) {
      _timers.add(
        Timer(Duration(seconds: sec), () => unawaited(_snapshot(gen))),
      );
    }
    for (final sec in [15, 49, 55]) {
      _timers.add(
        Timer(Duration(seconds: sec), () => unawaited(_collect(gen))),
      );
    }
  }

  Future<bool> _read(
    int gen,
    String command,
    List<String> args,
    void Function(String) line,
  ) async {
    if (gen != _generation) return false;
    Process? process;
    Timer? timeout;
    try {
      final child = await Process.start(
        command,
        args,
        includeParentEnvironment: false,
        environment: const {
          'PATH': '/usr/bin:/bin:/usr/sbin:/sbin',
          'LC_ALL': 'C',
        },
      );
      process = child;
      if (gen != _generation) {
        child.kill();
        return false;
      }
      _children.add(child);
      timeout = Timer(const Duration(seconds: 5), () => child.kill());
      unawaited(child.stderr.drain<void>());
      var bytes = 0;
      await for (final s
          in child.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        bytes += s.length;
        if (bytes > 8388608 || gen != _generation) {
          child.kill();
          return false;
        }
        line(s);
      }
      return await child.exitCode == 0;
    } on Object {
      process?.kill();
      return false;
    } finally {
      timeout?.cancel();
      _children.remove(process);
    }
  }

  Future<void> _snapshot(int gen) async {
    final start = DateTime.now().toUtc();
    final buf = StringBuffer();
    final ok = await _read(gen, '/usr/sbin/scutil', ['--dns'], buf.writeln);
    if (gen != _generation) return;
    snapshots.add({
      'phase': _wake == null ? 'armed' : 'wake',
      if (_wake != null) 'offsetMs': start.difference(_wake!).inMilliseconds,
      'ok': ok,
      if (ok) ..._state.parse(buf.toString()),
    });
  }

  Future<void> _collect(int gen) async {
    final wake = _wake!;
    final through = DateTime.now().toUtc().difference(wake).inMilliseconds;
    final prior = _sleep;
    final span = prior == null
        ? 0
        : wake.difference(prior).inMilliseconds.clamp(0, 600000);
    // The macOS store is read retrospectively after full wake. Avoid
    // scheduling work during sleep or extending a maintenance wake.
    for (final ms in {span, 0}) {
      final q = MacDnsAnswers(wake, lookbackMs: ms);
      final ok = await _read(
        gen,
        '/usr/bin/log',
        [
          'show',
          '--last',
          '${(ms / 1000).ceil() + 65}s',
          '--style',
          'ndjson',
          '--predicate',
          'process == "mDNSResponder" AND (eventMessage CONTAINS "DNSServiceQueryRecord" '
              'OR eventMessage CONTAINS "getaddrinfo result" OR eventMessage CONTAINS "query #" '
              'OR eventMessage CONTAINS "response from" OR eventMessage CONTAINS "negative TTL" '
              'OR eventMessage CONTAINS "GenerateNegativeResponse" OR eventMessage CONTAINS "Query suppressed")',
        ],
        (s) {
          if (s.startsWith('{')) q.consume(s);
        },
      );
      if (gen != _generation) return;
      if (!ok) {
        readErrors++;
        continue;
      }
      if (through > coveredMs && q.rows.length >= answers.length) {
        coveredMs = through;
        answers = q.rows;
        omitted = q.omitted;
        events = q.history();
        lookbackMs = ms;
        historyOmitted = q.historyOmitted;
        unlinked = q.unlinked;
      }
      break;
    }
  }
}
