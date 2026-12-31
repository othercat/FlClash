import 'dart:io';

import 'package:flutter/foundation.dart';

typedef MacOSDnsCommand = Future<ProcessResult> Function(String, List<String>);

class MacOSDns {
  MacOSDns({MacOSDnsCommand? run}) : _run = run ?? Process.run;

  final MacOSDnsCommand _run;
  static const _networkSetup = '/usr/sbin/networksetup';
  static const _additional = '223.5.5.5';

  // Only remember writes which actually succeeded. The default interface can
  // change between turning TUN on and off (USB, Wi-Fi, another VPN).
  final _original = <String, List<String>>{};
  Future<void> _pending = Future<void>.value();

  static String? serviceForDevice(String order, String device) {
    final header = RegExp(r'^\(\d+\)\s+(.+)$');
    final hardware = RegExp(r'(?:^|,\s*)Device:\s*([^,)]+)\s*\)$');
    String? service;
    for (final raw in order.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final match = header.firstMatch(line);
      if (match != null) {
        service = match.group(1);
        continue;
      }
      if (hardware.firstMatch(line)?.group(1)?.trim() == device) {
        if (service != null) return service;
      }
      service = null;
    }
    return null;
  }

  Future<String?> get defaultServiceName async {
    final route = await _run('/sbin/route', ['-n', 'get', 'default']);
    if (route.exitCode != 0) return null;
    final device = RegExp(
      r'^\s*interface:\s*(\S+)\s*$',
      multiLine: true,
    ).firstMatch(route.stdout.toString())?.group(1);
    if (device == null) return null;
    final order = await _run(_networkSetup, ['-listnetworkserviceorder']);
    if (order.exitCode != 0) return null;
    return serviceForDevice(order.stdout.toString(), device);
  }

  Future<List<String>?> _read(String service) async {
    final result = await _run(_networkSetup, ['-getdnsservers', service]);
    if (result.exitCode != 0) return null;
    final output = result.stdout.toString().trim();
    if (output == "There aren't any DNS Servers set on $service.") {
      return const [];
    }
    final servers = output.split(RegExp(r'\s+'));
    if (servers.any((s) => InternetAddress.tryParse(s) == null)) return null;
    return servers;
  }

  Future<bool> _write(String service, List<String> servers) async {
    final result = await _run(_networkSetup, [
      '-setdnsservers',
      service,
      if (servers.isEmpty) 'Empty' else ...servers,
    ]);
    return result.exitCode == 0;
  }

  Future<void> _restore(String service) async {
    final original = _original[service]!;
    final current = await _read(service);
    if (current == null) return; // retry when the service is available
    // Never revert a change made by the user or another client.
    if (!listEquals(current, [...original, _additional]) ||
        (await _write(service, original) &&
            listEquals(await _read(service), original))) {
      _original.remove(service);
    }
  }

  Future<void> _update(bool restore) async {
    final service = restore ? null : await defaultServiceName;
    if (!restore && service == null) return;
    for (final old in _original.keys.toList()) {
      if (old != service) await _restore(old);
    }
    if (service == null || _original.containsKey(service)) return;
    final original = await _read(service);
    if (original == null || original.contains(_additional)) return;
    if (await _write(service, [...original, _additional])) {
      _original[service] = original;
    }
  }

  Future<bool> restoreDns() async {
    await updateDns(true);
    return _original.isEmpty;
  }

  Future<void> updateDns(bool restore) {
    // Toggle events and app exit must not overtake a pending read/write.
    _pending = _pending.then((_) async {
      try {
        await _update(restore);
      } on ProcessException {
        // Preserve outstanding snapshots for the next restore.
      }
    });
    return _pending;
  }
}
