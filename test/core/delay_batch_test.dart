import 'dart:async';

import 'package:fl_clash/core/delay_batch.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'batch defers ordinary work, deduplicates exact targets and lets Phantom proceed',
    () async {
      final gate = Completer<void>();
      final seen = <DelayTarget>[];
      var active = 0;
      var peak = 0;
      final task = runDelayBatch(
        [
          for (var i = 0; i < 16; i++) (name: 'node$i', url: 'https://test/'),
          (name: 'node0', url: 'https://test/'),
          (name: 'node0', url: 'http://test/'),
          (name: 'phantom', url: 'https://test/'),
        ],
        isFishport: (name) => name == 'phantom',
        test: (target) async {
          seen.add(target);
          if (target.name == 'phantom') return;
          active++;
          if (active > peak) peak = active;
          await gate.future;
          active--;
        },
      );
      expect(active, 4);
      expect(seen.last.name, 'phantom');
      gate.complete();
      await task;
      expect(seen, hasLength(18));
      expect(seen.toSet(), hasLength(18));
      expect(peak, 4);
    },
  );
}
