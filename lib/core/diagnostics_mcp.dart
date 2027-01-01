import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

part 'wake_dns.dart';

typedef Fields = Map<String, Object?>;

/// Keeps only numeric timings and known outcomes. Never forward a log payload.
Fields? parseTcpTiming(String payload) {
  final start = RegExp(
    r'^\[TCP timing\] (\d{2}:\d{2}:\d{2}\.\d{3}Z) (reply|no_reply|dial_failed|no_payload|rejected|failed|early_write_failed|setup_failed)\b',
  ).firstMatch(payload);
  if (start == null) return null;
  final result = <String, Object?>{'utc': start[1], 'outcome': start[2]};
  for (final match in RegExp(
    r'\b(pre|dns|match|dial|incl_dns|retry_wait|peek|early|setup|first_up|first_down|reply_wait|budget_wait|socket_start|socket|after_connect|socks_handshake|redial_start|redial_decision|total)=(\d{1,10})ms\b',
  ).allMatches(payload)) {
    result['${match[1]}_ms'] = int.parse(match[2]!);
  }
  final attempts = RegExp(r'\battempts=(\d{1,5})\b').firstMatch(payload);
  if (attempts == null || !result.containsKey('total_ms')) return null;
  result['attempts'] = int.parse(attempts[1]!);
  for (final match in RegExp(
    r'\b(cause|last_error)=(timeout|canceled|refused|reset|unreachable|eof|no_address|other)\b',
  ).allMatches(payload)) {
    result[match[1]!] = match[2];
  }
  final dns = RegExp(
    r'\bdns=\d+ms\((ok|skipped|timeout|no_address|other|canceled),(hit|miss|stale|mixed|unknown)\)',
  ).firstMatch(payload);
  if (dns != null) {
    result['dns_result'] = dns[1];
    result['cache'] = dns[2];
  }
  final socket = RegExp(
    r'\bsockets=(\d{1,5}) socket_kind=(loopback|external|local) socket_result=(queued|failed|connected)\b',
  ).firstMatch(payload);
  if (socket != null) {
    result['sockets'] = int.parse(socket[1]!);
    result['socketKind'] = socket[2];
    result['socketResult'] = socket[3];
  }
  final redial = RegExp(
    r'\bredial=(won|original|failed)\b',
  ).firstMatch(payload);
  if (redial != null) result['redial'] = redial[1];
  final detail = RegExp(
    r'\bfresh_status=(connected|canceled|timeout|host_unreachable|net_unreachable|net_down|addr_unavailable|refused|reset|blocked|other|skipped|unobserved) '
    r'fresh_stop=(none|window|policy|settled|request_timeout|request_cancel|connect_timeout|race_end|canceled|unknown)\b',
  ).firstMatch(payload);
  if (redial != null && detail != null) {
    result['fresh_status'] = detail[1];
    result['fresh_stop'] = detail[2];
    for (final match in RegExp(
      r'\b(fresh_delay|fresh_elapsed|fresh_budget|redial_decision)=(\d{1,10})us\b',
    ).allMatches(payload)) {
      result['${match[1]}_us'] = int.parse(match[2]!);
    }
  }
  // Peer labels are random per wake. Other hashes rotate per log capture.
  for (final match in RegExp(
    r'\b(target|route|exit|winner_peer|fresh_peer)=([a-f0-9]{8})\b',
  ).allMatches(payload)) {
    result[match[1]!] = match[2];
  }
  return result;
}

Fields? parseWakeTiming(String payload) {
  final row = RegExp(
    r'^\[Wake timing\] (\d{2}:\d{2}:\d{2}\.\d{3}Z) (armed|sleep|wake) '
    r'elapsed=(\d{1,7})ms route=(true|false) up=(true|false) '
    r'running=(true|false) ipv4=(true|false) media=(active|inactive|unknown) '
    r'changed=(true|false)$',
  ).firstMatch(payload);
  if (row == null) return null;
  return {
    'utc': row[1],
    'phase': row[2],
    'elapsed_ms': int.parse(row[3]!),
    'defaultRoute': row[4] == 'true',
    'up': row[5] == 'true',
    'running': row[6] == 'true',
    'ipv4': row[7] == 'true',
    'media': row[8],
    'interfaceChanged': row[9] == 'true',
  };
}

class DiagnosticTools {
  DiagnosticTools({
    required this.status,
    required this.captureChanged,
    this.macDns = false,
  });
  final bool macDns;
  _MacDnsWindow? _system;
  final _dns = <Fields>[];
  int _dnsEvicted = 0;
  final Fields Function() status;
  final void Function(bool) captureChanged;
  final _results = Queue<Fields>();
  final _wake = Queue<Fields>();
  Timer? _expiry;
  Timer? _purge;
  DateTime? _until;
  int _sequence = 0;

  bool get capturing => _until != null;

  void _expire() {
    final limit = _until;
    if (limit != null && !DateTime.now().isBefore(limit)) stop();
  }

  // Keep TUN questions, writes and upstream failures ahead of routine
  // cache hits, including when the stdio reply must be shortened.
  static void _trimDns(List rows) {
    final middle = rows.length ~/ 2;
    for (var distance = 0; distance <= middle; distance++) {
      for (final i in [middle + distance, middle - distance]) {
        if (i < 0 || i >= rows.length) continue;
        final row = rows[i] as Fields;
        if (row['path'] == 'internal' &&
            row['error'] == 'none' &&
            row['step'] != 'upstream' &&
            !(row['target'] as String).endsWith('_alias')) {
          rows.removeAt(i);
          return;
        }
      }
    }
    rows.removeAt(middle);
  }

  void record(String payload) {
    if (!capturing) return;
    _expire();
    if (!capturing) return;
    if (payload.startsWith('[Wake DNS] ')) {
      final item = parseWakeDns(payload);
      if (item == null) return;
      if (_dns.length >= 192) {
        _trimDns(_dns);
        _dnsEvicted++;
      }
      _dns.add(item);
      return;
    }
    if (payload.startsWith('[Wake timing] ')) {
      final item = parseWakeTiming(payload);
      if (item == null) return;
      if (_wake.length >= 64) _wake.removeFirst();
      _wake.add(item);
      _system?.observe(item);
      return;
    }
    final fast = payload.startsWith('[Wake TCP] ');
    if (!fast && !payload.startsWith('[TCP timing] ')) return;
    final entry = parseTcpTiming(
      fast ? payload.replaceFirst('[Wake TCP]', '[TCP timing]') : payload,
    );
    if (entry == null) return;
    if (_results.length >= 256) _results.removeFirst();
    _results.add({...entry, 'sequence': ++_sequence});
  }

  void stop() {
    if (!capturing) return;
    _until = null;
    _expiry?.cancel();
    _system?.stop();
    _purge = Timer(const Duration(minutes: 10), _clear);
    captureChanged(false);
  }

  void dispose() {
    _expiry?.cancel();
    _purge?.cancel();
    _until = null;
    _clear();
  }

  void _clear() {
    _results.clear();
    _wake.clear();
    _system?.stop();
    _system = null;
    _dns.clear();
    _dnsEvicted = 0;
  }

  static Fields _tool(
    String name,
    String description, [
    String? property,
    int? maximum,
  ]) => {
    'name': name,
    'description': description,
    'inputSchema': {
      'type': 'object',
      'properties': {
        ?property: {'type': 'integer', 'minimum': 1, 'maximum': maximum},
      },
      'additionalProperties': false,
    },
  };

  static final tools = [
    _tool(
      'flclash_status',
      'Read core, TUN and capture state, without profile data.',
    ),
    _tool(
      'flclash_capture_start',
      'Begin a temporary TCP timing sample. Default 120 seconds. Includes 15 seconds of link and TCP data and sleep-period resolver history and 55 seconds of DNS wake diagnostics.',
      'seconds',
      600,
    ),
    _tool(
      'flclash_timings',
      'Read sanitized TCP timings and passive wake link, system resolver, DNS relay and cache observations. TCP default 32.',
      'limit',
      128,
    ),
    _tool(
      'flclash_capture_stop',
      'Stop the MCP sample. Leave user logging as configured. Results expire after 10 minutes.',
    ),
  ];

  Fields _state() => {
    ...status(),
    'capturing': capturing,
    'expiresUtc': _until?.toUtc().toIso8601String(),
    'records': _results.length,
    'wakeRecords': _wake.length,
    'dnsRecords': _dns.length,
    'dnsEvicted': _dnsEvicted,
    'osDnsRecords': _system?.answers.length ?? 0,
    'osDnsReadErrors': _system?.readErrors ?? 0,
    'osDnsOmitted': _system?.omitted ?? 0,
    'osDnsCoveredMs': _system?.coveredMs ?? 0,
    'osDnsLookbackMs': _system?.lookbackMs ?? 0,
    'osDnsHistoryOmitted': _system?.historyOmitted ?? 0,
    'osDnsUnlinked': _system?.unlinked ?? 0,
    'osDnsEventCount': _system?.events.length ?? 0,
  };

  Fields call(String name, Fields args) {
    _expire();
    final spec = tools.where((tool) => tool['name'] == name).firstOrNull;
    if (spec == null) throw const FormatException();
    final properties = (spec['inputSchema'] as Fields)['properties']! as Map;
    for (final arg in args.entries) {
      final value = arg.value;
      if (!properties.containsKey(arg.key) ||
          value is! int ||
          value < 1 ||
          value > (properties[arg.key]['maximum'] as int)) {
        throw const FormatException();
      }
    }
    switch (name) {
      case 'flclash_capture_start':
        if (!capturing) {
          _clear();
          if (macDns && Platform.isMacOS) _system = _MacDnsWindow();
          _purge?.cancel();
          final length = Duration(seconds: args['seconds'] as int? ?? 120);
          _until = DateTime.now().add(length);
          _expiry = Timer(length, stop);
          captureChanged(true);
        }
      case 'flclash_capture_stop':
        stop();
      case 'flclash_timings':
        final limit = args['limit'] as int? ?? 32;
        return {
          ..._state(),
          'wake': _wake.toList(),
          'dns': _dns.toList(),
          'dnsAnchorUtc': _system?._wake?.toIso8601String(),
          'systemDns': _system?.answers.toList() ?? <Fields>[],
          'osDnsEvents': _system?.events.toList() ?? <Fields>[],
          'resolvers': _system?.snapshots.toList() ?? <Fields>[],
          'timings': _results
              .skip((_results.length - limit).clamp(0, 256))
              .toList(),
        };
    }
    return _state();
  }

  static const versions = ['2025-11-25', '2025-06-18', '2025-03-26'];

  Fields? dispatch(Object? request) {
    final id = request is Fields ? request['id'] : null;
    final validId = id is int || id is String;
    Fields reply(Fields data) => {
      'jsonrpc': '2.0',
      'id': validId ? id : null,
      ...data,
    };
    Fields failure(int code, String message) => reply({
      'error': {'code': code, 'message': message},
    });
    if (request is! Fields ||
        request['jsonrpc'] != '2.0' ||
        request['method'] is! String) {
      return failure(-32600, 'Invalid request');
    }
    if (!request.containsKey('id')) return null; // Never act on notifications.
    if (!validId) return failure(-32600, 'Invalid id');
    final params = request['params'] ?? <String, Object?>{};
    if (params is! Fields) return failure(-32602, 'Invalid params');
    Fields result;
    switch (request['method']) {
      case 'initialize':
        final version = params['protocolVersion'];
        result = {
          'protocolVersion': versions.contains(version)
              ? version
              : versions.first,
          'capabilities': {'tools': <String, Object?>{}},
          'serverInfo': {'name': 'flclash-diagnostics', 'version': '1.0.0'},
        };
      case 'ping':
        result = {};
      case 'tools/list':
        result = {'tools': tools};
      case 'tools/call':
        final name = params['name'];
        final args = params['arguments'] ?? <String, Object?>{};
        if (name is! String || args is! Fields) {
          return failure(-32602, 'Invalid tool arguments');
        }
        try {
          final data = call(name, args);
          // The existing stdio client reads at most 256 KiB including
          // both MCP representations. Keep DNS independent of TCP churn.
          while (true) {
            result = {
              'content': [
                {'type': 'text', 'text': jsonEncode(data)},
              ],
              'structuredContent': data,
              'isError': false,
            };
            if (name != 'flclash_timings' ||
                utf8.encode(jsonEncode(result)).length < 245760) {
              break;
            }
            final tcp = data['timings'] as List;
            final dns = data['dns'] as List;
            if (tcp.length > 16) {
              tcp.removeRange(0, 16);
              data['tcpOmitted'] = (data['tcpOmitted'] as int? ?? 0) + 16;
            } else if (dns.length >= 16) {
              for (var i = 0; i < 16; i++) {
                _trimDns(dns);
              }
              data['dnsOmitted'] = (data['dnsOmitted'] as int? ?? 0) + 16;
            } else {
              throw const FormatException();
            }
          }
        } on FormatException {
          return failure(-32602, 'Unknown tool or invalid arguments');
        }
      default:
        return failure(-32601, 'Method not found');
    }
    return reply({'result': result});
  }
}

// HttpServer.listenOn needs a ServerSocket. Keep client authentication mandatory
// during the TLS handshake, including for requests without a certificate.
class _AuthenticatedSocket extends StreamView<Socket> implements ServerSocket {
  _AuthenticatedSocket(this.socket) : super(socket);
  final SecureServerSocket socket;
  @override
  InternetAddress get address => socket.address;
  @override
  int get port => socket.port;
  @override
  Future<ServerSocket> close() async {
    await socket.close();
    return this;
  }
}

class DiagnosticsServer {
  DiagnosticsServer(this.tools);
  final DiagnosticTools tools;
  HttpServer? _http;
  SecureServerSocket? _listener;
  bool _disposed = false;
  int _active = 0;

  static bool isPrivateV4(InternetAddress ip) {
    if (ip.type != InternetAddressType.IPv4) return false;
    final a = ip.rawAddress;
    return a[0] == 10 ||
        (a[0] == 172 && a[1] >= 16 && a[1] <= 31) ||
        (a[0] == 192 && a[1] == 168);
  }

  Future<void> start(Directory dir) async {
    final config =
        jsonDecode(await File('${dir.path}/listen.json').readAsString())
            as Fields;
    final address = InternetAddress(config['address'] as String);
    final peer = InternetAddress(config['peer'] as String);
    final port = config['port'] as int;
    if (!isPrivateV4(address) ||
        !isPrivateV4(peer) ||
        port < 1024 ||
        port > 65535 ||
        address.address == peer.address) {
      throw const FormatException(
        'Expected two distinct private IPv4 addresses and an unprivileged port',
      );
    }
    final client = await File('${dir.path}/client.pem').readAsBytes();
    final pin = sha256.convert(
      base64Decode(
        utf8.decode(client).replaceAll(RegExp(r'-----[A-Z ]+-----|\s'), ''),
      ),
    );
    final ctx = SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2
      ..useCertificateChain('${dir.path}/server.pem')
      ..usePrivateKey('${dir.path}/server.key')
      ..setTrustedCertificatesBytes(client);
    if (_disposed) return;
    final socket = await SecureServerSocket.bind(
      address,
      port,
      ctx,
      requireClientCertificate: true,
      backlog: 8,
    );
    if (_disposed) {
      await socket.close();
      return;
    }
    _listener = socket;
    final http = HttpServer.listenOn(_AuthenticatedSocket(socket))
      ..idleTimeout = const Duration(seconds: 8)
      ..autoCompress = false
      ..serverHeader = null;
    _http = http;
    http.listen(
      (r) => unawaited(_handle(r, peer, '${address.address}:$port', pin)),
      onError: (Object _) {},
    );
  }

  Future<void> _handle(
    HttpRequest req,
    InternetAddress peer,
    String host,
    Digest pin,
  ) async {
    final res = req.response;
    res.persistentConnection = false;
    res.headers.set('Cache-Control', 'no-store');
    _active++;
    try {
      final cert = req.certificate;
      final headers = req.headers;
      if (_disposed ||
          req.connectionInfo?.remoteAddress.address != peer.address ||
          cert == null ||
          sha256.convert(cert.der) != pin ||
          headers.value('host') != host ||
          headers['origin'] != null) {
        res.statusCode = 403;
        return;
      }
      if (req.uri.path != '/mcp' || req.uri.hasQuery) {
        res.statusCode = 404;
        return;
      }
      if (req.method != 'POST') {
        res.statusCode = 405;
        res.headers.set('allow', 'POST');
        return;
      }
      final version = headers.value('mcp-protocol-version');
      if (version != null && !DiagnosticTools.versions.contains(version)) {
        res.statusCode = 400;
        return;
      }
      if (headers.contentType?.mimeType != 'application/json') {
        res.statusCode = 415;
        return;
      }
      if (_active > 4) {
        res.statusCode = 429;
        return;
      }
      if (req.contentLength > 16384) {
        res.statusCode = 413;
        return;
      }
      final bytes = <int>[];
      await for (final part in req.timeout(const Duration(seconds: 4))) {
        if (bytes.length + part.length > 16384) {
          res.statusCode = 413;
          return;
        }
        bytes.addAll(part);
      }
      final response = tools.dispatch(jsonDecode(utf8.decode(bytes)));
      if (response == null) {
        res.statusCode = 202;
        return;
      }
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(response));
    } on FormatException {
      res.statusCode = 400;
    } on Object {
      res.statusCode = 500;
    } finally {
      _active--;
      try {
        await res.close();
      } on Object {
        /* Client disconnected. */
      }
    }
  }

  Future<void> close() async {
    _disposed = true;
    await _http?.close(force: true);
    await _listener?.close();
  }
}
