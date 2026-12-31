import 'dart:io';

/// Persist only complete, fixed-format lifecycle records. Do not copy raw
/// stdout, arbitrary errors, addresses, node names or user traffic.
class StartupLog {
  StartupLog(this.directory);
  final Future<String> Function() directory;
  Future<void> _pending = Future.value();
  static const maxBytes = 128 * 1024;
  static final _safe = RegExp(
    r'\[(?:Startup|Uplink)\] (?:failed (?:config|mixed|tun|dns|system|uplink|recovery)|'
    r'ready mixed=(?:true|false) tun=(?:true|false) dns=(?:true|false)|'
    r'sharing enabled=(?:true|false) active=(?:true|false)|'
    r'route available=(?:true|false) cellular=(?:true|false)|'
    r'cellular protection (?:on for (?:en|pdp_ip)\d+|off)|'
    r'(?:en|pdp_ip)\d+ TCP retransmissions \d+/\d+ in 10s, pausing automatic probes for 1m0s|'
    r'power (?:sleep|wake|unconfirmed)|cpu (?:app|core)=\d{1,5}|'
    r'stop (?:proxy|dns|listener) (?:ok|incomplete)|'
    r'proxy (?:apply|restore) (?:ok|incomplete)|'
    r'rollback (?:ok|incomplete)|system ready|stopped)',
  );

  Future<void> record(String line) {
    final match = _safe.firstMatch(line);
    if (match == null) return Future.value();
    final entry = '${DateTime.now().toUtc().toIso8601String()} ${match[0]}\n';
    return _pending = _pending.then((_) async {
      try {
        final file = File('${await directory()}/startup.log');
        if (await file.exists() &&
            await file.length() + entry.length > maxBytes) {
          await file.rename('${file.path}.1');
        }
        await file.writeAsString(entry, mode: FileMode.append);
      } catch (_) {
        // Diagnostics must not interfere with the listener or recovery.
      }
    });
  }
}
