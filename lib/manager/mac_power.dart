import 'dart:async';

import 'package:flutter/services.dart';

/// Screen blanking alone must not interrupt proxy activity on an awake Mac.
class MacPower {
  MacPower(this.probes, this.display, this.record);

  final Future<bool> Function(bool, int) probes;
  final void Function(bool) display;
  final Future<void> Function(String) record;
  static const _channel = MethodChannel('flclash/power');
  bool _sleeping = false;
  bool _dark = false;
  int _sequence = 0;
  Timer? _retry;

  void start() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'cpu') {
        unawaited(record('[Startup] cpu app=${call.arguments}'));
      } else {
        event(call.method);
      }
    });
  }

  void event(String name) {
    switch (name) {
      case 'dark':
        _dark = true;
      case 'light':
        _dark = false;
      case 'sleep':
      case 'wake':
        final asleep = name == 'sleep';
        if (_sleeping == asleep) return;
        _sleeping = asleep;
        _retry?.cancel();
        unawaited(record('[Startup] power $name'));
        unawaited(_send(asleep, ++_sequence, 0));
      default:
        return;
    }
    display(_sleeping || _dark);
  }

  Future<void> _send(bool asleep, int seq, int attempt) async {
    try {
      if (await probes(asleep, seq)) return;
    } catch (_) {
      // A core that is still connecting may not yet accept messages.
    }
    if (seq != _sequence) return;
    if (attempt == 3) {
      unawaited(record('[Startup] power unconfirmed'));
      return;
    }
    _retry = Timer(Duration(seconds: 2 << attempt), () {
      unawaited(_send(asleep, seq, attempt + 1));
    });
  }

  void dispose() {
    _sequence++;
    _retry?.cancel();
    _channel.setMethodCallHandler(null);
    display(false);
  }
}
