import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

typedef _Endpoint = ({String host, int port, bool enabled});

/// Keep only settings owned by this process. Never persist a service name,
/// an exception list or a proxy address, and never replace a password proxy.
class MacProxyTransaction {
  MacProxyTransaction(this.run);
  final Future<ProcessResult> Function(String, List<String>) run;
  static const _tool = '/usr/sbin/networksetup';
  static const _types = ['webproxy', 'securewebproxy', 'socksfirewallproxy'];
  final _original = <(String, String), _Endpoint>{};
  final _owned = <(String, String), _Endpoint>{};
  // A successful address write may enable a previously disabled proxy.
  // Retain both possible values if the verification read is interrupted.
  final _restoring = <(String, String), _Endpoint>{};
  final _bypass = <String, List<String>>{};
  final _installed = <String, List<String>>{};
  final _retry = <String>{};
  Future<void> _pending = Future.value();

  Future<bool> _serial(Future<bool> Function() action) {
    final result = _pending.then((_) => action());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<String> _command(List<String> args) async {
    final r = await run(_tool, args);
    if (r.exitCode != 0) throw const FormatException();
    return r.stdout.toString().trim();
  }

  Future<_Endpoint> _read(String service, String kind) async {
    final output = await _command(['-get$kind', service]);
    final fields = <String, String>{};
    for (final line in output.split('\n')) {
      final i = line.indexOf(':');
      if (i > 0) fields[line.substring(0, i)] = line.substring(i + 1).trim();
    }
    if (!['Yes', 'No'].contains(fields['Enabled']) ||
        !['0', 'No'].contains(fields['Authenticated Proxy Enabled']) ||
        !fields.containsKey('Server')) throw const FormatException();
    final endpoint = (
      host: fields['Server']!,
      port: int.parse(fields['Port']!),
      enabled: fields['Enabled'] == 'Yes'
    );
    if (endpoint.enabled && (endpoint.host.isEmpty || endpoint.port <= 0))
      throw const FormatException();
    return endpoint;
  }

  Future<List<String>> _exceptions(String service) async {
    final text = await _command(['-getproxybypassdomains', service]);
    if (text == "There aren't any bypass domains set on $service." ||
        text.isEmpty) return [];
    if (text.startsWith("There aren't")) throw const FormatException();
    return text.split('\n');
  }

  Future<void> _setExceptions(String service, List<String> values) async {
    await _command([
      '-setproxybypassdomains',
      service,
      if (values.isEmpty) 'Empty' else ...values
    ]);
  }

  Future<bool> start(FutureOr<List<String>> devices, String host, int port,
          List<String> bypass) =>
      _serial(() async {
        final services = await devices;
        if (services.isEmpty || port <= 0 || port > 65535) return false;
        final desired = (host: host, port: port, enabled: true);
        // A detached service may still be enumerated by networksetup.
        // Roll back just that service, then continue with the new uplink.
        var complete = true;
        for (final service in services) {
          try {
            // A service can be recreated under the same name after a failed
            // restore. Re-read its settings before trusting cached ownership.
            final retry = _retry.contains(service);
            for (final kind in _types) {
              final key = (service, kind);
              if (!retry && _owned[key] == desired) continue;
              final before = await _read(service, kind);
              if (_owned.containsKey(key) &&
                  before != _owned[key] &&
                  before != _restoring[key] &&
                  !(retry && before == _original[key]))
                throw const FormatException();
              if (before == desired) continue;
              _original.putIfAbsent(key, () => before);
              _restoring.remove(key);
              _owned[key] = desired;
              // networksetup -set...proxy also enables that proxy.
              await _command(['-set$kind', service, host, '$port']);
              final after = await _read(service, kind);
              if (!after.enabled && after.host == host && after.port == port) {
                _owned[key] = after;
                await _command(['-set${kind}state', service, 'on']);
                _owned[key] = desired;
                if (await _read(service, kind) != desired)
                  throw const FormatException();
              } else if (after != desired) {
                throw const FormatException();
              }
            }
            if (!retry && listEquals(_installed[service], bypass)) continue;
            final before = await _exceptions(service);
            if (_installed.containsKey(service) &&
                !listEquals(before, _installed[service]) &&
                !(retry && listEquals(before, _bypass[service])))
              throw const FormatException();
            _retry.remove(service);
            if (listEquals(before, bypass)) continue;
            _bypass.putIfAbsent(service, () => before);
            _installed[service] = List.of(bypass);
            await _setExceptions(service, bypass);
            if (!listEquals(await _exceptions(service), bypass)) {
              throw const FormatException();
            }
          } catch (_) {
            complete = false;
            await _restore(only: service);
          }
        }
        return complete;
      });

  Future<bool> stop() => _serial(() => _restore());

  Future<bool> _restore({String? only}) async {
    var ok = true;
    for (final key in _original.keys.toList().reversed) {
      try {
        final (service, kind) = key;
        if (only != null && service != only) continue;
        final old = _original[key]!;
        final current = await _read(service, kind);
        if (current == _owned[key] || current == _restoring[key]) {
          var observed = current;
          final hasEndpoint = old.host.isNotEmpty && old.port > 0;
          if (hasEndpoint &&
              (current.host != old.host || current.port != old.port)) {
            await _command(['-set$kind', service, old.host, '${old.port}']);
            _restoring[key] = (host: old.host, port: old.port, enabled: true);
            // A zero exit code doesn't prove that the service accepted it.
            observed = await _read(service, kind);
            if (observed.host != old.host || observed.port != old.port) {
              throw const FormatException();
            }
            _owned[key] = observed;
            _restoring.remove(key);
          }
          if (observed.enabled != old.enabled) {
            await _command([
              '-set${kind}state', service, old.enabled ? 'on' : 'off'
            ]);
            observed = await _read(service, kind);
          }
          // macOS can retain a disabled address even for an empty baseline.
          if (observed.enabled != old.enabled || (hasEndpoint && observed != old)) {
            throw const FormatException();
          }
        }
        _restoring.remove(key);
        _original.remove(key);
        _owned.remove(key);
      } catch (_) {
        _retry.add(key.$1);
        ok = false;
      }
    }
    for (final service in _bypass.keys.toList()) {
      if (only != null && service != only) continue;
      try {
        if (listEquals(await _exceptions(service), _installed[service])) {
          await _setExceptions(service, _bypass[service]!);
          if (!listEquals(await _exceptions(service), _bypass[service])) {
            throw const FormatException();
          }
        }
        _bypass.remove(service);
        _installed.remove(service);
      } catch (_) {
        _retry.add(service);
        ok = false;
      }
    }
    _retry.removeWhere((name) =>
        !_bypass.containsKey(name) &&
        !_original.keys.any((key) => key.$1 == name));
    return ok;
  }
}
