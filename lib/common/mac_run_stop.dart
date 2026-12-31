import 'dart:async';

/// Keep the local endpoint available until macOS has released it. Both
/// restore operations enqueue behind their own in-flight writes.
class MacRunStop {
  Future<void>? _pending;
  Future<void>? get pending => _pending;

  Future<void> stop({
    required void Function() markStopped,
    required Future<bool?> Function() restoreProxy,
    required Future<bool> Function() restoreDns,
    required Future<bool> Function() closeListener,
    required void Function(bool, bool, bool) report,
  }) {
    final existing = _pending;
    if (existing != null) return existing;
    final done = Completer<void>();
    _pending = done.future;

    Future<bool> attempt(Future<bool?> Function() operation) async {
      try {
        return await operation() == true;
      } catch (_) {
        return false;
      }
    }

    Future<void> run() async {
      try {
        markStopped();
        var results = await Future.wait([
          attempt(restoreProxy),
          attempt(restoreDns),
        ]);
        if (results.contains(false)) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          results = await Future.wait([
            if (!results.first) attempt(restoreProxy) else Future.value(true),
            if (!results.last) attempt(restoreDns) else Future.value(true),
          ]);
        }
        final closed = await attempt(closeListener);
        report(results.first, results.last, closed);
      } finally {
        _pending = null;
      }
    }

    done.complete(run());
    return done.future;
  }
}
