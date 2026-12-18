typedef DelayTarget = ({String name, String url});

// Create requests lazily. Batching an iterable of already-started Futures
// cannot limit work or prevent their IPC timers expiring in the queue.
Future<void> runDelayBatch(
  Iterable<DelayTarget> targets, {
  required bool Function(String name) isFishport,
  required Future<void> Function(DelayTarget target) test,
}) async {
  final ordinary = <DelayTarget>[];
  final phantom = <DelayTarget>[];
  for (final target in targets.toSet()) {
    (isFishport(target.name) ? phantom : ordinary).add(target);
  }
  var index = 0;
  Future<void> worker() async {
    while (index < ordinary.length) {
      await test(ordinary[index++]);
    }
  }

  await Future.wait([
    for (var i = 0; i < 4 && i < ordinary.length; i++) worker(),
    // The native Phantom queue owns ordering, coalescing and queue feedback.
    for (final target in phantom) test(target),
  ]);
}
