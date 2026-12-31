import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

typedef Fields = Map<String, Object?>;

/// Keeps only numeric timings and known outcomes. Never forward a log payload.
Fields? parseTcpTiming(String payload) {
  final start = RegExp(
    r'^\[TCP timing\] (\d{2}:\d{2}:\d{2}\.\d{3}Z) (reply|no_reply|dial_failed|no_payload|rejected|failed|early_write_failed|setup_failed)\b',
  ).firstMatch(payload);
  if (start == null) return null;
  final result = <String, Object?>{'utc': start[1], 'outcome': start[2]};
  for (final match in RegExp(
    r'\b(pre|dns|match|dial|incl_dns|retry_wait|peek|early|setup|first_up|first_down|reply_wait|total)=(\d{1,10})ms\b',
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
  // These three short hashes are randomized by the core for each capture.
  for (final match in RegExp(
    r'\b(target|route|exit)=([a-f0-9]{8})\b',
  ).allMatches(payload)) {
    result[match[1]!] = match[2];
  }
  return result;
}

class DiagnosticTools {
  DiagnosticTools({required this.status, required this.captureChanged});
  final Fields Function() status;
  final void Function(bool) captureChanged;
  final _results = Queue<Fields>();
  Timer? _expiry;
  Timer? _purge;
  DateTime? _until;
  int _sequence = 0;

  bool get capturing => _until != null;

  void _expire() {
    final limit = _until;
    if (limit != null && !DateTime.now().isBefore(limit)) stop();
  }

  void record(String payload) {
    if (!capturing) return;
    _expire();
    if (!capturing || !payload.startsWith('[TCP timing] ')) return;
    final entry = parseTcpTiming(payload);
    if (entry == null) return;
    if (_results.length >= 256) _results.removeFirst();
    _results.add({...entry, 'sequence': ++_sequence});
  }

  void stop() {
    if (!capturing) return;
    _until = null;
    _expiry?.cancel();
    _purge = Timer(const Duration(minutes: 10), _results.clear);
    captureChanged(false);
  }

  void dispose() {
    _expiry?.cancel();
    _purge?.cancel();
    _until = null;
    _results.clear();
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
      'Begin a temporary TCP timing sample. Default 120 seconds. The current core log level applies.',
      'seconds',
      600,
    ),
    _tool(
      'flclash_timings',
      'Read recent sanitized TCP timing records, oldest first. Default 32.',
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
          _results.clear();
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
          result = {
            'content': [
              {'type': 'text', 'text': jsonEncode(data)},
            ],
            'structuredContent': data,
            'isError': false,
          };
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
