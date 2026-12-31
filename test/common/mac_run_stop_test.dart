import 'dart:async';
import 'package:fl_clash/common/mac_run_stop.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'stop waits for both restores, deduplicates and then closes TUN',
    () async {
      final gate = MacRunStop();
      final proxy = Completer<bool>();
      final dns = Completer<bool>();
      final events = <String>[];
      Future<void> stop() => gate.stop(
        markStopped: () => events.add('off'),
        restoreProxy: () => proxy.future,
        restoreDns: () => dns.future,
        closeListener: () async {
          events.add('close');
          return true;
        },
        report: (p, d, c) => events.add('$p $d $c'),
      );
      final pending = stop();
      expect(identical(pending, stop()), isTrue);
      expect(gate.pending, isNotNull);
      proxy.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(events, ['off']);
      dns.complete(true);
      await pending;
      expect(events, ['off', 'close', 'true true true']);
      expect(gate.pending, isNull);
    },
  );

  test(
    'a transient proxy failure is retried before closing the listener',
    () async {
      final gate = MacRunStop();
      var attempts = 0;
      var dnsCalls = 0;
      final events = <String>[];
      await gate.stop(
        markStopped: () {},
        restoreProxy: () async => ++attempts == 2,
        restoreDns: () async => ++dnsCalls == 1,
        closeListener: () async {
          events.add('close $attempts');
          return true;
        },
        report: (p, d, c) => events.add('$p $d $c'),
      );
      expect(events, ['close 2', 'true true true']);
      expect(dnsCalls, 1);
    },
  );

  test(
    'a detached service does not block TUN shutdown or mask failure',
    () async {
      final gate = MacRunStop();
      final events = <String>[];
      await gate.stop(
        markStopped: () {},
        restoreProxy: () async => throw StateError('detached'),
        restoreDns: () async => true,
        closeListener: () async {
          events.add('close');
          return true;
        },
        report: (p, d, c) => events.add('$p $d $c'),
      );
      expect(events, ['close', 'false true true']);
    },
  );
}
